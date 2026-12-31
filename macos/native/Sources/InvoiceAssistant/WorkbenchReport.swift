import AppKit
import SwiftUI

/// Amounts and the invoice list are always calculated locally. AI can append
/// commentary but cannot edit the ledger, totals or the destination.
struct WorkbenchReport {
    let title: String
    let rows: [Invoice]
    let checked: Set<String>
    var analysis = ""

    private static func field(_ raw: String) -> String {
        let value = raw.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return value.reduce(into: "") { text, c in
            if "\\|`[]*_".contains(c) { text.append("\\") }
            text.append(c)
        }
    }

    var markdown: String {
        let missing = rows.filter { $0.amount == nil }.count
        let verified = rows.filter { checked.contains($0.id) }.count
        var output = [
            "# " + Self.field(title), "",
            "共 \(rows.count) 张，已核对 \(verified) 张。已知金额合计 ¥ \(money(rows))。"
        ]
        if missing > 0 { output.append("另有 \(missing) 张待补金额，未计入合计。") }
        output += ["", "## 分类汇总", "", "| 费用类别 | 张数 | 待补金额 | 已知金额（元） |", "|---|---:|---:|---:|"]
        let groups = Dictionary(grouping: rows, by: InvoiceDimension.category.key)
        for key in groups.keys.sorted() {
            let items = groups[key] ?? []
            output.append("| \(Self.field(key)) | \(items.count) | \(items.filter { $0.amount == nil }.count) | \(money(items)) |")
        }
        output += ["", "## 发票明细", "", "| 序号 | 开票日期 | 销售方 | 票号 | 类别 | 金额（元） | 核对 | 复核 | 原件 |",
                   "|---:|---|---|---|---|---:|---|---|---|"]
        for (i, row) in rows.enumerated() {
            let fields: [String] = [String(i + 1), row.date, row.vendor.isEmpty ? row.fileName : row.vendor,
                row.invoiceNo, row.category, row.amount == nil ? "待补金额" : money([row]),
                checked.contains(row.id) ? "已核对" : "未核对", row.status, InvoiceFilter.hasOriginal(row) ? "有" : "缺原件"]
            output.append("| " + fields.map { $0.isEmpty ? "—" : Self.field($0) }.joined(separator: " | ") + " |")
        }
        if !analysis.isEmpty {
            output += ["", "## AI 分析（仅供参考）", ""]
            output += analysis.components(separatedBy: .newlines).map { "> " + Self.field($0) }
        }
        return output.joined(separator: "\n") + "\n"
    }

    func validate(in ledger: Ledger) throws {
        try SecretaryDirectory.validateName(title + ".md")
        let ids = Set(rows.map(\.id))
        let byID = Dictionary(ledger.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !rows.isEmpty, ids.count == rows.count, rows.allSatisfy({ byID[$0.id] == $0 }),
              checked.intersection(ids) == ledger.checked.intersection(ids) else {
            throw SecretaryFileError("发票或核对状态已变化，请重新生成报告。")
        }
    }

    static func folder(in workspace: SecretaryDirectory) throws -> URL {
        try workspace.ensure()
        let name = "汇总报告"
        let folder = workspace.root.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: folder.path) {
            try workspace.create(name, in: workspace.root)
        }
        try workspace.check(folder, directory: true)
        return folder
    }

    func archive(in workspace: SecretaryDirectory, ledger: Ledger) throws -> URL {
        try validate(in: ledger)
        let draft = SecretaryFileDraft(name: title + ".md", content: markdown)
        return try workspace.generate(draft, in: Self.folder(in: workspace))
    }
}

@MainActor struct WorkbenchReportSheet: View {
    @ObservedObject var store: Store
    let rows: [Invoice]
    @Environment(\.dismiss) private var dismiss
    @LocalState private var selected: Set<String>
    @LocalState private var title = "发票汇总-" + InvoiceFilter.dateKey(Date())
    @LocalState private var search = ""
    @LocalState private var includeOther = false
    @LocalState private var useAI = false
    @LocalState private var error = ""
    @LocalState private var report: WorkbenchReport?
    @LocalState private var task: Task<Void, Never>?
    @LocalState private var sending = false

    init(store: Store, rows: [Invoice]) {
        self.store = store
        self.rows = rows
        _selected = LocalState(initialValue: Set(rows.map(\.id)))
    }

