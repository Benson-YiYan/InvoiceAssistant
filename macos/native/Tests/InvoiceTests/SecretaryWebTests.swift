import XCTest
@testable import InvoiceAssistant

final class SecretaryWebTests: XCTestCase {
    func testNoNetworkWhenDisabledOrLocalQuestion() async throws {
        for (question, mode, enabled) in [
            ("必须访问 https://localhost", "forbid", true),
            ("联网查 https://localhost", "auto", false),
            ("不联网，直接总结 https://localhost", "auto", true),
            ("从工作区搜索发票，算下总金额", "auto", true)
        ] {
            let result = try await SecretaryWeb.reference(question: question, mode: mode, autoEnabled: enabled)
            XCTAssertTrue(result.context.isEmpty && result.sources.isEmpty && result.warning.isEmpty)
        }
        do {
            _ = try await SecretaryWeb.reference(question: "https://127.0.0.1/foo", mode: "require", autoEnabled: false)
            XCTFail("显式联网不能将被拒绝的访问当作成功")
        } catch { XCTAssertTrue(error.localizedDescription.contains("HTTPS")) }
    }

    func testSearchExcludesInvoiceData() {
        XCTAssertEqual(SecretaryWeb.topic("帮我联网找到国家税务总局全国增值税发票查验平台", manual: true), "国家税务总局全国增值税发票查验平台")
        XCTAssertNil(SecretaryWeb.topic("我的 API key 是 secret-001", manual: true))
        XCTAssertNil(SecretaryWeb.topic("查一下 1 2 3 4 5 6 7 8", manual: true))
        let question = "最新电子发票政策，某某有限公司 12345678901234567890，客户 x@example.com"
        for manual in [true, false] {
            XCTAssertEqual(SecretaryWeb.topic(question, manual: manual), "电子发票 政策")
        }
    }

    func testRejectsPrivateTargetsAndCredentials() throws {
        for url in ["http://example.com", "file:///etc/hosts", "https://localhost", "https://repo.local",
                    "https://192.168.1.1/a", "https://[::1]", "https://2130706433", "https://0x7f.1",
                    "https://u:p@example.com/", "https://example.com:8443", "https://example.com/?token=demo",
                    "https://example.com/?id=0123456789", "https://evil.example\\@localhost/", "https://example.com/\r\n"] {
            XCTAssertThrowsError(try SecretaryWeb.publicURL(url), url)
        }
        XCTAssertEqual(try SecretaryWeb.publicURL("https://example.com/page#part").absoluteString, "https://example.com/page")
        for ip in ["0.0.0.0", "127.20.1.1", "10.0.0.5", "100.64.0.1", "172.16.2.3", "192.168.1.1",
                   "169.254.169.254", "198.18.1.2", "203.0.113.2", "224.0.0.1", "::1", "fe80::1", "fc00::1",
                   "2001:db8::1", "::ffff:127.0.0.1", "2002:7f00:1::1"] {
            XCTAssertFalse(SecretaryWeb.isPublicAddress(ip), ip)
        }
        XCTAssertTrue(SecretaryWeb.isPublicAddress("1.1.1.1"))
        XCTAssertTrue(SecretaryWeb.isPublicAddress("2606:4700:4700::1111"))
    }

    func testWebParsersFilterAndBoundContent() throws {
        let rss = """
        <rss><channel>
        <item><title>本机地址</title><link>https://localhost/</link></item>
        <item><title>公告</title><link>https://example.com/page</link><description>示例 &amp; 摘要</description></item>
        <item><title>重复</title><link>https://example.com/page</link></item>
        </channel></rss>
        """
        let items = try SecretaryWeb.searchItems(Data(rss.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.0.title, "公告")
        XCTAssertEqual(items.first?.1, "示例 & 摘要")
        let html = "<html><head><title>示例</title></head><body>公开正文<script>hidden</script><style>hidden</style><noscript>hidden</noscript></body></html>"
        let page = try SecretaryWeb.pageText(Data(html.utf8), kind: "text/html; charset=utf-8")
        XCTAssertEqual(page.title, "示例")
        XCTAssertEqual(page.body, "公开正文")
        XCTAssertEqual(try SecretaryWeb.pageText(Data(String(repeating: "x", count: 10000).utf8), kind: "text/plain").body.count, 9000)
        XCTAssertThrowsError(try SecretaryWeb.pageText(Data(), kind: "application/octet-stream"))
        XCTAssertThrowsError(try SecretaryWeb.searchItems(Data("<!DOCTYPE rss><rss/>".utf8)))
    }
}
