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
 func testFinalReimbursementTotals() throws {
    let inputs: [(String, Decimal, [Decimal])] = [
        ("办公费", 4046.85, [138,2030,49.63,39.89,50,48.74,143,414.25,65.71,49.63,458,469,91]),
        ("业务推广费", 6789, [125.77,79,147,444.36,61.75,25.80,29.83,100,120,149.70,1446.96,404.60,1278.37,1612.26,359,404.60]),
        ("业务招待费", 7176, [7176]),
        ("差旅费", 29426, [3000,2995,5000,1560,5462,3690,3500,1480,127,2105,507]),
        ("交通费用", 3074.74, [881.57,55.40,106.17,101.60,1930])
    ]
    var rows = [Invoice]()
    for (category, expected, values) in inputs {
        XCTAssertEqual(values.reduce(Decimal.zero) { $0 + $1 }, expected)
        for value in values {
            rows.append(Invoice(id: UUID().uuidString, fileName: "test", amount: NSDecimalNumber(decimal: value).doubleValue, category: category))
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
    XCTAssertEqual(classifyInvoice("*餐饮服务*餐费\n名称：广州示例酒家有限公司"), "业务推广费")
    XCTAssertEqual(classifyInvoice("*餐饮服务*餐费\n名称：深圳市示例餐厅有限公司"), "差旅费")
    XCTAssertEqual(classifyInvoice("*客运服务*网约车\n价税合计 20.00"), "交通费用")
    XCTAssertEqual(classifyInvoice("*纸制品*纸巾\n*食品*水果\n*纸制品*卫生纸"), "办公费")
    XCTAssertEqual(classifyInvoice("*食品*水果\n*食品*饮料\n*纸制品*纸巾"), "业务推广费")
    XCTAssertEqual(classifyInvoice("*服装*上衣"), "其他")
    XCTAssertEqual(standardFolderID("差旅费"), "standard-travel")
 }
}
