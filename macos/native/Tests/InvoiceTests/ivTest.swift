import XCTest
import PDFKit
@testable import InvoiceAssistant

final class InvoiceTests: XCTestCase {
 func testParsingAndDuplicate() throws {
    let r = parseInvoiceText("""
    发票号码：12345678901234567890
    开票日期：2026年01月02日
    名称：示例单位
    名称：
    123456789012345678
    销
    售
    方
    广州示例餐厅
    *餐饮服务*餐费
    价税合计（小写）￥15.36
    """,url: URL(fileURLWithPath:"/tmp/synthetic.pdf"))
    XCTAssertEqual(r.category,"业务推广费")
    XCTAssertEqual(r.amount,15.36)
    XCTAssertEqual(r.invoiceNo,"12345678901234567890")
    XCTAssertEqual(r.date,"2026-01-02")
    var copy = r; copy.id = "2";copy.filePath = ""
    XCTAssertTrue(duplicate(copy,[r]))
    XCTAssertThrowsError(try exportPDF([r,copy],proof:true))
 }
 func testProof() throws {
    let rows = [0.10,0.20,100.01].map { Invoice(id:UUID().uuidString,fileName:"test",amount:$0,category:"办公费") }
    XCTAssertEqual(money(rows),"100.31")
    let url=try exportPDF(rows,proof:true)
    defer { try? FileManager.default.removeItem(at:url) }
    let doc=try XCTUnwrap(PDFDocument(url:url))
    XCTAssertEqual(doc.pageCount,1)
    XCTAssertTrue(doc.string?.contains("壹佰元叁角壹分")==true)
 }
}
