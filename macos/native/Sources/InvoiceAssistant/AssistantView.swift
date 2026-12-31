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
    var pendingActions: [String] {
        var titles = [String]()
        if fileDraft != nil { titles.append("生成文件") }
        if action == "proof" { titles.append("支付证明单") }
        if action == "layout" { titles.append("粘贴排版") }
        if memory != nil { titles.append("添加记忆") }
        if let proposals, !proposals.isEmpty { titles.append("分类 \(proposals.count) 张") }
        return titles
    }
    mutating func declineActions() {
        if action == "proof" || action == "layout" { action = nil }
        fileDraft = nil; memory = nil; proposals = nil
    }
}
struct InvoiceConversation: Codable, Identifiable {
    var id = UUID().uuidString
    var title = "新对话"
    var messages = [InvoiceChatMessage]()
    func history(limit: Int, allowWorkspace: Bool) -> [[String: String]] {
        // Stop at the first workspace turn: later replies may quote it, too.
        let safe = allowWorkspace ? messages[...] : messages.prefix { item in
            item.files?.contains(where: { $0.hasPrefix("工作区 · ") }) != true
        }
        return safe.suffix(max(0, limit)).map { ["role": $0.role, "content": $0.text] }
    }
}
private struct ChatDraft {
    var question = ""
    var scope = SecretaryScope()
    var modes = SecretaryModes()
    var files = [URL]()
    var references = Set<URL>()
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
    @AppStorage("ia.memory") private var memory = ""
    @AppStorage("ia.assistantName") private var assistantName = ""
    @AppStorage("ia.userName") private var userName = ""
    private var current: InvoiceConversation? { archive.chats.first { $0.id == chatID } }
    private var messages: [InvoiceChatMessage] { current?.messages ?? [] }
    private var rows: [Invoice] { draft.scope.resolve(book: store.book, work: workRows) }
    private var scopeName: String { draft.scope.label(book: store.book, workName: workName) }
    private var available: [Invoice] { draft.scope.available(book: store.book, work: workRows) }
    private var helperName: String { assistantName.isEmpty ? "小秘书" : assistantName }
    private var scopeSummary: String { "\(scopeName) · \(rows.count) 张 · ¥ \(money(rows))" }
    private var canSend: Bool { isEnabled && !busy && (!draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.files.isEmpty) }
    private var referencePicker: ChatSheet {
        draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .workspace : .searchWorkspace
    }

