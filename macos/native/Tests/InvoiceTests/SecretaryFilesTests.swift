import XCTest
import PDFKit
@testable import InvoiceAssistant

final class SecretaryFilesTests: XCTestCase {
    private func temporaryDirectory() throws -> SecretaryDirectory {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = SecretaryDirectory(root: folder)
        try workspace.ensure()
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return workspace
    }

    private func xmlPart(_ path: String, in archive: URL) throws -> String {
        let unzip = Process(), pipe = Pipe()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", archive.path, path]
        unzip.standardOutput = pipe
        try unzip.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertTrue(XMLParser(data: data).parse(), "XML 结构无效：\(path)")
        return String(decoding: data, as: UTF8.self)
    }

    func testWorkspaceNeverOverwritesAndRejectsPathEscapes() throws {
        let a = try temporaryDirectory(), b = try temporaryDirectory()
        try a.create("批次", in: a.root)
        let sub = a.root.appendingPathComponent("批次", isDirectory: true)
        let first = try a.generate(.init(name: "明细.txt", content: "甲"), in: sub)
        let second = try a.generate(.init(name: "明细.txt", content: "乙"), in: sub)
        XCTAssertNotEqual(first.path, second.path)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "甲")
        XCTAssertEqual(a.relativePath(first), "批次/明细.txt")
        XCTAssertEqual(a.resolve("批次/明细.txt")?.path, first.path)
        XCTAssertNil(a.resolve("../明细.txt"))
        XCTAssertNil(a.resolve("/批次/明细.txt"))
        XCTAssertNil(a.resolve("批次/../批次/明细.txt"))
        for name in ["../escape.pdf", "/outside.md", ".hidden.txt", "file.app", "file.exe", "a\\b.csv", "bad\u{202e}.pdf"] {
            XCTAssertThrowsError(try a.generate(.init(name: name, content: "无效文件")))
        }
        let outside = try b.generate(.init(name: "outside.txt", content: "outside"))
        try FileManager.default.createSymbolicLink(at: a.root.appendingPathComponent("alias.txt"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: a.root.appendingPathComponent("aliasDir", isDirectory: true), withDestinationURL: b.root)
        XCTAssertNil(a.resolve("alias.txt"))
        XCTAssertNil(a.resolve("aliasDir/outside.txt"))
        XCTAssertThrowsError(try a.generate(.init(name: "outside.txt", content: "覆盖"), in: a.root.appendingPathComponent("aliasDir")))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside")
        XCTAssertEqual(Set(try a.files().map(\.standardizedFileURL.path)), Set([first.standardizedFileURL.path, second.standardizedFileURL.path]))
    }

    func testOfficeAndPDFAttachmentRoundTrip() async throws {
        let workspace = try temporaryDirectory()
        let docx = try workspace.generate(.init(name: "说明.docx", content: "# 交通费用\n甲 & 乙 <明细> 145.23"))
        let xlsx = try workspace.generate(.init(name: "明细.xlsx", content: "票号\t金额\t备注\n01234567890123456789\t145.23\t=A1"))
        let pdf = try workspace.generate(.init(name: "核对.pdf", content: String(repeating: "报销资料 145.23\n", count: 105)))
        XCTAssertEqual(try Data(contentsOf: docx).prefix(2), Data("PK".utf8))
        XCTAssertEqual(try Data(contentsOf: xlsx).prefix(2), Data("PK".utf8))
        XCTAssertGreaterThan(try XCTUnwrap(PDFDocument(url: pdf)).pageCount, 1)
        let context = try await SecretaryFiles.context(for: [docx, xlsx, pdf])
        let files = try JSONDecoder().decode([[String: String]].self, from: Data(context.utf8))
        XCTAssertEqual(files.count, 3)
        XCTAssertTrue(files[0]["text"]?.contains("甲 & 乙 <明细>") == true)
        XCTAssertTrue(files[1]["text"]?.contains("01234567890123456789\t145.23\t=A1") == true)
        XCTAssertTrue(files[2]["text"]?.contains("145.23") == true)
    }

