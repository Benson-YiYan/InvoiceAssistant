import SwiftUI
import AppKit
import CryptoKit

struct ChatInvoiceSnapshot: Codable {
    var id: String
    var amount: Double?
    var invoiceNo: String
    var category: String
    var revision: String?
    init(_ row: Invoice) {
        id = row.id; amount = row.amount; invoiceNo = row.invoiceNo; category = row.category
        revision = Self.digest(row)
    }
    private static func digest(_ row: Invoice) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(row) else { return nil }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }
    func matches(_ row: Invoice) -> Bool {
        row.id == id && amount == row.amount && invoiceNo == row.invoiceNo && row.category == category &&
            (revision == nil || revision == Self.digest(row))
    }
    static func rows(for item: InvoiceChatMessage, in book: Ledger) throws -> [Invoice] {
        guard let ids = item.invoiceIDs, !ids.isEmpty, Set(ids).count == ids.count else {
            throw aiError("这条消息没有可用的发票，请选择发票后重试。")
        }
        let rows = ids.compactMap { id in book.rows.first { $0.id == id } }
        guard rows.count == ids.count, let snapshots = item.snapshots,
              snapshots.count == rows.count, Set(snapshots.map(\.id)) == Set(ids),
              snapshots.allSatisfy({ snapshot in rows.contains(where: { snapshot.matches($0) }) }) else {
            throw aiError("这批发票已修改或删除，请重新选票后再操作。")
        }
        return rows
    }
}
struct InvoiceChatMessage: Codable, Identifiable {
    var id = UUID().uuidString
    var role: String
    var text: String
    var action: String?
    var invoiceIDs: [String]?
    var proposals: [String: String]?
    var snapshots: [ChatInvoiceSnapshot]?
    var files: [String]?
    var sources: [SecretaryWebSource]?
    var fileDraft: SecretaryFileDraft?
    var memory: String?
    var output: String?
    var workspaceRoot: String?
    var context: String?
    var operation: SecretaryOperation?
    var usedWorkspace: Bool?
    var pendingActions: [String] {
        var titles = [String]()
        if fileDraft != nil { titles.append(invoiceText("生成文件")) }
        if action == "proof" { titles.append(invoiceText("支付证明单")) }
        if action == "layout" { titles.append(invoiceText("粘贴排版")) }
        if memory != nil { titles.append(invoiceText("添加记忆")) }
        if let operation { titles.append(operation.title) }
        if let proposals, !proposals.isEmpty { titles.append(String(format: invoiceText("分类 %ld 张"), proposals.count)) }
        return titles
    }
    mutating func declineActions() {
        if action == "proof" || action == "layout" { action = nil }
        fileDraft = nil; memory = nil; proposals = nil; operation = nil
    }
}
struct InvoiceConversation: Codable, Identifiable {
    var id = UUID().uuidString
    var title = "新对话"
    var messages = [InvoiceChatMessage]()
    var displayTitle: String { title == "新对话" && messages.isEmpty ? invoiceText("新对话") : title }
    private func safeHistory(allowWorkspace: Bool) -> ArraySlice<InvoiceChatMessage> {
        // Stop at the first workspace turn: later replies may quote it, too.
        allowWorkspace ? messages[...] : messages.prefix { item in
            item.usedWorkspace != true && item.output == nil && item.operation == nil &&
                item.files?.contains(where: { $0.hasPrefix("工作区 · ") }) != true
        }
    }
    func history(limit: Int, allowWorkspace: Bool) -> [[String: String]] {
        safeHistory(allowWorkspace: allowWorkspace).suffix(max(0, limit)).map { ["role": $0.role, "content": $0.text] }
    }
    /// Local extractive compression: keep useful amounts and corrections,
    /// preserve speaker and chronology, and never issue a second AI request.
    func earlierSummary(limit: Int, allowWorkspace: Bool) -> String {
        guard limit > 0 else { return "" }
        let older = safeHistory(allowWorkspace: allowWorkspace).dropLast(limit)
        var parts = [String](), budget = 4_000
        for message in older.suffix(80).reversed() where ["user", "assistant"].contains(message.role) {
            let raw = String(message.text.prefix(4_000))
            let lines = raw.components(separatedBy: .newlines).filter { !$0.isEmpty }
            guard let first = lines.first else { continue }
            var part = (message.role == "user" ? "用户：" : "小秘书：") + String(first.prefix(105))
            if let key = lines.dropFirst().first(where: { $0.range(of: #"更正|改成|不要|注意|确认|合计|[0-9]"#, options: .regularExpression) != nil }) {
                part += " … " + String(key.prefix(100))
            } else if raw.count > 105 { part += " … " + String(raw.dropFirst(105).suffix(60)) }
            guard part.count + 1 <= budget else { break }
            parts.append(part)
            budget -= part.count + 1
        }
        return parts.reversed().joined(separator: "\n")
    }
    func isDiscardable(draft: ChatDraft?, generating: String?) -> Bool {
        id != generating && title == "新对话" && messages.isEmpty && draft?.isEmpty != false
    }
}
struct ChatDraft {
    var question = ""
    var scope = SecretaryScope()
    var modes = SecretaryModes()
    var files = [URL]()
    var references = Set<URL>()
    var isEmpty: Bool {
        question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && files.isEmpty && references.isEmpty &&
            scope == SecretaryScope() && modes == SecretaryModes()
    }
    var filenames: [String] {
        files.map { references.contains($0) ? "工作区 · " + (SecretaryFiles.relativePath($0) ?? $0.lastPathComponent) : $0.lastPathComponent }
    }
    var modeLabels: [String] {
        [(modes.web,"联网搜索"),(modes.workspace,"引用工作区"),(modes.generation,"生成文件"),(modes.memory,"更新记忆")]
            .compactMap { $0.0 == .auto ? nil : invoiceText($0.1) + ": " + invoiceText($0.0.title) }
    }
    func includesRules(_ preferences: SecretaryPreferences) -> Bool { scope.source != .none && preferences.includeRules }
}
private enum ChatSheet: String, Identifiable {
    case scope, invoices, workspace, searchWorkspace, memory, classification
    var id: String { rawValue }
}

@MainActor private final class InvoiceChats: ObservableObject {
    @Published var chats = [InvoiceConversation]()
    @Published var error = ""
    private var readable = true
    private let url = dataURL.appendingPathComponent("assistant-conversations.json")
    init() { reload() }
    func reload() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { chats = try JSONDecoder().decode([InvoiceConversation].self, from: Data(contentsOf: url)); readable = true; error = "" }
        catch { readable = false; self.error = "无法读取对话记录：" + error.localizedDescription }
    }
    func save() {
        guard readable else { return }
        do {
            try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
            try JSONEncoder().encode(chats).write(to: url, options: .atomic)
        } catch { self.error = "无法保存对话：" + error.localizedDescription }
    }
}

struct InvoiceAssistantView: View {
    @Environment(\.isEnabled) private var isEnabled
    @ObservedObject var store: Store
    let workRows: [Invoice]
    let workName: String
    let askRequest: UUID
    var onImport: () -> Void = {}
    var onCheck: (Set<String>) -> Void = { _ in }
    var onRules: () -> Void = {}
    @StateObject private var archive = InvoiceChats()
    @LocalState private var chatID = ""
    @LocalState private var draft = ChatDraft()
    @LocalState private var unsent = [String: ChatDraft]()
    @LocalState private var error = ""
    @LocalState private var busy = false
    @LocalState private var generating: String?
    @LocalState private var pendingDraft: ChatDraft?
    @LocalState private var notices = [String: String]()
    @LocalState private var visibleCount = 60
    @LocalState private var partialAnswer = ""
    @LocalState private var requestID = UUID()
    @LocalState private var task: Task<Void, Never>?
    @LocalState private var stage = ""
    @LocalState private var sheet: ChatSheet?
    @LocalState private var deleteID: String?
    @LocalState private var renameID: String?
    @LocalState private var newName = ""
    @LocalState private var proposed = [String: String]()
    @LocalState private var proposalRows = [Invoice]()
    @LocalState private var approved = Set<String>()
    @LocalState private var proposalMessage = ""
    @LocalState private var previewItem: InvoiceChatMessage?
    @LocalState private var memoryItem: InvoiceChatMessage?
    @LocalState private var declineItem: InvoiceChatMessage?
    @LocalState private var pendingQuestion = ""
    @LocalState private var pendingFiles = [String]()
    @LocalState private var search = ""
    @LocalState private var dropTarget = false
    @AppStorage("ia.showChats") private var showChats = true
    @AppStorage("ia.enter") private var enter = false
    @AppStorage("ia.bodySize") private var size = 15.0
    @AppStorage("ia.assistantName") private var assistantName = ""
    @AppStorage("ia.userName") private var userName = ""
    private var current: InvoiceConversation? { archive.chats.first { $0.id == chatID } }
    private var messages: [InvoiceChatMessage] { current?.messages ?? [] }
    private var busyHere: Bool { busy && generating == chatID }
    private var rows: [Invoice] { draft.scope.resolve(book: store.book, work: workRows) }
    private var scopeName: String {
        var scope = draft.scope
        scope.selected = nil
        let name = scope.label(book: store.book, workName: workName)
        let title = scope.source == .folders && !scope.folderIDs.isEmpty ? name : invoiceText(name)
        return draft.scope.selected == nil ? title : title + " · " + invoiceText("指定发票")
    }
    private var available: [Invoice] { draft.scope.available(book: store.book, work: workRows) }
    private var helperName: String { assistantName.isEmpty ? invoiceText("小秘书") : assistantName }
    private var speakerName: String { userName.isEmpty ? invoiceText("你") : userName }
    private var scopeSummary: String { scopeName + " · " + String(format: invoiceText("%ld 张发票"), rows.count) + " · ¥ " + money(rows) }
    private var canSend: Bool { isEnabled && !busy && (!draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.files.isEmpty) }

