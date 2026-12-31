import Foundation
import SwiftUI
import Darwin

struct SecretaryModelChoice: Identifiable, Sendable {
    let id: String
    let name: String
    let efforts: [String]
    let isDefault: Bool
}

// Only the catalog protocol is used here. No thread, turn or invoice is sent to Codex.
enum SecretaryModelCatalog {
    private static let allowedEfforts = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func fetch(_ settings: AppSettings, timeout: TimeInterval = 25) throws -> [SecretaryModelChoice] {
        let tool = Process(), input = Pipe(), output = Pipe()
        tool.executableURL = URL(fileURLWithPath: try launcher(settings))
        tool.arguments = ["app-server"]
        tool.currentDirectoryURL = FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        tool.environment = environment
        tool.standardInput = input
        tool.standardOutput = output
        tool.standardError = FileHandle.nullDevice
        try tool.run()
        let pid = tool.processIdentifier
        let ownGroup = pid > 1 && getpgid(pid) == pid
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            try? writer.close()
            try? reader.close()
            // A Node launcher may have spawned another process holding stdout open.
            if ownGroup { _ = Darwin.kill(-pid, SIGTERM) }
            else if tool.isRunning { tool.terminate() }
            for _ in 0..<20 where tool.isRunning { usleep(10_000) }
            if ownGroup { _ = Darwin.kill(-pid, SIGKILL) }
            else if tool.isRunning { _ = Darwin.kill(pid, SIGKILL) }
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = Data()
        var block = [UInt8](repeating: 0, count: 16_384)
        let closed = aiError("Codex 提前断开连接，请检查命令路径和登录状态。")
        func send(_ object: [String: Any]) throws {
            try Task.checkCancellation()
            var bytes = try JSONSerialization.data(withJSONObject: object)
            bytes.append(10)
            do { try writer.write(contentsOf: bytes) } catch { throw closed }
        }
        func response(_ id: Int) throws -> [String: Any] {
            while ProcessInfo.processInfo.systemUptime < deadline {
                try Task.checkCancellation()
                if let index = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<index])
                    buffer.removeSubrange(...index)
                    guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          json["id"] as? Int == id, json["method"] == nil else { continue }
                    if let err = json["error"] as? [String: Any] {
                        let code = (err["code"] as? Int).map { "（RPC \($0)）" } ?? ""
                        throw aiError("Codex 拒绝了模型列表请求" + code + "。")
                    }
                    guard let result = json["result"] as? [String: Any] else { throw aiError("Codex 返回的模型数据无效。") }
                    return result
                }
                var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&fd, 1, 120)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { throw closed }
                let count = Darwin.read(fd.fd, &block, block.count)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw closed }
                buffer.append(contentsOf: block.prefix(count))
                guard buffer.count < 8_388_608 else { throw aiError("Codex 单页模型数据过大，已停止读取。") }
            }
            throw aiError("获取 Codex 模型列表超时，请检查网络或稍后重试。")
        }

        try send(["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "invoice_assistant", "version": "1.0"]]])
        _ = try response(1)
        try send(["method": "initialized"])
        var cursor: String?
        var choices = [SecretaryModelChoice](), seen = Set<String>()
        for id in 2...21 {
            var params: [String: Any] = ["limit": 100, "includeHidden": false]
            if let cursor { params["cursor"] = cursor }
            try send(["id": id, "method": "model/list", "params": params])
            let result = try response(id)
            guard let page = result["data"] as? [[String: Any]] else { throw aiError("Codex 返回的模型列表无效。") }
            for item in page {
                guard let model = item["model"] as? String, !model.isEmpty,
                      (item["hidden"] as? Bool) != true, seen.insert(model).inserted else { continue }
                let levels = (item["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
                let name = item["displayName"] as? String ?? ""
                choices.append(SecretaryModelChoice(id: model, name: name.isEmpty ? model : name,
                    efforts: allowedEfforts.filter(levels.contains), isDefault: item["isDefault"] as? Bool ?? false))
            }
            cursor = result["nextCursor"] as? String
            if cursor?.isEmpty != false { return choices }
        }
        throw aiError("Codex 模型列表超过 20 页，已停止读取。")
    }
}

struct SecretaryModelPicker: View {
    @Binding var settings: AppSettings
    @LocalState private var catalog = [SecretaryModelChoice]()
    @LocalState private var loading = false
    @LocalState private var failure = ""
    @LocalState private var refresh = 0
    @LocalState private var requestedPath: String?
    @LocalState private var requestID = UUID()

    private var codex: Bool { settings.provider == "codex" }
    private var model: Binding<String> {
        Binding(get: { (codex ? settings.codexModel : settings.harnessModel) ?? "" }, set: {
            if codex { settings.codexModel = $0; settings.codexEffort = "" }
            else { settings.harnessModel = $0 }
        })
    }
    private var effort: Binding<String> {
        Binding(get: { (codex ? settings.codexEffort : settings.harnessEffort) ?? "" }, set: {
            if codex { settings.codexEffort = $0 } else { settings.harnessEffort = $0 }
        })
    }
    private var levels: [String] {
        guard codex else { return ["off", "low", "high", "max"] }
        let selected = model.wrappedValue.isEmpty ? catalog.first(where: \.isDefault) : catalog.first { $0.id == model.wrappedValue }
        return selected?.efforts ?? []
    }
    private var refreshKey: String { "\(settings.provider)|\(settings.codexCommand)|\(refresh)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if codex {
                HStack {
                    Picker("模型", selection: model) {
                        Text("使用 Codex 默认模型").tag("")
                        if !model.wrappedValue.isEmpty && !catalog.contains(where: { $0.id == model.wrappedValue }) {
                            Text(model.wrappedValue + "（未验证）").tag(model.wrappedValue)
                        }
                        ForEach(catalog) { item in Text(item.name).tag(item.id) }
                    }
                    Button("刷新模型列表") { requestedPath = settings.codexCommand; refresh += 1 }.disabled(loading)
                    if loading { ProgressView().controlSize(.small) }
                }
                if !failure.isEmpty { Text(failure).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            } else {
                TextField("模型名，留空使用 Harness 的默认模型", text: model)
                Text("使用本机已登录的 DeepSeek Harness，请先在该应用中配置模型凭据。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("思考等级", selection: effort) {
                Text("工具默认").tag("")
                if !effort.wrappedValue.isEmpty && !levels.contains(effort.wrappedValue) {
                    Text(effort.wrappedValue + "（未验证）").tag(effort.wrappedValue)
                }
                ForEach(levels, id: \.self) { value in
                    Text(Self.effortLabels[value] ?? value).tag(value)
                }
            }
        }
        .task(id: refreshKey) {
            let token = UUID()
            requestID = token
            failure = ""
            loading = false
            catalog = []
            guard codex else { return }
            let snapshot = settings
            if !snapshot.codexCommand.isEmpty && snapshot.codexCommand != savedAI().codexCommand && requestedPath != snapshot.codexCommand {
                failure = "请点「刷新模型列表」读取所选启动器的模型。"
                return
            }
            do {
                try await Task.sleep(nanoseconds: 350_000_000)
                guard requestID == token else { return }
                loading = true
                let task = Task.detached(priority: .utility) { try SecretaryModelCatalog.fetch(snapshot) }
                let choices = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard requestID == token, !Task.isCancelled else { return }
                catalog = choices
                if choices.isEmpty { failure = "未取到可用模型，可继续使用 Codex 默认模型。" }
            } catch {
                if requestID == token && !Task.isCancelled { failure = error.localizedDescription }
            }
            if requestID == token { loading = false }
        }
    }

    private static let effortLabels = ["none": "关闭", "off": "关闭", "minimal": "最低", "low": "低", "medium": "中", "high": "高", "xhigh": "极高", "max": "最大"]
}
