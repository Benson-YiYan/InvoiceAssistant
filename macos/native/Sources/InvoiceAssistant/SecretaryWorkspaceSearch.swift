import SwiftUI
import Darwin

enum SecretaryWorkspacePolicy {
    /// An explicit refusal is also applied to the historical context. Attaching
    /// an unrelated document by itself is not a request to search the workspace.
    static func effective(_ mode: SecretaryMode, question: String) -> SecretaryMode {
        let negative = #"(?:不要|禁止|不用|不准|别|无需|不许|不得|避免|不想|不再|不从|不读|不查|不看|不引用|不使用|不访问)[^。；，\n]{0,14}工作区|工作区[^。；，\n]{0,8}(?:不要|禁止|不用|别|无需|不得|不许|不引用|不读取|不使用)"#
        let translated = #"\b(?:don['’]t|do not|never|avoid|without|no|sin|nunca|evita)\b[^.,;!?\n]{0,50}\b(?:workspace|espacio de trabajo)\b"#
        let refused = [negative, translated].contains { question.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
        return refused ? .forbid : mode
    }

    static func shouldSearch(question: String, mode: SecretaryMode, enabled: Bool,
                             hasReferences: Bool, hasAttachments: Bool) -> Bool {
        let effective = effective(mode, question: question)
        guard effective != .forbid, !hasReferences else { return false }
        if effective == .require { return true }
        let management = #"新建|创建|移动|重命名|删除|移除|清空|移到|拷贝|复制|另存|写入|保存|改名|编辑|替换|导出到|\b(?:create|move|rename|delete|remove|copy|save|edit|replace|crear?|mover?|mueve|renombra\w*|elimina\w*|borra\w*|copia\w*|guarda\w*|edita\w*)\b"#
        if question.range(of: management, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        let request = #"(?:查找|找出|查询|搜索|查阅|参考|引用|阅读|读取|查看|看看|根据|按照|结合|对照|用|查|找|从|看)[^。；，\n]{0,14}工作区|工作区[^。；，\n]{0,18}(?:找|查|看|读|参考|引用|核对|分析|总结|概括|提取|里的|中的)"#
        let translated = #"\b(?:search|find|read|refer|review|check|use|from|in|consulta\w*|busca\w*|revisa\w*|lee|leer|usa\w*|del|en)\b[^,;!?\n]{0,64}\b(?:workspace|espacio de trabajo)\b"#
        return [request, translated].contains { question.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } || (enabled && !hasAttachments)
    }

    static func references(in directory: SecretaryDirectory, question: String, slots: Int) async throws -> [URL] {
        guard slots > 0 else { return [] }
        let job = Task.detached(priority: .userInitiated) {
            let index = try SecretaryWorkspaceIndex.load(directory, question: question, automatic: true)
            let search = SecretaryWorkspaceIndex.Query(question)
            let matches = search.strongMatches(index.items)
            let ids = SecretaryWorkspaceIndex.choose(matches, limit: min(3, slots))
            guard !ids.isEmpty else { return [URL]() }
            return try index.selectedURLs(ids)
        }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
}

/// A short-lived, local index. Paths always come from SecretaryDirectory, never from the question.
struct SecretaryWorkspaceIndex {
    static let sampleCount = 8
    static let sampleBytes = 12 * 1024
    static let selectionLimit = 10
    static let byteLimit = 50 * 1024 * 1024
    private static let plainText: Set<String> = ["txt", "md", "tsv", "csv", "json"]

    struct Item: Identifiable {
        let id: String  // relative path, including the filename
        let size: Int
        let modified: Date?
        var excerpt = ""
        var name: String { (id as NSString).lastPathComponent }
        var folder: String { (id as NSString).deletingLastPathComponent }
    }

    let directory: SecretaryDirectory
    private(set) var items = [Item]()
    private(set) var limited = false
    private(set) var skipped = 0

    // Do not try to materialize cloud placeholders or open network shares.
    private static func local(_ url: URL) -> Bool {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_flags & UInt32(SF_DATALESS)) == 0
    }

    private static func item(_ url: URL, in directory: SecretaryDirectory) -> Item? {
        guard SecretaryFiles.inputFormats.contains(url.pathExtension.lowercased()),
              let path = directory.relativePath(url), local(url),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isReadableKey]),
              values.isReadable == true, let size = values.fileSize, size > 0, size <= 20 * 1024 * 1024 else { return nil }
        return Item(id: path, size: size, modified: values.contentModificationDate)
    }

