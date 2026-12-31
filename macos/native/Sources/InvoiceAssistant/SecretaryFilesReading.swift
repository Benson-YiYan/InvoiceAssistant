import Foundation
import PDFKit
import Vision

extension SecretaryFiles {
    static func attachmentWarnings(_ context: String) -> String {
        guard let items = try? JSONSerialization.jsonObject(with: Data(context.utf8)) as? [[String: String]] else { return "" }
        let names = items.compactMap { $0["unreadable"] }
        return names.isEmpty ? "" : "已跳过无法读取的附件：" + names.joined(separator: "、")
    }

    static func context(for urls: [URL]) async throws -> String {
        guard !urls.isEmpty else { return "" }
        guard urls.count <= 10 else { throw SecretaryFileError("一次最多引用 10 个文件，请移除多余附件。") }
        let job = Task.detached(priority: .userInitiated) { () throws -> String in
            var result = [[String: String]](), total = 0
            var readable = [URL]()
            for url in urls {
                try Task.checkCancellation()
                guard url.isFileURL, !SecretaryNotes.isPrivate(url), inputFormats.contains(url.pathExtension.lowercased()),
                      let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey]),
                      v.isRegularFile == true, v.isSymbolicLink != true, v.isAliasFile != true,
                      url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
                      let size = v.fileSize, size > 0, size <= 20 * 1024 * 1024 else {
                    result.append(["unreadable": url.lastPathComponent]); continue
                }
                total += size
                guard total <= 50 * 1024 * 1024 else {
                    throw SecretaryFileError("附件每个最多 20 MB，合计最多 50 MB。")
                }
                readable.append(url)
            }
            let limit = min(16_000, 36_000 / urls.count)
            for url in readable {
                try Task.checkCancellation()
                do {
                    let text = try autoreleasepool { try SecretaryAttachment.text(url, limit: limit) }
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { throw SecretaryFileError("未识别出文字，请换用可读的文件。") }
                    var item = ["file": relativePath(url) ?? url.lastPathComponent, "text": String(text.prefix(limit))]
                    if text.count > limit { item["notice"] = "文字仅显示前 \(limit) 个字符，后续内容未读取。" }
                    result.append(item)
                } catch is CancellationError { throw CancellationError() }
                catch { result.append(["unreadable": url.lastPathComponent]) }
            }
            guard result.contains(where: { $0["text"] != nil }) else {
                throw SecretaryFileError("所选附件均无法读取，请检查是否为空、加密、已移动或超过 20 MB。")
            }
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
}

