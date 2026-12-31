import SwiftUI

extension SecretaryOperations {
    static func validatePath(_ path: String) throws {
        let parts = path.components(separatedBy: "/")
        guard !path.isEmpty, path.utf8.count <= 2048, parts.count <= 32 else { throw invalid }
        for part in parts { try SecretaryDirectory.validateName(part) }
    }
    static func isEditable(_ path: String) -> Bool {
        ["txt","md","csv"].contains((path as NSString).pathExtension.lowercased())
    }
    static func entry(_ path: String, in workspace: SecretaryDirectory, folder: Bool = false) throws -> URL {
        var url = workspace.root
        if !path.isEmpty {
            try validatePath(path)
            for part in path.components(separatedBy: "/") { url.appendPathComponent(part) }
        } else if !folder { throw invalid }
        let isDir = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        guard !folder || isDir else { throw invalid }
        url = URL(fileURLWithPath: url.path, isDirectory: isDir)
        try workspace.check(url, directory: isDir)
        return url
    }
    static func move(_ url: URL, to folder: URL, in workspace: SecretaryDirectory) throws {
        try workspace.check(url, directory: url.hasDirectoryPath)
        try workspace.check(folder, directory: true)
        guard url.standardizedFileURL.path != workspace.root.standardizedFileURL.path,
              !((folder.standardizedFileURL.path + "/").lowercased().hasPrefix((url.standardizedFileURL.path + "/").lowercased())) else { throw invalid }
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: dest.path) else { throw SecretaryFileError("目标文件夹已有同名项目。") }
        try FileManager.default.moveItem(at: url, to: dest)
    }
    static func editableText(_ url: URL, _ workspace: SecretaryDirectory) throws -> String {
        try workspace.check(url, directory: false)
        let info = try url.resourceValues(forKeys: [.linkCountKey, .fileSizeKey])
        guard isEditable(url.path), info.linkCount == 1, (info.fileSize ?? Int.max) <= 500_000 else {
            throw SecretaryFileError("仅可编辑 500 KB 以内的 TXT、Markdown、CSV 普通文件。")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
    static func replaceText(_ url: URL, original: String, content: String, workspace: SecretaryDirectory) throws -> URL {
        let draft = SecretaryFileDraft(name: url.lastPathComponent, content: content)
        try SecretaryFiles.validate(draft)
        let data = try SecretaryDocument.render(draft)
        guard try editableText(url, workspace) == original else { throw stale }
        let backup = try workspace.copy(url, into: url.deletingLastPathComponent())
        guard try editableText(url, workspace) == original else { throw stale }
        try data.write(to: url, options: .atomic)
        return backup
    }
    private static func identity(_ url: URL, includeChanges: Bool) throws -> String {
        let f = try FileManager.default.attributesOfItem(atPath: url.path)
        let keys: [FileAttributeKey] = includeChanges ? [.systemNumber, .systemFileNumber, .size, .modificationDate, .creationDate] : [.systemNumber, .systemFileNumber]
        return url.standardizedFileURL.path + keys.map { key in
            if let date = f[key] as? Date { return String(date.timeIntervalSince1970) }
            return String(describing: f[key])
        }.joined(separator: ":")
    }
    static func filePreview(_ op: SecretaryOperation, book: Ledger, workspace: SecretaryDirectory) throws -> (String, String) {
        let fm = FileManager.default
        if op.kind == "mkdir" || op.kind == "copyInvoices" { try workspace.ensure() }
        var revision = try identity(workspace.root, includeChanges: false)
        let target = try entry(op.destination, in: workspace, folder: true)
        revision += try identity(target, includeChanges: false)
        let prefix = "工作区/" + (op.destination.isEmpty ? "" : op.destination + "/")
        if op.kind == "mkdir" {
            try SecretaryDirectory.validateName(op.name)
            guard !fm.fileExists(atPath: target.appendingPathComponent(op.name).path) else { throw SecretaryFileError("已有同名项目。") }
            return (prefix + op.name, revision)
        }
        if op.kind == "copyInvoices" {
            let rows = book.rows.filter { op.ids.contains($0.id) }
            guard !rows.isEmpty, rows.count == op.ids.count else { throw stale }
            for row in rows where !row.filePath.isEmpty {
                let url = URL(fileURLWithPath: row.filePath)
                revision += row.id + ((try? identity(url, includeChanges: true)) ?? "missing")
            }
            let group = op.grouping.isEmpty ? "不分组" : op.grouping
            return ("\(rows.count) 张 → \(prefix) · \(group)\n" + rows.map { $0.fileName }.joined(separator: "\n"), revision)
        }
        let url = try entry(op.path, in: workspace)
        let source = url.standardizedFileURL.path.lowercased()
        guard !book.rows.contains(where: {
            guard !$0.filePath.isEmpty else { return false }
            let path = URL(fileURLWithPath: $0.filePath).resolvingSymlinksInPath().path.lowercased()
            return path == source || path.hasPrefix(source + "/")
        }) else { throw SecretaryFileError("此项目关联发票库原件，不能由小秘书修改或移走。") }
        revision += try identity(url, includeChanges: true)
        if url.hasDirectoryPath {
            // Nonempty folders can contain unrelated or hidden material. Their
            // destructive management belongs in the manual workspace browser.
            guard try fm.contentsOfDirectory(atPath: url.path).isEmpty else {
                throw SecretaryFileError("非空文件夹请在「管理工作区」中手动操作。")
            }
        }
        switch op.kind {
        case "rename":
            try SecretaryDirectory.validateName(op.name)
            guard (url.hasDirectoryPath || url.pathExtension.lowercased() == (op.name as NSString).pathExtension.lowercased()),
                  !fm.fileExists(atPath: url.deletingLastPathComponent().appendingPathComponent(op.name).path) else { throw invalid }
            return (op.path + " → " + op.name, revision)
        case "move":
            guard !fm.fileExists(atPath: target.appendingPathComponent(url.lastPathComponent).path) else { throw invalid }
            return (op.path + " → " + prefix, revision)
        case "trash": return (op.path + " → 废纸篓（可恢复）", revision)
        case "edit":
            let original = try editableText(url, workspace)
            return (op.path + " · 保留旧版副本", revision + digest(original) + digest(op.content))
        default: throw invalid
        }
    }
    static func mutateFile(_ op: SecretaryOperation, _ workspace: SecretaryDirectory) throws {
        let dest = try entry(op.destination, in: workspace, folder: true)
        if op.kind == "mkdir" { try workspace.create(op.name, in: dest); return }
        let url = try entry(op.path, in: workspace)
        switch op.kind {
        case "rename": try workspace.rename(url, to: op.name)
        case "move": try move(url, to: dest, in: workspace)
        case "trash": try workspace.trash(url)
        case "edit": _ = try replaceText(url, original: editableText(url, workspace), content: op.content, workspace: workspace)
        default: throw invalid
        }
    }
    static func copyOriginals(_ rows: [Invoice], _ op: SecretaryOperation, _ workspace: SecretaryDirectory) throws -> String {
        let dest = try entry(op.destination, in: workspace, folder: true)
        var failures = [String]()
        for row in rows {
            do {
                guard !row.filePath.isEmpty else { throw invalid }
                var folder = dest
                let group: String
                switch op.grouping {
                case "月份": group = String(row.date.prefix(7))
                case "商户": group = row.vendor
                case "类别": group = row.category
                default: group = ""
                }
                if !["","不分组"].contains(op.grouping) {
                    let clean = String(group.split(whereSeparator: { "/:|\\".contains($0) || $0.isNewline }).joined(separator: "-").prefix(50)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = clean.isEmpty ? "未填写" : clean
                    try SecretaryDirectory.validateName(name)
                    folder = dest.appendingPathComponent(name, isDirectory: true)
                    if !FileManager.default.fileExists(atPath: folder.path) { try workspace.create(name, in: dest) }
                    try workspace.check(folder, directory: true)
                }
                _ = try workspace.copy(URL(fileURLWithPath: row.filePath), into: folder)
            } catch { failures.append(row.fileName) }
        }
        InvoiceLog.record("workspace.completed", detail: "count=\(rows.count - failures.count)")
        return "已复制 \(rows.count - failures.count) 张发票原件。" +
            (failures.isEmpty ? "" : "以下 \(failures.count) 张未复制：" + failures.joined(separator: "、"))
    }
}

struct SecretaryOperationCard: View {
    let operation: SecretaryOperation
    let message: InvoiceChatMessage
    @ObservedObject var store: Store
    let completion: (String) -> Void
    @LocalState private var show = false
    @LocalState private var busy = false
    @LocalState private var error = ""
    var body: some View {
        Button(operation.title + "…", systemImage: "checkmark.shield") { show = true }
            .sheet(isPresented: $show) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(operation.title).font(.title2.bold())
                    Text("核对下面的改动。只有确认后，才会在这台 Mac 上执行。").foregroundStyle(.secondary)
                    ScrollView {
                        Text(operation.detail).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        if operation.kind == "edit" {
                            Divider()
                            Text("更新后全文").font(.headline)
                            Text(operation.content).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    }
                    if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                    HStack {
                        Button("取消") { show = false }.keyboardShortcut(.cancelAction)
                        Spacer()
                        if busy { ProgressView().controlSize(.small) }
                        Button("确认执行", role: ["trash","deleteRule","deleteInvoices"].contains(operation.kind) ? .destructive : nil) {
                            busy = true
                            Task { @MainActor in
                                defer { busy = false }
                                do {
                                    let result = try await SecretaryOperations.execute(operation, message: message, store: store)
                                    show = false; completion(result)
                                } catch { self.error = error.localizedDescription }
                            }
                        }.buttonStyle(.borderedProminent)
                    }.disabled(busy)
                }.padding(22).frame(width: 560, height: 390).interactiveDismissDisabled(busy)
            }
    }
}
