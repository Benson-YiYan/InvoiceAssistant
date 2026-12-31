import XCTest
@testable import InvoiceAssistant

final class SecretaryOperationTests: XCTestCase {
    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
    private func defaults() throws -> UserDefaults {
        let suite = "operation-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
    func testApprovalSwitchesDefaultOnAreIndependentAndCannotBeChangedByModel() throws {
        let defaults = try defaults()
        let previous = SecretaryPreferences(defaults)
        for approval in SecretaryApproval.allCases { XCTAssertTrue(approval.required(defaults)) }
        defaults.set(false, forKey: SecretaryApproval.edit.key)
        XCTAssertFalse(SecretaryPreferences(defaults).requiresApproval(for: "edit"))
        XCTAssertTrue(previous.requiresApproval(for: "edit"))
        XCTAssertTrue(SecretaryPreferences(defaults).requiresApproval(for: "trash"))
        XCTAssertTrue(SecretaryPreferences(defaults).requiresApproval(for: "unknown"))
        XCTAssertThrowsError(try SecretaryOperations.parse(["kind":"setting", "key":"approveOperation.trash", "value":"关"], modes: .init(), rowIDs: []))
    }
    @MainActor func testGroupingOnlyChangesDisplayAndOldApprovalBecomesStale() async throws {
        let store = Store(directory: try directory(), startMonitoring: false)
        store.book.rows = [.init(id: "1", fileName: "测试.pdf", amount: 17, folderId: "root")]
        let defaults = try defaults()
        let raw: [String: Any] = ["kind":"groupInvoices", "grouping":"月份,商户"]
        let parsed = try XCTUnwrap(SecretaryOperations.parse(raw, modes: .init(workspace: .forbid), rowIDs: []))
        let operation = try SecretaryOperations.preview(parsed, book: store.book, defaults: defaults)
        let message = InvoiceChatMessage(role: "assistant", text: "待执行")
        let original = store.book.rows
        _ = try await SecretaryOperations.execute(operation, message: message, store: store, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "ia.workbench.groupLevels"), "月份,商户")
        XCTAssertEqual(store.book.rows, original)
        do { _ = try await SecretaryOperations.execute(operation, message: message, store: store, defaults: defaults); XCTFail("过期确认必须拒绝") }
        catch { XCTAssertEqual(error.localizedDescription, SecretaryOperations.stale.localizedDescription) }
        for invalid in ["月份,月份", "月份,", "未知", ",商户"] {
            XCTAssertThrowsError(try SecretaryOperations.validateGrouping(invalid))
        }
    }
    @MainActor func testChatDeletionPreservesOriginalAndRestoresCheckedStateAndHashesAfterRestart() async throws {
        let folder = try directory()
        let file = folder.appendingPathComponent("原件.pdf")
        try Data("测试原件".utf8).write(to: file)
        let row = Invoice(id: "r", fileName: file.lastPathComponent, filePath: file.path, invoiceNo: "00123", amount: 19.93)
        let store = Store(directory: folder, startMonitoring: false)
        store.book.rows = [row]; store.book.checked = [row.id]; store.book.hashes[row.id] = "content-hash"
        let op = try SecretaryOperations.preview(.init(kind: "deleteInvoices", ids: [row.id]), book: store.book)
        let message = InvoiceChatMessage(role: "assistant", text: "删除记录", invoiceIDs: [row.id], snapshots: [.init(row)])
        _ = try await SecretaryOperations.execute(op, message: message, store: store)
        XCTAssertTrue(store.book.rows.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), Data("测试原件".utf8))
        let reloaded = Store(directory: folder, startMonitoring: false)
        try Data("损坏的备份".utf8).write(to: reloaded.secretaryRecoveryFolder.appendingPathComponent(UUID().uuidString + ".json"))
        var skipped = 0
        XCTAssertEqual(try reloaded.secretaryDeletedBatches { skipped = $0 }.count, 1)
        XCTAssertEqual(skipped, 1)
        let batch = try XCTUnwrap(reloaded.secretaryDeletedBatches().first)
        try reloaded.restoreSecretaryDeletion(batch.id)
        XCTAssertEqual(reloaded.book.rows, [row])
        XCTAssertEqual(reloaded.book.checked, [row.id])
        XCTAssertEqual(reloaded.book.hashes[row.id], "content-hash")
        XCTAssertFalse(reloaded.book.removedHashes?.contains("content-hash") == true)
        XCTAssertTrue(try reloaded.secretaryDeletedBatches().isEmpty)
        XCTAssertThrowsError(try reloaded.restoreSecretaryDeletion(batch.id))
    }
    @MainActor func testDeletionRejectsOutOfScopeChangedRowsAndDuplicateRestoration() async throws {
        let store = Store(directory: try directory(), startMonitoring: false)
        let row = Invoice(id: "r", fileName: "票.pdf", invoiceNo: "123", amount: 5)
        store.book.rows = [row]
        XCTAssertThrowsError(try SecretaryOperations.parse(["kind":"deleteInvoices", "ids":["r","other"]], modes: .init(), rowIDs: ["r"]))
        let op = try SecretaryOperations.preview(.init(kind: "deleteInvoices", ids: [row.id]), book: store.book)
        XCTAssertThrowsError(try SecretaryOperations.bind(op, question: "不要删除这张发票", book: store.book, modes: .init()))
        for question in ["请按月份分组，不删除发票记录", "只移动发票，不删除原件", "Group invoices without deleting records", "Agrupar facturas sin eliminar registros"] {
            XCTAssertThrowsError(try SecretaryOperations.bind(op, question: question, book: store.book, modes: .init()))
        }
        let message = InvoiceChatMessage(role: "assistant", text: "待执行", invoiceIDs: [row.id], snapshots: [.init(row)])
        store.book.rows[0].amount = 6
        do { _ = try await SecretaryOperations.execute(op, message: message, store: store); XCTFail("金额已改必须拒绝") }
        catch { XCTAssertTrue(try store.secretaryDeletedBatches().isEmpty) }
        store.book.rows = [row]
        try store.archiveSecretaryDeletion([row])
        let batch = try XCTUnwrap(store.secretaryDeletedBatches().first)
        store.book.rows = [.init(id: "new", fileName: "新版.pdf", invoiceNo: "123", amount: 5)]
        XCTAssertThrowsError(try store.restoreSecretaryDeletion(batch.id))
        XCTAssertEqual(store.book.rows.map(\.id), ["new"])
        XCTAssertEqual(try store.secretaryDeletedBatches().count, 1)
    }
}
