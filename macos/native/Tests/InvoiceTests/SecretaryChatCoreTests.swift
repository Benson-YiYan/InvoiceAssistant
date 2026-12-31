import Foundation
import XCTest
@testable import InvoiceAssistant

final class SecretaryChatCoreTests: XCTestCase {
    func testCLIUsageSeparatesProviderAndModelAndNeverEstimatesSubscriptions() throws {
        let suite = "invoice-usage-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var codex = AppSettings()
        codex.provider = "codex"; codex.codexModel = "test-model"
        var harness = codex
        harness.provider = "harness"; harness.harnessModel = "test-model"
        XCTAssertNotEqual(SecretaryUsage.identity(codex), SecretaryUsage.identity(harness))
        var another = codex; another.codexModel = "different-model"
        XCTAssertNotEqual(SecretaryUsage.identity(codex), SecretaryUsage.identity(another))
        SecretaryUsage.record(codex, usage: ["input_tokens": 11, "output_tokens": 7, "cost": 999, "currency": "USD"], defaults: defaults)
        SecretaryUsage.record(codex, usage: nil, defaults: defaults)
        SecretaryUsage.record(harness, usage: nil, defaults: defaults)
        let summaries = try SecretaryUsage.read(defaults: defaults)
        XCTAssertEqual(summaries.count, 2)
        let row = try XCTUnwrap(summaries.first { $0.provider == "codex" })
        XCTAssertEqual(row.calls, 2)
        XCTAssertEqual(row.input, 11)
        XCTAssertEqual(row.output, 7)
        XCTAssertEqual(row.unknownTokens, 1)
        XCTAssertTrue(row.actual.isEmpty)
        XCTAssertTrue(row.estimated.isEmpty)
        XCTAssertEqual(summaries.first { $0.provider == "harness" }?.unknownTokens, 1)
        let old = try JSONEncoder().encode(SecretaryUsage.Summary(id: "old", model: "model"))
        XCTAssertNil(try JSONDecoder().decode(SecretaryUsage.Summary.self, from: old).provider)
    }

    func testCLIUsageEventsNeverBecomeAnswerText() throws {
        var codex = SecretaryCLIEvents(codex: true)
        try codex.consume(Data("{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":12,\"output_tokens\":3}}\n".utf8))
        XCTAssertEqual(codex.usage?["input_tokens"] as? Int, 12)
        XCTAssertTrue(codex.raw.isEmpty)
        XCTAssertNil(codex.final)
        var harness = SecretaryCLIEvents(codex: false)
        try harness.consume(Data("{\"type\":\"final\",\"text\":\"公开回答\",\"usage\":{\"input_tokens\":5,\"output_tokens\":2}}\n".utf8))
        XCTAssertEqual(harness.final, "公开回答")
        XCTAssertEqual(harness.usage?["output_tokens"] as? Int, 2)
    }

    private final class TestKeyStorage: InvoiceAPIKeyStorage {
        var entries = [String: String]()
        var removals = [String]()
        var fail = false
        func read(account: String) throws -> String? {
            if fail { throw aiError("read failed") }
            return entries[account]
        }
        func write(_ value: String, account: String) throws {
            if fail { throw aiError("write failed") }
            entries[account] = value
        }
        func remove(account: String) throws {
            removals.append(account)
            if fail { throw aiError("remove failed") }
            entries[account] = nil
        }
    }

    func testEndpointNormalizationPreservesPathAndPortBoundaries() throws {
        let keys = InvoiceAPIKeys(storage: TestKeyStorage(), legacyEndpoint: nil)
        let address = try keys.account(for: " HTTPS://API.Example.com:443/v1/// ")
        XCTAssertEqual(address, try keys.account(for: "https://api.example.com/v1/chat/completions/"))
        for other in ["https://api.example.com/V1", "https://api.example.com/v1/tenant",
                      "https://api.example.com:8443/v1", "https://another.example.com/v1"] {
            XCTAssertNotEqual(address, try keys.account(for: other))
        }
        XCTAssertNotEqual(try keys.account(for: "https://example.com/a%2Fb"), try keys.account(for: "https://example.com/a/b"))
        XCTAssertEqual(try keys.account(for: "http://localhost:80"), try keys.account(for: "http://LOCALHOST/chat/completions"))
        for invalid in ["", "https://example.com/../v1", "http://not-local.example.com",
                        "https://user@example.com", "https://example.com/v1?key=x", "https://example.com/v1#x"] {
            XCTAssertThrowsError(try keys.account(for: invalid))
        }
    }

