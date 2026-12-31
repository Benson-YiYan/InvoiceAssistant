import XCTest
@testable import InvoiceAssistant

final class WorkbenchTests: XCTestCase {
    func testRightClickTargetsVisibleSelectionOrStandaloneRow() {
        let selected: Set<String> = ["a", "b", "hidden"]
        let visible: Set<String> = ["a", "b", "c"]
        XCTAssertEqual(WorkbenchSelection.context("a", selected: selected, visible: visible), ["a", "b"])
        XCTAssertEqual(WorkbenchSelection.context("c", selected: selected, visible: visible), ["c"])
        XCTAssertTrue(WorkbenchSelection.context("hidden", selected: selected, visible: visible).isEmpty)
    }

    func testRangeToggleAndFolderSelection() {
        let order = ["a", "b", "c", "d"]
        let range = WorkbenchSelection.toggle("b", selected: ["d"], order: order, anchor: "d", shift: true)
        XCTAssertEqual(range, ["b", "c", "d"])
        XCTAssertEqual(WorkbenchSelection.toggle("c", selected: range, order: order, anchor: nil, shift: false), ["b", "d"])
        XCTAssertEqual(WorkbenchSelection.folders(["root", "a"], previous: ["root"]), ["a"])
        XCTAssertEqual(WorkbenchSelection.folders(["root", "a"], previous: ["a"]), ["root"])
        XCTAssertEqual(WorkbenchSelection.folders(["a", "b"], previous: ["a"]), ["a", "b"])
    }

    func testFolderRemovalKeepsUnrelatedRowsAndMetadata() throws {
        var book = Ledger()
        book.folders = [Folder(id: "a", name: "批次"), Folder(id: "b", name: "内层", parentId: "a"), Folder(id: "c", name: "另一批")]
        book.rows = [Invoice(id: "1", fileName: "1.pdf", amount: 3.21, folderId: "b"), Invoice(id: "2", fileName: "2.jpg", amount: 7.65, folderId: "c")]
        book.checked = ["1", "2"]
        book.hashes = ["1": "x", "2": "y"]
        XCTAssertNil(WorkbenchRemoval(folders: ["root"], ledger: book))
        XCTAssertEqual(book.workbenchPath("b").map(\.name), ["批次", "内层"])
        let request = try XCTUnwrap(WorkbenchRemoval(folders: ["a", "b"], ledger: book))
        XCTAssertEqual(request.rowIDs, ["1"])
        XCTAssertTrue(book.removeFromWorkbench(request))
        XCTAssertEqual(book.rows.map(\.id), ["2"])
        XCTAssertEqual(money(book.rows), "7.65")
        XCTAssertEqual(book.checked, ["2"])
        XCTAssertEqual(book.hashes, ["2": "y"])
        XCTAssertEqual(book.folders.map(\.id), ["c"])
    }

    func testMoveAndStaleRemoval() throws {
        var book = Ledger()
        book.folders = [Folder(id: "a", name: "批次"), Folder(id: "standard-office", name: "办公费", category: "办公费")]
        book.rows = [Invoice(id: "1", fileName: "1.pdf", amount: 3.21, category: "差旅费")]
        book.checked = ["1"]
        let request = try XCTUnwrap(WorkbenchRemoval(folders: ["a"], ledger: book))
        book.moveWorkbenchRows(["1"], into: "a")
        XCTAssertFalse(book.removeFromWorkbench(request))
        XCTAssertEqual(book.rows.first?.category, "差旅费")
        XCTAssertEqual(book.checked, ["1"])
        book.moveWorkbenchRows(["1"], into: "standard-office")
        XCTAssertEqual(book.rows.first?.category, "办公费")
        XCTAssertTrue(book.checked.isEmpty)
        let onlyRecord = WorkbenchRemoval(rows: book.rows)
        XCTAssertTrue(book.removeFromWorkbench(onlyRecord))
        XCTAssertTrue(book.rows.isEmpty)
        XCTAssertEqual(book.folders.count, 2)
    }
}
