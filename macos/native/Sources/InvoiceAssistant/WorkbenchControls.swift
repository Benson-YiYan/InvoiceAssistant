import AppKit
import SwiftUI

enum WorkbenchRulesTab: String, CaseIterable {
    case reference = "AI 参考", archive = "自动归档", inbox = "自动收票"
}

enum WorkbenchPanel: Identifiable {
    case filters, report([Invoice]), recognition([Invoice]), issues
    var id: String {
        switch self {
        case .filters: "filters"
        case .report: "report"
        case .recognition: "recognition"
        case .issues: "issues"
        }
    }
}

extension Desktop {
    var workbenchFooter: some View {
        HStack(spacing: 12) {
            if let progress = s.batchProgress {
                ProgressView(value: Double(progress.completed), total: Double(progress.total)).frame(width: 120)
                Text("\(invoiceText(progress.title)) · \(progress.completed) / \(progress.total)").monospacedDigit()
                Spacer()
                Button(invoiceText(s.batchTask?.isCancelled == true ? "正在停止…" : "停止")) {
                    s.batchTask?.cancel()
                    s.batchProgress = progress
                }.disabled(s.batchTask?.isCancelled == true)
            } else {
                if s.busy || s.scanRunning { ProgressView().controlSize(.small) }
                let note = s.scanRunning && !s.scanStatus.isEmpty ? s.scanStatus : s.note
                Text(note).lineLimit(1).truncationMode(.middle).help(note).foregroundStyle(s.blocked ? Color.red : Color.secondary)
                Spacer()
                if !s.workbenchIssues.isEmpty && !s.busy {
                    Button("查看 \(s.workbenchIssues.count) 笔失败明细") { workPanel = .issues }
                }
                if s.watchEnabled {
                    Button { ruleTab = .inbox; page = .mailbox } label: {
                        Label("自动收票", systemImage: "tray.and.arrow.down")
                    }.buttonStyle(.link).disabled(s.busy)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 7).background(.bar)
    }

    var workbenchTools: some View {
        Menu {
            Button("生成汇总报告…", systemImage: "doc.richtext") { workPanel = .report(target) }.disabled(target.isEmpty)
            Button("查看汇总归档", systemImage: "archivebox") {
                do { NSWorkspace.shared.open(try WorkbenchReport.folder(in: SecretaryFiles.workspace)) }
                catch { s.note = error.localizedDescription }
            }
            Divider()
            Button("补识别原件…", systemImage: "text.viewfinder") { workPanel = .recognition(target) }
                .disabled(target.allSatisfy { $0.filePath.isEmpty } || s.scanRunning)
            Button("自动归档规则…", systemImage: "folder.badge.gearshape") { ruleTab = .archive; page = .mailbox }
            Button("自动收票与历史补扫…", systemImage: "tray.and.arrow.down") { ruleTab = .inbox; page = .mailbox }
            Button("查看失败明细…", systemImage: "exclamationmark.triangle") { workPanel = .issues }
                .disabled(s.workbenchIssues.isEmpty)
        } label: { Image(systemName: "ellipsis.circle") }
        .fixedSize().help("更多操作").accessibilityLabel("更多操作")
    }

    var groupMenu: some View {
        Menu {
            Button("平铺所有发票") { groupRaw = "" }
            Button("月份 → 费用类别") { groupRaw = "月份,费用类别" }
            Button("商户 → 月份 → 费用类别") { groupRaw = "商户,月份,费用类别" }
            Divider()
            Text("按勾选顺序分层")
            ForEach(InvoiceDimension.allCases) { dimension in
                Toggle(invoiceText(dimension.rawValue), isOn: Binding(get: { groupLevels.contains(dimension) }, set: { on in
                    var levels = groupLevels.filter { $0 != dimension }
                    if on { levels.append(dimension) }
                    groupRaw = levels.map(\.rawValue).joined(separator: ",")
                }))
            }
        } label: { Image(systemName: groupLevels.isEmpty ? "list.bullet" : "list.bullet.indent") }
        .fixedSize().disabled(batchMode).help("平铺或按多级分组浏览").accessibilityLabel("分组方式")
    }

    var groupBreadcrumb: some View {
        HStack {
            Button { if !groupPath.isEmpty { groupPath.removeLast(); resetWorkbenchSelection() } } label: {
                Image(systemName: "chevron.left")
            }.disabled(groupPath.isEmpty || batchMode).accessibilityLabel("返回上级分组")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Button("全部分组") { clearGroupingPath() }
                    ForEach(Array(groupPath.enumerated()), id: \.offset) { level, key in
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        Button(key) { groupPath = Array(groupPath.prefix(level + 1)); resetWorkbenchSelection() }
                    }
                }.buttonStyle(.link).disabled(batchMode)
            }
            Text(groupLevels.map { invoiceText($0.rawValue) }.joined(separator: " › ")).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    @ViewBuilder var groupList: some View {
        if groupPath.count < groupLevels.count {
            let dimension = groupLevels[groupPath.count]
            let groups = Dictionary(grouping: shown, by: dimension.key)
            List(groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { key in
                let rows = groups[key] ?? []
                Button {
                    groupPath.append(key)
                    resetWorkbenchSelection()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "folder").foregroundStyle(Color.accentColor)
                        Text(key).fontWeight(.medium).lineLimit(1)
                        Text("\(rows.count) 张").foregroundStyle(.secondary)
                        Spacer()
                        if rows.contains(where: { $0.amount == nil }) { Text("含待补金额").foregroundStyle(.orange) }
                        Text("¥ " + money(rows)).monospacedDigit()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.padding(.vertical, 8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .contextMenu {
                    Button("生成汇总报告…") { workPanel = .report(rows) }
                    Button("多选这组发票") { groupPath.append(key); batchMode = true; selection = Set(rows.map(\.id)) }
                }
            }.listStyle(.inset).overlay {
                if groups.isEmpty { ContentUnavailableView("暂无匹配的发票", systemImage: "folder") }
            }
        }
    }

    @ViewBuilder func workbenchSheet(_ panel: WorkbenchPanel) -> some View {
        switch panel {
        case .filters:
            WorkbenchFilters(draft: filters, vendors: Set(all.map(\.vendor)).union([filters.vendor]).filter { !$0.isEmpty }.sorted()) {
                filters = $0
            }
        case .report(let rows):
            WorkbenchReportSheet(store: s, rows: rows)
        case .recognition(let rows):
            WorkbenchRecognitionSheet(store: s, rows: rows.filter { !$0.filePath.isEmpty })
        case .issues:
            VStack(alignment: .leading, spacing: 12) {
                Text("最近一次任务的失败明细").font(.title2.bold())
                List(s.workbenchIssues) { issue in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(issue.name).font(.headline)
                        Text(invoiceText(issue.reason)).foregroundStyle(.secondary)
                    }.padding(.vertical, 5).textSelection(.enabled)
                }
                HStack { Spacer(); Button("关闭") { workPanel = nil }.keyboardShortcut(.cancelAction) }
            }.padding(20).frame(width: 620, height: 430)
        }
    }
}

private struct WorkbenchFilters: View {
    @LocalState var draft: InvoiceFilter
    let vendors: [String]
    let apply: (InvoiceFilter) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("组合筛选").font(.title2.bold())
            Form {
                Picker("商户", selection: $draft.vendor) {
                    Text("全部").tag("")
                    ForEach(vendors, id: \.self) { Text($0).tag($0) }
                }
                dateControl("开始日期", key: $draft.from)
                dateControl("结束日期", key: $draft.through)
                HStack {
                    TextField("金额下限", text: $draft.minimum, prompt: Text("不限"))
                    TextField("金额上限", text: $draft.maximum, prompt: Text("不限"))
                }.disabled(draft.noAmount).textFieldStyle(.roundedBorder)
                Toggle("只看待补金额", isOn: $draft.noAmount)
                options("核对状态", $draft.verification, InvoiceFilter.Verification.allCases)
                options("复核状态", $draft.review, InvoiceFilter.Review.allCases)
                options("电子原件", $draft.original, InvoiceFilter.Original.allCases)
            }.formStyle(.grouped)
            if let error = draft.error { Text(invoiceText(error)).foregroundStyle(.red) }
            HStack {
                Button("重置") { draft = InvoiceFilter() }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用筛选") { apply(draft); dismiss() }.keyboardShortcut(.defaultAction).disabled(draft.error != nil)
            }
        }.padding(20).frame(width: 545, height: 500)
    }

    func options<T: Hashable & RawRepresentable>(_ title: String, _ selection: Binding<T>, _ values: [T]) -> some View
    where T.RawValue == String {
        Picker(invoiceText(title), selection: selection) {
            ForEach(values, id: \.self) { Text(invoiceText($0.rawValue)).tag($0) }
        }.pickerStyle(.segmented)
    }

    func dateControl(_ title: String, key: Binding<String>) -> some View {
        HStack {
            Toggle(invoiceText(title), isOn: Binding(get: { !key.wrappedValue.isEmpty }, set: { key.wrappedValue = $0 ? InvoiceFilter.dateKey(Date()) : "" }))
            Spacer()
            DatePicker(invoiceText(title), selection: Binding(get: { InvoiceFilter.day(key.wrappedValue) ?? Date() },
                set: { key.wrappedValue = InvoiceFilter.dateKey($0) }), displayedComponents: .date)
                .labelsHidden().disabled(key.wrappedValue.isEmpty)
        }
    }
}

private struct WorkbenchRecognitionSheet: View {
    @ObservedObject var store: Store
    let rows: [Invoice]
    @LocalState private var selected: Set<String>
    @Environment(\.dismiss) private var dismiss
    init(store: Store, rows: [Invoice]) {
        self.store = store
        self.rows = rows
        _selected = LocalState(initialValue: Set(rows.map(\.id)))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("补识别原件").font(.title2.bold())
            Text("仅在本机重新提取原件文字、补齐空字段。已有金额、票号和分类不会被覆盖。原件内容有变化时会跳过并说明原因。")
                .foregroundStyle(.secondary)
            HStack {
                Button("全选") { selected = Set(rows.map(\.id)) }
                Button("仅选信息不全") {
                    selected = Set(rows.filter { $0.amount == nil || $0.text.isEmpty || $0.vendor.isEmpty || $0.date.isEmpty || $0.invoiceNo.isEmpty }.map(\.id))
                }
                Button("清空") { selected = [] }
            }
            List(rows) { row in
                Toggle(row.fileName, isOn: Binding(get: { selected.contains(row.id) }, set: {
                    if $0 { selected.insert(row.id) } else { selected.remove(row.id) }
                })).lineLimit(2).padding(.vertical, 4)
            }
            HStack {
                Text("已选 \(selected.count) 张")
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始补识别") {
                    store.startBatch(rows.filter { selected.contains($0.id) }, mode: .recognize)
                    dismiss()
                }.disabled(selected.isEmpty || store.scanRunning || store.busy).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 635, height: 460)
    }
}
