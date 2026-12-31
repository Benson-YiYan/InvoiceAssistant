import SwiftUI

struct WorkbenchFolderDraft: Identifiable {
    let id = UUID()
    var editingID: String?
    var name = ""
    var parent: String
}

struct WorkbenchFolderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @LocalState var draft: WorkbenchFolderDraft
    let ledger: Ledger
    let accept: (WorkbenchFolderDraft) -> Void

    private var trimmed: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicateName: Bool {
        ledger.folders.contains {
            $0.id != draft.editingID && $0.parentId == draft.parent && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
    }
    private var forbidden: Set<String> {
        draft.editingID.map { ledger.workbenchBranch([$0]) } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(invoiceText(draft.editingID == nil ? "新建文件夹" : "编辑文件夹"), systemImage: "folder")
                .font(.title2.bold())
            TextField("批次或文件夹名称", text: $draft.name).textFieldStyle(.roundedBorder)
            Picker("所在位置", selection: $draft.parent) {
                Text("全部发票（根目录）").tag("root")
                ForEach(ledger.workbenchDestinations.filter { !forbidden.contains($0.id) }, id: \.id) { item in
                    Text(item.title).tag(item.id)
                }
            }
            if duplicateName { Text("这里已有同名文件夹。").foregroundStyle(.orange) }
            if let id = draft.editingID, let category = ledger.folders.first(where: { $0.id == id })?.category {
                Text("此目录仍用于自动归档「\(category)」发票。").foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(invoiceText(draft.editingID == nil ? "创建" : "保存")) {
                    draft.name = trimmed
                    accept(draft)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty || duplicateName || forbidden.contains(draft.parent))
            }
        }.padding(24).frame(width: 460)
    }
}

extension Desktop {
    var folderScopeTitle: String {
        if folders.count > 1 { return String(format: invoiceText("已选 %lld 个文件夹"), Int64(folders.count)) }
        return s.book.folders.first { $0.id == active }?.displayName ?? invoiceText("全部发票")
    }

    var folderSidebar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text("报销批次与文件夹").font(.headline).lineLimit(1)
                Spacer()
                Button { folderEditor = WorkbenchFolderDraft(parent: active) } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .help("新建文件夹").accessibilityLabel("新建文件夹").disabled(folders.count != 1)
            }.padding(.horizontal, 12)
            List(selection: Binding(get: { folders }, set: { folders = WorkbenchSelection.folders($0, previous: folders) })) {
                Label("全部发票", systemImage: "tray.full")
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).tag("root")
                    .contextMenu {
                        Button("新建文件夹…", systemImage: "folder.badge.plus") { folderEditor = WorkbenchFolderDraft(parent: "root") }
                        Button("导入发票…", systemImage: "square.and.arrow.down") { importFiles(into: "root") }
                        Button("在工作台打开") { openFolderScope(["root"], page: .reports) }
                        Button("问小秘书") { openFolderScope(["root"], page: .assistant) }
                    }
                folderTree("root", [])
            }
            .listStyle(.sidebar)
            .onDeleteCommand { pendingRemoval = WorkbenchRemoval(folders: folders, ledger: s.book) }
            HStack {
                Button("新建批次") { folderEditor = WorkbenchFolderDraft(parent: "root") }
                Spacer()
                Button(role: .destructive) { pendingRemoval = WorkbenchRemoval(folders: folders, ledger: s.book) } label: {
                    Image(systemName: "trash")
                }.help("删除所选文件夹").accessibilityLabel("删除所选文件夹")
                    .disabled(folders.isEmpty || folders.contains("root"))
            }.padding(.horizontal, 12).padding(.bottom, 10)
        }
    }

    private func folderTree(_ parent: String, _ seen: Set<String>) -> AnyView {
        let children = s.book.folders.filter { $0.parentId == parent && !seen.contains($0.id) }
        return AnyView(ForEach(children) { folder in
            if s.book.folders.contains(where: { $0.parentId == folder.id }) {
                DisclosureGroup(isExpanded: Binding(get: { expandedFolders.contains(folder.id) }, set: { flag in
                    if flag { expandedFolders.insert(folder.id) } else { expandedFolders.remove(folder.id) }
                })) {
                    folderTree(folder.id, seen.union([folder.id]))
                } label: { folderLabel(folder) }.tag(folder.id)
            } else { folderLabel(folder).tag(folder.id) }
        })
    }

    private func folderLabel(_ folder: Folder) -> some View {
        let ids = folders.contains(folder.id) ? folders : [folder.id]
        let branch = s.book.workbenchBranch([folder.id])
        let count = s.book.rows.lazy.filter { branch.contains($0.folderId) }.count
        return HStack(spacing: 6) {
            Label(folder.displayName, systemImage: "folder").lineLimit(1)
            Spacer(minLength: 0)
            Text("\(count)").monospacedDigit().foregroundStyle(.secondary).font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .help(folder.name + " · 含子文件夹共 \(count) 张")
        .contextMenu {
            Button("在工作台打开", systemImage: "folder") { openFolderScope(ids, page: .reports) }
            Button("问小秘书", systemImage: "bubble.left.and.text.bubble.right") { openFolderScope(ids, page: .assistant) }
            if ids.count == 1 {
                Divider()
                Button("导入发票…", systemImage: "square.and.arrow.down") { importFiles(into: folder.id) }
                Button("新建子文件夹…", systemImage: "folder.badge.plus") { folderEditor = WorkbenchFolderDraft(parent: folder.id) }
                Button("重命名或移动…", systemImage: "pencil") {
                    folderEditor = WorkbenchFolderDraft(editingID: folder.id, name: folder.name, parent: folder.parentId)
                }
            }
            Divider()
            Button(ids.count == 1 ? invoiceText("删除文件夹…") : String(format: invoiceText("删除 %lld 个文件夹…"), Int64(ids.count)), role: .destructive) {
                pendingRemoval = WorkbenchRemoval(folders: ids, ledger: s.book)
            }
        }
    }

    func openFolderScope(_ ids: Set<String>, page destination: WorkspacePage) {
        folders = ids
        resetWorkbenchSelection()
        resetWorkbenchFilters()
        if destination == .assistant { askSecretary() } else { page = destination }
    }

    func saveFolder(_ draft: WorkbenchFolderDraft) {
        let id = draft.editingID ?? UUID().uuidString
        var next = s.book
        if let index = next.folders.firstIndex(where: { $0.id == id }) {
            guard !next.workbenchBranch([id]).contains(draft.parent) else { return }
            next.folders[index].name = draft.name
            next.folders[index].parentId = draft.parent
        } else {
            next.folders.append(Folder(id: id, name: draft.name, parentId: draft.parent))
        }
        do { try s.commitLedger(next) }
        catch { s.note = error.localizedDescription; return }
        expandedFolders.formUnion(s.book.workbenchPath(draft.parent).map(\.id))
        folders = [id]
    }

    func confirmRemoval(_ request: WorkbenchRemoval) {
        var next = s.book
        guard next.removeFromWorkbench(request) else {
            s.note = "文件夹内容已更改，请重新选择后再删除。"
            return
        }
        do { try s.commitLedger(next) }
        catch { s.note = error.localizedDescription; return }
        InvoiceLog.record("invoice.deleted", detail: "count=\(request.rowIDs.count)")
        selection.subtract(request.rowIDs)
        expandedFolders.subtract(request.folderIDs)
        if !request.folderIDs.isDisjoint(with: folders) { folders = ["root"] }
        if selection.isEmpty { batchAnchor = nil }
    }
}
