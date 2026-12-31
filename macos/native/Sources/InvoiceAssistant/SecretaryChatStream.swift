import Foundation

typealias SecretaryAnswerHandler = @MainActor @Sendable (String) -> Void

/// Only expose the first JSON string named `message`. A late or out-of-order
/// message is displayed after validation instead of guessing from tool payloads.
struct SecretaryAnswerStream {
    private var lastDelivery: TimeInterval = -1
    private var delivered = ""
    private var complete = false
    static let totalLimit = 16 * 1024 * 1024
    static let lineLimit = 4 * 1024 * 1024

    static func visible(_ raw: String) -> (text: String, closed: Bool)? {
        guard let start = raw.range(of: #"^\s*(?:```(?:json)?\s*)?\{\s*"message"\s*:\s*""#,
                                    options: [.regularExpression, .caseInsensitive]) else { return nil }
        let bytes = raw[start.upperBound...].utf8
        var end = bytes.startIndex, closed = false
        while end < bytes.endIndex {
            if bytes[end] == 34 { closed = true; break }
            if bytes[end] == 92 {
                let escape = bytes.index(after: end)
                guard escape < bytes.endIndex else { break }
                let width = bytes[escape] == 117 ? 6 : 2
                guard let next = bytes.index(end, offsetBy: width, limitedBy: bytes.endIndex) else { break }
                end = next
            } else {
                end = bytes.index(after: end)
            }
        }
        var quoted = Data([34])
        quoted.append(contentsOf: bytes[..<end])
        quoted.append(34)
        // This also rejects broken UTF-16 surrogate pairs and invalid escapes.
        guard var value = try? JSONDecoder().decode(String.self, from: quoted) else { return nil }
        value = clean(value)
        if !closed, let bracket = value.lastIndex(of: "["), "[mail.body]".hasPrefix(value[bracket...].lowercased()) {
            value.removeSubrange(bracket...)
        }
        return (value, closed)
    }

    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "[mail.body]", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func emit(_ raw: String, to handler: SecretaryAnswerHandler, force: Bool = false) async {
        let now = ProcessInfo.processInfo.systemUptime
        guard !Task.isCancelled, !complete, force || now - lastDelivery >= 0.075 else { return }
        lastDelivery = now
        guard let result = Self.visible(raw) else { return }
        complete = result.closed
        if result.text != delivered && !result.text.isEmpty {
            delivered = result.text
            await handler(result.text)
        }
    }
}

/// Supports chat-completions SSE (including multi-line data and usage-only
/// events). Reasoning, tool calls, events from other choices and error bodies
/// never become part of the answer.
struct SecretarySSE {
    private var data = ""
    private(set) var raw = ""
    private(set) var usage: [String: Any]?
    private(set) var done = false
    private var finished = false
    mutating func receive(_ line: String) throws -> Bool {
        guard !done else { return false }
        if line.hasPrefix("data:") {
            if !data.isEmpty { data.append("\n") }
            data += line.dropFirst(5).drop(while: { $0 == " " })
            guard data.utf8.count <= SecretaryAnswerStream.lineLimit else { throw aiError("AI 返回的单条内容过长，请分批处理。") }
            return false
        }
        guard line.isEmpty, !data.isEmpty else { return false }
        defer { data.removeAll(keepingCapacity: true) }
        if data.trimmingCharacters(in: .whitespaces) == "[DONE]" { done = true; return false }
        guard let obj = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
              obj["error"] == nil, let choices = obj["choices"] as? [[String: Any]] else {
            throw aiError("AI 流式回复中断或格式错误，请重试。")
        }
        if let info = obj["usage"] as? [String: Any] { usage = info }
        guard let first = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return false }
        if let reason = first["finish_reason"] as? String, !reason.isEmpty {
            guard reason == "stop" else { throw aiError("本次回答未能完整生成，请缩小范围后再试。") }
            finished = true
        }
        let part = (first["delta"] ?? first["message"]) as? [String: Any]
        guard let value = part?["content"] as? String, !value.isEmpty else { return false }
        raw += value
        return true
    }
    mutating func finish() throws -> String {
        _ = try receive("")
        guard (done || finished), !raw.isEmpty else { throw aiError("AI 回复不完整，请重试。") }
        return raw
    }
}

