import AppKit
import SwiftUI

@MainActor struct WorkbenchRuleEditor: View {
    @ObservedObject var store: Store
    @LocalState private var rules: [InvoiceArchiveRule]
    @LocalState private var original: [InvoiceArchiveRule]
    @LocalState private var trial: [InvoiceRuleHit]?
    @LocalState private var message = ""

    init(store: Store) {
        self.store = store
        let loaded = store.book.archiveRules ?? []
        _rules = LocalState(initialValue: loaded)
        _original = LocalState(initialValue: loaded)
    }

    private var stale: Bool { (store.book.archiveRules ?? []) != original }
    private var destinations: [(id: String, title: String)] {
        let custom = Set(store.book.folders.filter { $0.category == nil }.map(\.id))
        return store.book.workbenchDestinations.filter { custom.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新导入的发票按顺序匹配，第一条命中即停止。指定文件夹会优先于导入位置。只改变工作台记录，不移动原件。")
                .foregroundStyle(.secondary)
            HStack {
                Button("添加规则", systemImage: "plus") { rules.append(InvoiceArchiveRule()) }
                    .disabled(rules.count >= 100)
                Button("重新载入") { reload() }.disabled(rules == original && !stale)
                Spacer()
                Button("试跑全部发票") { tryRules() }.disabled(stale || rules.isEmpty)
                Button("保存规则") { save() }.disabled(stale || rules == original)
                    .buttonStyle(.borderedProminent)
            }
            if stale {
                Text("规则已在其他位置更新。请重新载入后再编辑。").foregroundStyle(.orange)
            } else if !message.isEmpty {
                Text(invoiceText(message)).foregroundStyle(.secondary).textSelection(.enabled)
            } else if rules != original {
                Text("有未保存的修改，切换页面前请保存。").foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach($rules) { $rule in
                        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
                            let id = rule.id
                            WorkbenchRuleRow(rule: $rule, number: index + 1, last: index == rules.count - 1,
                                destinations: destinations, shift: { delta in
                                    guard rules.indices.contains(index + delta) else { return }
                                    rules.swapAt(index, index + delta)
                                }, remove: { rules.removeAll { $0.id == id } })
                        }
                    }
                }
            }.overlay {
                if rules.isEmpty {
                    ContentUnavailableView("还没有自动归档规则", systemImage: "folder.badge.gearshape",
                        description: Text("例如：商户包含「酒店」时，将费用类别设为「差旅费」。"))
                }
            }
        }
        .onChange(of: rules) { _, _ in trial = nil; message = "" }
        .onChange(of: store.book.archiveRules) { _, _ in if rules == original { reload() } }
        .sheet(isPresented: Binding(get: { trial != nil }, set: { if !$0 { trial = nil } })) {
            WorkbenchTrialSheet(store: store, rules: rules, original: original, hits: trial ?? [])
        }
    }

    private func reload() {
        original = store.book.archiveRules ?? []
        rules = original
        message = ""
    }

    private func tryRules() {
        do {
            try store.book.validateArchiveRules(rules)
            trial = store.book.rows.compactMap { store.book.ruleHit(for: $0, using: rules) }
        } catch { message = error.localizedDescription }
    }

    private func save() {
        do {
            guard !stale else { return }
            try store.saveArchiveRules(rules)
            original = rules
            message = "已保存。后续导入将使用这些规则。"
        } catch { message = error.localizedDescription }
    }
}

