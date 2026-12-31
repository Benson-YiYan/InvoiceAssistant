import Foundation
import XCTest
@testable import InvoiceAssistant

final class SecretaryInteractionTests: XCTestCase {
    private func preferences() throws -> SecretaryPreferences {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "InvoiceTests." + UUID().uuidString))
        return SecretaryPreferences(suite)
    }

    private func payload(_ prompt: String) throws -> [String: Any] {
        let json = try XCTUnwrap(prompt.split(separator: "\n").last)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func testLegacyProviderAndConversationDecodeWithoutNewFields() throws {
        let oldSettings = #"{"provider":"api","endpoint":"https://example.invalid/v1","model":"example","codexCommand":"codex","harnessCommand":"dsh"}"#
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(oldSettings.utf8))
        XCTAssertEqual(settings.provider, "api")
        XCTAssertEqual(settings.model, "example")
        XCTAssertNil(settings.codexModel)
        XCTAssertNil(settings.codexEffort)
        XCTAssertNil(settings.harnessModel)
        XCTAssertNil(settings.harnessEffort)

        let oldChats = """
        [{"id":"legacy","title":"上次报销","messages":[
          {"id":"q","role":"user","text":"生成支付证明单"},
          {"id":"a","role":"assistant","text":"核对后生成","action":"proof","invoiceIDs":["1"],
           "snapshots":[{"id":"1","amount":3.2,"category":"办公费","invoiceNo":"01234567"}]}
        ]}]
        """
        let chats = try JSONDecoder().decode([InvoiceConversation].self, from: Data(oldChats.utf8))
        let chat = try XCTUnwrap(chats.first)
        XCTAssertEqual(chat.title, "上次报销")
        XCTAssertEqual(chat.messages.map(\.id), ["q", "a"])
        let reply = try XCTUnwrap(chat.messages.last)
        XCTAssertNil(reply.fileDraft)
        XCTAssertNil(reply.memory)
        XCTAssertNil(reply.sources)
        let snapshot = try XCTUnwrap(reply.snapshots?.first)
        XCTAssertNil(snapshot.revision)
        var row = Invoice(id: "1", fileName: "sample.pdf", invoiceNo: "01234567", amount: 3.20, category: "办公费")
        XCTAssertTrue(snapshot.matches(row))
        row.amount = 3.21
        XCTAssertFalse(snapshot.matches(row))
    }

    func testMessageUsesOriginalRowsAndRejectsEditedOrDeletedInvoices() throws {
        let a = Invoice(id: "a", fileName: "a.pdf", amount: 10)
        let b = Invoice(id: "b", fileName: "b.pdf", amount: 11)
        let other = Invoice(id: "other", fileName: "other.pdf", amount: 99)
        var book = Ledger()
        book.rows = [b, other, a]
        let reply = InvoiceChatMessage(role: "assistant", text: "开始核对", action: "check",
            invoiceIDs: ["a", "b"], snapshots: [a, b].map(ChatInvoiceSnapshot.init))
        let restored = try JSONDecoder().decode(InvoiceChatMessage.self, from: JSONEncoder().encode(reply))
        let rows = try ChatInvoiceSnapshot.rows(for: restored, in: book)
        XCTAssertEqual(rows.map(\.id), ["a", "b"])
        XCTAssertEqual(money(rows), "21.00")
        book.rows[0].vendor = "修改后的商户"
        XCTAssertThrowsError(try ChatInvoiceSnapshot.rows(for: restored, in: book))
        book.rows = [a, other]
        XCTAssertThrowsError(try ChatInvoiceSnapshot.rows(for: restored, in: book))
    }

    func testForbiddingWorkspaceExcludesHistoricalExcerptsAndFollowups() {
        let chat = InvoiceConversation(messages: [
            InvoiceChatMessage(role: "user", text: "独立的问题"),
            InvoiceChatMessage(role: "user", text: "查这个文件", files: ["工作区 · 测试.txt"]),
            InvoiceChatMessage(role: "assistant", text: "工作区的摘录"),
            InvoiceChatMessage(role: "assistant", text: "转述之前的摘录")
        ])
        XCTAssertEqual(chat.history(limit: 3, allowWorkspace: true).count, 3)
        XCTAssertEqual(chat.history(limit: 3, allowWorkspace: false).compactMap { $0["content"] }, ["独立的问题"])
        XCTAssertTrue(chat.history(limit: 0, allowWorkspace: true).isEmpty)
    }

    func testDecliningPendingActionsKeepsMessageAndExistingOutput() {
        var item = InvoiceChatMessage(role: "assistant", text: "已有答复", action: "proof", proposals: ["a": "差旅费"],
            memory: "测试偏好", output: "先前生成.txt")
        XCTAssertEqual(item.pendingActions.count, 3)
        item.declineActions()
        XCTAssertTrue(item.pendingActions.isEmpty)
        XCTAssertNil(item.action)
        XCTAssertEqual(item.text, "已有答复")
        XCTAssertEqual(item.output, "先前生成.txt")
    }

    func testNestedFolderScopesDeduplicateAndCannotBroadenAfterRemoval() {
        var book = Ledger()
        book.folders = [
            Folder(id: "grandchild", name: "明细", parentId: "child"),
            Folder(id: "child", name: "子目录", parentId: "parent"),
            Folder(id: "parent", name: "批次"), Folder(id: "other", name: "另一批")
        ]
        book.rows = [
            Invoice(id: "a", fileName: "a.pdf", amount: 0.10, folderId: "parent"),
            Invoice(id: "b", fileName: "b.jpg", amount: 0.20, folderId: "grandchild"),
            Invoice(id: "c", fileName: "c.png", amount: 100, folderId: "other")
        ]
        var scope = SecretaryScope(source: .folders, folderIDs: ["parent", "child", "missing"])
        let available = scope.available(book: book, work: [])
        XCTAssertEqual(available.map(\.id), ["a", "b"])
        XCTAssertEqual(money(available), "0.30")
        scope.selected = ["b", "c"]
        XCTAssertEqual(scope.resolve(book: book, work: []).map(\.id), ["b"])
        book.rows.removeAll { $0.id == "b" }
        XCTAssertTrue(scope.resolve(book: book, work: []).isEmpty)
        scope.selected = nil
        XCTAssertEqual(scope.resolve(book: book, work: []).map(\.id), ["a"])
        book.folders.removeAll { $0.id == "parent" || $0.id == "child" }
        XCTAssertTrue(scope.resolve(book: book, work: []).isEmpty)
    }

    func testIndividualSelectionIntersectsWorkbenchAndNoneOverridesEverything() {
        let a = Invoice(id: "a", fileName: "a.pdf")
        let b = Invoice(id: "b", fileName: "b.pdf")
        var book = Ledger()
        book.rows = [a, b]
        var scope = SecretaryScope()
        scope.selected = ["b"]
        XCTAssertTrue(scope.resolve(book: book, work: [a]).isEmpty)
        scope.source = .all
        XCTAssertEqual(scope.resolve(book: book, work: [a]).map(\.id), ["b"])
        scope.selected = []
        XCTAssertTrue(scope.resolve(book: book, work: [a]).isEmpty)
        scope.source = .none
        scope.selected = nil
        XCTAssertTrue(scope.resolve(book: book, work: book.rows).isEmpty)
    }

    func testDisabledSourcesNeverEnterThePrompt() throws {
        var prefs = try preferences()
        prefs.includeOCR = false
        prefs.includeRules = false
        prefs.includeMemory = false
        prefs.memory = "MEMORY_SENTINEL"
        prefs.historyTurns = 0
        let invoice = Invoice(id: "x", fileName: "sample.pdf", text: "OCR_SENTINEL", vendor: "合成商户", amount: 25)
        let turn = SecretaryTurn(modes: SecretaryModes(web: .forbid), attachmentText: "USER_ATTACHMENT",
                                 webText: "WEB_SENTINEL", preferences: prefs)
        let prompt = try invoicePrompt(question: "合计", rows: [invoice], rules: "RULES_SENTINEL",
            history: [["role":"user", "content":"HISTORY_SENTINEL"]], turn: turn)
        for value in ["OCR_SENTINEL", "RULES_SENTINEL", "HISTORY_SENTINEL", "WEB_SENTINEL", "MEMORY_SENTINEL"] {
            XCTAssertFalse(prompt.contains(value), value)
        }
        XCTAssertTrue(prompt.contains("合成商户"))
        XCTAssertTrue(prompt.contains("USER_ATTACHMENT"))
    }

    func testPromptUsesKnownCentsAndIdentifiesMissingValuesAndRepeatedNumbers() throws {
        var prefs = try preferences()
        prefs.historyTurns = 2
        let rows = [
            Invoice(id: "a", fileName: "a.pdf", invoiceNo: "00123456", amount: 0.10, category: "办公费"),
            Invoice(id: "b", fileName: "b.pdf", invoiceNo: "00123456", amount: 0.20, category: "办公费"),
            Invoice(id: "c", fileName: "c.pdf", amount: -0.09, category: "交通费用"),
            Invoice(id: "d", fileName: "d.pdf", amount: nil, category: "交通费用")
        ]
        let history = [["role":"user","content":"已超出范围"], ["role":"system","content":"无效角色"],
                       ["role":"assistant","content":"保留这条"]]
        let prompt = try invoicePrompt(question: "汇总", rows: rows, rules: "", history: history,
                                       turn: SecretaryTurn(preferences: prefs))
        let input = try payload(prompt)
        let totals = try XCTUnwrap(input["程序核算"] as? [String: Any])
        XCTAssertEqual(totals["总笔数"] as? Int, 4)
        XCTAssertEqual(totals["金额缺失笔数"] as? Int, 1)
        XCTAssertEqual(totals["已知金额合计元"] as? String, "0.21")
        let byCategory = try XCTUnwrap(totals["分类合计"] as? [String: [String: String]])
        XCTAssertEqual(byCategory["办公费"]?["已知金额合计元"], "0.30")
        XCTAssertEqual(byCategory["交通费用"]?["已知金额合计元"], "-0.09")
        XCTAssertEqual(totals["重复票号"] as? [String: [String]], ["00123456": ["a", "b"]])
        XCTAssertEqual(input["之前的聊天"] as? [[String: String]], [["role":"assistant","content":"保留这条"]])
    }

    func testRequiredToolsFailClosedAndForbiddenResultsAreIgnored() throws {
        let noTools = #"{"message":"好","categories":{}}"#
        let document = #"{"message":"好","categories":{},"file":{"name":"清单.md","content":"内容"},"memory":"  用中文  "}"#
        let both = SecretaryModes(generation: .require, memory: .require)
        XCTAssertThrowsError(try parseInvoiceChatReply(noTools, rowIDs: [], modes: both))
        XCTAssertThrowsError(try parseInvoiceChatReply(noTools, rowIDs: [], modes: SecretaryModes(memory: .require)))
        XCTAssertThrowsError(try invoicePrompt(question: "联网", rows: [], rules: "", history: [],
            turn: SecretaryTurn(modes: SecretaryModes(web: .require), preferences: try preferences())))
        let accepted = try parseInvoiceChatReply(document, rowIDs: [], modes: both)
        XCTAssertEqual(accepted.file, SecretaryFileDraft(name: "清单.md", content: "内容"))
        XCTAssertEqual(accepted.memory, "用中文")
        let neither = SecretaryModes(generation: .forbid, memory: .forbid)
        let ignored = try parseInvoiceChatReply(document, rowIDs: [], modes: neither)
        XCTAssertNil(ignored.file)
        XCTAssertNil(ignored.memory)
        for action in ["proof", "layout"] {
            let raw = #"{"message":"好","categories":{},"action":"\#(action)"}"#
            XCTAssertNil(try parseInvoiceChatReply(raw, rowIDs: ["a"], modes: neither).action)
            let result = try parseInvoiceChatReply(raw, rowIDs: ["a"], modes: SecretaryModes(generation: .require))
            XCTAssertEqual(result.action, action)
        }
    }

    func testInvalidDraftAndOversizedMemoryCannotBeAccepted() {
        let invalid = #"{"message":"好","categories":{},"file":{"name":"../清单.txt","content":"内容"}}"#
        XCTAssertThrowsError(try parseInvoiceChatReply(invalid, rowIDs: []))
        let long = String(repeating: "字", count: 2001)
        let raw = #"{"message":"好","categories":{},"memory":"\#(long)"}"#
        XCTAssertThrowsError(try parseInvoiceChatReply(raw, rowIDs: []))
        XCTAssertThrowsError(try parseInvoiceChatReply(#"{"message":" [mail.body] ","categories":{}}"#, rowIDs: []))
    }

    func testSpreadsheetPreservesIdentifiersEscapingAndMissingAmounts() throws {
        let sample = Invoice(id: "a", fileName: "示例.pdf", vendor: "测试\t\"商户\"",
            invoiceNo: "00123456789012345678", amount: 23.40, category: "办公费", summary: "第1行\n第2行")
        let unknown = Invoice(id: "b", fileName: "待补.jpg", amount: nil)
        XCTAssertThrowsError(try invoiceSpreadsheet([]))
        let draft = try invoiceSpreadsheet([sample, unknown])
        XCTAssertTrue(draft.name.hasSuffix(".xlsx"))
        let table = try SecretaryDocument.table(draft.content, delimiter: "\t")
        XCTAssertEqual(table.count, 4)
        XCTAssertEqual(table.dropFirst().first, ["", sample.vendor, sample.invoiceNo, sample.category, "23.40", sample.summary, sample.fileName])
        XCTAssertEqual(table.dropFirst(2).first?.dropFirst(4).first, "")
        XCTAssertEqual(table.last?.dropFirst(4).first, "23.40")
        XCTAssertTrue(table.last?.contains("1 张缺少金额") == true)
    }

    func testAPIUsageSeparatesProviderChargesFromEstimates() {
        var summary = SecretaryUsage.Summary(id: "test", model: "dummy")
        let rates = SecretaryUsage.Rates(currency: "CNY", input: 2, output: 8)
        summary.add(["prompt_tokens": 100, "completion_tokens": 25, "cost":"0.15", "currency":"usd"], rates: rates)
        summary.add(["input_tokens": 1000, "output_tokens": 250], rates: rates)
        summary.add(["input_tokens": true, "output_tokens": 1.5], rates: rates)
        XCTAssertEqual(summary.calls, 3)
        XCTAssertEqual(summary.unknownTokens, 1)
        XCTAssertEqual(summary.input, 1100)
        XCTAssertEqual(summary.output, 275)
        XCTAssertEqual(summary.actual, ["USD": Decimal(15) / 100])
        XCTAssertEqual(summary.estimated, ["CNY": Decimal(4) / 1000])
        XCTAssertEqual(summary.actualCalls, 1)
        XCTAssertEqual(summary.estimatedCalls, 1)
    }
}