    static func load(_ directory: SecretaryDirectory, question: String, automatic: Bool = false) throws -> Self {
        var result = Self(directory: directory)
        guard FileManager.default.fileExists(atPath: directory.root.path) else { return result }
        guard local(directory.root) else { throw SecretaryFileError("请把工作区放在本机，并确保文件已下载。") }
        var folders = [directory.root], scanned = 0
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            guard local(folder) else { result.skipped += 1; continue }
            let entries: [URL]
            do { entries = try directory.entries(in: folder) }
            catch where folder != directory.root { result.skipped += 1; continue }
            for url in entries {
                try Task.checkCancellation()
                guard scanned < 1_500, result.items.count < 500 else { result.limited = true; break }
                scanned += 1
                if url.hasDirectoryPath { folders.append(url) }
                else if let file = item(url, in: directory), !automatic || Query.safeForAutomaticUse(file) { result.items.append(file) }
                else { result.skipped += 1 }
            }
            if result.limited { break }
        }

        // Search names everywhere; only sample the start of a few plain documents, once per sheet.
        // No OCR, archive expansion, or model call is involved in building the index.
        let search = Query(question)
        result.items = search.rank(result.items, includeOthers: true)
        var sampled = 0
        for i in result.items.indices {
            try Task.checkCancellation()
            if sampled >= sampleCount { break }
            let file = result.items[i]
            guard plainText.contains((file.name as NSString).pathExtension.lowercased()),
                  let url = try? result.validated(file) else { continue }
            sampled += 1
            guard let stream = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? stream.close() }
            guard let bytes = try? stream.read(upToCount: sampleBytes) else { continue }
            if bytes.starts(with: [0xfe, 0xff]) || bytes.starts(with: [0xff, 0xfe]) {
                result.items[i].excerpt = String(data: bytes, encoding: .utf16) ?? ""
            } else if !bytes.contains(0) {
                result.items[i].excerpt = String(decoding: bytes, as: UTF8.self)
            }
        }
        return result
    }

    private func validated(_ file: Item) throws -> URL {
        guard let url = directory.resolve(file.id), let current = Self.item(url, in: directory),
              current.size == file.size, current.modified == file.modified else {
            throw SecretaryFileError("“\(file.name)”已更改、移走或不在本机，请刷新后重新选择。")
        }
        return url
    }

    func selectedURLs(_ ids: Set<String>) throws -> [URL] {
        let selected = items.filter { ids.contains($0.id) }
        guard !ids.isEmpty, selected.count == ids.count, ids.count <= Self.selectionLimit,
              selected.reduce(0, { $0 + $1.size }) <= Self.byteLimit else {
            throw SecretaryFileError("请选择工作区内的 1–10 个文件，合计不超过 50 MB。")
        }
        return try selected.map(validated)
    }

    func preview(_ file: Item) async throws -> String {
        struct Attachment: Decodable { let text: String; let notice: String? }
        let url = try validated(file)
        let context = try await SecretaryFiles.context(for: [url])
        try Task.checkCancellation()
        _ = try validated(file)
        guard let content = try JSONDecoder().decode([Attachment].self, from: Data(context.utf8)).first else {
            throw SecretaryFileError("此文件没有可用的文字预览。")
        }
        return String(content.text.prefix(4_000)) + (content.text.count > 4_000 || content.notice != nil ? "\n\n（仅预览前面部分）" : "")
    }

    struct Query {
        private let text: String
        private let words: [String]
        init(_ question: String) {
            let query = String(question.prefix(512)).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            text = query
            // Adjacent Chinese characters let a filename like “差旅标准” match a full question.
            let clean = query.replacingOccurrences(of: #"工作区|小秘书|请帮我|帮我|请问|查找|找到|搜索|引用|一下|文件|资料|关于|里面|根据|\b(?:workspace|espacio de trabajo|please|the|this|my|these|from|find|use|your|read|list|search|files?|documents?|refer|consulta|busca|revisa|leer|lee|usa|archivos?|documentos?|mis|por favor|del|las|los|una|con|para)\b"#,
                                                   with: " ", options: .regularExpression)
            var terms = [String]()
            for token in clean.matches(of: #/[\p{Han}]+|[a-z0-9]+(?:\.[0-9]+)*|\p{L}+/#) {
                let word = String(token.0)
                if word.count > 1 || word == query || word.first?.isNumber == true { terms.append(word) }
                if word.count > 2 && word.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
                    terms += zip(word, word.dropFirst()).map { String($0) + String($1) }
                }
                if terms.count >= 48 { break }
            }
            var seen = Set<String>()
            words = terms.filter { seen.insert($0).inserted }.prefix(48).map { $0 }
        }

        var isEmpty: Bool { text.isEmpty || words.isEmpty }
        static func safeForAutomaticUse(_ file: Item) -> Bool {
            let path = file.id.lowercased()
            let privateNames = #"(?:^|/)(?:\.|agent\.md$|memory\.md$)|密码|密钥|凭据|口令|password|credential|api[-_ ]?key|access[-_ ]?token|secret"#
            return path.range(of: privateNames, options: .regularExpression) == nil
        }

        func strongMatches(_ files: [Item]) -> [Item] {
            let ranked = rank(files.filter(Self.safeForAutomaticUse))
            let namedPaths = ranked.filter { !$0.folder.isEmpty && text.contains($0.id.lowercased()) }
            if !namedPaths.isEmpty { return namedPaths }
            let named = ranked.filter { text.contains($0.name.lowercased()) }
            if !named.isEmpty {
                // Don't choose between same-named documents in different folders.
                return Dictionary(grouping: named, by: { $0.name.lowercased() }).values.contains(where: { $0.count > 1 }) ? [] : named
            }
            let generic: Set<String> = ["工作", "报销", "发票", "费用", "表格", "文档", "明细", "文件", "内容", "合计", "总额", "金额",
                                        "整理", "分类", "生成", "核对", "汇总", "资料", "回答", "读取", "查看", "查询", "总结", "对照",
                                        "参考", "帮忙", "标准", "清单", "规则", "要求", "使用", "问题", "这个", "需要", "哪些", "现在"]
            let significant = words.filter { term in
                !generic.contains(term) && term.count >= 2 && !term.allSatisfy(\.isNumber) &&
                    !SecretaryFiles.inputFormats.contains(term)
            }
            guard !significant.isEmpty else { return [] }
            return ranked.filter { file in
                let title = (file.name as NSString).deletingPathExtension.lowercased()
                if title.count >= 3 && text.contains(title) { return true }
                let hits = significant.filter { title.contains($0) }
                if hits.contains(where: { $0.count >= 3 }) || hits.count >= 2 { return true }
                let excerpt = file.excerpt.lowercased()
                return significant.contains { $0.count >= 4 && excerpt.contains($0) } ||
                    significant.filter { excerpt.contains($0) }.count >= 3
            }
        }

        func rank(_ files: [Item], includeOthers: Bool = false) -> [Item] {
            var matches = [(file: Item, score: Int)]()
            for file in files {
                let name = file.name.lowercased(), path = file.id.lowercased(), excerpt = file.excerpt.lowercased()
                var score = text.contains(path) ? 2_000 : (text.contains(name) ? 1_000 : 0)
                for word in words {
                    let weight = min(12, word.count)
                    if name.contains(word) { score += 6 * weight }
                    else if path.contains(word) { score += 3 * weight }
                    else if excerpt.contains(word) { score += weight }
                }
                if isEmpty || includeOthers || score > 0 { matches.append((file, score)) }
            }
            return matches.sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.file.id.localizedStandardCompare($1.file.id) == .orderedAscending
            }.map(\.file)
        }
    }

    static func choose(_ matches: [Item], limit: Int = selectionLimit) -> Set<String> {
        var selection = Set<String>(), sum = 0
        for file in matches {
            if selection.count >= min(limit, selectionLimit) { break }
            if file.size + sum <= byteLimit { selection.insert(file.id); sum += file.size }
        }
        return selection
    }
}