func secretaryStreamingAPI(_ request: URLRequest, session: URLSession, settings: AppSettings, body: [String: Any],
                           onAnswer: SecretaryAnswerHandler) async throws -> String {
    var req = request
    var payload = body
    payload["stream"] = true
    payload["stream_options"] = ["include_usage": true]
    while true {
        try Task.checkCancellation()
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (bytes, response) = try await session.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            // Retry a rejected unsupported option only, never an interrupted or
            // partially accepted request, and never copy service errors to UI.
            if [400, 422].contains(status), payload["stream"] != nil {
                var rejected = Data()
                for try await byte in bytes.prefix(8_192) { rejected.append(byte) }
                let reason = String(decoding: rejected, as: UTF8.self).lowercased()
                if reason.contains("stream_options"), payload.removeValue(forKey: "stream_options") != nil { continue }
                if reason.contains("stream") && !reason.contains("stream_options") {
                    payload = body
                    continue
                }
            }
            throw aiError("接口请求失败（HTTP \(status)），请检查地址、密钥和模型。")
        }
        var preview = SecretaryAnswerStream(), parser = SecretarySSE()
        var buffer = Data(), count = 0
        // Some compatible endpoints ignore `stream` and return a single JSON body.
        var single = response.mimeType?.lowercased() == "application/json"
        for try await byte in bytes {
            count += 1
            guard count <= SecretaryAnswerStream.totalLimit, buffer.count <= SecretaryAnswerStream.lineLimit else {
                throw aiError("AI 回复过大，请分批处理。")
            }
            if count.isMultiple(of: 4_096) { try Task.checkCancellation() }
            if !single && byte == 10 {
                if buffer.last == 13 { buffer.removeLast() }
                guard let value = String(data: buffer, encoding: .utf8) else { throw aiError("无法读取 AI 回复。") }
                if value.trimmingCharacters(in: .whitespaces).hasPrefix("{") {
                    single = true
                    buffer.append(byte)
                    continue
                }
                buffer.removeAll(keepingCapacity: true)
                if try parser.receive(value) { await preview.emit(parser.raw, to: onAnswer) }
                if parser.done { break }
            } else { buffer.append(byte) }
        }
        try Task.checkCancellation()
        if single || buffer.first == 123 {
            guard let obj = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                  let first = (obj["choices"] as? [[String: Any]])?.first,
                  (first["finish_reason"] as? String ?? "stop") == "stop",
                  let message = first["message"] as? [String: Any], let text = message["content"] as? String else {
                throw aiError("服务未返回完整的 Chat Completions 内容。")
            }
            SecretaryUsage.record(settings, usage: obj["usage"] as? [String: Any])
            return text
        }
        if !buffer.isEmpty { _ = try parser.receive(String(decoding: buffer, as: UTF8.self)) }
        let text = try parser.finish()
        await preview.emit(text, to: onAnswer, force: true)
        SecretaryUsage.record(settings, usage: parser.usage)
        return text
    }
}

/// Parse only documented public answer events. The final message/file is
/// authoritative; incomplete blocks never execute actions or enter history.
struct SecretaryCLIEvents {
    let codex: Bool
    init(codex: Bool) { self.codex = codex }
    private var pending = Data()
    private var count = 0
    private(set) var raw = ""
    private(set) var final: String?
    private(set) var usage: [String: Any]?
    mutating func consume(_ bytes: Data, eof: Bool = false) throws {
        count += bytes.count
        guard count <= SecretaryAnswerStream.totalLimit else { throw aiError("AI 启动器输出过大，已停止。") }
        pending.append(bytes)
        while let newline = pending.firstIndex(of: 10) {
            try parse(pending[..<newline])
            pending.removeSubrange(...newline)
        }
        guard pending.count <= SecretaryAnswerStream.lineLimit else { throw aiError("AI 启动器返回的单条内容过长。") }
        if eof && !pending.isEmpty { try parse(pending); pending.removeAll() }
    }
    private mutating func parse(_ bytes: Data) throws {
        guard bytes.count <= SecretaryAnswerStream.lineLimit else { throw aiError("AI 启动器返回的单条内容过长。") }
        guard let row = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let type = row["type"] as? String, row["truncated"] as? Bool != true else { return }
        if codex {
            if type == "turn.completed", let value = row["usage"] as? [String: Any] {
                usage = value; return
            }
            guard ["item.started", "item.updated", "item.completed"].contains(type),
                  let item = row["item"] as? [String: Any], item["type"] as? String == "agent_message",
                  let text = item["text"] as? String, !text.isEmpty else { return }
            raw = text
            if type == "item.completed" { final = text }
        } else if let text = row["text"] as? String {
            if type == "text" { raw += text }
            if type == "final" { raw = text; final = text; usage = row["usage"] as? [String: Any] }
        }
    }
}