    var body: some View {
        HSplitView {
            if showChats { conversationList }
            VStack(spacing: 0) {
                header
                Divider()
                transcript
                if !error.isEmpty || !archive.error.isEmpty {
                    HStack(alignment: .top) {
                        Text(invoiceText(error.isEmpty ? archive.error : error)).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button("关闭") { error = ""; archive.error = "" }.buttonStyle(.plain)
                    }.padding(10)
                }
                composer
            }.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if chatID.isEmpty { chatID = archive.chats.first?.id ?? "" } }
        .onChange(of: askRequest) { _,_ in
            if busyHere { newChat() }
            draft.scope = SecretaryScope()
        }
        .sheet(item: $sheet) { which in sheetView(which) }
        .sheet(item: $previewItem) { item in
            if let file = item.fileDraft {
                SecretaryFilePreview(draft: file) { value in
                    do { try generate(value, message: item.id); previewItem = nil }
                    catch { self.error = error.localizedDescription; previewItem = nil }
                }
            }
        }
        .sheet(item: $memoryItem) { item in
            SecretaryMemoryPreview(text: item.memory ?? "") { value in
                do { try remember(value, message: item.id); memoryItem = nil }
                catch { self.error = error.localizedDescription; memoryItem = nil }
            }
        }
        .alert("删除这段对话？", isPresented: presence($deleteID), presenting: deleteID) { id in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                guard id != generating else { return }
                archive.chats.removeAll { $0.id == id }
                unsent[id] = nil
                notices[id] = nil
                if chatID == id { chatID = ""; draft = ChatDraft(); error = ""; select(archive.chats.first?.id ?? "") }
                archive.save()
                InvoiceLog.record("chat.deleted")
            }
        } message: { _ in Text("保留发票和已生成的工作区文件。") }
        .alert("重命名对话", isPresented: presence($renameID), presenting: renameID) { id in
            TextField("对话名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                if let i = archive.chats.firstIndex(where: { $0.id == id }) {
                    archive.chats[i].title = String(newName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                    archive.save()
                }
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .alert("忽略这条回复的待确认操作？", isPresented: presence($declineItem), presenting: declineItem) { item in
            Button("取消", role: .cancel) {}
            Button("忽略") { update(item.id) { $0.declineActions() } }
        } message: { item in Text(String(format: invoiceText("不会执行：%@。对话内容仍会保留。"), item.pendingActions.joined(separator: " · "))) }
    }
    private func presence<Value>(_ binding: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { binding.wrappedValue != nil }, set: { if !$0 { binding.wrappedValue = nil } })
    }
    @ViewBuilder private func sheetView(_ which: ChatSheet) -> some View {
        switch which {
        case .scope:
            InvoiceScopePicker(book: store.book, work: workRows, draft: draft.scope) { draft.scope = $0 }
        case .invoices:
            IndividualInvoicePicker(rows: available, selected: draft.scope.selected ?? []) { draft.scope.selected = $0 }
        case .workspace:
            if draft.modes.workspace == .forbid { SecretaryWorkspaceView(rows: rows) }
            else { SecretaryWorkspaceView(rows: rows) { urls in addFiles(urls, workspace: true) } }
        case .searchWorkspace:
            SecretaryWorkspaceSearch(question: draft.question) { urls in addFiles(urls, workspace: true) }
        case .memory: SecretaryNotesView()
        case .classification: classificationSheet
        }
    }

