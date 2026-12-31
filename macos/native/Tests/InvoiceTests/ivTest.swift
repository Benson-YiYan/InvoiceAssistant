import XCTest
import PDFKit
@testable import InvoiceAssistant

final class InvoiceTests: XCTestCase {
 func testChatProposalValidation() throws {
    let answer = try parseInvoiceChatReply(#"{"message":"可以分类[mail.body]","categories":{"a":"办公费"},"action":"proof"}"#, rowIDs:["a"])
    XCTAssertEqual(answer.message,"可以分类")
    XCTAssertEqual(answer.categories,["a":"办公费"])
    XCTAssertEqual(answer.action,"proof")
    XCTAssertThrowsError(try parseInvoiceChatReply(#"{"message":"分类","categories":{"outside":"办公费"}}"#,rowIDs:["a"]))
    XCTAssertThrowsError(try parseInvoiceChatReply(#"{"message":"分类","categories":{"a":"未知"}}"#,rowIDs:["a"]))
    XCTAssertThrowsError(try parseInvoiceChatReply(#"{"message":"操作","categories":{},"action":"delete"}"#,rowIDs:["a"]))
 }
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
 func testFinalReimbursementTotals() throws {
    let groups = ["办公费", "业务推广费", "业务招待费", "差旅费", "交通费用"]
    var rows = groups.flatMap { category in
        (0..<10).map { _ in Invoice(id: UUID().uuidString, fileName: "test", amount: 1001.01, category: category) }
    }
    rows.append(Invoice(id: UUID().uuidString, fileName: "test", amount: 0.05, category: "交通费用"))
    XCTAssertEqual(rows.count, 51)
    XCTAssertEqual(money(rows), "50050.55")
    let url = try exportPDF(rows, proof: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let text = try XCTUnwrap(PDFDocument(url: url)?.string)
    XCTAssertTrue(text.contains("伍万零伍拾元伍角伍分"))
    XCTAssertTrue(text.contains("50050.55"))
    XCTAssertTrue(text.contains("10010.10"))
    XCTAssertTrue(text.contains("10010.15"))
    for category in groups { XCTAssertTrue(text.contains(category)) }
 }
 func testClassificationRules() {
    XCTAssertEqual(classifyInvoice("*餐饮服务*餐费\n名称：示例购买方\n名称：广州示例酒家有限公司"), "业务推广费")
    XCTAssertEqual(classifyInvoice("*餐饮服务*餐费\n名称：示例购买方\n名称：深圳市示例餐厅有限公司"), "差旅费")
    XCTAssertEqual(classifyInvoice("*客运服务*网约车\n价税合计 20.00"), "交通费用")
    XCTAssertEqual(classifyInvoice("*纸制品*纸巾\n*食品*水果\n*纸制品*卫生纸"), "办公费")
    XCTAssertEqual(classifyInvoice("*食品*水果\n*食品*饮料\n*纸制品*纸巾"), "业务推广费")
    XCTAssertEqual(classifyInvoice("*服装*上衣"), "其他")
    XCTAssertEqual(standardFolderID("差旅费"), "standard-travel")
 }
}