private enum SecretaryAttachment {
    static func text(_ url: URL, limit: Int) throws -> String {
        switch url.pathExtension.lowercased() {
        case "pdf": return try pdf(url, limit: limit)
        case "png", "jpg", "jpeg", "heic", "tif", "tiff": return try extractInvoice(url).text
        case "docx", "xlsx", "pptx": return try office(url, limit: limit)
        case "doc", "rtf":
            let data = try output("/usr/bin/textutil", ["-convert", "txt", "-encoding", "UTF-8", "-stdout", "-noload", url.path], maxBytes: 4_000_000)
            return String(decoding: data, as: UTF8.self)
        default:
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let encoding: String.Encoding = (data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])) ? .utf16 : .utf8
            guard let value = String(data: data, encoding: encoding) else { throw SecretaryFileError("请将文本另存为 UTF-8。") }
            return String(value.prefix(limit + 1))
        }
    }

    private static func pdf(_ url: URL, limit: Int) throws -> String {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.pageCount > 0 else {
            throw SecretaryFileError("PDF 已加密或损坏。")
        }
        var result = ""
        for i in 0..<min(40, doc.pageCount) {
            try Task.checkCancellation()
            let value: String = try autoreleasepool {
                guard let page = doc.page(at: i) else { throw SecretaryFileError("无法读取第 \(i + 1) 页。") }
                let raw = page.string ?? ""
                if !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return raw }
                let bounds = page.bounds(for: .cropBox)
                guard bounds.width > 0, bounds.height > 0 else { return "" }
                let scale = 2600 / max(bounds.width, bounds.height)
                let size = NSSize(width: bounds.width * scale, height: bounds.height * scale)
                guard let image = page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil) else { return "" }
                let req = VNRecognizeTextRequest()
                req.recognitionLanguages = ["zh-Hans", "en-US"]
                req.recognitionLevel = .accurate
                req.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
                return (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            }
            result += value + "\n"
            if result.count > limit { break }
        }
        if doc.pageCount > 40 { result = "（只解析了前 40 页）\n" + result }
        return result
    }

    /// Drain child output in bounded chunks. Never extract archive paths or
    /// expand embedded relationships. This also limits compressed Office data.
    private static func output(_ executable: String, _ args: [String], maxBytes: Int) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
        defer {
            timer.cancel()
            try? pipe.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
        }
        var data = Data()
        while let bytes = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            guard data.count + bytes.count <= maxBytes else { throw SecretaryFileError("文档解压后过大，请分拆后上传。") }
            data.append(bytes)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SecretaryFileError("无法提取文字，请检查文件是否损坏或已加密。") }
        return data
    }

    private static func office(_ url: URL, limit: Int) throws -> String {
        let listing = try output("/usr/bin/unzip", ["-Z1", url.path], maxBytes: 512_000)
        let entries = String(decoding: listing, as: UTF8.self).components(separatedBy: "\n")
        var remaining = 12 * 1024 * 1024
        func document(_ name: String, _ kind: OfficeText.Kind, _ strings: [String] = []) throws -> OfficeText {
            try Task.checkCancellation()
            let data = try output("/usr/bin/unzip", ["-p", url.path, name], maxBytes: remaining)
            remaining -= data.count
            return try OfficeText.parse(data, kind: kind, strings: strings)
        }
        let ext = url.pathExtension.lowercased()
        if ext == "docx" { return try document("word/document.xml", .word).text }
        let xlsx = ext == "xlsx"
        var strings = [String]()
        if xlsx && entries.contains("xl/sharedStrings.xml") {
            strings = try document("xl/sharedStrings.xml", .strings).shared
        }
        let pattern = xlsx ? #"^xl/worksheets/sheet[0-9]+\.xml$"# : #"^ppt/slides/slide[0-9]+\.xml$"#
        let matching = entries.filter { $0.range(of: pattern, options: .regularExpression) != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !matching.isEmpty else { throw SecretaryFileError("文档中没有可读取的工作表或幻灯片。") }
        let maxParts = xlsx ? 20 : 50
        var result = ""
        for (n, name) in matching.prefix(maxParts).enumerated() {
            let text = try document(name, xlsx ? .sheet : .slides, strings).text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result += "\(xlsx ? "工作表" : "幻灯片") \(n + 1)\n\(text)\n"
            }
            if result.count > limit { break }
        }
        if matching.count > maxParts { result = "（只解析了前 \(maxParts) 项）\n" + result }
        return result
    }
}

private final class OfficeText: NSObject, XMLParserDelegate {
    enum Kind { case word, strings, sheet, slides }
    let kind: Kind
    var shared: [String]
    var text = ""
    private var capture = false, cell = "", cellType = "", column = 0, cellColumn = 0

    private init(_ kind: Kind, _ strings: [String]) {
        self.kind = kind; self.shared = strings
    }

    static func parse(_ data: Data, kind: Kind, strings: [String]) throws -> OfficeText {
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw SecretaryFileError("Office 文档编码或 XML 声明不受支持。")
        }
        let reader = OfficeText(kind, strings)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse() else { throw SecretaryFileError("Office 文档结构异常，无法解析。") }
        return reader
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch kind {
        case .word, .slides:
            if elementName == "t" { capture = true }
            if elementName == "br" { text.append("\n") }
            if elementName == "tab" { text.append("\t") }
        case .strings:
            if elementName == "si" { cell = "" }
            if elementName == "t" { capture = true }
        case .sheet:
            if elementName == "row" { column = 0 }
            if elementName == "c" {
                cell = ""; cellType = attributeDict["t"] ?? ""
                let address = (attributeDict["r"] ?? "").utf8.prefix(3).prefix(while: { $0 >= 65 && $0 <= 90 })
                cellColumn = address.reduce(0) { $0 * 26 + Int($1) - 64 }
            }
            if elementName == "v" || elementName == "t" { capture = true }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard capture else { return }
        if kind == .word || kind == .slides { text += string } else { cell += string }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" || elementName == "v" { capture = false }
        switch kind {
        case .word, .slides:
            if elementName == "p" { text.append("\n") }
        case .strings:
            if elementName == "si" { shared.append(cell) }
        case .sheet:
            if elementName == "row" { text.append("\n") }
            if elementName == "c" {
                let index = max(column + 1, cellColumn)
                let spaces = index - max(column, 1)
                text += String(repeating: "\t", count: min(128, max(0, spaces)))
                if cellType == "s", let i = Int(cell), shared.indices.contains(i) { text += shared[i] }
                else { text += cell }
                column = index
            }
        }
        // Repeated shared-string references must not cause unbounded expansion.
        if text.utf8.count > 4_000_000 { parser.abortParsing() }
    }
}
