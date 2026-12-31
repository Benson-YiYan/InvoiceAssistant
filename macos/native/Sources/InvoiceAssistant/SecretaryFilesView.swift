import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SecretaryFileCard: View {
    let url: URL
    @LocalState private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("已保存到工作区").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("打开") { act { if !NSWorkspace.shared.open($0) { throw SecretaryFileError("找不到可打开此文件的应用。") } } }
                Button("另存为…") { act { try saveAs($0) } }
                Button { act { NSWorkspace.shared.activateFileViewerSelecting([$0]) } } label: {
                    Image(systemName: "folder")
                }.help("在访达中显示").accessibilityLabel("在访达中显示")
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
        }
        .padding(11)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    }

    private func act(_ work: (URL) throws -> Void) {
        error = ""
        guard SecretaryFiles.relativePath(url) != nil, SecretaryFiles.outputFormats.contains(url.pathExtension.lowercased()) else {
            error = "文件已移动或不可用，请在工作区查看。"; return
        }
        do { try work(url) } catch { self.error = error.localizedDescription }
    }
    private func saveAs(_ file: URL) throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.lastPathComponent
        if let type = UTType(filenameExtension: file.pathExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let dest = panel.url, file.standardizedFileURL != dest.standardizedFileURL else { return }
        try Data(contentsOf: file, options: .mappedIfSafe).write(to: dest, options: .atomic)
        NSWorkspace.shared.activateFileViewerSelecting([dest])
    }
}

