import XCTest
@testable import InvoiceAssistant

final class WorkbenchAutomationTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testOlderLedgerDefaultsToNoScanAndNoRules() throws {
        let json = #"{"rows":[],"folders":[],"checked":[],"rules":"已有的规则","hashes":{},"schemaVersion":2}"#
        let book = try JSONDecoder().decode(Ledger.self, from: Data(json.utf8))
        XCTAssertEqual(book.rules, "已有的规则")
        XCTAssertNil(book.archiveRules)
        XCTAssertNil(book.inbox)
        XCTAssertNil(book.removedHashes)
    }

    func testCompoundFiltersUseInclusiveDatesCentsAndUnknowns() throws {
        let row = Invoice(id: "r", fileName: "r.pdf", vendor: "甲", date: "2026年3月2日", amount: -10.01, status: "已复核")
        var filter = InvoiceFilter(vendor: "甲", from: "2026-03-02", through: "2026-03-02",
            minimum: "-10.01", maximum: "-10.01", verification: .checked, original: .missing, review: .reviewed)
        XCTAssertNil(filter.error)
        XCTAssertTrue(filter.matches(row, checked: ["r"]))
        XCTAssertFalse(filter.matches(row, checked: []))
        filter.minimum = "-10.00"
        XCTAssertNotNil(filter.error)
        filter.maximum = "100.123"
        XCTAssertNotNil(filter.error)
        filter.noAmount = true
        var empty = row
        empty.amount = nil
        XCTAssertNil(filter.error)
        XCTAssertFalse(filter.matches(row, checked: ["r"]))
        XCTAssertTrue(filter.matches(empty, checked: ["r"]))
        empty.date = "2026-02-29"
        XCTAssertFalse(filter.matches(empty, checked: ["r"]))
        filter.through = "2026-03-01"
        XCTAssertNotNil(filter.error)
    }

    func testChangingGroupingDoesNotMoveInvoices() {
        let rows = [
            Invoice(id: "a", fileName: "a", vendor: "甲", date: "2026-01-31", category: "差旅费", folderId: "batch"),
            Invoice(id: "b", fileName: "b", vendor: "乙", date: "2026-01-01"),
            Invoice(id: "c", fileName: "c", vendor: "甲", date: "2026-02-01")
        ]
        let levels = InvoiceDimension.decode("商户,月份,商户,非法,费用类别")
        XCTAssertEqual(levels, [.vendor, .month, .category])
        XCTAssertEqual(InvoiceDimension.resolve(rows, levels: levels, path: ["甲"]).map(\.id), ["a", "c"])
        XCTAssertEqual(InvoiceDimension.resolve(rows, levels: levels, path: ["甲", "2026-01"]), [rows[0]])
        XCTAssertEqual(InvoiceDimension.resolve(rows, levels: [], path: []), rows)
        XCTAssertTrue(InvoiceDimension.resolve(rows, levels: [], path: ["foo"]).isEmpty)
        XCTAssertEqual(rows[0].folderId, "batch")
    }

    func testOrderedRulePreviewPreservesRecordsUntilSelectedAndRejectsStaleHits() throws {
        var book = Ledger()
        book.folders = [Folder(id: "batch", name: "工作")]
        book.rows = [Invoice(id: "x", fileName: "x", vendor: "甲酒店", amount: 100.02, category: "待分类"),
                     Invoice(id: "y", fileName: "y", vendor: "乙酒店", amount: 100.01, category: "待分类")]
        book.checked = ["x", "y"]
        let first = InvoiceArchiveRule(field: "金额", comparison: "不少于", value: "100.02", category: "办公费", folderID: "batch")
        let other = InvoiceArchiveRule(value: "酒店", category: "差旅费")
        var rules = [first, other]
        try book.validateArchiveRules(rules)
        let hits = book.rows.compactMap { book.ruleHit(for: $0, using: rules) }
        XCTAssertEqual(hits.map(\.position), [1, 2])
        XCTAssertEqual(book.rows.map(\.folderId), ["root", "root"])
        let x = try XCTUnwrap(hits.first)
        XCTAssertEqual(x.result.folderId, "batch")
        rules[0].enabled = false
        XCTAssertEqual(book.ruleHit(for: x.original, using: rules)?.position, 2)
        XCTAssertThrowsError(try book.applyArchiveHits(hits, rules: rules))
        rules[0].enabled = true
        try book.applyArchiveHits([x], rules: rules)
        XCTAssertEqual(book.rows.map(\.folderId), ["batch", "root"])
        XCTAssertEqual(book.checked, ["y"])
        XCTAssertThrowsError(try book.applyArchiveHits(hits, rules: rules))
        XCTAssertThrowsError(try book.validateArchiveRules([first, first]))
        XCTAssertThrowsError(try book.validateArchiveRules([InvoiceArchiveRule(value: "甲", folderID: "missing")]))
        XCTAssertFalse(InvoiceArchiveRule(comparison: "不包含", value: "酒店", category: "办公费")
            .matches(Invoice(id: "z", fileName: "z")))
        book.archiveRules = rules
        let removal = try XCTUnwrap(WorkbenchRemoval(folders: ["batch"], ledger: book))
        XCTAssertTrue(book.removeFromWorkbench(removal))
        XCTAssertEqual(book.archiveRules?.first?.enabled, false)
    }

    func testInboxOnlySeesImmediateRegularFilesAndBaselineExcludesOldFiles() throws {
        let dir = try temporaryDirectory()
        let file = dir.appendingPathComponent("正常.PDF")
        try Data("stub".utf8).write(to: file)
        let nested = dir.appendingPathComponent("子目录", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data("nested".utf8).write(to: nested.appendingPathComponent("child.pdf"))
        try Data("noop".utf8).write(to: dir.appendingPathComponent("message.txt"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("alias.pdf"), withDestinationURL: file)
        var inbox = InvoiceInbox(directory: dir.path)
        XCTAssertFalse(inbox.enabled)
        inbox.seen = try inbox.listing()
        XCTAssertEqual(Set(inbox.seen.keys), ["正常.PDF"])
        try Data("new".utf8).write(to: dir.appendingPathComponent("new.docx"))
        let listing = try inbox.listing()
        let later = Date().addingTimeInterval(60)
        XCTAssertEqual(inbox.candidates(listing, includeExisting: false, now: later).map(\.lastPathComponent), ["new.docx"])
        XCTAssertEqual(inbox.candidates(listing, includeExisting: true).count, 2)
        XCTAssertTrue(inbox.candidates(listing, includeExisting: true, dates: later...Date.distantFuture).isEmpty)
    }

    func testInboxDeduplicatesContentAndNumbersAndRemembersDeletion() throws {
        var ledger = Ledger()
        ledger.archiveRules = [InvoiceArchiveRule(value: "甲", category: "办公费")]
        let row = Invoice(id: "i", fileName: "a.pdf", vendor: "甲", invoiceNo: "12345678", amount: 10)
        XCTAssertTrue(try ledger.acceptInvoice(row, hash: "abc", folder: "root", scanning: true))
        XCTAssertEqual(ledger.rows.first?.folderId, standardFolderID("办公费"))
        var copy = row
        copy.id = "j"
        XCTAssertFalse(try ledger.acceptInvoice(copy, hash: "def", folder: "root", scanning: true))
        copy.invoiceNo = "87654321"
        XCTAssertFalse(try ledger.acceptInvoice(copy, hash: "abc", folder: "root", scanning: true))
        let removal = WorkbenchRemoval(rows: ledger.rows)
        XCTAssertTrue(ledger.removeFromWorkbench(removal))
        XCTAssertFalse(try ledger.acceptInvoice(row, hash: "abc", folder: "root", scanning: true))
        XCTAssertTrue(try ledger.acceptInvoice(row, hash: "abc", folder: "root", scanning: false))
        XCTAssertFalse(ledger.removedHashes?.contains("abc") ?? true)
        let other = Invoice(id: "o", fileName: "other.pdf", text: "付款通知书", amount: 25)
        XCTAssertThrowsError(try ledger.acceptInvoice(other, hash: "ghi", folder: "root", scanning: true))
    }

    func testMultiSourceMigrationKeepsIndependentBaselinesAndSelectedSource() throws {
        let first = InvoiceFileStamp(modified: Date(timeIntervalSince1970: 100), size: 10, created: nil)
        let second = InvoiceFileStamp(modified: Date(timeIntervalSince1970: 200), size: 20, created: nil)
        var ledger = Ledger()
        ledger.inbox = InvoiceInbox(directory: "/one", enabled: true, interval: 15, seen: ["same.pdf": first])
        XCTAssertEqual(ledger.watchSources.count, 1)
        ledger.storeInbox(InvoiceInbox(directory: "/two", interval: 300, seen: ["same.pdf": second]), selecting: true)
        XCTAssertEqual(ledger.watchSources.map(\.directory), ["/one", "/two"])
        XCTAssertEqual(ledger.inbox?.directory, "/two")
        var a = try XCTUnwrap(ledger.watchSources.first)
        a.lastChecked = Date(timeIntervalSince1970: 300)
        ledger.storeInbox(a)
        XCTAssertEqual(ledger.inbox?.directory, "/two")
        XCTAssertEqual(ledger.watchSources[0].seen["same.pdf"], first)
        XCTAssertEqual(ledger.watchSources[1].seen["same.pdf"], second)
        let loaded = try JSONDecoder().decode(Ledger.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(loaded.watchSources, ledger.watchSources)
        ledger.removeInbox("/two")
        XCTAssertEqual(ledger.inbox?.directory, "/one")
        ledger.removeInbox("/one")
        XCTAssertTrue(ledger.watchSources.isEmpty)
        XCTAssertNil(ledger.inbox)
        XCTAssertEqual(ledger.inboxes, [])
    }

    func testHistoricalPreviewNeverCrossesSourcesOrAcceptsChangedFiles() throws {
        let stamp = InvoiceFileStamp(modified: Date(timeIntervalSince1970: 100), size: 10, created: nil)
        let a = InvoiceInbox(directory: "/one"), b = InvoiceInbox(directory: "/two")
        let preview = InvoiceInboxPreview(directory: a.directory, files: ["same.pdf": stamp])
        XCTAssertEqual(try preview.checkedURLs(in: a, listing: preview.files).map(\.path), ["/one/same.pdf"])
        XCTAssertThrowsError(try preview.checkedURLs(in: b, listing: preview.files))
        XCTAssertThrowsError(try preview.checkedURLs(in: a, listing: [:]))
        let other = InvoiceInboxPreview(directory: b.directory, files: preview.files)
        XCTAssertTrue(other.retainedSelection(preview, selected: ["same.pdf"]).isEmpty)
        let refreshed = InvoiceInboxPreview(directory: a.directory, files: ["same.pdf": stamp, "new.pdf": stamp])
        XCTAssertEqual(refreshed.retainedSelection(preview, selected: ["same.pdf"]), ["same.pdf"])
        XCTAssertTrue(InvoiceInboxPreview(directory: a.directory, files: [:]).retainedSelection(preview, selected: ["same.pdf"]).isEmpty)
        XCTAssertEqual(InvoiceInbox(directory: "/one", interval: 1).safeInterval, 10)
        XCTAssertEqual(InvoiceInbox(directory: "/one", interval: 100_000).safeInterval, 86_400)
    }

    @MainActor func testChoosingExistingSourceDoesNotResetItsBaseline() async throws {
        let first = try temporaryDirectory(), second = try temporaryDirectory()
        let file = first.appendingPathComponent("same.pdf")
        try Data("first".utf8).write(to: file)
        try Data("second".utf8).write(to: second.appendingPathComponent("same.pdf"))
        let store = Store(directory: try temporaryDirectory(), startMonitoring: false)
        try await store.chooseInbox(first)
        let baseline = try XCTUnwrap(store.book.inbox?.seen["same.pdf"])
        try await store.chooseInbox(second)
        XCTAssertEqual(store.watchSources.count, 2)
        XCTAssertEqual(store.watchDirectory, second.path)
        try Data("different contents".utf8).write(to: file)
        try await store.chooseInbox(first)
        XCTAssertEqual(store.book.inbox?.seen["same.pdf"], baseline)
        XCTAssertEqual(store.watchSources.count, 2)
        store.removeInbox(first.path)
        XCTAssertEqual(store.watchDirectory, second.path)
        XCTAssertEqual(try Data(contentsOf: file), Data("different contents".utf8))
    }

    @MainActor func testBackgroundScanUpdatesOnlyItsSourceWithoutChangingSelection() async throws {
        let first = try temporaryDirectory(), second = try temporaryDirectory()
        let store = Store(directory: try temporaryDirectory(), startMonitoring: false)
        var a = InvoiceInbox(directory: first.path, enabled: true, interval: 10)
        a.lastChecked = Date(timeIntervalSince1970: 1)
        store.book.storeInbox(a, selecting: true)
        store.book.storeInbox(InvoiceInbox(directory: second.path), selecting: true)
        await store.scanInbox(includeExisting: false, directory: first.path)
        XCTAssertEqual(store.watchDirectory, second.path)
        XCTAssertNil(store.book.inbox?.lastChecked)
        XCTAssertGreaterThan(try XCTUnwrap(store.watchSources.first?.lastChecked), Date(timeIntervalSince1970: 1))
        let loaded = Store(directory: store.url.deletingLastPathComponent(), startMonitoring: false)
        XCTAssertEqual(loaded.watchDirectory, second.path)
        XCTAssertEqual(loaded.watchSources, store.watchSources)
    }

    func testSupplementFillsMissingFieldsButDoesNotReplaceHumanAmounts() throws {
        var ledger = Ledger()
        let original = Invoice(id: "x", fileName: "a.pdf", vendor: "甲", amount: -8.01, category: "办公费", status: "已复核")
        ledger.rows = [original]
        ledger.hashes = ["x":"correct"]
        ledger.checked = ["x"]
        let source = Invoice(id: "y", fileName: "a.pdf", text: "发票", vendor: "乙", invoiceNo: "12345678", amount: 8.01)
        XCTAssertThrowsError(try ledger.supplement(original, from: source, hash: "wrong"))
        XCTAssertEqual(ledger.rows, [original])
        try ledger.supplement(original, from: source, hash: "correct")
        XCTAssertEqual(ledger.rows[0].invoiceNo, "12345678")
        XCTAssertEqual(ledger.rows[0].amount, -8.01)
        XCTAssertEqual(ledger.rows[0].vendor, "甲")
        XCTAssertEqual(ledger.rows[0].category, "办公费")
        XCTAssertTrue(ledger.checked.isEmpty)
    }

    @MainActor func testBatchReviewIsolatesFailuresAndPersistsSuccesses() async throws {
        let directory = try temporaryDirectory()
        let store = Store(directory: directory, startMonitoring: false)
        let rows = ["a", "b", "c"].map { Invoice(id: $0, fileName: $0, amount: 2.35) }
        store.book.rows = rows
        await store.processBatch(rows, mode: .review) { row, _ in
            if row.id == "b" { throw SecretaryFileError("服务暂时不可用") }
            var result = row
            result.amount = 999
            result.summary = "已处理"
            return result
        }
        XCTAssertEqual(store.workbenchIssues.map(\.name), ["b"])
        XCTAssertEqual(store.book.rows.map(\.summary), ["已处理", "", "已处理"])
        XCTAssertEqual(money(store.book.rows), "7.05")
        XCTAssertEqual(Store(directory: directory, startMonitoring: false).book.rows, store.book.rows)
    }

    @MainActor func testCancellationDropsInFlightResultAndDoesNotStartNextInvoice() async throws {
        let store = Store(directory: try temporaryDirectory(), startMonitoring: false)
        let rows = ["a", "b", "c"].map { Invoice(id: $0, fileName: $0, amount: 1) }
        store.book.rows = rows
        let ids = await Task { @MainActor in
            var calls = [String]()
            await store.processBatch(rows, mode: .review) { row, _ in
                calls.append(row.id)
                if row.id == "b" { withUnsafeCurrentTask { $0?.cancel() } }
                var result = row
                result.summary = "已处理"
                return result
            }
            return calls
        }.value
        XCTAssertEqual(ids, ["a", "b"])
        XCTAssertEqual(store.book.rows.map(\.summary), ["已处理", "", ""])
    }

    func testIndependentReportEscapesFieldsAndDoesNotOverwriteArchive() throws {
        let directory = SecretaryDirectory(root: try temporaryDirectory())
        var ledger = Ledger()
        ledger.rows = [
            Invoice(id: "a", fileName: "a", vendor: "甲|乙\n<外部>", invoiceNo: "00123", amount: 29.83, category: "办公费"),
            Invoice(id: "b", fileName: "b", amount: -10.01, category: "办公费"),
            Invoice(id: "c", fileName: "c", amount: nil, category: "待分类")
        ]
        ledger.checked = ["a"]
        let report = WorkbenchReport(title: "自选发票", rows: ledger.rows, checked: ledger.checked)
        XCTAssertTrue(report.markdown.contains("¥ 19.82"))
        XCTAssertTrue(report.markdown.contains("1 张待补金额"))
        XCTAssertTrue(report.markdown.contains("甲\\|乙 &lt;外部&gt;"))
        XCTAssertFalse(report.markdown.contains("AI 分析"))
        let first = try report.archive(in: directory, ledger: ledger)
        let second = try report.archive(in: directory, ledger: ledger)
        XCTAssertNotEqual(first.path, second.path)
        XCTAssertEqual(directory.relativePath(first), "汇总报告/自选发票.md")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), report.markdown)
        ledger.checked = []
        XCTAssertThrowsError(try report.archive(in: directory, ledger: ledger))
        ledger.checked = ["a"]
        ledger.rows[0].amount = 100
        XCTAssertThrowsError(try report.validate(in: ledger))
    }
}