    func testLegacyKeyCannotFollowChangingAPIAddresses() throws {
        let storage = TestKeyStorage()
        storage.entries["api-key"] = "test-legacy"
        let a = "https://example.com/tenant/a", b = "https://example.com/tenant/b"
        let keys = InvoiceAPIKeys(storage: storage, legacyEndpoint: a + "/")
        XCTAssertEqual(try keys.key(for: a), "test-legacy")
        XCTAssertEqual(try keys.key(for: b), "")
        XCTAssertEqual(try InvoiceAPIKeys(storage: storage, legacyEndpoint: nil).key(for: a), "")
        XCTAssertEqual(try InvoiceAPIKeys(storage: storage, legacyEndpoint: "invalid").key(for: a), "")
        try keys.save("test-B", for: b)
        try keys.save("", for: a)
        XCTAssertEqual(try keys.key(for: a), "test-legacy")
        XCTAssertEqual(try keys.key(for: b + "/chat/completions"), "test-B")
        try keys.clear(for: b)
        XCTAssertEqual(try keys.key(for: a), "test-legacy")
        XCTAssertEqual(try keys.key(for: b), "")
        try keys.save("test-B2", for: b)
        try keys.clear(for: a)
        XCTAssertNil(storage.entries["api-key"])
        XCTAssertEqual(try keys.key(for: b), "test-B2")
    }

    func testKeyStorageFailuresDoNotDeleteOrFallBack() throws {
        let storage = TestKeyStorage()
        let keys = InvoiceAPIKeys(storage: storage, legacyEndpoint: nil)
        let a = "https://example.com/v1"
        try keys.save("test-old", for: a)
        XCTAssertThrowsError(try keys.save("bad\nvalue", for: a))
        storage.fail = true
        XCTAssertThrowsError(try keys.save("test-new", for: a))
        XCTAssertTrue(storage.removals.isEmpty)
        XCTAssertThrowsError(try keys.key(for: a))
        XCTAssertThrowsError(try keys.clear(for: a))
        storage.fail = false
        XCTAssertEqual(try keys.key(for: a), "test-old")
    }