struct SecretaryWorkspaceView: View {
    let rows: [Invoice]
    var onReference: (([URL]) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @LocalState private var workspace = SecretaryFiles.workspace
    @LocalState private var directory = SecretaryFiles.root
    @LocalState private var items: [URL] = []
    @LocalState private var selected: Set<URL> = []
    @LocalState private var references: [URL] = []
    @LocalState private var busy = false
    @LocalState private var note = ""
    @LocalState private var error = ""
    @LocalState private var naming = false
    @LocalState private var name = ""
    @LocalState private var renameItem: URL?
    @LocalState private var deleting: [URL] = []
    @LocalState private var destination: URL?
    @LocalState private var search = ""
    @LocalState private var edit: WorkspaceTextEdit?

    private var current: [URL] { items.filter { selected.contains($0) } }
    private var isRoot: Bool { directory.standardizedFileURL.path == workspace.root.standardizedFileURL.path }
    private var location: String {
        if isRoot { return "工作区" }
        return "工作区 / " + directory.pathComponents.dropFirst(workspace.root.pathComponents.count).joined(separator: " / ")
    }
    private var filtered: [URL] {
        search.isEmpty ? items : items.filter { $0.lastPathComponent.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("工作区", systemImage: "folder").font(.title2.bold())
                Spacer()
                Button("在访达中打开") { NSWorkspace.shared.open(directory) }
                Button("更改位置…") { chooseParent() }
            }
            Text(workspace.root.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
            toolbar
            HStack {
                Text(location).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                TextField("查找当前文件夹", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.help("刷新").accessibilityLabel("刷新")
            }
            browser
            if !references.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(references, id: \.self) { url in
                            Button(url.lastPathComponent, systemImage: "xmark.circle") {
                                references.removeAll { $0 == url }
                            }.help("取消引用 · \(url.lastPathComponent)")
                        }
                    }.controlSize(.small)
                }.fixedSize(horizontal: false, vertical: true)
            }
            if !note.isEmpty || !error.isEmpty {
                Text(error.isEmpty ? note : error).lineLimit(3).textSelection(.enabled)
                    .foregroundStyle(error.isEmpty ? Color.secondary : Color.red)
            }
            footer
        }
        .padding(20).frame(width: 760, height: 540).disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear { refresh() }
        .sheet(item: $edit) { text in
            WorkspaceTextEditor(edit: text, workspace: workspace) { backup in
                refresh(); note = "已保存，旧版副本：" + backup.lastPathComponent
            }
        }
        .onChange(of: search) { _, _ in selected.removeAll() }
        .alert(renameItem == nil ? "新建文件夹" : "重命名", isPresented: $naming) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("确定") { commitName() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("移到废纸篓？", isPresented: Binding(get: { !deleting.isEmpty }, set: { if !$0 { deleting = [] } })) {
            Button("取消", role: .cancel) {}
            Button("移到废纸篓", role: .destructive) { remove(deleting) }
        } message: {
            Text("将移走工作区中的 \(deleting.count) 项，包括所选文件夹内的内容。工作区外的原件不受影响。")
        }
        .alert("复制工作区并更改位置？", isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } })) {
            Button("取消", role: .cancel) {}
            Button("复制并切换") { if let parent = destination { relocate(parent) } }
        } message: {
            Text("将在“\(destination?.lastPathComponent ?? "")”中新建“发票小秘书工作区”，复制当前资料后切换到新目录。旧位置的文件仍然保留。")
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button { navigate(directory.deletingLastPathComponent()) } label: { Image(systemName: "arrow.left") }
                .disabled(isRoot).help("上一级").accessibilityLabel("上一级")
            Button("新建文件夹", systemImage: "folder.badge.plus") { beginNaming(nil) }
            Button("导入文件…", systemImage: "square.and.arrow.down") {
                let files = SecretaryFiles.pickAttachments()
                if !files.isEmpty { copy(files) }
            }
            if !rows.isEmpty {
                Menu("存入发票（\(rows.count) 张）") {
                    Button("复制电子原件") { copy(rows.filter { !$0.filePath.isEmpty }.map { URL(fileURLWithPath: $0.filePath) }, missing: rows.filter { $0.filePath.isEmpty }.count) }
                    Button("保存明细表 Excel") { saveList() }
                }.fixedSize()
            }
            Spacer()
            Button { deleting = current } label: { Image(systemName: "trash") }
                .disabled(current.isEmpty).help("移到废纸篓").accessibilityLabel("移到废纸篓")
        }
    }

    private var browser: some View {
        List(filtered, id: \.self, selection: $selected) { url in
            HStack(spacing: 9) {
                if url.hasDirectoryPath {
                    Button { navigate(url) } label: {
                        Label(url.lastPathComponent, systemImage: "folder.fill").foregroundStyle(.tint)
                    }.buttonStyle(.plain)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if references.contains(url) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                if url.hasDirectoryPath {
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                } else if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4).contentShape(Rectangle()).tag(url)
        }
        .listStyle(.inset)
        .contextMenu(forSelectionType: URL.self) { keys in
            let targets = items.filter { keys.contains($0) }
            if targets.count == 1, let first = targets.first {
                Button("打开") { open(first) }
                Button("重命名…") { beginNaming(first) }
                if !first.hasDirectoryPath, SecretaryOperations.isEditable(first.path) {
                    Button("编辑文本…") {
                        do { edit = WorkspaceTextEdit(url: first, original: try SecretaryOperations.editableText(first, workspace)) }
                        catch { self.error = error.localizedDescription }
                    }
                }
            }
            if !targets.isEmpty {
                Button("移动到…") { move(targets) }
                if onReference != nil && targets.allSatisfy(canReference) {
                    Button("加入引用") { addReferences(targets) }
                }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(targets) }
                Divider()
                Button("移到废纸篓", role: .destructive) { deleting = targets }
            }
        } primaryAction: { keys in
            if keys.count == 1, let item = keys.first { open(item) }
        }
        .onDeleteCommand { deleting = current }
        .overlay {
            if filtered.isEmpty {
                ContentUnavailableView(search.isEmpty ? "文件夹为空" : "没有匹配的文件", systemImage: "folder",
                    description: Text(search.isEmpty ? "可导入文件，或在对话中生成文档。" : "请更换搜索词。"))
                .allowsHitTesting(false)
            }
        }
    }

    private var footer: some View {
        HStack {
            if busy { ProgressView().controlSize(.small) }
            Text("\(items.count) 项" + (selected.isEmpty ? "" : " · 已选 \(selected.count) 项")).foregroundStyle(.secondary)
            Spacer()
            if onReference != nil {
                Button("加入引用") { addReferences(current) }.disabled(current.isEmpty || !current.allSatisfy(canReference))
            }
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            if let onReference {
                let files = Array(Set(references + current.filter(canReference)))
                Button("引用到对话（\(files.count)）") {
                    guard files.allSatisfy({ workspace.relativePath($0) != nil }) else { error = "文件已移动，请重新选择。"; return }
                    onReference(files.sorted { $0.path < $1.path }); dismiss()
                }
                .disabled(files.isEmpty || files.count > 10 || current.contains(where: { !canReference($0) }))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func canReference(_ url: URL) -> Bool {
        !url.hasDirectoryPath && SecretaryFiles.inputFormats.contains(url.pathExtension.lowercased())
    }
    private func addReferences(_ urls: [URL]) {
        let merged = references + urls.filter { !references.contains($0) }
        guard merged.count <= 10 else { error = "一次最多引用 10 个文件。"; return }
        references = merged
        selected = []
        note = ""; error = ""
    }

    private func refresh() {
        do {
            try workspace.ensure()
            items = try workspace.entries(in: directory)
            references.removeAll { workspace.relativePath($0) == nil }
            selected = []; error = ""; note = ""
        } catch { self.error = error.localizedDescription; items = [] }
    }
    private func navigate(_ url: URL) {
        directory = url; search = ""; refresh()
    }
    private func open(_ url: URL) {
        if url.hasDirectoryPath { navigate(url); return }
        guard workspace.relativePath(url) != nil, canReference(url) else { error = "无法打开此工作区文件。"; return }
        if !NSWorkspace.shared.open(url) { error = "未找到可打开此文件的应用。" }
    }
    private func beginNaming(_ url: URL?) {
        renameItem = url; name = url?.lastPathComponent ?? ""; naming = true
    }
    private func move(_ urls: [URL]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = false; panel.directoryURL = workspace.root
        panel.message = invoiceText("请选择工作区内的目标文件夹")
        panel.prompt = invoiceText("移动")
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        var failures = [String]()
        for url in urls {
            do { try SecretaryOperations.move(url, to: dest, in: workspace) }
            catch { failures.append(url.lastPathComponent + " · " + error.localizedDescription) }
        }
        refresh()
        if failures.isEmpty { note = "已移动 \(urls.count) 项。" }
        else { error = "\(failures.count) 项未移动：" + failures.prefix(2).joined(separator: "；") }
    }
    private func commitName() {
        do {
            if let old = renameItem { try workspace.rename(old, to: name) }
            else { try workspace.create(name, in: directory) }
            refresh()
        } catch { self.error = error.localizedDescription }
    }
    private func remove(_ urls: [URL]) {
        do {
            for url in urls { try workspace.trash(url) }
            refresh()
        } catch { refresh(); self.error = error.localizedDescription }
    }
    private func copy(_ urls: [URL], missing: Int = 0) {
        let location = directory, storage = workspace
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let failures = await Task.detached(priority: .userInitiated) {
                var failures = [String]()
                for file in urls {
                    do { _ = try storage.copy(file, into: location) }
                    catch { failures.append(file.lastPathComponent + " · " + error.localizedDescription) }
                }
                return failures
            }.value
            refresh()
            let summary = "已复制 \(urls.count - failures.count) 个文件。" + (missing > 0 ? "另有 \(missing) 笔缺少电子原件。" : "")
            if failures.isEmpty { note = summary }
            else { error = summary + "\(failures.count) 个失败。" + failures.prefix(2).joined(separator: "；") }
        }
    }
    private func saveList() {
        do {
            let file = try workspace.generate(invoiceWorkbook(rows), in: directory)
            refresh(); note = "已保存 " + file.lastPathComponent
        } catch { self.error = error.localizedDescription }
    }
    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "选择位置"
        if panel.runModal() == .OK { destination = panel.url }
    }
    private func relocate(_ parent: URL) {
        busy = true
        let source = workspace
        Task { @MainActor in
            defer { busy = false }
            do {
                let dest = try await Task.detached(priority: .userInitiated) { try source.relocate(to: parent) }.value
                UserDefaults.standard.set(dest.path, forKey: SecretaryFiles.pathKey)
                workspace = SecretaryFiles.workspace
                references = []
                navigate(dest); note = "已切换工作区。旧位置的文件仍然保留。"
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct WorkspaceTextEdit: Identifiable {
    let url: URL
    let original: String
    var id: URL { url }
}

private struct WorkspaceTextEditor: View {
    let edit: WorkspaceTextEdit
    let workspace: SecretaryDirectory
    let completion: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var value = ""
    @LocalState private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.url.lastPathComponent).font(.title2.bold())
            Text("保存前会在同一文件夹中保留旧版副本。").foregroundStyle(.secondary)
            TextEditor(text: $value).font(.system(.body, design: .monospaced)).border(.secondary.opacity(0.3))
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") {
                    do {
                        let backup = try SecretaryOperations.replaceText(edit.url, original: edit.original, content: value, workspace: workspace)
                        completion(backup); dismiss()
                    } catch { self.error = error.localizedDescription }
                }.disabled(value == edit.original).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 640, height: 460).onAppear { value = edit.original }
    }
}