private struct WorkbenchRuleRow: View {
    @Binding var rule: InvoiceArchiveRule
    let number: Int
    let last: Bool
    let destinations: [(id: String, title: String)]
    let shift: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("第 \(number) 条", isOn: $rule.enabled)
                Spacer()
                Button { shift(-1) } label: { Image(systemName: "arrow.up") }
                    .disabled(number == 1).help("上移").accessibilityLabel("上移")
                Button { shift(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(last).help("下移").accessibilityLabel("下移")
                Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                    .help("删除规则").accessibilityLabel("删除规则")
            }
            HStack {
                Picker("条件", selection: Binding(get: { rule.field }, set: { field in
                    rule.field = field
                    if !rule.comparisons.contains(rule.comparison) { rule.comparison = rule.comparisons[0] }
                })) {
                    ForEach(InvoiceArchiveRule.fields, id: \.self) { Text(invoiceText($0)).tag($0) }
                }.fixedSize()
                Picker("匹配方式", selection: $rule.comparison) {
                    ForEach(rule.comparisons, id: \.self) { Text(invoiceText($0)).tag($0) }
                }.labelsHidden().fixedSize()
                TextField(invoiceText(rule.field == "金额" ? "输入金额" : "输入关键词"), text: $rule.value).textFieldStyle(.roundedBorder)
            }
            HStack {
                Picker("类别", selection: $rule.category) {
                    Text("不改变").tag("")
                    ForEach(categories, id: \.self) { Text(invoiceText($0)).tag($0) }
                }.fixedSize()
                Picker("文件夹", selection: $rule.folderID) {
                    Text("跟随分类或原位置").tag("")
                    if !rule.folderID.isEmpty && !destinations.contains(where: { $0.id == rule.folderID }) {
                        Text("原文件夹已删除").tag(rule.folderID)
                    }
                    ForEach(destinations, id: \.id) { Text($0.title).tag($0.id) }
                }
            }
        }.padding(16).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
}

@MainActor private struct WorkbenchTrialSheet: View {
    @ObservedObject var store: Store
    let rules: [InvoiceArchiveRule]
    let original: [InvoiceArchiveRule]
    let hits: [InvoiceRuleHit]
    @Environment(\.dismiss) private var dismiss
    @LocalState private var selected: Set<String> = []
    @LocalState private var confirm = false
    @LocalState private var error = ""
    private var changes: [InvoiceRuleHit] { hits.filter(\.changed) }

    private func describe(_ row: Invoice) -> String {
        let path = store.book.workbenchPath(row.folderId).map(\.name).joined(separator: " › ")
        return row.category + " / " + (path.isEmpty ? (row.folderId == "root" ? "根目录" : row.category) : path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("试跑结果").font(.title2.bold())
            Text("命中 \(hits.count) 张，预计变更 \(changes.count) 张。试跑不会自动保存规则或修改发票。").foregroundStyle(.secondary)
            HStack {
                Button("全选有变化的发票") { selected = Set(changes.map(\.id)) }.disabled(changes.isEmpty)
                Button("清空") { selected = [] }
            }
            List(hits) { hit in
                Toggle(isOn: Binding(get: { selected.contains(hit.id) }, set: {
                    if $0 { selected.insert(hit.id) } else { selected.remove(hit.id) }
                })) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("第 \(hit.position) 条 · \(hit.original.fileName)").font(.headline).lineLimit(2)
                        Text(hit.changed ? describe(hit.original) + " → " + describe(hit.result) : invoiceText("已在目标位置"))
                            .foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }.disabled(!hit.changed)
            }.overlay { if hits.isEmpty { Text("没有匹配的发票").foregroundStyle(.secondary) } }
            if !error.isEmpty { Text(invoiceText(error)).foregroundStyle(.red) }
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("应用于选中的 \(selected.count) 张…") { confirm = true }
                    .disabled(selected.isEmpty || store.busy || store.scanRunning || store.blocked)
            }
        }.padding(22).frame(width: 675, height: 490)
        .alert("更改选中发票的类别或位置？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("确认应用") {
                do {
                    var next = store.book
                    guard (next.archiveRules ?? []) == original else { throw SecretaryFileError("规则已更改，请重新试跑。") }
                    let chosen = changes.filter { selected.contains($0.id) }
                    try next.applyArchiveHits(chosen, rules: rules)
                    try store.commitLedger(next)
                    store.note = "已归档 \(chosen.count) 张，等待复核。"
                    InvoiceLog.record("rules.completed", detail: "count=\(chosen.count)")
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
        } message: { Text("这会撤销这些发票的已核对标记。磁盘上的原件会保留。") }
    }
}