    func testInvoiceSpreadsheetStoresAmountsAsNumbersAndIdentifiersAsText() throws {
        let workspace = try temporaryDirectory()
        let rows = [
            Invoice(id: "1", fileName: "a.pdf", vendor: "甲 & 乙", invoiceNo: "00123456789012345678", amount: 155.30, summary: "=X99"),
            Invoice(id: "2", fileName: "b.pdf", invoiceNo: "12345678", amount: -10.00),
            Invoice(id: "3", fileName: "c.pdf", amount: nil)
        ]
        let file = try workspace.generate(invoiceSpreadsheet(rows))
        let sheet = try xmlPart("xl/worksheets/sheet1.xml", in: file)
        XCTAssertTrue(sheet.contains(#"r="C2" t="inlineStr""#))
        XCTAssertTrue(sheet.contains("00123456789012345678"))
        XCTAssertTrue(sheet.contains(#"r="C3" t="inlineStr""#))
        XCTAssertTrue(sheet.contains(#"r="E2" t="n" s="1"><v>155.30</v>"#))
        XCTAssertTrue(sheet.contains(#"r="E3" t="n" s="1"><v>-10.00</v>"#))
        XCTAssertTrue(sheet.contains(#"r="E5" t="n" s="1"><v>145.30</v>"#))
        XCTAssertTrue(sheet.contains("1 张缺少金额"))
        XCTAssertTrue(sheet.contains("甲 &amp; 乙"))
        XCTAssertTrue(sheet.contains("=X99"))
        XCTAssertFalse(sheet.contains("<f>"))
        XCTAssertTrue(try xmlPart("xl/styles.xml", in: file).contains(#"numFmtId="4""#))
    }

    func testPresentationCanBeReferencedAgainAndChecksPageLimits() async throws {
        let workspace = try temporaryDirectory()
        let presentation = try workspace.generate(.init(name: "复核.pptx", content: "# 甲 & 乙\n- 描述 <明细>\n---\n# 待核实\n• 文件未提供"))
        let manifest = try xmlPart("ppt/presentation.xml", in: presentation)
        XCTAssertEqual(manifest.components(separatedBy: "<p:sldId ").count - 1, 2)
        for part in ["ppt/slideMasters/slideMaster1.xml", "ppt/slideLayouts/slideLayout1.xml", "ppt/theme/theme1.xml",
                     "ppt/slides/slide1.xml", "ppt/slides/slide2.xml", "ppt/_rels/presentation.xml.rels"] {
            XCTAssertFalse(try xmlPart(part, in: presentation).contains("TargetMode=\"External\""))
        }
        let context = try await SecretaryFiles.context(for: [presentation])
        let files = try JSONDecoder().decode([[String: String]].self, from: Data(context.utf8))
        let text = try XCTUnwrap(files.first?["text"])
        XCTAssertTrue(text.contains("幻灯片 1\n甲 & 乙"))
        XCTAssertTrue(text.contains("描述 <明细>"))
        XCTAssertTrue(text.contains("幻灯片 2\n待核实"))
        XCTAssertTrue(text.contains("文件未提供"))
        XCTAssertThrowsError(try workspace.generate(.init(name: "空白.pptx", content: "---")))
        XCTAssertThrowsError(try workspace.generate(.init(name: "超页.pptx", content: String(repeating: "标题\n---\n", count: 41))))
        XCTAssertThrowsError(try workspace.generate(.init(name: "长标题.pptx", content: String(repeating: "字", count: 66))))
    }

    func testWorkspaceRelocationDoesNotIncludeOtherFilesOrChangeOriginal() throws {
        let workspace = try temporaryDirectory(), parent = try temporaryDirectory()
        let original = try workspace.generate(.init(name: "附件.txt", content: "档案"))
        _ = try parent.generate(.init(name: "其他.txt", content: "未选择的资料"))
        XCTAssertThrowsError(try workspace.relocate(to: workspace.root))
        let copy = SecretaryDirectory(root: try workspace.relocate(to: parent.root))
        XCTAssertThrowsError(try workspace.relocate(to: parent.root))
        XCTAssertEqual(try copy.files().map(\.lastPathComponent), ["附件.txt"])
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "档案")
        XCTAssertNil(copy.resolve("../其他.txt"))
    }

    func testCSVAndReferenceLimits() async throws {
        let workspace = try temporaryDirectory()
        let file = try workspace.generate(.init(name: "款项.csv", content: "金额,项目,备注\n-12.5,\"A,B\",\"=SUM(1,2)\""))
        let value = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(value.contains("\"-12.5\",\"A,B\",\"'=SUM(1,2)\""))
        XCTAssertThrowsError(try workspace.generate(.init(name: "broken.csv", content: "\"oops")))
        XCTAssertThrowsError(try workspace.generate(.init(name: "big.md", content: String(repeating: "a", count: 160_001))))
        do {
            _ = try await SecretaryFiles.context(for: Array(repeating: file, count: 11))
            XCTFail("不能引用超过 10 份附件")
        } catch { XCTAssertTrue(error.localizedDescription.contains("10")) }
    }
}