    private var candidates: [Invoice] {
        let ids = Set(rows.map(\.id))
        return includeOther ? rows + store.book.rows.filter { !ids.contains($0.id) } : rows
    }
    private var chosen: [Invoice] { candidates.filter { selected.contains($0.id) } }
    private var visible: [Invoice] {
        candidates.filter { row in
            search.isEmpty || [row.date, row.invoiceNo, row.vendor, row.category, row.fileName, row.amount == nil ? "" : money([row])]
                .joined(separator: " ").localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("汇总报告").font(.title2.bold())
            if let report {
                ScrollView {
                    Text(verbatim: report.markdown).font(.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(.background)
            } else {
                selectionView.disabled(task != nil)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
            HStack {
                Button("取消") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let report {
                    Button("返回选票") { self.report = nil; error = "" }
                    Button("保存到工作区") {
                        do {
                            let url = try report.archive(in: SecretaryFiles.workspace, ledger: store.book)
                            store.note = "报告已保存：" + url.lastPathComponent
                            InvoiceLog.record("export.saved", detail: "count=\(report.rows.count)")
                            dismiss()
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } catch { self.error = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                } else if task != nil {
                    ProgressView().controlSize(.small)
                    Text("正在分析…")
                } else {
                    Button(invoiceText(useAI ? "发送并预览…" : "预览报告")) {
                        if useAI { sending = true } else { prepare() }
                    }.buttonStyle(.borderedProminent)
                        .disabled(chosen.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (useAI && chosen.count > 200))
                }
            }
        }.padding(22).frame(width: 720, height: 535)
        .onDisappear { task?.cancel() }
        .alert("发送 \(chosen.count) 张发票进行 AI 分析？", isPresented: $sending) {
            Button("取消", role: .cancel) {}
            Button("确认发送") { prepare() }
        } message: {
            Text("只发送所选发票的登记信息和摘要，不含原件、票面全文、工作区资料、记忆或历史对话。AI 分析仅附在报告末尾。")
        }
    }

    private var selectionView: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("报告名称", text: $title)
            HStack {
                TextField("搜索商户、金额或票号", text: $search)
                Button("全选搜索结果") { selected.formUnion(visible.map(\.id)) }
                Button("清空") { selected = [] }
            }
            Toggle("从全部文件夹增选发票", isOn: $includeOther)
                .onChange(of: includeOther) { _, on in if !on { selected.formIntersection(rows.map(\.id)) } }
            List(visible) { row in
                Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: {
                    if $0 { selected.insert(row.id) } else { selected.remove(row.id) }
                })) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.vendor.isEmpty ? row.fileName : row.vendor).lineLimit(1)
                            Text([row.date, invoiceText(row.category), row.invoiceNo].filter { !$0.isEmpty }.joined(separator: " · "))
                                .foregroundStyle(.secondary).font(.callout).lineLimit(1)
                        }
                        Spacer()
                        Text(row.amount == nil ? invoiceText("待补金额") : "¥ " + money([row])).monospacedDigit()
                    }.padding(.vertical, 4)
                }
            }
            HStack {
                Text("已选 \(chosen.count) 张 · 已知金额 ¥ \(money(chosen))").monospacedDigit()
                Spacer()
                Toggle("附加 AI 分析", isOn: $useAI)
            }
            Text(invoiceText(useAI && chosen.count > 200 ? "AI 分析一次最多支持 200 张。" : "汇总由本机计算，保存后在工作区的「汇总报告」中查看。"))
                .foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }

    private func prepare() {
        error = ""
        let draft = WorkbenchReport(title: title.trimmingCharacters(in: .whitespacesAndNewlines), rows: chosen, checked: store.book.checked)
        do { try draft.validate(in: store.book) } catch { self.error = error.localizedDescription; return }
        guard useAI else { report = draft; return }
        task = Task {
            defer { task = nil }
            do {
                var turn = SecretaryTurn()
                turn.modes = SecretaryModes(web: .forbid, workspace: .forbid, generation: .forbid, memory: .forbid)
                turn.preferences.includeMemory = false
                turn.preferences.includeRules = false
                turn.preferences.includeOCR = false
                turn.preferences.instructions = ""
                turn.preferences.userName = ""
                turn.preferences.assistantName = "小秘书"
                let reply = try await invoiceChat(question: "只给出简短的待核对事项和异常提示，按现有类别与已知合计分析，不提出操作。", rows: draft.rows, rules: "", history: [], turn: turn)
                try Task.checkCancellation()
                try draft.validate(in: store.book)
                var result = draft
                result.analysis = reply.message
                report = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
