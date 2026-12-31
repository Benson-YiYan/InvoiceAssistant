import SwiftUI
import AppKit

struct WorkbenchWorkspaceBatch: Identifiable {
    let id = UUID()
    let rows: [Invoice]
}

extension Desktop {
    var selectedRows: [Invoice] { shown.filter { selection.contains($0.id) } }
    var target: [Invoice] { selection.isEmpty && !batchMode ? shown : selectedRows }
    var workbenchIDs: Set<String> { Set(shown.map(\.id)) }
    var reviewRows: [Invoice] { target.filter { !$0.text.isEmpty } }
    var browsingGroups: Bool { !batchMode && groupPath.count < groupLevels.count }
    var currentWorkbenchName: String {
        let path = ([folderScopeTitle] + groupPath).joined(separator: " › ")
        return hasActiveFilter ? path + " · " + invoiceText("筛选结果") : path
    }
    var hasActiveFilter: Bool { !search.isEmpty || filter != "全部" || filters != InvoiceFilter() }

    func clearGroupingPath() {
        groupPath = []
        selection = []
        batchAnchor = nil
    }

    func resetWorkbenchFilters() {
        search = ""; filter = "全部"; filters = InvoiceFilter(); clearGroupingPath()
    }

    var work: some View {
        VStack(alignment: .leading, spacing: 12) {
            workbenchHeader
            ViewThatFits(in: .horizontal) {
                workbenchToolbar
                ScrollView(.horizontal, showsIndicators: false) { workbenchToolbar.fixedSize().padding(.vertical, 2) }
            }
            searchBar
            if !groupLevels.isEmpty { groupBreadcrumb }
            HSplitView {
                if browsingGroups { groupList } else {
                    invoiceList
                    if preview { workbenchPreview }
                }
            }
            .background(.background).clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(18)
        .onChange(of: shown.map(\.id)) { _, ids in
            selection.formIntersection(ids)
            if let batchAnchor, !ids.contains(batchAnchor) { self.batchAnchor = nil }
        }
    }

    private var workbenchHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text(groupPath.last ?? folderScopeTitle).font(.title.bold()).lineLimit(1)
                HStack(spacing: 6) {
                    Text(invoiceText(selection.isEmpty && !batchMode ? "当前范围" : "已选择") + " · \(target.count) " + invoiceText("张"))
                    let missing = target.filter { $0.amount == nil }.count
                    if missing > 0 { Text("· \(missing) 张待补金额").foregroundStyle(.orange) }
                    if selection.isEmpty && !batchMode && shown.count < all.count { Text("· 共 \(all.count) 张") }
                }.foregroundStyle(.secondary)
            }
            Spacer()
            Text("¥ " + money(target)).font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).accessibilityIdentifier("workbench-total")
        }
    }

    private var workbenchToolbar: some View {
        HStack(spacing: 9) {
            if batchMode {
                Button(invoiceText(!shown.isEmpty && selection.count == shown.count ? "取消全选" : "全选")) {
                    selection = selection.count == shown.count ? [] : workbenchIDs
                    batchAnchor = nil
                }.disabled(shown.isEmpty)
                Button("反选") { selection = workbenchIDs.subtracting(selection); batchAnchor = nil }
                    .disabled(shown.isEmpty)
                Menu("批量操作") {
                    workbenchActions(selectedRows)
                }.fixedSize().disabled(selectedRows.isEmpty).accessibilityIdentifier("invoice-batch-menu")
                Button("完成") { resetWorkbenchSelection() }.buttonStyle(.borderedProminent)
                Spacer()
            } else {
                Button("导入发票", systemImage: "square.and.arrow.down") { openFiles() }
                    .buttonStyle(.borderedProminent).disabled(folders.count != 1)
                Button("手工登记") {
                    editor = Invoice(id: UUID().uuidString, fileName: "纸质票据", category: "待分类", folderId: active)
                }.disabled(folders.count != 1)
                Button("AI 复核", systemImage: "sparkles") { startReview(reviewRows) }.disabled(reviewRows.isEmpty)
                Button("问小秘书") { askSecretary() }
                Menu("导出") { exportMenu(target) }.fixedSize().disabled(target.isEmpty)
                Spacer()
                Button("多选") { batchMode = true }.disabled(shown.isEmpty)
            }
            workbenchTools
            Button { preview.toggle() } label: { Image(systemName: "sidebar.right") }
                .help("切换原件预览").accessibilityLabel("切换原件预览")
                .disabled(browsingGroups)
        }.lineLimit(1)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            TextField("搜索商户、票号、日期或金额", text: $search).textFieldStyle(.roundedBorder)
            Picker("筛选", selection: $filter) {
                ForEach(["全部", "待复核"] + Array(Set(categories + s.book.rows.map(\.category))).sorted(), id: \.self) {
                    Text(invoiceText($0)).tag($0)
                }
            }.labelsHidden().frame(width: 120)
            Button { workPanel = .filters } label: { Image(systemName: filters == InvoiceFilter() ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
                .help("组合筛选").accessibilityLabel("组合筛选")
            if hasActiveFilter {
                Button { resetWorkbenchFilters() } label: { Image(systemName: "xmark.circle") }
                    .help("重置筛选").accessibilityLabel("重置筛选")
            }
            groupMenu
            Button("编辑") { editor = selectedRows.first }.disabled(selectedRows.count != 1)
            Menu("移到") { moveMenu(selectedRows) }.fixedSize().disabled(selectedRows.isEmpty)
            Button(role: .destructive) { requestRemoval(selectedRows) } label: { Image(systemName: "trash") }
                .disabled(selectedRows.isEmpty).help("删除所选发票").accessibilityLabel("删除所选发票")
        }
    }

    private var invoiceList: some View {
        Group {
            if batchMode {
                List(shown) { invoice in
                    Button {
                        selection = WorkbenchSelection.toggle(invoice.id, selected: selection, order: shown.map(\.id),
                            anchor: batchAnchor, shift: NSEvent.modifierFlags.contains(.shift))
                        if !NSEvent.modifierFlags.contains(.shift) || batchAnchor == nil { batchAnchor = invoice.id }
                    } label: {
                        HStack(spacing: 10) {
                            let checked = selection.contains(invoice.id)
                            Image(systemName: checked ? "checkmark.square.fill" : "square")
                                .font(.title3).foregroundStyle(checked ? Color.accentColor : Color.secondary)
                            invoiceLabel(invoice)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection.contains(invoice.id) ? .isSelected : [])
                    .contextMenu { invoiceMenu(invoice) }
                }
            } else {
                List(shown, selection: $selection) { invoice in
                    invoiceLabel(invoice).tag(invoice.id)
                        .contextMenu { invoiceMenu(invoice) }
                }
            }
        }
        .listStyle(.inset).frame(minWidth: 330)
        .onDeleteCommand { requestRemoval(selectedRows) }
        .onExitCommand { resetWorkbenchSelection() }
        .overlay {
            if shown.isEmpty {
                ContentUnavailableView("暂无匹配的发票", systemImage: "tray", description: Text("导入 PDF、图片或 Word 文件，或调整筛选条件。"))
            }
        }
    }

    private func invoiceLabel(_ row: Invoice) -> some View {
        HStack(spacing: 10) {
            if !batchMode {
                Image(systemName: row.filePath.isEmpty ? "doc.badge.plus" : "doc.text")
                    .font(.title2).foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(row.vendor.isEmpty ? row.fileName : row.vendor).fontWeight(.semibold).lineLimit(1)
                Text([row.date, invoiceText(row.category), invoiceText(row.filePath.isEmpty ? "缺电子原件" : row.status)]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 2)
            if s.book.checked.contains(row.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            Text(row.amount.map { String(format: "¥ %.2f", $0) } ?? invoiceText("待补金额"))
                .monospacedDigit().fontWeight(.medium).lineLimit(1).layoutPriority(1)
        }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private var workbenchPreview: some View {
        Group {
            if selectedRows.count == 1, let row = selectedRows.first {
                if !row.filePath.isEmpty && FileManager.default.fileExists(atPath: row.filePath) {
                    Preview(path: row.filePath).id(row.id)
                } else {
                    ContentUnavailableView("暂无原件", systemImage: "doc.badge.ellipsis", description: Text(row.summary))
                }
            } else if !selectedRows.isEmpty {
                let groups = Dictionary(grouping: selectedRows, by: \.category)
                VStack(alignment: .leading, spacing: 12) {
                    Text("已选 \(selectedRows.count) 张").font(.title2.bold())
                    List(groups.keys.sorted(), id: \.self) { key in
                        let rows = groups[key] ?? []
                        HStack {
                            Text(invoiceText(key)).lineLimit(1)
                            Text("\(rows.count) 张").foregroundStyle(.secondary).font(.callout)
                            Spacer()
                            Text("¥ " + money(rows)).monospacedDigit().lineLimit(1)
                        }.padding(.vertical, 4)
                    }.listStyle(.plain)
                    Button("问小秘书", systemImage: "bubble.left.and.text.bubble.right") { askSecretary() }
                }.padding(16)
            } else {
                ContentUnavailableView("原件预览", systemImage: "doc.viewfinder",
                    description: Text("选中 1 张查看原件\n按住 ⌘ 或 ⇧ 多选，也可以右键选择「多选」"))
            }
        }.frame(minWidth: 250, idealWidth: 370, maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func invoiceMenu(_ invoice: Invoice) -> some View {
        let ids = WorkbenchSelection.context(invoice.id, selected: selection, visible: workbenchIDs)
        let rows = shown.filter { ids.contains($0.id) }
        if batchMode {
            Button(invoiceText(selection.contains(invoice.id) ? "取消选择这张" : "选择这张")) {
                if !selection.insert(invoice.id).inserted { selection.remove(invoice.id) }
                batchAnchor = invoice.id
            }
            Button("完成多选") { resetWorkbenchSelection() }
        } else {
            Button("多选", systemImage: "checklist") {
                batchMode = true
                selection.insert(invoice.id)
                batchAnchor = invoice.id
            }.accessibilityIdentifier("invoice-multi-select")
        }
        Divider()
        if rows.count == 1 {
            Button("编辑", systemImage: "pencil") { editor = invoice }
            if !invoice.filePath.isEmpty {
                Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: invoice.filePath)])
                }
            }
        }
        workbenchActions(rows)
    }

    @ViewBuilder private func workbenchActions(_ rows: [Invoice]) -> some View {
        let ids = Set(rows.map(\.id))
        let checked = ids.isSubset(of: s.book.checked)
        Button("问小秘书", systemImage: "bubble.left.and.text.bubble.right") { selection = ids; askSecretary() }
        Button("AI 复核…", systemImage: "sparkles") { startReview(rows) }.disabled(rows.allSatisfy { $0.text.isEmpty })
        Button("补识别原件…", systemImage: "text.viewfinder") { workPanel = .recognition(rows) }
            .disabled(rows.allSatisfy { $0.filePath.isEmpty })
        Button("生成汇总报告…", systemImage: "doc.richtext") { workPanel = .report(rows) }.disabled(rows.isEmpty)
        Button(invoiceText(checked ? "撤销核对" : "标为已核对"), systemImage: "checkmark.circle") {
            var next = s.book
            if checked { next.checked.subtract(ids) } else { next.checked.formUnion(ids) }
            do { try s.commitLedger(next) } catch { s.note = error.localizedDescription }
        }
        Menu("移到") { moveMenu(rows) }
        Button("存入工作区…", systemImage: "folder.badge.plus") { workspaceBatch = WorkbenchWorkspaceBatch(rows: rows) }
        Menu("导出") { exportMenu(rows) }
        Divider()
        Button(rows.count == 1 ? invoiceText("删除发票…") : String(format: invoiceText("删除 %lld 张发票…"), Int64(rows.count)), role: .destructive) { requestRemoval(rows) }
            .disabled(rows.isEmpty).accessibilityIdentifier("invoice-delete")
    }

    @ViewBuilder private func moveMenu(_ rows: [Invoice]) -> some View {
        Button("全部发票（根目录）") { move(rows, into: "root") }
        Divider()
        ForEach(s.book.workbenchDestinations, id: \.id) { folder in
            Button(folder.title) { move(rows, into: folder.id) }
        }
    }

    @ViewBuilder private func exportMenu(_ rows: [Invoice]) -> some View {
        Button("汇总报告…") { workPanel = .report(rows) }
        Divider()
        Button("支付证明单 PDF") { output(rows, proof: true) }
        Button("发票粘贴排版 PDF") { output(rows, proof: false) }
        Button("明细 Excel（保存到工作区）") {
            do {
                let file = try SecretaryFiles.generate(try invoiceWorkbook(rows))
                s.note = "已保存 " + file.lastPathComponent
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } catch { s.note = error.localizedDescription }
        }
        Button("明细 CSV…") { csv(rows) }
    }

    func resetWorkbenchSelection() {
        selection = []
        batchMode = false
        batchAnchor = nil
    }

    private func startReview(_ rows: [Invoice]) {
        reviewCandidates = rows.filter { !$0.text.isEmpty }
        reviewIDs = Set(reviewCandidates.map(\.id))
        review = !reviewCandidates.isEmpty
    }

    private func requestRemoval(_ rows: [Invoice]) {
        guard !rows.isEmpty else { return }
        pendingRemoval = WorkbenchRemoval(rows: rows)
    }

    private func move(_ rows: [Invoice], into destination: String) {
        let ids = Set(rows.map(\.id))
        var next = s.book
        next.moveWorkbenchRows(ids, into: destination)
        do {
            try s.commitLedger(next)
            selection.subtract(ids)
        } catch { s.note = error.localizedDescription }
    }

    private func output(_ rows: [Invoice], proof: Bool) {
        do { NSWorkspace.shared.open(try exportPDF(rows, proof: proof)) }
        catch { s.note = error.localizedDescription }
    }
}
