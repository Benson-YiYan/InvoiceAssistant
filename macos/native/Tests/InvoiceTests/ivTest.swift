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
    let inputs: [(String, Int, [Int])] = [
        ("办公费", 404685, [13800,203000,4963,3989,5000,4874,14300,41425,6571,4963,45800,46900,9100]),
        ("业务推广费", 678900, [12577,7900,14700,44436,6175,2580,2983,10000,12000,14970,144696,40460,127837,161226,35900,40460]),
        ("业务招待费", 717600, [717600]),
        ("差旅费", 2942600, [300000,299500,500000,156000,546200,369000,350000,148000,12700,210500,50700]),
        ("交通费用", 307474, [88157,5540,10617,10160,193000])
    ]
    var rows = [Invoice]()
    for (category, expectedCents, values) in inputs {
        XCTAssertEqual(values.reduce(0, +), expectedCents)
        for cents in values {
            rows.append(Invoice(id: UUID().uuidString, fileName: "test", amount: Double(cents) / 100, category: category))
        }
    }
    XCTAssertEqual(rows.count, 46)
    XCTAssertEqual(money(rows), "50512.59")
    let url = try exportPDF(rows, proof: true)
    defer { try? FileManager.default.removeItem(at: url) }
    let text = try XCTUnwrap(PDFDocument(url: url)?.string)
    XCTAssertTrue(text.contains("伍万零伍佰壹拾贰元伍角玖分"))
    XCTAssertTrue(text.contains("50512.59"))
    for item in inputs { XCTAssertTrue(text.contains(item.0)) }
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