struct SecretaryWorkspaceSearch: View {
    private let onSelect: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var query: String
    @LocalState private var index: SecretaryWorkspaceIndex?
    @LocalState private var results = [SecretaryWorkspaceIndex.Item]()
    @LocalState private var selected = Set<String>()
    @LocalState private var focused: String?
    @LocalState private var reading: String?
    @LocalState private var preview = ""
    @LocalState private var error = ""
    @LocalState private var loading = true
    @LocalState private var reload = UUID()

    init(question: String, onSelect: @escaping ([URL]) -> Void) {
        _query = LocalState(initialValue: question)
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("查找工作区资料", systemImage: "folder.badge.magnifyingglass").font(.title2.bold())
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") { reload = UUID() }.disabled(loading)
            }
            Text("只在本机查找。勾选后点“选用”加入输入框，发送消息时才交给 AI。").foregroundStyle(.secondary)
            HStack {
                TextField("输入问题或关键词，留空浏览全部", text: $query).textFieldStyle(.roundedBorder)
                Button("清除搜索") { query = "" }.disabled(query.isEmpty)
            }
            if loading {
                ProgressView("正在查找本机资料…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                let empty = index?.items.isEmpty != false
                ContentUnavailableView(invoiceText(index == nil ? "无法读取工作区" : (empty ? "工作区没有可引用的文件" : "没有匹配的资料")),
                    systemImage: "doc.text.magnifyingglass", description: Text(invoiceText(empty ? "请先在工作区导入本机文件，或刷新重试。" : "可以换个关键词，或清除搜索查看全部文件。")))
            } else {
                HSplitView {
                    matches.frame(minWidth: 280, idealWidth: 350)
                    details.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.leading, 12)
                }
            }
            if let index {
                Text(invoiceText("匹配文件名、目录和最多 8 份文本的开头。") + (index.limited ? " " + invoiceText("已达检索上限，请在工作区手动选取其他文件。") : "") +
                     (index.skipped > 0 ? " " + String(format: invoiceText("已跳过 %ld 个不可用或不支持的项目。"), index.skipped) : ""))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(invoiceText(error)).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            HStack {
                Text(String(format: invoiceText("已勾选 %ld 份 · 最多 10 份，合计 50 MB"), selected.count)).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(format: invoiceText("选用 %ld 份"), selected.count)) { confirm() }.buttonStyle(.borderedProminent)
                    .disabled(loading || selected.isEmpty)
            }
        }
        .padding(20).frame(minWidth: 675, idealWidth: 785, minHeight: 465, idealHeight: 530)
        .task(id: reload) { await load() }
        .task(id: reading) { await readPreview() }
        .onChange(of: query) { _, _ in updateResults(recommend: false) }
        .onChange(of: focused) { _, _ in reading = nil; preview = "" }
    }

    private var matches: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(String(format: invoiceText("%ld 份资料"), results.count)).font(.headline)
                Spacer()
                let all = SecretaryWorkspaceIndex.choose(results)
                Button(all.count == results.count ? invoiceText("全选") : String(format: invoiceText("选前 %ld 份"), all.count)) { selected = all; error = "" }
                Button("全部移除") { selected.removeAll(); error = "" }.disabled(selected.isEmpty)
            }
            List(results, selection: $focused) { item in
                HStack(spacing: 8) {
                    Toggle(invoiceText("引用") + " " + item.name, isOn: check(item)).toggleStyle(.checkbox).labelsHidden()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(invoiceText("工作区") + (item.folder.isEmpty ? "" : " / " + item.folder)).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }.padding(.vertical, 4).contentShape(Rectangle()).tag(item.id).help(item.id)
            }.listStyle(.inset)
        }.padding(.trailing, 10)
    }

    @ViewBuilder private var details: some View {
        if let item = results.first(where: { $0.id == focused }), let index {
            VStack(alignment: .leading, spacing: 9) {
                Text(item.name).font(.headline).lineLimit(2).truncationMode(.middle)
                Text(index.directory.root.appendingPathComponent(item.id).path).foregroundStyle(.secondary)
                    .font(.callout).textSelection(.enabled).lineLimit(4).truncationMode(.middle)
                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
                    Spacer()
                    if reading == item.id { ProgressView().controlSize(.small) }
                    else { Button("读取文字预览") { reading = item.id } }
                }
                Divider()
                ScrollView {
                    let sample = item.excerpt.isEmpty ? invoiceText("点“读取文字预览”查看文件内容。") : String(item.excerpt.prefix(4_000))
                    Text(verbatim: preview.isEmpty ? sample : preview)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else { Text("选择文件查看位置和内容。").foregroundStyle(.secondary) }
    }

    private func check(_ item: SecretaryWorkspaceIndex.Item) -> Binding<Bool> {
        Binding(get: { selected.contains(item.id) }, set: { value in
            error = ""
            if !value { selected.remove(item.id); return }
            let bytes = results.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.size }
            guard selected.count < SecretaryWorkspaceIndex.selectionLimit, bytes + item.size <= SecretaryWorkspaceIndex.byteLimit else {
                error = "已达到数量或大小限制，请先移除部分文件。"; return
            }
            selected.insert(item.id)
            focused = item.id
        })
    }

    @MainActor private func load() async {
        loading = true; error = ""; index = nil; results = []; selected = []; reading = nil; preview = ""
        let directory = SecretaryFiles.workspace, question = query
        let job = Task.detached(priority: .userInitiated) { try SecretaryWorkspaceIndex.load(directory, question: question) }
        do {
            let loaded = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
            try Task.checkCancellation()
            index = loaded
            updateResults(recommend: true)
        } catch is CancellationError { return }
        catch { self.error = error.localizedDescription }
        loading = false
    }

    private func updateResults(recommend: Bool) {
        guard let index else { return }
        let search = SecretaryWorkspaceIndex.Query(query)
        results = search.rank(index.items)
        if recommend && !search.isEmpty { selected = SecretaryWorkspaceIndex.choose(results, limit: 3) }
        else { selected.formIntersection(results.map(\.id)) }
        focused = results.first?.id
        error = ""
    }

    @MainActor private func readPreview() async {
        guard let id = reading, let index, let file = results.first(where: { $0.id == id }) else { return }
        defer { if reading == id { reading = nil } }
        do {
            let content = try await index.preview(file)
            try Task.checkCancellation()
            if focused == id { preview = content }
        } catch is CancellationError { return }
        catch { if focused == id { preview = "无法预览：" + error.localizedDescription } }
    }

    private func confirm() {
        guard let index, index.directory.root.standardizedFileURL == SecretaryFiles.root.standardizedFileURL else {
            error = "工作区位置已更改，请刷新后再选择。"; return
        }
        do {
            let urls = try index.selectedURLs(selected)
            onSelect(urls)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
