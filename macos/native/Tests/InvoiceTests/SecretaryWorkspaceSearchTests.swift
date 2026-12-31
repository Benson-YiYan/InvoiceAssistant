import XCTest
@testable import InvoiceAssistant

final class SecretaryWorkspaceSearchTests: XCTestCase {
    private typealias Index = SecretaryWorkspaceIndex

    private func workspace() throws -> SecretaryDirectory {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = SecretaryDirectory(root: root)
        try directory.ensure()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return directory
    }

    @discardableResult private func write(_ name: String, _ text: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    func testQuestionFindsNestedNamesPathsAndTextWithoutMixingDuplicateNames() throws {
        let directory = try workspace()
        for city in ["广州", "中山"] {
            try directory.create(city, in: directory.root)
            try write("差旅标准.md", "\(city)的规定", in: directory.root.appendingPathComponent(city))
        }
        try write("说明.txt", "餐饮限额为 385.70 元。", in: directory.root)
        try write("PriceList.CSV", "name,price", in: directory.root)
        let question = "帮我找到广州的差旅标准，核对一下"
        let index = try Index.load(directory, question: question)
        let ordered = Index.Query(question).rank(index.items)
        XCTAssertEqual(ordered.first?.id, "广州/差旅标准.md")
        XCTAssertEqual(Index.Query("请引用中山/差旅标准.md").rank(index.items).first?.id, "中山/差旅标准.md")
        XCTAssertEqual(Index.Query("请查找餐饮限额").rank(index.items).map(\.id), ["说明.txt"])
        XCTAssertEqual(Index.Query("385.70").rank(index.items).map(\.id), ["说明.txt"])
        XCTAssertEqual(Index.Query("pricelist").rank(index.items).map(\.id), ["PriceList.CSV"])
        XCTAssertTrue(Index.Query("绿化采购").rank(index.items).isEmpty)
        XCTAssertEqual(Index.Query("").rank(index.items).count, 4)
        XCTAssertTrue(Index.Query("请帮我搜索工作区文件").isEmpty)
        let ids = Set(ordered.map(\.id))
        XCTAssertEqual(ids, ["广州/差旅标准.md", "中山/差旅标准.md"])
        XCTAssertEqual(Set(try index.selectedURLs(ids).map { directory.relativePath($0) ?? "" }), ids)
    }

    func testEmptyUnsupportedHiddenAndLinkedFilesCannotBecomeCandidates() throws {
        let directory = try workspace(), other = try workspace()
        XCTAssertTrue(try Index.load(directory, question: "").items.isEmpty)
        let outside = try write("外部.txt", "外部内容", in: other.root)
        try FileManager.default.createSymbolicLink(at: directory.root.appendingPathComponent("外部.txt"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: directory.root.appendingPathComponent("子目录"), withDestinationURL: other.root)
        try write(".隐藏.txt", "不应读取", in: directory.root)
        try write("应用.command", "不应读取", in: directory.root)
        try write("空白.txt", "", in: directory.root)
        let index = try Index.load(directory, question: outside.path)
        XCTAssertTrue(index.items.isEmpty)
        for path in ["../外部.txt", outside.path, "外部.txt", "子目录/外部.txt", ".隐藏.txt", "应用.command"] {
            XCTAssertThrowsError(try index.selectedURLs([path]))
        }
        XCTAssertThrowsError(try index.selectedURLs([]))
    }

    func testSamplingIsBoundedAndNeverExtractsBinaryFilesAutomatically() throws {
        let directory = try workspace()
        for i in 0..<16 {
            try write("示例\(i).txt", String(repeating: "a", count: Index.sampleBytes + 1) + "此处不应采样", in: directory.root)
        }
        for ext in ["pdf", "docx", "png"] { try write("二进制.\(ext)", "此处不应采样", in: directory.root) }
        let index = try Index.load(directory, question: "示例15.txt")
        XCTAssertEqual(index.items.count, 19)
        XCTAssertEqual(index.items.first?.name, "示例15.txt")
        XCTAssertEqual(index.items.filter { !$0.excerpt.isEmpty }.count, Index.sampleCount)
        XCTAssertTrue(index.items.allSatisfy { $0.excerpt.utf8.count <= Index.sampleBytes })
        XCTAssertTrue(index.items.filter { !$0.name.hasSuffix(".txt") }.allSatisfy { $0.excerpt.isEmpty })
        XCTAssertTrue(Index.Query("此处不应采样").rank(index.items).isEmpty)
        XCTAssertEqual(Index.choose(index.items, limit: 3).count, 3)
        XCTAssertEqual(Index.choose(index.items).count, 10)
        XCTAssertThrowsError(try index.selectedURLs(Set(index.items.prefix(11).map(\.id))))
        let large = (0..<5).map { Index.Item(id: "\($0).txt", size: 20 * 1024 * 1024, modified: nil) }
        XCTAssertEqual(Index.choose(large), ["0.txt", "1.txt"])
    }

    func testPreviewAndSelectionRevalidateAfterMovingOrReplacingAFile() async throws {
        let directory = try workspace(), other = try workspace()
        let original = try write("报销.txt", "本机预览", in: directory.root)
        let outside = try write("其他.txt", "其他资料", in: other.root)
        let index = try Index.load(directory, question: "报销")
        let item = try XCTUnwrap(index.items.first)
        let preview = try await index.preview(item)
        XCTAssertEqual(preview, "本机预览")
        XCTAssertEqual(try index.selectedURLs([item.id]).map(\.path), [original.path])
        try directory.rename(original, to: "已移走.txt")
        XCTAssertThrowsError(try index.selectedURLs([item.id]))
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: outside)
        XCTAssertThrowsError(try index.selectedURLs([item.id]))
        do {
            _ = try await index.preview(item)
            XCTFail("不得预览替换进来的链接")
        } catch { XCTAssertTrue(error.localizedDescription.contains("刷新")) }
    }
}
