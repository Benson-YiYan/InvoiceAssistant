import XCTest
import SwiftUI
@testable import InvoiceAssistant

final class InvoiceMenuTests: XCTestCase {
    func testInsertionFeedbackWritesOnlyActualStateChanges() {
        var current = false
        var writes = 0
        let state = Binding(get: { current }, set: { current = $0; writes += 1 })
        let insertion = invoiceMenuInsertionBinding(state)
        for _ in 0..<100 { insertion.wrappedValue = false }
        XCTAssertEqual(writes, 0)
        insertion.wrappedValue = true
        for _ in 0..<100 { insertion.wrappedValue = true }
        XCTAssertTrue(current)
        XCTAssertEqual(writes, 1)
        insertion.wrappedValue = false
        XCTAssertFalse(current)
        XCTAssertEqual(writes, 2)
    }
}
