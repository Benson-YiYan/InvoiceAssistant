import SwiftUI

enum SecretaryMode: String, Codable, CaseIterable, Identifiable {
    case auto, require, forbid
    var id: String { rawValue }
    var title: String { switch self { case .auto: "未指定"; case .require: "必须"; case .forbid: "禁止" } }
}

struct SecretaryModes: Equatable {
    var web = SecretaryMode.auto
    var workspace = SecretaryMode.auto
    var generation = SecretaryMode.auto
    var memory = SecretaryMode.auto
    var labels: [String] {
        [(web,"联网搜索"),(workspace,"引用工作区"),(generation,"生成文件"),(memory,"更新记忆")]
            .compactMap { $0.0 == .auto ? nil : $0.0.title + $0.1 }
    }
}

struct SecretaryScope: Equatable {
    enum Source: String, CaseIterable {
        case work = "跟随工作台", all = "全部发票", folders = "指定文件夹", none = "不引用发票"
    }
    var source = Source.work
    var folderIDs = Set<String>()
    // nil means the whole scope. An explicit selection that disappears must never broaden to all.
    var selected: Set<String>?
    func available(book: Ledger, work: [Invoice]) -> [Invoice] {
        switch source {
        case .work: return work
        case .all: return book.rows
        case .none: return []
        case .folders:
            let ids = book.workbenchBranch(folderIDs.intersection(book.folders.map(\.id)))
            return book.rows.filter { ids.contains($0.folderId) }
        }
    }
    func resolve(book: Ledger, work: [Invoice]) -> [Invoice] {
        let rows = available(book: book, work: work)
        guard let selected else { return rows }
        return rows.filter { selected.contains($0.id) }
    }
    func label(book: Ledger, workName: String) -> String {
        var name = source.rawValue
        if source == .work { name = workName }
        if source == .folders {
            let names = book.folders.filter { folderIDs.contains($0.id) }.map(\.name)
            name = names.isEmpty ? "文件夹已删除" : names.joined(separator: "、")
        }
        return selected == nil ? name : name + " · 指定发票"
    }
}