    var body: some View {
        HSplitView {
            if showChats { conversationList }
            VStack(spacing: 0) {
                header
                Divider()
                transcript
                if !error.isEmpty || !archive.error.isEmpty {
                    HStack(alignment: .top) {
                        Text(error.isEmpty ? archive.error : error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button("关闭") { error = ""; archive.error = "" }.buttonStyle(.plain)
                    }.padding(10)
                }
                composer
            }.frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if chatID.isEmpty { chatID = archive.chats.first?.id ?? "" } }
        .onChange(of: askRequest) { _,_ in draft.scope = SecretaryScope() }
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
                archive.chats.removeAll { $0.id == id }
                unsent[id] = nil
                if chatID == id { chatID = ""; draft = ChatDraft(); select(archive.chats.first?.id ?? "") }
                archive.save()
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
        } message: { item in Text("不会执行：\(item.pendingActions.joined(separator: "、"))。对话内容仍会保留。") }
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
                }.help("刷新对话")
                Button("新建对话", systemImage: "plus") { newChat() }.help("新建对话")
            }.labelStyle(.iconOnly).disabled(busy).padding(.horizontal, 12).frame(height: 48)
            Divider()
            if !archive.chats.isEmpty {
                TextField("搜索对话", text: $search).textFieldStyle(.roundedBorder).padding(8)
            }
            List {
                ForEach(archive.chats.filter { chat in search.isEmpty || chat.title.localizedCaseInsensitiveContains(search) || chat.messages.contains(where: { $0.text.localizedCaseInsensitiveContains(search) }) }) { chat in
                    Button { select(chat.id) } label: {
                        Text(chat.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6).contentShape(Rectangle())
                            .foregroundStyle(chat.id == chatID ? Color.white : Color.primary)
                    }.buttonStyle(.plain).disabled(busy)
                        .listRowBackground(chat.id == chatID ? Color.accentColor : Color.clear)
                        .contextMenu {
                            Button("复制对话为 Markdown") { copy(chat) }
                            Button("重命名") { newName = chat.title; renameID = chat.id }.disabled(busy)
                            Button("删除对话", role: .destructive) { deleteID = chat.id }.disabled(busy)
                        }
                }
            }.listStyle(.sidebar)
        }.frame(minWidth: 160, idealWidth: 197, maxWidth: 270)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Button("对话列表", systemImage: "sidebar.left") { showChats.toggle() }.labelStyle(.iconOnly).help("显示或隐藏对话列表")
                Text(current?.title ?? "新对话").font(.headline).lineLimit(1).truncationMode(.middle)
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
            }.font(.callout).foregroundStyle(.secondary).disabled(busy)
        }.padding(.horizontal, 15).padding(.vertical, 11)
    }
    private var tools: some View {
        HStack(spacing: 6) {
            Button("导入发票", systemImage: "square.and.arrow.down", action: onImport).help("导入发票")
            Button("报销规则", systemImage: "list.bullet.clipboard", action: onRules).help("报销规则")
            Button("工作区", systemImage: "folder") { sheet = .workspace }.help("工作区")
            Menu("生成文件", systemImage: "doc.badge.plus") {
                Button("支付证明单 PDF") { export(true) }
                Button("发票粘贴排版 PDF") { export(false) }
                Divider()
                Button("发票明细 Excel") { exportTable() }
                Button("自定义文件…") { draft.modes.generation = .require }
            }.fixedSize().help("生成文件")
            Button("新对话", systemImage: "square.and.pencil") { newChat() }.help("新对话")
        }.controlSize(.regular).disabled(busy)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if messages.isEmpty && !busy { welcome }
                    ForEach(messages) { item in message(item) }
                    if busy {
                        Text(pendingQuestion).textSelection(.enabled)
                        if !pendingFiles.isEmpty { Text(pendingFiles.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary) }
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text(stage).foregroundStyle(.secondary) }.padding(.vertical, 8)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(18).frame(maxWidth: 960, alignment: .leading).frame(maxWidth: .infinity)
            }
            .onChange(of: messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: busy) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: chatID, initial: true) { _, _ in if !messages.isEmpty { proxy.scrollTo("bottom", anchor: .bottom) } }
            let pending = messages.filter { !$0.pendingActions.isEmpty }
            if !pending.isEmpty {
                HStack {
                    Menu("查看待确认操作 · \(pending.reduce(0) { $0 + $1.pendingActions.count })", systemImage: "tray") {
                        ForEach(pending.reversed()) { item in
                            Button(item.pendingActions.joined(separator: "、") + " · " + String(item.text.prefix(24))) {
                                proxy.scrollTo(item.id, anchor: .center)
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
                Button { draft.question = prompt } label: {
                    HStack { Text(prompt); Spacer(); Image(systemName: "arrow.up.left") }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            }
        }.padding(.vertical, 14)
    }

    private func message(_ item: InvoiceChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(item.role == "user" ? (userName.isEmpty ? "你" : userName) : helperName, systemImage: item.role == "user" ? "person.circle" : "sparkles").font(.headline).foregroundStyle(item.role == "user" ? Color.secondary : Color.accentColor)
                Spacer()
                Button("复制消息", systemImage: "doc.on.doc") { pasteboard(item.text) }.buttonStyle(.plain).labelStyle(.iconOnly).help("复制消息")
            }
            if let scope = item.context { Text(scope).font(.callout).foregroundStyle(.secondary) }
            if let names = item.files, !names.isEmpty {
                Label(names.joined(separator: "、"), systemImage: "paperclip").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(renderedMessage(item)).font(.system(size: size)).lineSpacing(5).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.openURL, OpenURLAction { url in url.scheme == "https" ? .systemAction : .discarded })
            if let links = item.sources, !links.isEmpty {
                DisclosureGroup("联网来源 · \(links.count)") {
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
    private func renderedMessage(_ item: InvoiceChatMessage) -> AttributedString {
        guard item.role == "assistant",
              let markdown = try? AttributedString(markdown: item.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            return AttributedString(item.text)
        }
        return markdown
    }
    @ViewBuilder private func actions(_ item: InvoiceChatMessage) -> some View {
        if let path = item.output {
            if item.workspaceRoot == SecretaryFiles.root.path, let url = SecretaryFiles.resolve(path) {
                SecretaryFileCard(url: url)
            } else { Text("文件已移动或工作区已切换 · " + path).font(.callout).foregroundStyle(.secondary) }
        }
        if let file = item.fileDraft {
            Button("预览并生成 " + file.name, systemImage: "doc.badge.gearshape") { previewItem = item }.disabled(busy)
        }
        if item.memory != nil { Button("查看记忆建议", systemImage: "book") { memoryItem = item }.disabled(busy) }
        if let action = item.action, ["proof", "layout"].contains(action) {
            Button(action == "proof" ? "生成支付证明单 PDF" : "生成发票粘贴排版 PDF", systemImage: "doc.badge.gearshape") {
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
            Button("查看分类建议 · \(values.count) 张", systemImage: "checklist") { prepareProposal(item) }.disabled(busy)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !draft.modes.labels.isEmpty || draft.scope != SecretaryScope() {
                HStack {
                    Text((draft.modes.labels + (draft.scope == SecretaryScope() ? [] : [scopeName])).joined(separator: "、"))
                        .font(.callout).lineLimit(2).foregroundStyle(Color.accentColor)
                    Spacer()
                    Button("清除指定") { draft.modes = SecretaryModes(); draft.scope = SecretaryScope() }.controlSize(.small)
                }.disabled(busy)
            }
            if !draft.files.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(draft.files, id: \.self) { file in
                            Button((draft.references.contains(file) ? "工作区 · " : "") + file.lastPathComponent, systemImage: "xmark.circle") {
                                draft.files.removeAll { $0 == file }; draft.references.remove(file)
                            }.help("移除附件 · " + file.lastPathComponent)
                        }
                    }
                }.controlSize(.small).disabled(busy)
            }
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    if draft.question.isEmpty {
                        Text("问\(helperName)，或将文件拖到这里").foregroundStyle(.tertiary).padding(.leading, 10).padding(.top, 5).allowsHitTesting(false)
                    }
                    ChatComposer(text: $draft.question, enabled: !busy, enterToSend: enter, size: size, send: send)
                        .frame(height: max(55, size * 3.5)).accessibilityLabel("输入发票相关问题")
                }
                HStack(spacing: 8) {
                    options
                    Button("上传附件", systemImage: "paperclip") { addFiles(SecretaryFiles.pickAttachments()) }
                        .labelStyle(.iconOnly).help("上传附件").disabled(busy)
                    Text(enter ? "Enter 发送 · ⇧↩ 换行" : "⌘↩ 发送").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if busy { Button("停止", systemImage: "stop.fill") { stop() } }
                    else {
                        Button("发送", systemImage: "arrow.up") { send() }.buttonStyle(.borderedProminent).disabled(!canSend)
                    }
                }.padding(.horizontal, 5).padding(.bottom, 3)
            }.padding(7).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(dropTarget ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: dropTarget ? 2 : 1))
                .dropDestination(for: URL.self) { urls, _ in
                    guard !busy, !urls.isEmpty else { return false }; addFiles(urls); return true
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
            .fixedSize().accessibilityIdentifier("agent-options-menu").accessibilityLabel("对话选项").help("对话选项").disabled(busy)
    }
    private func modeMenu(_ label: String, _ icon: String, _ mode: Binding<SecretaryMode>) -> some View {
        Menu {
            ForEach(SecretaryMode.allCases) { option in
                Button {
                    mode.wrappedValue = option
                    if label == "引用工作区" {
                        if option == .require && draft.references.isEmpty { sheet = referencePicker }
                        if option == .forbid {
                            draft.files.removeAll { draft.references.contains($0) }
                            draft.references = []
                        }
                    }
                } label: {
                    if mode.wrappedValue == option { Label(option.title, systemImage: "checkmark") }
                    else { Text(option.title) }
                }
            }
        } label: { Label(label + (mode.wrappedValue == .auto ? "" : " · " + mode.wrappedValue.title), systemImage: icon) }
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
            Text("将更新勾选的 \(approved.count) 张发票。标准分类目录中的发票随类别移动，自建批次保留原位置。").foregroundStyle(.secondary)
            List(proposalRows) { row in
                Toggle(isOn: Binding(get: { approved.contains(row.id) }, set: { if $0 { approved.insert(row.id) } else { approved.remove(row.id) } })) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(row.date)  \(row.vendor.isEmpty ? row.fileName : row.vendor)    \(row.amount == nil ? "待补金额" : "¥ " + money([row]))").lineLimit(2)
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
        let chat = InvoiceConversation()
        archive.chats.insert(chat, at: 0)
        select(chat.id)
        search = ""; archive.save()
    }
    private func select(_ id: String) {
        guard id != chatID else { return }
        if !chatID.isEmpty { unsent[chatID] = draft }
        chatID = id
        draft = unsent.removeValue(forKey: id) ?? ChatDraft()
        error = ""
    }
    private func ensureChat() {
        if current == nil {
            let chat = InvoiceConversation()
            archive.chats.insert(chat, at: 0); chatID = chat.id
        }
    }
    private func append(_ item: InvoiceChatMessage) {
        ensureChat()
        guard let index = archive.chats.firstIndex(where: { $0.id == chatID }) else { return }
        if archive.chats[index].messages.isEmpty && archive.chats[index].title == "新对话" {
            archive.chats[index].title = String(item.text.prefix(26))
        }
        archive.chats[index].messages.append(item)
        archive.save()
    }
    private func update(_ id: String, _ change: (inout InvoiceChatMessage) -> Void) {
        guard let i = archive.chats.firstIndex(where: { $0.id == chatID }),
              let j = archive.chats[i].messages.firstIndex(where: { $0.id == id }) else { return }
        change(&archive.chats[i].messages[j]); archive.save()
    }
    private func send() {
        guard canSend else { return }
        let text = draft.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = text.isEmpty ? "请阅读所附文件，概括内容并标出与发票有关的信息。" : text
        let context = rows, params = draft, prefs = SecretaryPreferences()
        let summary = scopeSummary
        if context.count > 200 { error = "本次最多引用 200 张发票，请用「+」选择发票范围。"; return }
        if params.modes.workspace == .require && params.references.isEmpty {
            error = "已指定必须引用工作区，请选择要引用的文件。"; sheet = referencePicker; return
        }
        if params.references.contains(where: { SecretaryFiles.relativePath($0) == nil }) {
            error = "工作区文件已移动或保存位置有变化，请重新选择。"; return
        }
        if params.modes.workspace == .forbid && params.files.contains(where: { SecretaryFiles.relativePath($0) != nil }) {
            error = "本次禁止引用工作区，请移除工作区文件。"; return
        }
        let rules = params.scope.source == .none ? "" : store.book.rules
        let history = current?.history(limit: prefs.historyTurns, allowWorkspace: params.modes.workspace != .forbid) ?? []
        let names = params.files.map { (params.references.contains($0) ? "工作区 · " : "") + $0.lastPathComponent }
        error = ""; busy = true; pendingQuestion = input; pendingFiles = names
        draft.question = ""
        let request = UUID(); requestID = request
        task = Task { @MainActor in
            defer { if requestID == request { busy = false; task = nil; pendingQuestion = "" } }
            do {
                stage = "正在读取附件和工作区文件…"
                let documents = try await SecretaryFiles.context(for: params.files)
                try Task.checkCancellation()
                stage = "正在检索公开资料…"
                let web = try await SecretaryWeb.reference(question: input, mode: params.modes.web.rawValue, autoEnabled: prefs.autoWeb)
                try Task.checkCancellation()
                stage = "正在整理回答…"
                let turn = SecretaryTurn(modes: params.modes, attachmentText: documents, webText: web.context, preferences: prefs)
                let reply = try await invoiceChat(question: input, rows: context, rules: rules, history: history, turn: turn)
                try Task.checkCancellation()
                guard requestID == request else { return }
                let description = ([summary] + params.modes.labels).joined(separator: " · ")
                append(InvoiceChatMessage(role:"user", text:input, files:names, context:description))
                let response = InvoiceChatMessage(role:"assistant", text:reply.message + (web.warning.isEmpty ? "" : "\n\n" + web.warning),
                    action:reply.action, invoiceIDs:context.map(\.id), proposals:reply.categories,
                    snapshots:context.map(ChatInvoiceSnapshot.init), sources:web.sources, fileDraft:reply.file, memory:reply.memory)
                append(response)
                SecretaryNotifications.finished("小秘书已回复")
                draft.files = []; draft.references = []; draft.modes = SecretaryModes()
                do {
                    if !prefs.approveFile {
                        if let file = reply.file { try generate(file, message: response.id) }
                        if reply.action == "proof" || reply.action == "layout" { export(reply.action == "proof", from: response) }
                    }
                    if !prefs.approveMemory, let value = reply.memory { try remember(value, message: response.id) }
                    if !prefs.approveClassification && !reply.categories.isEmpty { prepareProposal(response, automatic: true) }
                } catch { self.error = error.localizedDescription }
            } catch {
                if requestID == request {
                    draft.question = params.question
                    self.error = error is CancellationError ? "已停止。" : error.localizedDescription
                }
            }
        }
    }
    private func stop() {
        requestID = UUID(); task?.cancel(); task = nil; busy = false
        draft.question = pendingQuestion; pendingQuestion = ""; error = "已停止。"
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
        let next = memory.isEmpty ? line : memory + "\n" + line
        guard !line.isEmpty, next.count <= 8000 else { throw aiError("记忆为空或已超过 8000 字，请在「记忆与指令」中整理。") }
        if !memory.components(separatedBy: "\n").contains(line) { memory = next }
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
            let url = try SecretaryFiles.generate(try invoiceSpreadsheet(rows))
            try attachOutput(url, to: nil)
        } catch { self.error = error.localizedDescription }
    }
    private func pasteboard(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
    private func copy(_ chat: InvoiceConversation) {
        let lines = chat.messages.map { item in
            let sources = (item.sources ?? []).map { "[\($0.title)](\($0.url.absoluteString))" }.joined(separator: "\n")
            return "## " + (item.role == "user" ? "你" : helperName) + "\n\n" + item.text + "\n" + sources + (item.output ?? "")
        }
        pasteboard("# \(chat.title)\n\n" + lines.joined(separator: "\n\n"))
    }
}