@MainActor struct WorkbenchInboxSettings: View {
    @ObservedObject var store: Store
    @LocalState private var useDates = false
    @LocalState private var from = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @LocalState private var through = Date()
    @LocalState private var message = ""
    @LocalState private var sweep: Task<Void, Never>?
    @LocalState private var previewing = false
    @LocalState private var intervalText = ""
    @LocalState private var removingSource = false
    private var seconds: Int? {
        guard let value = Int(intervalText.trimmingCharacters(in: .whitespacesAndNewlines)),
              InvoiceInbox.intervalRange.contains(value) else { return nil }
        return value
    }
    private var currentInterval: Int { store.book.inbox?.safeInterval ?? 60 }
    private var disabled: Bool { store.watchDirectory.isEmpty || store.scanRunning || store.busy || store.blocked || sweep != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 15) {
                WorkspaceCard("自动收票") {
                    if !store.watchSources.isEmpty {
                        Picker("收票来源", selection: Binding(get: { store.watchDirectory }, set: { store.selectInbox($0) })) {
                            ForEach(store.watchSources, id: \.directory) { source in
                                Text(URL(fileURLWithPath: source.directory).lastPathComponent + " · " + source.directory).tag(source.directory)
                            }
                        }.disabled(store.scanRunning || store.busy || store.blocked || sweep != nil)
                        HStack {
                            Text(String(format: invoiceText("已添加 %lld 个来源，已启用 %lld 个"), Int64(store.watchSources.count), Int64(store.enabledWatchSources))).foregroundStyle(.secondary)
                            Spacer()
                            Button("移除来源…", role: .destructive) { removingSource = true }
                                .disabled(disabled)
                        }
                    }
                    HStack {
                        Text(store.watchDirectory.isEmpty ? invoiceText("未选择收票目录") : store.watchDirectory)
                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Button("添加目录…") { choose() }.disabled(store.scanRunning || store.busy || store.blocked || sweep != nil)
                    }
                    HStack {
                        Toggle("检查新发票", isOn: Binding(get: { store.watchEnabled }, set: { store.setWatchEnabled($0) }))
                            .disabled(disabled)
                        Spacer()
                        Text("每 \(currentInterval) 秒").foregroundStyle(.secondary)
                    }
                    intervalControls
                    Text("每个来源分别保存开关、检查间隔和收票记录。应用运行时按各自间隔依次检查已启用来源，不含子目录。首次添加跳过已有文件，历史文件可在下方预览补扫。")
                        .foregroundStyle(.secondary)
                    if let checked = store.book.inbox?.lastChecked {
                        LabeledContent("最近检查") { Text(checked, format: .dateTime.year().month().day().hour().minute().second()) }
                    }
                }
                WorkspaceCard("历史补扫") {
                    Text("补扫包含目录中已有的文件和上次识别失败的文件。跳过重复文件、已登记票号和已从工作台删除的原件。如需恢复，请手动导入原件。")
                        .foregroundStyle(.secondary)
                    Toggle("按文件修改日期限制范围", isOn: $useDates).disabled(disabled)
                    if useDates {
                        HStack {
                            DatePicker("从", selection: $from, displayedComponents: .date)
                            DatePicker("至", selection: $through, displayedComponents: .date)
                        }.disabled(disabled)
                        if range == nil { Text("结束日期不能早于开始日期。").foregroundStyle(.red) }
                    }
                    HStack {
                        Button("预览并选取文件…") { previewing = true }
                            .buttonStyle(.borderedProminent).disabled(disabled || (useDates && range == nil))
                        if let sweep {
                            Button("停止补扫") { sweep.cancel() }
                        }
                        if store.scanRunning { ProgressView().controlSize(.small) }
                        Text(invoiceText(message.isEmpty ? store.scanStatus : message)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { intervalText = String(currentInterval) }
        .onChange(of: currentInterval) { _, value in intervalText = String(value) }
        .onChange(of: store.watchDirectory) { _, _ in intervalText = String(currentInterval); previewing = false }
        .alert("移除此收票来源？", isPresented: $removingSource) {
            Button("取消", role: .cancel) {}
            Button("移除来源", role: .destructive) { store.removeInbox(store.watchDirectory) }
        } message: {
            Text(store.watchDirectory + "\n" + invoiceText("只停止监控此目录，原目录、发票原件和已导入的记录都会保留。"))
        }
        .sheet(isPresented: $previewing) {
            if let inbox = store.book.inbox {
                WorkbenchInboxPreviewSheet(store: store, inbox: inbox, dates: useDates ? range : nil) { picked in
                    message = ""
                    sweep = Task {
                        await store.scanInbox(includeExisting: true, selection: picked)
                        sweep = nil
                    }
                }
            }
        }
    }

    private var intervalControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu("间隔") {
                    Button("15 秒") { applyInterval(15) }
                    Button("1 分钟") { applyInterval(60) }
                    Button("5 分钟") { applyInterval(300) }
                    Button("15 分钟") { applyInterval(900) }
                    Button("1 小时") { applyInterval(3600) }
                }.fixedSize()
                TextField("秒数", text: $intervalText).frame(width: 86).textFieldStyle(.roundedBorder)
                    .onSubmit { if let seconds { applyInterval(seconds) } }
                Text("秒（10–86400）").foregroundStyle(.secondary)
                Spacer()
                Button("应用间隔") { if let seconds { applyInterval(seconds) } }
                    .disabled(seconds == nil || seconds == currentInterval)
            }.disabled(disabled)
            if seconds == nil && !disabled { Text("请输入 10 到 86400 之间的整数秒数。").foregroundStyle(.red) }
        }
    }