struct InvoiceScopePicker: View {
    let book: Ledger
    let work: [Invoice]
    @LocalState var draft: SecretaryScope
    let completion: (SecretaryScope) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("选择发票范围").font(.title2.bold())
            Picker("发票范围", selection: $draft.source) {
                ForEach(SecretaryScope.Source.allCases, id: \.self) { Text(invoiceText($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                if draft.source == .folders {
                    Text("包含所选文件夹的所有子目录，重叠的发票只计算一次。").foregroundStyle(.secondary)
                    List(book.folders) { folder in
                        Toggle(path(folder), isOn: membership($draft.folderIDs, folder.id)).padding(.vertical, 3)
                    }
                } else {
                    let detail = draft.source == .work ? "跟随工作台选中的发票。没有选择时，使用当前文件夹及子目录。" :
                        (draft.source == .all ? "使用整个发票库。可再通过「选择发票」缩小范围。" : "只使用对话和你添加的资料，不附带发票库和报销规则。")
                    ContentUnavailableView(invoiceText(draft.source.rawValue), systemImage: draft.source == .none ? "bubble.left" : "tray.full", description: Text(invoiceText(detail)))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            let items = draft.resolve(book: book, work: work)
            HStack {
                Text("\(items.count) 张   ¥ \(money(items))").monospacedDigit()
                if draft.selected != nil && draft.source != .none {
                    Button("使用整个范围") { draft.selected = nil }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用此范围") {
                    if draft.source == .none { draft.selected = nil }
                    else { draft.selected?.formIntersection(items.map(\.id)) }
                    completion(draft); dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((draft.source == .folders && draft.folderIDs.isEmpty) ||
                          (draft.source != .none && draft.selected != nil && items.isEmpty))
            }
        }.padding(22).frame(width: 640, height: 465)
    }
    func path(_ folder: Folder) -> String {
        var names = [folder.name], current = folder
        var seen: Set<String> = [folder.id]
        while let parent = book.folders.first(where: { $0.id == current.parentId }), seen.insert(parent.id).inserted {
            names.insert(parent.name, at: 0); current = parent
        }
        return names.joined(separator: " / ")
    }
}

private func membership(_ binding: Binding<Set<String>>, _ id: String) -> Binding<Bool> {
    Binding(get: { binding.wrappedValue.contains(id) }, set: { value in
        if value { binding.wrappedValue.insert(id) } else { binding.wrappedValue.remove(id) }
    })
}

struct IndividualInvoicePicker: View {
    let rows: [Invoice]
    @LocalState var selected: Set<String>
    let completion: (Set<String>?) -> Void
    @LocalState private var search = ""
    @Environment(\.dismiss) private var dismiss
    var filtered: [Invoice] {
        rows.filter { row in
            search.isEmpty || [row.vendor, row.fileName, row.invoiceNo, row.category, row.date, row.summary, money([row])]
                .joined(separator: " ").localizedCaseInsensitiveContains(search)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("选择发票").font(.title2.bold())
                Spacer()
                Button("全选搜索结果") { selected.formUnion(filtered.map(\.id)) }
                Button("清空") { selected.removeAll() }
            }
            TextField("搜索销售方、金额、日期、票号、类别或文件名", text: $search).textFieldStyle(.roundedBorder)
            List(filtered) { row in
                Toggle(isOn: membership($selected, row.id)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.vendor.isEmpty ? row.fileName : row.vendor).font(.headline).lineLimit(1)
                            Text([row.date, row.category, row.invoiceNo].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(row.amount == nil ? "待补金额" : "¥ " + money([row])).monospacedDigit()
                    }.padding(.vertical, 4)
                }
            }.overlay { if filtered.isEmpty { Text("当前范围内没有匹配的发票").foregroundStyle(.secondary) } }
            let chosen = rows.filter { selected.contains($0.id) }
            HStack {
                Text("已选 \(chosen.count) 张   ¥ \(money(chosen))").monospacedDigit()
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("使用整个范围") { completion(nil); dismiss() }
                Button("确定") { completion(Set(chosen.map(\.id))); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || chosen.count > 200)
            }
            if chosen.count > 200 { Text("一次最多指定 200 张发票。").foregroundStyle(.orange) }
        }.padding(22).frame(width: 700, height: 510)
    }
}

struct SecretaryTurn {
    var modes = SecretaryModes()
    var attachmentText = ""
    var webText = ""
    var preferences = SecretaryPreferences()
    var operationContext = ""
}

struct SecretaryPreferences {
    var assistantName = "小秘书"
    var userName = ""
    var language = "简体中文"
    var style = "简明"
    var instructions = ""
    var memory = ""
    var reviewPrompt = ""
    var historyTurns = 12
    var autoWeb = false
    var autoWorkspace = false
    var compressHistory = true
    var includeOCR = true
    var includeRules = true
    var includeMemory = true
    var approveFile = true
    var approveMemory = true
    var approveClassification = true
    var operationApprovals = [String: Bool]()
    var fileType = "按要求"
    init(_ d: UserDefaults = .standard) {
        func string(_ key: String, _ fallback: String = "") -> String {
            let value = d.string(forKey: "ia." + key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return value.isEmpty ? fallback : value
        }
        func bool(_ key: String, _ fallback: Bool = true) -> Bool { d.object(forKey: "ia." + key) as? Bool ?? fallback }
        assistantName = string("assistantName", "小秘书")
        userName = string("userName")
        language = string("language", "简体中文")
        style = string("style", "简明")
        instructions = string("instructions")
        memory = string("memory")
        if d === UserDefaults.standard {
            let notes = SecretaryNotes.current()
            memory = notes.memory
            instructions = notes.instructions
        }
        reviewPrompt = string("reviewPrompt")
        historyTurns = min(40, max(0, (d.object(forKey: "ia.historyTurns") as? Int) ?? 12))
        autoWeb = bool("autoWeb", false)
        autoWorkspace = bool("autoWorkspace", false)
        compressHistory = bool("compressHistory")
        includeOCR = bool("includeOCR")
        includeRules = bool("includeRules")
        includeMemory = bool("includeMemory")
        approveMemory = bool("approveMemory")
        approveFile = bool("approveFile")
        approveClassification = bool("approveClassification")
        operationApprovals = Dictionary(uniqueKeysWithValues: SecretaryApproval.allCases.map { ($0.rawValue, $0.required(d)) })
        fileType = string("fileType", "按要求")
    }
    func requiresApproval(for kind: String) -> Bool {
        guard let category = SecretaryApproval.category(kind) else { return true }
        return operationApprovals[category.rawValue] ?? true
    }
}