    func testStreamPublishesOnlyVisibleMessageAndWaitsForSafeEscapes() throws {
        for text in [#"{"reasoning":"INTERNAL","message":"正文"}"#,
                     #"{"operation":{"message":"TOOL"},"message":"正文"}"#, "analysis: INTERNAL", "```json\n{"] {
            XCTAssertNil(SecretaryAnswerStream.visible(text))
        }
        let answer = #"{"message":"金额 \"12.00\"\n中\u6587[mail.body]","file":{"content":"HIDDEN"}}"#
        let preview = try XCTUnwrap(SecretaryAnswerStream.visible("```json\n" + answer))
        XCTAssertTrue(preview.closed)
        XCTAssertEqual(preview.text, "金额 \"12.00\"\n中文")
        XCTAssertEqual(SecretaryAnswerStream.visible(#"{"message":"123\u67"#)?.text, "123")
        XCTAssertEqual(SecretaryAnswerStream.visible(#"{"message":"123\"#)?.text, "123")
        XCTAssertEqual(SecretaryAnswerStream.visible(#"{"message":"123[mail.b"#)?.text, "123")
        XCTAssertEqual(SecretaryAnswerStream.visible(#"{"message":"\uD83D\uDE00"#)?.text, "😀")
        for length in 1...answer.count {
            if let partial = SecretaryAnswerStream.visible(String(answer.prefix(length))) {
                XCTAssertFalse(partial.text.contains("HIDDEN"))
                XCTAssertFalse(partial.text.contains("mail.body"))
                XCTAssertFalse(partial.text.contains("file"))
            }
        }
    }

    func testSSESupportsUsageAndSkipsUndisplayableEvents() throws {
        var parser = SecretarySSE()
        let events = [
            ": keep-alive",
            #"data: {"choices":[{"delta":{"reasoning_content":"INTERNAL","tool_calls":["TOOL"]}}]}"#,
            #"data: {"choices":[{"index":1,"delta":{"content":"OTHER"}},{"index":0,"delta":{"content":"{\"message\":\"你"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"好\",\"categories\":{}}"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[],"usage":{"total_tokens":123}}"#, "data: [DONE]"
        ]
        for line in events { _ = try parser.receive(line); _ = try parser.receive("") }
        XCTAssertEqual(try parser.finish(), #"{"message":"你好","categories":{}}"#)
        XCTAssertEqual(parser.usage?["total_tokens"] as? Int, 123)
        XCTAssertTrue(parser.done)
        var interrupted = SecretarySSE()
        _ = try interrupted.receive(#"data: {"choices":[{"delta":{"content":"part"}}]}"#)
        XCTAssertThrowsError(try interrupted.finish())
        var rejected = SecretarySSE()
        _ = try rejected.receive(#"data: {"choices":[{"finish_reason":"length"}]}"#)
        XCTAssertThrowsError(try rejected.receive(""))
    }

    func testJSONLReadsSplitUTF8AndOnlyCommittedAnswerEvents() throws {
        var harness = SecretaryCLIEvents(codex: false)
        let events = [
            #"{"type":"reasoning","text":"INTERNAL"}"#,
            #"{"type":"tool","text":"TOOL"}"#,
            #"{"type":"text","truncated":true,"text":"FRAGMENT"}"#,
            #"{"type":"text","text":"你好"}"#
        ].joined(separator: "\n") + "\n"
        for byte in events.utf8 { try harness.consume(Data([byte])) }
        XCTAssertEqual(harness.raw, "你好")
        XCTAssertNil(harness.final)
        try harness.consume(Data(#"{"type":"final","text":"你好！"}"#.utf8), eof: true)
        XCTAssertEqual(harness.final, "你好！")
        var codex = SecretaryCLIEvents(codex: true)
        try codex.consume(Data("""
            {"type":"item.completed","item":{"type":"reasoning","text":"PRIVATE"}}
            {"type":"item.updated","item":{"type":"agent_message","text":"答"}}

            """.utf8))
        XCTAssertEqual(codex.raw, "答")
        XCTAssertNil(codex.final)
        try codex.consume(Data(#"{"type":"item.completed","item":{"type":"agent_message","text":"答案"}}"#.utf8), eof: true)
        XCTAssertEqual(codex.raw, "答案")
        XCTAssertEqual(codex.final, "答案")
    }

    func testCompressionHonorsHistoryLimitAndWorkspaceBoundary() {
        var chat = InvoiceConversation(messages: [
            .init(role: "user", text: "改成 16.20 元"),
            .init(role: "assistant", text: "已核对"),
            .init(role: "user", text: "WORKSPACE", usedWorkspace: true),
            .init(role: "assistant", text: "PRIVATE")
        ])
        for index in 0..<90 {
            chat.messages.append(.init(role: "assistant", text: String(repeating: "PRIVATE \(index)", count: 60)))
        }
        let summary = chat.earlierSummary(limit: 1, allowWorkspace: false)
        XCTAssertTrue(summary.contains("16.20"))
        XCTAssertFalse(summary.contains("PRIVATE"))
        XCTAssertFalse(summary.contains("WORKSPACE"))
        XCTAssertEqual(chat.history(limit: 1, allowWorkspace: false).first?["content"], "已核对")
        XCTAssertTrue(chat.earlierSummary(limit: 0, allowWorkspace: true).isEmpty)
        let full = chat.earlierSummary(limit: 1, allowWorkspace: true)
        XCTAssertLessThanOrEqual(full.count, 4_000)
        XCTAssertTrue(full.contains("PRIVATE 88"))
        XCTAssertFalse(full.contains("PRIVATE 89"))
    }

    func testEmptyConversationCleanupProtectsDraftModesFilesAndInFlightTurns() {
        var chat = InvoiceConversation()
        XCTAssertTrue(chat.isDiscardable(draft: nil, generating: nil))
        XCTAssertFalse(chat.isDiscardable(draft: nil, generating: chat.id))
        XCTAssertFalse(chat.isDiscardable(draft: .init(question: "未发"), generating: nil))
        XCTAssertFalse(chat.isDiscardable(draft: .init(scope: .init(source: .none)), generating: nil))
        XCTAssertFalse(chat.isDiscardable(draft: .init(modes: .init(web: .require)), generating: nil))
        XCTAssertFalse(chat.isDiscardable(draft: .init(files: [URL(fileURLWithPath: "/tmp/example")]), generating: nil))
        chat.title = "我命名的对话"
        XCTAssertFalse(chat.isDiscardable(draft: nil, generating: nil))
    }

    func testAutoReferenceRespectsThreeModesAndIgnoresAmbiguousNames() {
        func search(_ text: String, _ mode: SecretaryMode, enabled: Bool = false,
                    refs: Bool = false, attachments: Bool = false) -> Bool {
            SecretaryWorkspacePolicy.shouldSearch(question: text, mode: mode, enabled: enabled, hasReferences: refs, hasAttachments: attachments)
        }
        XCTAssertTrue(search("请参考工作区的出差政策", .auto))
        XCTAssertFalse(search("请参考工作区的出差政策", .forbid, enabled: true))
        XCTAssertFalse(search("不要参考工作区的资料", .auto, enabled: true))
        XCTAssertFalse(search("请删除工作区的出差政策", .auto, enabled: true))
        XCTAssertFalse(search("读这个附件", .auto, enabled: true, attachments: true))
        XCTAssertTrue(search("Read Travel.xlsx in my workspace", .auto))
        XCTAssertFalse(search("Don't search the workspace", .auto, enabled: true))
        XCTAssertTrue(search("Busca viajes.xlsx en mi espacio de trabajo", .auto))
        XCTAssertFalse(search("No uses el espacio de trabajo", .auto, enabled: true))
        XCTAssertFalse(search("参考出差政策", .auto))
        XCTAssertTrue(search("参考出差政策", .require))
        XCTAssertFalse(search("参考出差政策", .require, refs: true))
        let files = ["甲/出差政策.txt", "乙/出差政策.txt", "发票明细.xlsx", "memory.md", "密码.txt"]
            .map { SecretaryWorkspaceIndex.Item(id: $0, size: 512, modified: nil) }
        XCTAssertTrue(SecretaryWorkspaceIndex.Query("参考工作区的出差政策.txt").strongMatches(files).isEmpty)
        XCTAssertEqual(SecretaryWorkspaceIndex.Query("参考工作区的甲/出差政策.txt").strongMatches(files).map(\.id), ["甲/出差政策.txt"])
        XCTAssertTrue(SecretaryWorkspaceIndex.Query("工作区").strongMatches(files).isEmpty)
        XCTAssertTrue(SecretaryWorkspaceIndex.Query("读取密码.txt 或 memory.md").strongMatches(files).isEmpty)
    }

    func testMarkdownFencesPreserveWhitespaceAndTablesKeepEscapedPipes() {
        let blocks = SecretaryMarkdownBlock.parse("""
            ## 报销
            | 类别 | 金额 |
            | :--- | ---: |
            | 餐\\|饮 | 12.34 |
            ```swift
              let x = 1
            a|b
            ```
            需要复核。
            """)
        XCTAssertEqual(blocks, [.heading("报销", 2), .table(["类别","金额"], [["餐|饮","12.34"]]),
                                .code("swift","  let x = 1\na|b"), .prose("需要复核。")])
        XCTAssertEqual(SecretaryMarkdownBlock.parse("A | B\nC | D"), [.prose("A | B\nC | D")])
        let longTable = ["A | B", "--- | ---"] + Array(repeating: "1 | 2", count: 60)
        XCTAssertEqual(SecretaryMarkdownBlock.parse(longTable.joined(separator: "\n")).count, 1)
        XCTAssertEqual(SecretaryMarkdownBlock.parse((longTable + ["", "A | B", "--- | ---"]).joined(separator: "\n")).count, 2)
    }

    func testNoInvoicesScopeAlsoExcludesRules() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var preferences = SecretaryPreferences(defaults)
        preferences.includeRules = true
        XCTAssertTrue(ChatDraft().includesRules(preferences))
        XCTAssertFalse(ChatDraft(scope: .init(source: .none)).includesRules(preferences))
        preferences.includeRules = false
        XCTAssertFalse(ChatDraft().includesRules(preferences))
    }

    func testManagedGenerationRequiresEligibleOperationAndDeclineClearsIt() throws {
        let raw = #"{"message":"请确认","categories":{},"operation":{"kind":"mkdir","name":"样本"}}"#
        let result = try parseInvoiceChatReply(raw, rowIDs: [], modes: .init(generation: .require))
        XCTAssertEqual(result.operation?.name, "样本")
        XCTAssertThrowsError(try parseInvoiceChatReply(raw, rowIDs: [], modes: .init(workspace: .forbid, generation: .require)))
        var message = InvoiceChatMessage(role: "assistant", text: "请确认", operation: result.operation)
        XCTAssertEqual(message.pendingActions.count, 1)
        message.declineActions()
        XCTAssertNil(message.operation)
        XCTAssertTrue(message.pendingActions.isEmpty)
    }
}