    private func applyInterval(_ value: Int) {
        guard !disabled else { return }
        store.setWatchInterval(value)
        intervalText = String(currentInterval)
    }

    private var range: ClosedRange<Date>? {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: from)
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: through)), end > start else { return nil }
        return start...end.addingTimeInterval(-0.000001)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = invoiceText("设为收票目录")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await store.chooseInbox(url); message = "" }
            catch { message = error.localizedDescription }
        }
    }
}

@MainActor private struct WorkbenchInboxPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: Store
    let inbox: InvoiceInbox
    let dates: ClosedRange<Date>?
    let run: (InvoiceInboxPreview) -> Void
    @LocalState private var preview: InvoiceInboxPreview?
    @LocalState private var names = [String]()
    @LocalState private var selected = Set<String>()
    @LocalState private var search = ""
    @LocalState private var loading = true
    @LocalState private var error = ""
    @LocalState private var refreshID = UUID()

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("历史补扫").font(.title2.bold())
            Text(inbox.directory).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Text("预览只读取文件名、修改日期和大小。只补扫勾选的文件；刷新不会自动勾选新文件。")
                .foregroundStyle(.secondary)
            HStack {
                TextField("搜索文件名", text: $search).textFieldStyle(.roundedBorder)
                Button("全选搜索结果") { selected.formUnion(matches) }.disabled(matches.isEmpty)
                Button("清空") { selected.removeAll() }.disabled(selected.isEmpty)
                Button("刷新") { loading = true; refreshID = UUID() }
            }.disabled(loading)
            List(matches, id: \.self) { name in
                if let stamp = preview?.files[name] {
                    Toggle(isOn: Binding(get: { selected.contains(name) }, set: {
                        if $0 { selected.insert(name) } else { selected.remove(name) }
                    })) {
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle).help(name)
                            Spacer()
                            Text(stamp.modified, format: .dateTime.year().month().day().hour().minute())
                            Text(ByteCountFormatter.string(fromByteCount: Int64(stamp.size), countStyle: .file))
                                .frame(width: 90, alignment: .trailing)
                        }
                    }.toggleStyle(.checkbox)
                }
            }.disabled(loading).overlay {
                if loading { ProgressView() }
                else if matches.isEmpty && error.isEmpty { Text("没有匹配的文件").foregroundStyle(.secondary) }
            }
            if !error.isEmpty { Text(invoiceText(error)).foregroundStyle(.red).lineLimit(3) }
            HStack {
                Text("已选 \(selected.count) 份 · 当前显示 \(matches.count) 份")
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("开始补扫") {
                    guard let preview, !selected.isEmpty, !loading, error.isEmpty else { return }
                    let picked = preview.restricting(to: selected)
                    dismiss()
                    run(picked)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty || loading || !error.isEmpty || store.watchDirectory != inbox.directory ||
                    store.scanRunning || store.busy || store.blocked)
            }
        }.padding(20).frame(minWidth: 610, idealWidth: 720, minHeight: 400, idealHeight: 500)
        .task(id: refreshID) {
            let source = inbox, range = dates
            do {
                let updated = try await Task.detached(priority: .utility) { try source.preview(dates: range) }.value
                guard !Task.isCancelled else { return }
                selected = preview.map { updated.retainedSelection($0, selected: selected) } ?? []
                names = updated.files.keys.sorted()
                preview = updated
                error = ""
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