    private var conversationList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对话").font(.headline)
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") {
                    archive.reload()
                    if current == nil { select(archive.chats.first?.id ?? "") }
                }.help("刷新对话").disabled(busy)
                Button("新建对话", systemImage: "plus") { newChat() }.help("新建对话")
            }.labelStyle(.iconOnly).padding(.horizontal, 12).frame(height: 48)
            Divider()
            if !archive.chats.isEmpty {
                TextField("搜索对话", text: $search).textFieldStyle(.roundedBorder).padding(8)
            }
            List {
                ForEach(archive.chats.filter { chat in search.isEmpty || chat.displayTitle.localizedCaseInsensitiveContains(search) || chat.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(search) }) }) { chat in
                    Button { select(chat.id) } label: {
                        HStack(spacing: 6) {
                            if generating == chat.id { ProgressView().controlSize(.small).help("正在生成") }
                            else if notices[chat.id] != nil { Image(systemName: "exclamationmark.circle").help("有新提示") }
                            else if unsent[chat.id]?.isEmpty == false { Image(systemName: "pencil").help("有草稿") }
                            Text(chat.displayTitle).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                            .padding(.vertical, 6).contentShape(Rectangle())
                            .foregroundStyle(chat.id == chatID ? Color.white : Color.primary)
                    }.buttonStyle(.plain)
                        .listRowBackground(chat.id == chatID ? Color.accentColor : Color.clear)
                        .contextMenu {
                            Button("复制对话为 Markdown") { copy(chat) }
                            Button("重命名") { newName = chat.title; renameID = chat.id }
                            Button("删除对话", role: .destructive) { deleteID = chat.id }.disabled(generating == chat.id)
                        }
                }
            }.listStyle(.sidebar)
        }.frame(minWidth: 160, idealWidth: 197, maxWidth: 270)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Button("对话列表", systemImage: "sidebar.left") { showChats.toggle() }.labelStyle(.iconOnly).help("显示或隐藏对话列表")
                Text(current?.displayTitle ?? invoiceText("新对话")).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                ViewThatFits(in: .horizontal) {
                    tools
                    tools.labelStyle(.iconOnly)
                }
            }
            HStack {
                Button { sheet = .scope } label: {
                    Label(scopeSummary, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("选择发票范围")
                if draft.scope != SecretaryScope() {
                    Button("跟随工作台") { draft.scope = SecretaryScope() }.controlSize(.small)
                }
                Spacer()
                if rows.contains(where: { $0.amount == nil }) { Text("含待补金额").foregroundStyle(.orange) }
            }.font(.callout).foregroundStyle(.secondary).disabled(busyHere)
        }.padding(.horizontal, 15).padding(.vertical, 11)
    }
    private var tools: some View {
        HStack(spacing: 6) {
            Button("导入发票", systemImage: "square.and.arrow.down", action: onImport).help("导入发票")
            Button("报销规则", systemImage: "list.bullet.clipboard", action: onRules).help("报销规则")
            Button("工作区", systemImage: "folder") { sheet = .workspace }.help("工作区").disabled(busyHere)
            Menu("生成文件", systemImage: "doc.badge.plus") {
                Button("支付证明单 PDF") { export(true) }
                Button("发票粘贴排版 PDF") { export(false) }
                Divider()
                Button("发票明细 Excel") { exportTable() }
                Button("自定义文件…") { draft.modes.generation = .require }
            }.fixedSize().help("生成文件").disabled(busyHere)
            Button("新对话", systemImage: "square.and.pencil") { newChat() }.help("新对话")
        }.controlSize(.regular)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    let page = messages.suffix(visibleCount)
                    if messages.count > visibleCount {
                        Button(invoiceText("加载更早的消息") + " · \(messages.count - visibleCount)") {
                            let anchor = page.first?.id
                            visibleCount += 60
                            if let anchor { DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .top) } }
                        }.buttonStyle(.link).frame(maxWidth: .infinity)
                    }
                    if messages.isEmpty && !busyHere { welcome }
                    ForEach(page) { item in message(item) }
                    if busyHere {
                        Text(verbatim: pendingQuestion).textSelection(.enabled)
                        if !pendingFiles.isEmpty { Text(pendingFiles.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary) }
                        if !partialAnswer.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                Label(helperName, systemImage: "sparkles").font(.headline).foregroundStyle(Color.accentColor)
                                Text(verbatim: partialAnswer).font(.system(size: size)).lineSpacing(5).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(14).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                        }
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text(invoiceText(stage)).foregroundStyle(.secondary) }.padding(.vertical, 8)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(18).frame(maxWidth: 960, alignment: .leading).frame(maxWidth: .infinity)
            }
            .onChange(of: messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: busyHere) { _, _ in if busyHere { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: partialAnswer) { _, _ in if busyHere { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: chatID, initial: true) { _, _ in if !messages.isEmpty || busyHere { proxy.scrollTo("bottom", anchor: .bottom) } }
            let pending = messages.filter { !$0.pendingActions.isEmpty }
            if !pending.isEmpty {
                HStack {
                    Menu(invoiceText("查看待确认操作") + " · \(pending.reduce(0) { $0 + $1.pendingActions.count })", systemImage: "tray") {
                        ForEach(pending.reversed()) { item in
                            Button(item.pendingActions.joined(separator: "、") + " · " + String(item.text.prefix(24))) {
                                if let index = messages.firstIndex(where: { $0.id == item.id }) {
                                    visibleCount = max(visibleCount, messages.count - index)
                                    DispatchQueue.main.async { proxy.scrollTo(item.id, anchor: .center) }
                                }
                            }
                        }
                    }.fixedSize()
                    Spacer()
                }.padding(.horizontal, 15).padding(.bottom, 6)
            }
            }
        }
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(helperName, systemImage: "sparkles").font(.title2.bold()).foregroundStyle(Color.accentColor)
            Text("今天想先处理哪些发票？").font(.title.bold())
            Text("在下方点「+」可以选票、添加附件，或指定我联网查资料。").foregroundStyle(.secondary)
            ForEach(["按报销规则分类，列出需要我确认的票据", "核对金额，检查重复票和缺失的原件", "按费用类别汇总，生成一份 Excel 明细表"], id: \.self) { prompt in
                Button { draft.question = invoiceText(prompt) } label: {
                    HStack { Text(invoiceText(prompt)); Spacer(); Image(systemName: "arrow.up.left") }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            }
        }.padding(.vertical, 14)
    }

    private func message(_ item: InvoiceChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(item.role == "user" ? speakerName : helperName, systemImage: item.role == "user" ? "person.circle" : "sparkles").font(.headline).foregroundStyle(item.role == "user" ? Color.secondary : Color.accentColor)
                Spacer()
                Button("复制消息", systemImage: "doc.on.doc") { pasteboard(item.text) }.buttonStyle(.plain).labelStyle(.iconOnly).help("复制消息")
            }
            if let scope = item.context { Text(scope).font(.callout).foregroundStyle(.secondary) }
            if let names = item.files, !names.isEmpty {
                Label(names.joined(separator: "、"), systemImage: "paperclip").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if item.role == "assistant" {
                SecretaryMarkdown(text: item.text, size: size).equatable()
            } else {
                Text(verbatim: item.text).font(.system(size: size)).lineSpacing(5).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let links = item.sources, !links.isEmpty {
                DisclosureGroup(invoiceText("联网来源") + " · \(links.count)") {
                    ForEach(links) { link in
                        if link.url.scheme == "https" {
                            Link(destination: link.url) { Label(link.title, systemImage: "link").lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }.help(link.url.absoluteString)
                        }
                    }
                }.font(.callout)
            }
            actions(item)
            if !item.pendingActions.isEmpty {
                Button("忽略这条回复的待确认操作") { declineItem = item }
                    .buttonStyle(.link).font(.callout).disabled(busy)
            }
        }.padding(14).background(item.role == "user" ? Color.accentColor.opacity(0.07) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }
    @ViewBuilder private func actions(_ item: InvoiceChatMessage) -> some View {
        if let op = item.operation {
            SecretaryOperationCard(operation: op, message: item, store: store) { receipt in
                update(item.id) { $0.operation = nil; $0.text += "\n\n" + receipt }
            }.disabled(busy)
        }
        if let path = item.output {
            if item.workspaceRoot == SecretaryFiles.root.path, let url = SecretaryFiles.resolve(path) {
                SecretaryFileCard(url: url)
            } else { Text(invoiceText("文件已移动或工作区已切换") + " · " + path).font(.callout).foregroundStyle(.secondary) }
        }
        if let file = item.fileDraft {
            Button(invoiceText("预览并生成") + " " + file.name, systemImage: "doc.badge.gearshape") { previewItem = item }.disabled(busy)
        }
        if item.memory != nil { Button("查看记忆建议", systemImage: "book") { memoryItem = item }.disabled(busy) }
        if let action = item.action, ["proof", "layout"].contains(action) {
            Button(invoiceText(action == "proof" ? "生成支付证明单 PDF" : "生成发票粘贴排版 PDF"), systemImage: "doc.badge.gearshape") {
                export(action == "proof", from: item)
            }.disabled(busy)
        }
        if item.action == "check" {
            Button("打开逐笔核对", systemImage: "checklist") {
                do { onCheck(Set(try ChatInvoiceSnapshot.rows(for: item, in: store.book).map(\.id))) }
                catch { self.error = error.localizedDescription }
            }.disabled(busy)
        }
        if let values = item.proposals, !values.isEmpty {
            Button(invoiceText("查看分类建议") + " · \(values.count)", systemImage: "checklist") { prepareProposal(item) }.disabled(busy)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if busy, !busyHere, let id = generating {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("另一段对话正在生成，当前可编辑草稿。").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("查看回复") { select(id) }
                    Button("停止生成") { stop() }
                }.controlSize(.small)
            }
            if !draft.modes.labels.isEmpty || draft.scope != SecretaryScope() {
                HStack {
                    Text((draft.modeLabels + (draft.scope == SecretaryScope() ? [] : [scopeName])).joined(separator: " · "))
                        .font(.callout).lineLimit(2).foregroundStyle(Color.accentColor)
                    Spacer()
                    Button("清除指定") { draft.modes = SecretaryModes(); draft.scope = SecretaryScope() }.controlSize(.small)
                }.disabled(busyHere)
            }
            if !draft.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.files, id: \.self) { file in
                            Button((draft.references.contains(file) ? invoiceText("工作区") + " · " : "") + file.lastPathComponent, systemImage: "xmark.circle") {
                                draft.files.removeAll { $0 == file }; draft.references.remove(file)
                            }.help(invoiceText("移除附件") + " · " + file.lastPathComponent)
                        }
                    }
                }.controlSize(.small).disabled(busyHere)
            }
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    if draft.question.isEmpty {
                        Text(String(format: invoiceText("问%@，或将文件拖到这里"), helperName)).foregroundStyle(.tertiary).padding(.leading, 10).padding(.top, 5).allowsHitTesting(false)
                    }
                    ChatComposer(text: $draft.question, enabled: !busyHere, enterToSend: enter, size: size, send: send)
                        .id(chatID)
                        .frame(height: max(55, size * 3.5)).accessibilityLabel("输入发票相关问题")
                }
                HStack(spacing: 8) {
                    options
                    Button("上传附件", systemImage: "paperclip") { addFiles(SecretaryFiles.pickAttachments()) }
                        .labelStyle(.iconOnly).help("上传附件").disabled(busyHere)
                    Text(invoiceText(enter ? "Enter 发送 · ⇧↩ 换行" : "⌘↩ 发送")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if busyHere { Button("停止", systemImage: "stop.fill") { stop() } }
                    else {
                        Button("发送", systemImage: "arrow.up") { send() }.buttonStyle(.borderedProminent).disabled(!canSend)
                    }
                }.padding(.horizontal, 5).padding(.bottom, 3)
            }.padding(7).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(dropTarget ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: dropTarget ? 2 : 1))
                .dropDestination(for: URL.self) { urls, _ in
                    guard !busyHere, !urls.isEmpty else { return false }; addFiles(urls); return true
                } isTargeted: { dropTarget = $0 }
        }.padding(.horizontal, 15).padding(.vertical, 11).background(.bar)
    }
    private var options: some View {
        Menu {
            Button("选择发票范围", systemImage: "folder") { sheet = .scope }
            Button("选择发票", systemImage: "checklist") { sheet = .invoices }
            Button("上传附件", systemImage: "paperclip") { addFiles(SecretaryFiles.pickAttachments()) }
            Button("选择工作区文件…", systemImage: "folder.badge.plus") { sheet = .workspace }
                .disabled(draft.modes.workspace == .forbid)
            Button("按问题查找工作区文件…", systemImage: "doc.text.magnifyingglass") { sheet = .searchWorkspace }
                .disabled(draft.modes.workspace == .forbid)
            Divider()
            modeMenu("联网搜索", "globe", $draft.modes.web)
            modeMenu("引用工作区", "folder", $draft.modes.workspace)
            modeMenu("生成文件", "doc.badge.plus", $draft.modes.generation)
            modeMenu("更新记忆", "book", $draft.modes.memory)
            Divider()
            Button("记忆与指令…", systemImage: "book.closed") { sheet = .memory }
        } label: { Image(systemName: "plus").font(.system(size: 16, weight: .medium)).frame(width: 22, height: 20) }
            .fixedSize().accessibilityIdentifier("agent-options-menu").accessibilityLabel("对话选项").help("对话选项").disabled(busyHere)
    }
    private func modeMenu(_ label: String, _ icon: String, _ mode: Binding<SecretaryMode>) -> some View {
        Menu {
            ForEach(SecretaryMode.allCases) { option in
                Button {
                    mode.wrappedValue = option
                    if label == "引用工作区" {
                        if option == .forbid {
                            draft.files.removeAll { draft.references.contains($0) }
                            draft.references = []
                        }
                    }
                } label: {
                    if mode.wrappedValue == option { Label(invoiceText(option.title), systemImage: "checkmark") }
                    else { Text(invoiceText(option.title)) }
                }
            }
        } label: { Label(invoiceText(label) + (mode.wrappedValue == .auto ? "" : " · " + invoiceText(mode.wrappedValue.title)), systemImage: icon) }
    }
    private func addFiles(_ urls: [URL], workspace: Bool = false) {
        for url in urls {
            guard url.isFileURL, SecretaryFiles.inputFormats.contains(url.pathExtension.lowercased()) else {
                error = "暂不支持此附件：" + url.lastPathComponent; continue
            }
            let isReference = workspace || SecretaryFiles.relativePath(url) != nil
            if draft.modes.workspace == .forbid && isReference { error = "已禁止引用工作区，请先修改「+」中的指定。"; continue }
            if !draft.files.contains(url) {
                guard draft.files.count < 10 else { error = "每次最多添加 10 个文件。"; return }
                draft.files.append(url)
            }
            if isReference { draft.references.insert(url) }
        }
    }

    private var classificationSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("确认分类建议").font(.title2.bold())
            Text(String(format: invoiceText("将更新勾选的 %ld 张发票。标准分类目录中的发票随类别移动，自建批次保留原位置。"), approved.count)).foregroundStyle(.secondary)
            List(proposalRows) { row in
                Toggle(isOn: Binding(get: { approved.contains(row.id) }, set: { if $0 { approved.insert(row.id) } else { approved.remove(row.id) } })) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(row.date)  \(row.vendor.isEmpty ? row.fileName : row.vendor)    \(row.amount == nil ? invoiceText("待补金额") : "¥ " + money([row]))").lineLimit(2)
                        Text("\(row.category)  →  \(proposed[row.id] ?? row.category)").font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            HStack {
                Button("取消") { sheet = nil }
                Spacer()
                Button("应用分类") { apply() }.buttonStyle(.borderedProminent).disabled(approved.isEmpty)
            }
        }.padding(22).frame(width: 660, height: 480)
    }
    private func newChat() {
        if chatID.isEmpty && !draft.isEmpty { ensureChat() }
        let chat = InvoiceConversation()
        archive.chats.insert(chat, at: 0)
        select(chat.id)
        let empty = Set(archive.chats.filter { $0.id != chat.id && $0.isDiscardable(draft: unsent[$0.id], generating: generating) }.map(\.id))
        archive.chats.removeAll { empty.contains($0.id) }
        for id in empty { unsent[id] = nil; notices[id] = nil }
        search = ""; archive.save()
    }
    private func select(_ id: String) {
        guard id != chatID else { return }
        if !chatID.isEmpty {
            unsent[chatID] = draft.isEmpty ? nil : draft
            if !error.isEmpty { notices[chatID] = error }
        }
        chatID = id
        draft = unsent.removeValue(forKey: id) ?? ChatDraft()
        visibleCount = 60
        error = notices.removeValue(forKey: id) ?? ""
    }
    private func ensureChat() {
        if current == nil {
            let chat = InvoiceConversation()
            archive.chats.insert(chat, at: 0); chatID = chat.id
        }
    }
    private func append(_ item: InvoiceChatMessage) {
        ensureChat()
        append([item], to: chatID)
    }
    private func append(_ items: [InvoiceChatMessage], to target: String) {
        guard let index = archive.chats.firstIndex(where: { $0.id == target }), let first = items.first else { return }
        if archive.chats[index].messages.isEmpty && archive.chats[index].title == "新对话" {
            archive.chats[index].title = String(first.text.prefix(26))
        }
        archive.chats[index].messages.append(contentsOf: items)
        archive.save()
    }
    private func update(_ id: String, _ change: (inout InvoiceChatMessage) -> Void) {
        guard let i = archive.chats.firstIndex(where: { $0.messages.contains { $0.id == id } }),
              let j = archive.chats[i].messages.firstIndex(where: { $0.id == id }) else { return }
        change(&archive.chats[i].messages[j]); archive.save()
    }
    private func send() {
        guard canSend else { return }
        let text = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = text.isEmpty ? invoiceText("请阅读所附文件，概括内容并标出与发票有关的信息。") : text
        let context = rows, original = draft, prefs = SecretaryPreferences(), settings = savedAI()
        let summary = scopeSummary
        let workspace = SecretaryFiles.workspace
        let mode = SecretaryWorkspacePolicy.effective(original.modes.workspace, question: input)
        if input.count > 12_000 { error = "这条消息太长，请分成几次发送。"; return }
        if context.count > 200 { error = "本次最多引用 200 张发票，请用「+」选择发票范围。"; return }
        if original.references.contains(where: { workspace.relativePath($0) == nil }) {
            error = "工作区文件已移动或保存位置有变化，请重新选择。"; return
        }
        if mode == .forbid && original.files.contains(where: { workspace.relativePath($0) != nil }) {
            error = "本次禁止引用工作区，请移除工作区文件。"; return
        }
        if mode == .forbid && original.modes.workspace == .require {
            error = "消息与「必须引用工作区」冲突，请先调整指定。"; return
        }
        let includeRules = original.includesRules(prefs)
        let rules = includeRules ? store.book.rules : ""
        let managementBook = includeRules ? store.book : Ledger()
        let history = current?.history(limit: prefs.historyTurns, allowWorkspace: mode != .forbid) ?? []
        let earlier = prefs.compressHistory ? (current?.earlierSummary(limit: prefs.historyTurns, allowWorkspace: mode != .forbid) ?? "") : ""
        ensureChat()
        let origin = chatID, request = UUID()
        requestID = request; generating = origin; busy = true; pendingDraft = original
        error = ""; pendingQuestion = input; pendingFiles = original.filenames; partialAnswer = ""
        draft.question = ""
        InvoiceLog.record("chat.started", detail: String(context.count))
        task = Task { @MainActor in
            defer { if requestID == request { clearRequest() } }
            do {
                try Task.checkCancellation()
                var params = original
                params.modes.workspace = mode
                params.references.formUnion(params.files.filter { workspace.relativePath($0) != nil })
                var warnings = [String]()
                if SecretaryWorkspacePolicy.shouldSearch(question: input, mode: mode, enabled: prefs.autoWorkspace,
                        hasReferences: !params.references.isEmpty, hasAttachments: !params.files.isEmpty) {
                    stage = "正在查找相关工作区文件…"
                    do {
                        let found = try await SecretaryWorkspacePolicy.references(in: workspace, question: input, slots: 10 - params.files.count)
                        try Task.checkCancellation()
                        params.files += found
                        params.references.formUnion(found)
                        if found.isEmpty && input.contains("工作区") { warnings.append("未找到可自动引用的工作区文件。") }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        if mode == .require { throw error }
                        warnings.append("本次未能自动查找工作区文件。")
                    }
                }
                try Task.checkCancellation()
                if mode == .require && params.references.isEmpty {
                    if chatID == origin { sheet = text.isEmpty ? .workspace : .searchWorkspace }
                    throw aiError("没有找到明确匹配的工作区资料，请手动选取要引用的文件。")
                }
                guard SecretaryFiles.root == workspace.root else { throw aiError("工作区已切换，请重新发送。") }
                let names = params.filenames
                pendingFiles = names
                stage = "正在读取附件和工作区文件…"
                let documents = try await SecretaryFiles.context(for: params.files)
                try Task.checkCancellation()
                let unreadable = SecretaryFiles.attachmentWarnings(documents)
                if !unreadable.isEmpty { warnings.append(unreadable) }
                if mode == .require {
                    let files = try JSONSerialization.jsonObject(with: Data(documents.utf8)) as? [[String: String]] ?? []
                    let paths = Set(params.references.compactMap { workspace.relativePath($0) })
                    guard files.contains(where: { $0["text"] != nil && paths.contains($0["file"] ?? "") }) else {
                        throw aiError("未能读取所选工作区文件，请检查后重新发送。")
                    }
                }
                stage = "正在检索公开资料…"
                let web = try await SecretaryWeb.reference(question: input, mode: params.modes.web.rawValue, autoEnabled: prefs.autoWeb)
                try Task.checkCancellation()
                guard SecretaryFiles.root == workspace.root else { throw aiError("工作区已切换，请重新发送。") }
                stage = "正在整理回答…"
                var turn = SecretaryTurn(modes: params.modes, attachmentText: documents, webText: web.context, preferences: prefs)
                turn.operationContext = SecretaryOperations.context(question: input, modes: params.modes, book: managementBook)
                var reply = try await invoiceChat(question: input, rows: context, rules: rules, history: history, turn: turn,
                        summary: earlier, settings: settings) { value in
                    guard requestID == request && generating == origin else { return }
                    partialAnswer = value
                    stage = "正在生成…"
                }
                try Task.checkCancellation()
                guard requestID == request else { return }
                if !web.warning.isEmpty { warnings.append(web.warning) }
                if let op = reply.operation {
                    do {
                        guard SecretaryFiles.root == workspace.root else { throw aiError("工作区已切换。") }
                        guard !op.kind.hasSuffix("Rule") || includeRules else { throw aiError("本次未引用报销规则，不能修改归档规则。") }
                        reply.operation = try SecretaryOperations.bind(op, question: input, book: store.book, modes: params.modes)
                    } catch {
                        reply.operation = nil
                        warnings.append("管理操作未执行：" + error.localizedDescription)
                    }
                }
                let labels = [summary] + params.modeLabels + (earlier.isEmpty ? [] : [invoiceText("含早期对话节选")])
                let fileOperation = reply.operation.map { SecretaryOperations.isWorkspaceOperation($0.kind) } ?? false
                let usedWorkspace = !params.references.isEmpty || fileOperation || turn.operationContext.contains("工作区项目")
                let userMessage = InvoiceChatMessage(role:"user", text:input, files:names,
                    context:labels.joined(separator: " · "), usedWorkspace:usedWorkspace)
                let response = InvoiceChatMessage(role:"assistant", text:([reply.message] + warnings).joined(separator: "\n\n"),
                    action:reply.action, invoiceIDs:context.map(\.id), proposals:reply.categories,
                    snapshots:context.map(ChatInvoiceSnapshot.init), sources:web.sources, fileDraft:reply.file, memory:reply.memory,
                    operation:reply.operation, usedWorkspace:usedWorkspace)
                append([userMessage, response], to: origin)
                var next = ChatDraft()
                next.scope = original.scope
                setDraft(next, for: origin)
                SecretaryNotifications.finished(invoiceText("小秘书已回复"))
                InvoiceLog.record("chat.completed")
                // Never edit another conversation's sheet, or auto-apply to a
                // workspace switched while this question was being answered.
                guard chatID == origin, sheet == nil, SecretaryFiles.root == workspace.root else { return }
                do {
                    if let operation = reply.operation, !prefs.requiresApproval(for: operation.kind),
                       !SecretaryPreferences().requiresApproval(for: operation.kind) {
                        let receipt = try await SecretaryOperations.execute(operation, message: response, store: store)
                        update(response.id) { $0.operation = nil; $0.text += "\n\n" + receipt }
                    }
                    if !prefs.approveFile {
                        if let file = reply.file { try generate(file, message: response.id) }
                        if reply.action == "proof" || reply.action == "layout" { export(reply.action == "proof", from: response) }
                    }
                    if !prefs.approveMemory, let value = reply.memory { try remember(value, message: response.id) }
                    if !prefs.approveClassification && !reply.categories.isEmpty { prepareProposal(response, automatic: true) }
                } catch { self.error = error.localizedDescription }
            } catch {
                if requestID == request {
                    setDraft(original, for: origin, notice: error is CancellationError ? "已停止。" : error.localizedDescription)
                    InvoiceLog.record(error is CancellationError ? "chat.cancelled" : "chat.failed", detail: String((error as NSError).code))
                }
            }
        }
    }
    private func setDraft(_ value: ChatDraft, for id: String, notice: String = "") {
        if chatID == id { draft = value; error = notice }
        else { unsent[id] = value.isEmpty ? nil : value; notices[id] = notice.isEmpty ? nil : notice }
    }
    private func clearRequest() {
        task = nil; busy = false; generating = nil; pendingDraft = nil
        pendingQuestion = ""; partialAnswer = ""; pendingFiles = []; stage = ""
    }
    private func stop() {
        guard let id = generating, let pendingDraft else { return }
        requestID = UUID(); task?.cancel()
        setDraft(pendingDraft, for: id, notice: "已停止，草稿已恢复。")
        clearRequest()
        InvoiceLog.record("chat.stopped")
    }
    private func prepareProposal(_ item: InvoiceChatMessage, automatic: Bool = false) {
        proposed = item.proposals ?? [:]
        proposalMessage = item.id
        proposalRows = (item.snapshots ?? []).compactMap { snapshot in
            guard proposed[snapshot.id] != nil else { return nil }
            return store.book.rows.first { snapshot.matches($0) }
        }
        guard !proposalRows.isEmpty else { error = "这些发票已修改或删除，请重新获取分类建议。"; return }
        if proposalRows.count < proposed.count { error = "已跳过 \(proposed.count - proposalRows.count) 张有变化的发票。" }
        approved = Set(proposalRows.map(\.id))
        if automatic { apply() } else { sheet = .classification }
    }
    private func apply() {
        guard !store.blocked else { error = "账本无法写入。"; sheet = nil; return }
        var completed = Set<String>()
        for row in proposalRows where approved.contains(row.id) {
            guard let category = proposed[row.id],
                  let index = store.book.rows.firstIndex(where: { $0.id == row.id }),
                  ChatInvoiceSnapshot(row).matches(store.book.rows[index]) else { continue }
            let folder = store.categoryFolder(category, current: row.folderId)
            store.book.rows[index].category = category
            store.book.rows[index].folderId = folder
            store.book.rows[index].status = "AI 已整理，待复核"
            store.book.checked.remove(row.id); completed.insert(row.id)
        }
        store.save(); sheet = nil
        update(proposalMessage) { $0.proposals = [:] }
        append(InvoiceChatMessage(role: "assistant", text: "已应用 \(completed.count) 张发票的分类建议。"))
    }
    private func remember(_ text: String, message: String) throws {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try SecretaryNotes.append(line)
        update(message) { $0.memory = nil; $0.text += "\n\n已更新长期记忆。" }
    }
    private func generate(_ file: SecretaryFileDraft, message: String) throws {
        let url = try SecretaryFiles.generate(file)
        try attachOutput(url, to: message)
    }
    private func attachOutput(_ url: URL, to id: String?) throws {
        guard let path = SecretaryFiles.relativePath(url) else { throw aiError("未能定位生成的工作区文件。") }
        if let id {
            update(id) { $0.output = path; $0.workspaceRoot = SecretaryFiles.root.path; $0.fileDraft = nil; $0.action = nil }
        } else {
            append(InvoiceChatMessage(role: "assistant", text: "已生成 " + url.lastPathComponent, output: path, workspaceRoot: SecretaryFiles.root.path, context: scopeSummary))
        }
    }
    private func export(_ proof: Bool, from item: InvoiceChatMessage? = nil) {
        do {
            let batch = try item.map { try ChatInvoiceSnapshot.rows(for: $0, in: store.book) } ?? rows
            let temp = try exportPDF(batch, proof: proof)
            defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
            let url = try SecretaryFiles.savePDF(temp)
            try attachOutput(url, to: item?.id)
        } catch { self.error = error.localizedDescription }
    }
    private func exportTable() {
        guard !rows.isEmpty else { error = "请先选择发票。"; return }
        do {
            let url = try SecretaryFiles.generate(try invoiceWorkbook(rows))
            try attachOutput(url, to: nil)
        } catch { self.error = error.localizedDescription }
    }
    private func pasteboard(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    private func copy(_ chat: InvoiceConversation) {
        let lines = chat.messages.map { item in
            let sources = (item.sources ?? []).map { "[\($0.title)](\($0.url.absoluteString))" }.joined(separator: "\n")
            return "## " + (item.role == "user" ? speakerName : helperName) + "\n\n" + item.text + "\n" + sources + (item.output ?? "")
        }
        pasteboard("# \(chat.displayTitle)\n\n" + lines.joined(separator: "\n\n"))
    }
}
