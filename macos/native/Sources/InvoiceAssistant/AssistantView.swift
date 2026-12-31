import SwiftUI
import AppKit

private struct ChatInvoiceSnapshot: Codable {
    var id: String
    var amount: Double?
    var invoiceNo: String
    var category: String
}
private struct InvoiceChatMessage: Codable, Identifiable {
    var id = UUID().uuidString
    var role: String
    var text: String
    var action: String?
    var invoiceIDs: [String]?
    var proposals: [String: String]?
    var snapshots: [ChatInvoiceSnapshot]?
}
private struct InvoiceConversation: Codable, Identifiable {
    var id = UUID().uuidString
    var title = "新对话"
    var messages = [InvoiceChatMessage]()
}
@MainActor private final class InvoiceChats: ObservableObject {
    @Published var chats = [InvoiceConversation]()
    @Published var error = ""
    private var readable = true
    private let url = dataURL.appendingPathComponent("assistant-conversations.json")
    init() {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { chats = try JSONDecoder().decode([InvoiceConversation].self, from: Data(contentsOf: url)) }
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
    @ObservedObject var store: Store
    let rows: [Invoice]
    let scopeName: String
    var onImport: () -> Void = {}
    var onCheck: () -> Void = {}
    @StateObject private var archive = InvoiceChats()
    @LocalState private var chatID = ""
    @LocalState private var question = ""
    @LocalState private var error = ""
    @LocalState private var busy = false
    @LocalState private var requestID = UUID()
    @LocalState private var task: Task<Void, Never>?
    @LocalState private var showChats = true
    @LocalState private var deleteID: String?
    @LocalState private var proposed = [String: String]()
    @LocalState private var proposalRows = [Invoice]()
    @LocalState private var approved = Set<String>()
    @LocalState private var showProposal = false
    private var current: InvoiceConversation? { archive.chats.first { $0.id == chatID } }
    private var messages: [InvoiceChatMessage] { current?.messages ?? [] }

    var body: some View {
        HSplitView {
            if showChats { conversationList }
            VStack(spacing: 0) {
                header
                Divider()
                transcript
                if !proposed.isEmpty {
                    HStack {
                        Label("分类建议已准备好", systemImage: "checklist")
                        Spacer()
                        Button("查看并应用分类") { showProposal = true }.buttonStyle(.borderedProminent)
                    }.padding(12).background(Color.accentColor.opacity(0.08))
                }
                if !error.isEmpty || !archive.error.isEmpty {
                    HStack(alignment: .top) {
                        Text(error.isEmpty ? archive.error : error).foregroundStyle(.red).textSelection(.enabled)
                        Spacer()
                        Button("关闭") { error = ""; archive.error = "" }.buttonStyle(.plain)
                    }.padding(12)
                }
                composer
            }.frame(minWidth: 430, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if chatID.isEmpty { chatID = archive.chats.first?.id ?? "" } }
        .onDisappear { stop() }
        .sheet(isPresented: $showProposal) { classificationSheet }
        .alert("删除这段对话？", isPresented: Binding(get: { deleteID != nil }, set: { if !$0 { deleteID = nil } })) {
            Button("取消", role: .cancel) { deleteID = nil }
            Button("删除", role: .destructive) {
                let id = deleteID
                archive.chats.removeAll { $0.id == id }
                if chatID == id { chatID = archive.chats.first?.id ?? "" }
                archive.save(); deleteID = nil
            }
        }
    }

    private var conversationList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("对话").font(.headline)
                Spacer()
                Button { newChat() } label: { Image(systemName: "plus") }.help("新建对话").disabled(busy)
            }.padding(.horizontal, 12).frame(height: 48)
            Divider()
            List {
                ForEach(archive.chats) { chat in
                    Button {
                        chatID = chat.id; question = ""; proposed = [:]; error = ""
                    } label: {
                        Text(chat.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 7).contentShape(Rectangle())
                            .foregroundStyle(chat.id == chatID ? Color.white : Color.primary)
                    }.buttonStyle(.plain).disabled(busy)
                        .listRowBackground(chat.id == chatID ? Color.accentColor : Color.clear)
                        .contextMenu {
                            Button("复制对话") { copy(chat) }
                            Button("删除对话", role: .destructive) { deleteID = chat.id }.disabled(busy)
                        }
                }
            }.listStyle(.sidebar)
        }.frame(minWidth: 165, idealWidth: 190, maxWidth: 240)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Button { showChats.toggle() } label: { Image(systemName: "sidebar.left") }.help("显示或隐藏对话列表")
                Label("小秘书", systemImage: "sparkles").font(.title2.bold())
                Spacer()
                Button("导入发票", systemImage: "square.and.arrow.down", action: onImport).disabled(busy)
                Menu("生成文件") {
                    Button("支付证明单 PDF") { export(true) }
                    Button("发票粘贴排版 PDF") { export(false) }
                }.disabled(rows.isEmpty || busy)
                Button("新对话", systemImage: "plus") { newChat() }.disabled(busy)
            }
            HStack(spacing: 7) {
                Image(systemName: "folder")
                Text(scopeName).lineLimit(1)
                Text("· \(rows.count) 张 · ¥ \(money(rows))").monospacedDigit()
                Spacer()
            }.font(.callout).foregroundStyle(.secondary)
        }.padding(.horizontal, 18).padding(.vertical, 14)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if messages.isEmpty {
                        VStack(alignment: .leading, spacing: 17) {
                            Text("发票交给我，咱们一起把账理清楚。 ").font(.title2.bold())
                            Text("我可以根据当前范围的发票和报销规则回答问题、核对金额、提出分类建议。生成的表单可直接打开打印。").foregroundStyle(.secondary)
                            ForEach(["按报销规则整理这批发票，给我分类建议", "核对金额，找出重复票和缺少的信息", "统计各类费用，告诉我还有哪些需要确认"], id: \.self) { prompt in
                                Button { question = prompt } label: {
                                    HStack { Text(prompt); Spacer(); Image(systemName: "arrow.up.left") }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                            }
                        }.padding(.vertical, 28)
                    }
                    ForEach(messages) { item in message(item) }
                    if busy {
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("小秘书正在查看票据并整理回答…").foregroundStyle(.secondary) }.padding(.vertical, 8)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }.padding(22).frame(maxWidth: 1000, alignment: .leading).frame(maxWidth: .infinity)
            }.onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
        }
    }

    private func message(_ item: InvoiceChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(item.role == "user" ? "你" : "小秘书", systemImage: item.role == "user" ? "person.circle" : "sparkles").font(.headline).foregroundStyle(item.role == "user" ? Color.secondary : Color.accentColor)
            Text(LocalizedStringKey(item.text)).font(.system(size: 15)).lineSpacing(5).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action = item.action, ["proof", "layout"].contains(action) {
                Button(action == "proof" ? "生成支付证明单 PDF" : "生成发票粘贴排版 PDF", systemImage: "doc.badge.gearshape") {
                    let ids = Set(item.invoiceIDs ?? [])
                    let selectedRows = store.book.rows.filter { ids.contains($0.id) }
                    guard selectedRows.count == ids.count else { error = "部分票据已删除，请基于当前范围重新生成。"; return }
                    do { NSWorkspace.shared.open(try exportPDF(selectedRows, proof: action == "proof")) }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.bordered).disabled(busy)
            }
            if item.action == "check" { Button("打开逐笔核对", systemImage: "checklist", action: onCheck).buttonStyle(.bordered).disabled(busy) }
            if let values = item.proposals, !values.isEmpty {
                Button("查看分类建议", systemImage: "checklist") {
                    proposed = values
                    proposalRows = (item.snapshots ?? []).compactMap { snapshot in
                        guard var row = store.book.rows.first(where: { $0.id == snapshot.id }), values[row.id] != nil else { return nil }
                        row.amount = snapshot.amount; row.invoiceNo = snapshot.invoiceNo; row.category = snapshot.category
                        return row
                    }
                    approved = Set(proposalRows.map(\.id)); showProposal = true
                }.buttonStyle(.bordered).disabled(busy)
            }
        }.padding(16).background(item.role == "user" ? Color.accentColor.opacity(0.07) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("问小秘书，例如“帮我分好这批发票，再算各类金额”", text: $question, axis: .vertical)
                .lineLimit(3...7).font(.system(size: 15)).textFieldStyle(.plain).padding(13)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .disabled(busy)
            HStack {
                Text("发送时会将当前范围的票据资料和规则交给已选 AI。⌘↩ 发送").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if busy { Button("停止") { stop() } }
                Button("发送", systemImage: "arrow.up") { send() }.buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command).disabled(busy || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).background(.bar)
    }

    private var classificationSheet: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("确认分类建议").font(.title2.bold())
            Text("将更新勾选的 \(approved.count) 张发票的类别。标准分类目录中的发票会随类别移动，自建批次中的发票保留在原批次。").foregroundStyle(.secondary)
            List(proposalRows) { row in
                Toggle(isOn: Binding(get: { approved.contains(row.id) }, set: { if $0 { approved.insert(row.id) } else { approved.remove(row.id) } })) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(row.date)  \(row.vendor.isEmpty ? row.fileName : row.vendor)  ¥ \(money([row]))").lineLimit(2)
                        Text("\(row.category)  →  \(proposed[row.id] ?? row.category)").font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            HStack {
                Button("取消") { showProposal = false }
                Spacer()
                Button("应用分类") { apply() }.buttonStyle(.borderedProminent).disabled(approved.isEmpty)
            }
        }.padding(22).frame(width: 660, height: 480)
    }

    private func newChat() {
        let chat = InvoiceConversation()
        archive.chats.insert(chat, at: 0); chatID = chat.id
        question = ""; proposed = [:]; error = ""; archive.save()
    }
    private func append(_ text: String, role: String, to id: String, action: String? = nil, invoiceIDs: [String]? = nil, proposals: [String: String]? = nil, snapshots: [ChatInvoiceSnapshot]? = nil) {
        guard let index = archive.chats.firstIndex(where: { $0.id == id }) else { return }
        archive.chats[index].messages.append(InvoiceChatMessage(role: role, text: text, action: action, invoiceIDs: invoiceIDs, proposals: proposals, snapshots: snapshots))
        archive.save()
    }
    private func send() {
        let input = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !busy else { return }
        if chatID.isEmpty { newChat() }
        let id = chatID
        let history = messages.suffix(16).map { ["role": $0.role, "content": $0.text] }
        let context = rows, rules = store.book.rules
        if let index = archive.chats.firstIndex(where: { $0.id == id }), archive.chats[index].messages.isEmpty { archive.chats[index].title = String(input.prefix(24)) }
        append(input, role: "user", to: id)
        question = ""; error = ""; busy = true; proposed = [:]
        let request = UUID(); requestID = request
        task = Task { @MainActor in
            defer { if requestID == request { busy = false; task = nil } }
            do {
                let reply = try await invoiceChat(question: input, rows: context, rules: rules, history: history)
                try Task.checkCancellation()
                let ids = Set(context.map(\.id))
                proposed = reply.categories.filter { ids.contains($0.key) && categories.contains($0.value) }
                let snapshots = context.map { ChatInvoiceSnapshot(id: $0.id, amount: $0.amount, invoiceNo: $0.invoiceNo, category: $0.category) }
                append(reply.message, role: "assistant", to: id, action: reply.action, invoiceIDs: context.map(\.id), proposals: proposed, snapshots: snapshots)
                proposalRows = context.filter { proposed[$0.id] != nil }
                approved = Set(proposalRows.map(\.id))
            } catch is CancellationError { if requestID == request { error = "已停止。" } }
            catch { if requestID == request { self.error = error.localizedDescription } }
        }
    }
    private func stop() {
        requestID = UUID(); task?.cancel(); task = nil; busy = false
    }
    private func apply() {
        var count = 0
        for id in approved {
            guard let category = proposed[id], let original = proposalRows.first(where: { $0.id == id }), let index = store.book.rows.firstIndex(where: { $0.id == id }) else { continue }
            guard store.book.rows[index].amount == original.amount, store.book.rows[index].invoiceNo == original.invoiceNo, store.book.rows[index].category == original.category else { continue }
            let folder = store.categoryFolder(category, current: store.book.rows[index].folderId)
            store.book.rows[index].category = category
            store.book.rows[index].folderId = folder
            store.book.rows[index].status = "AI 已整理，待复核"
            store.book.checked.remove(id); count += 1
        }
        store.save(); showProposal = false; proposed = [:]
        append("已应用 \(count) 张发票的分类建议。", role: "assistant", to: chatID)
    }
    private func export(_ proof: Bool) {
        do { NSWorkspace.shared.open(try exportPDF(rows, proof: proof)) }
        catch { self.error = error.localizedDescription }
    }
    private func copy(_ chat: InvoiceConversation) {
        let text = chat.messages.map { "\($0.role == "user" ? "你" : "小秘书")\n\($0.text)" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
}
