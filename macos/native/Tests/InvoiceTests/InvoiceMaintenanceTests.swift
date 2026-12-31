import Foundation
import XCTest
@testable import InvoiceAssistant

final class InvoiceMaintenanceTests: XCTestCase {
    private let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let base = "https://github.com/Benson-YiYan/InvoiceAssistant/releases/download/"

    private func item(_ version: String, draft: Bool = false, beta: Bool = false,
                      size: Int64 = 3, checksum: String? = nil, source: String? = nil) -> [String: Any] {
        let name = "InvoiceAssistant-\(version)-arm64.pkg"
        return ["draft": draft, "prerelease": beta, "body": "  version \(version)  ",
                "assets": [["name": name, "browser_download_url": source ?? base + "v\(version)/" + name,
                            "digest": "sha256:" + (checksum ?? sha), "size": size]]]
    }

    private func feed(_ items: [[String: Any]], current: String = "2.2.0") throws -> InvoiceRelease? {
        try InvoiceRelease.latest(JSONSerialization.data(withJSONObject: items), current: current)
    }

    private func withDirectory(_ operation: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        try operation(dir)
    }

    func testReleaseChoosesHighestStableMacVersionNotFirstRegardlessOfListOrder() throws {
        let items = [item("2.3.1"), item("9.0.0", beta: true), item("3.0.0", draft: true),
                     item("2.10.0"), item("2.9.0"), item("2.8.0")]
        let release = try XCTUnwrap(feed(items))
        XCTAssertEqual(release.version, "2.10.0")
        XCTAssertEqual(release.notes, "version 2.10.0")
        XCTAssertNil(try feed(items, current: "2.10.0"))
        XCTAssertNil(try feed([], current: "4.0.0"))
        XCTAssertThrowsError(try feed(items, current: "开发版"))
        XCTAssertThrowsError(try feed([item("2.5.1"), item("2.5.2", size: 0)]))
        XCTAssertThrowsError(try feed([item("3.0.0", size: 999_999_999)]))
        XCTAssertThrowsError(try feed([item("3.0.0", checksum: "bad")]))
        XCTAssertNil(InvoiceRelease.versionNumbers("1.2.3\n"))
        XCTAssertNil(InvoiceRelease.versionNumbers("01.2.3"))
    }

    func testRejectsUntrustedPackageURLsAndRedirects() throws {
        let release = try XCTUnwrap(feed([item("2.5.0")]))
        let name = release.name
        for bad in ["http://github.com/Benson-YiYan/InvoiceAssistant/releases/download/v2.5.0/" + name,
                    base + "../" + name, base + "v2.5.0/" + name + "?host=x", base + "v2.5.0/input.pkg",
                    base + "%2e%2e/" + name, base + "tag//" + name, base + "tag/" + name + "#ignore",
                    base.replacingOccurrences(of: "github.com/", with: "github.com.test/") + "tag/" + name] {
            XCTAssertThrowsError(try feed([item("2.5.0", source: bad)]), bad)
        }
        XCTAssertTrue(release.acceptsDownload(release.url))
        XCTAssertTrue(release.acceptsDownload(URL(string: "https://release-assets.githubusercontent.com/example?signature=1")))
        for target in ["http://release-assets.githubusercontent.com/file", "https://example.com/file",
                       "https://release-assets.githubusercontent.com.example.com/file",
                       "https://other@objects.githubusercontent.com/file", "https://objects.githubusercontent.com:8080/file"] {
            XCTAssertFalse(release.acceptsDownload(URL(string: target)), target)
        }
    }

    func testPackageSizeDigestAndLinkCheck() throws {
        let release = try XCTUnwrap(feed([item("2.5.0")]))
        try withDirectory { dir in
            let file = dir.appendingPathComponent("fixture.pkg")
            try Data("abc".utf8).write(to: file)
            XCTAssertNoThrow(try release.verify(file))
            let link = dir.appendingPathComponent("alias.pkg")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            XCTAssertThrowsError(try release.verify(link))
            try Data("abd".utf8).write(to: file)
            XCTAssertThrowsError(try release.verify(file))
            try Data("ab".utf8).write(to: file)
            XCTAssertThrowsError(try release.verify(file))
        }
    }

    func testOfficialDownloadFallbackIsBoundToTheFeedAssetID() throws {
        var value = item("2.5.0")
        var assets = try XCTUnwrap(value["assets"] as? [[String: Any]])
        assets[0]["id"] = 42
        value["assets"] = assets
        let release = try XCTUnwrap(feed([value]))
        XCTAssertEqual(release.apiDownloadURL?.absoluteString,
                       "https://api.github.com/repos/Benson-YiYan/InvoiceAssistant/releases/assets/42")
        XCTAssertTrue(release.acceptsDownload(release.apiDownloadURL))
        XCTAssertFalse(release.acceptsDownload(URL(string: "https://api.github.com/repos/Benson-YiYan/InvoiceAssistant/releases/assets/43")))
        XCTAssertFalse(release.acceptsDownload(URL(string: "https://api.github.com/repos/another/repo/releases/assets/42")))
        XCTAssertNil(try XCTUnwrap(feed([item("2.5.0")])).apiDownloadURL)
    }

    func testResumeCheckpointBindsReleaseRequestsTimeAndByteLimits() throws {
        let release = try XCTUnwrap(feed([item("2.5.0")]))
        let now = Date()
        func payload(_ request: NSURLRequest, current: NSURLRequest? = nil, localPath: String? = nil) throws -> Data {
            var data: [String: Any] = ["NSURLSessionResumeOriginalRequest":
                try NSKeyedArchiver.archivedData(withRootObject: request, requiringSecureCoding: true),
                "NSURLSessionResumeInfoTempFileName": "CFNetworkDownload_fixture.tmp"]
            if let current {
                data["NSURLSessionResumeCurrentRequest"] = try NSKeyedArchiver.archivedData(withRootObject: current, requiringSecureCoding: true)
            }
            if let localPath { data["NSURLSessionResumeInfoLocalPath"] = localPath }
            return try PropertyListSerialization.data(fromPropertyList: data, format: .binary, options: 0)
        }
        let raw = try payload(NSURLRequest(url: release.url))
        let good = InvoiceResumeCheckpoint(release: release, data: raw, received: 1, saved: now)
        XCTAssertEqual(try good.validated(for: release, now: now), raw)
        var changed = release
        changed.assetID = 42
        XCTAssertThrowsError(try good.validated(for: changed, now: now))
        XCTAssertThrowsError(try good.validated(for: release, now: now.addingTimeInterval(604_801)))
        XCTAssertThrowsError(try good.validated(for: release, now: now.addingTimeInterval(-1)))
        XCTAssertThrowsError(try InvoiceResumeCheckpoint(release: release, data: raw, received: 4, saved: now).validated(for: release, now: now))
        let bad = try payload(NSURLRequest(url: URL(string: "https://example.com/unrelated")!))
        XCTAssertThrowsError(try InvoiceResumeCheckpoint(release: release, data: bad, received: 1, saved: now).validated(for: release, now: now))
        let redirect = try payload(NSURLRequest(url: release.url), current: NSURLRequest(url: URL(string: "https://example.com/unrelated")!))
        XCTAssertThrowsError(try InvoiceResumeCheckpoint(release: release, data: redirect, received: 1, saved: now).validated(for: release, now: now))
        let external = try payload(NSURLRequest(url: release.url), localPath: "/Users/person/document.pdf")
        XCTAssertThrowsError(try InvoiceResumeCheckpoint(release: release, data: external, received: 1, saved: now).validated(for: release, now: now))
        let request = NSMutableURLRequest(url: release.url)
        request.setValue("sensitive", forHTTPHeaderField: "Authorization")
        let authenticated = try payload(request)
        XCTAssertThrowsError(try InvoiceResumeCheckpoint(release: release, data: authenticated, received: 1, saved: now).validated(for: release, now: now))
    }

    func testInstallReceiptSeparatesInstalledPendingAndIncomplete() {
        let now = Date()
        let pending = InvoiceInstallReceipt(target: "2.5.0", previous: "2.3.0", started: now)
        XCTAssertTrue(pending.message(current: "2.5.0", now: now).contains("2.5.0"))
        XCTAssertTrue(pending.message(current: "2.3.0", now: now).contains("尚未确认"))
        XCTAssertTrue(pending.message(current: "2.3.0", now: now.addingTimeInterval(1_801)).contains("未完成"))
        var complete = pending
        complete.finished = true
        XCTAssertTrue(complete.message(current: "2.3.0", now: now).contains("未完成"))
        XCTAssertFalse(complete.message(current: "2.3.0", now: now).contains("已完成"))
    }

    func testBillingAcceptsOfficialAPIEndpointsOnly() {
        var settings = AppSettings()
        settings.endpoint = "https://api.deepseek.com"
        XCTAssertNil(InvoiceBillingProvider(settings: settings))
        settings.provider = "api"
        for good in ["https://api.deepseek.com", "https://api.deepseek.com:443/v1/", "https://api.deepseek.com/v1/chat/completions"] {
            settings.endpoint = good
            XCTAssertEqual(InvoiceBillingProvider(settings: settings), .deepSeek)
        }
        settings.endpoint = "https://openrouter.ai/api/v1/"
        XCTAssertEqual(InvoiceBillingProvider(settings: settings), .openRouter)
        for bad in ["https://api.deepseek.com.invalid/v1", "https://proxy.example.com/api.deepseek.com",
                    "http://api.deepseek.com", "https://api.deepseek.com:1234/v1", "https://api.deepseek.com/v1?key=x",
                    "https://user@openrouter.ai/api/v1", "https://openrouter.ai/other", "https://api.deepseek.com/%76%31"] {
            settings.endpoint = bad
            XCTAssertNil(InvoiceBillingProvider(settings: settings), bad)
        }
    }

    func testBalanceParsingPreservesDecimalsAndRejectsMalformedBalances() throws {
        let deep = Data(#"{"balance_infos":[{"currency":"CNY","total_balance":"15.19","granted_balance":"5.01","topped_up_balance":"10.18"}]}"#.utf8)
        let account = try XCTUnwrap(InvoiceBillingProvider.deepSeek.parse(deep).first)
        XCTAssertEqual(account.total, Decimal(1519) / 100)
        XCTAssertEqual(account.granted, Decimal(501) / 100)
        XCTAssertEqual(account.toppedUp, Decimal(1018) / 100)
        let router = Data(#"{"data":{"total_credits":3.11,"total_usage":3.35}}"#.utf8)
        XCTAssertEqual(try InvoiceBillingProvider.openRouter.parse(router).first?.total, -Decimal(24) / 100)
        for malformed in [#"{"balance_infos":[]}"#, #"{"balance_infos":[{"currency":"XYZ","total_balance":"4","granted_balance":"1","topped_up_balance":"3"}]}"#,
                          #"{"balance_infos":[{"currency":"CNY","total_balance":"4abc","granted_balance":"1","topped_up_balance":"3"}]}"#] {
            XCTAssertThrowsError(try InvoiceBillingProvider.deepSeek.parse(Data(malformed.utf8)))
        }
        XCTAssertThrowsError(try InvoiceBillingProvider.openRouter.parse(Data(#"{"data":{"total_credits":-1,"total_usage":0}}"#.utf8)))
    }

    func testDiagnosticsNeverPersistRawFieldsAndRevalidateOnRead() throws {
        let suite = "invoice.maintenance." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        InvoiceLog.append("chat.failed", detail: "/Users/person/secret.pdf", defaults: defaults)
        InvoiceLog.append("fake.token", detail: "count=3", defaults: defaults)
        InvoiceLog.append("watch.failed", detail: "code=-1009", defaults: defaults)
        let lines = InvoiceLog.lines(defaults: defaults)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("code=-1009"))
        XCTAssertFalse(lines.joined().contains("secret"))
        let raw = String(decoding: try XCTUnwrap(defaults.data(forKey: InvoiceLog.key)), as: UTF8.self)
        XCTAssertFalse(raw.contains("secret"))
        XCTAssertEqual(InvoiceLog.safeDetail("HTTP 401"), "HTTP 401")
        XCTAssertEqual(InvoiceLog.safeDetail("count=9 failed=1"), "count=9 failed=1")
        for unsafe in ["token=xyz", "HTTP 500\n", "count=3 /path", "code=123456789", "123.45", "https://example.com"] {
            XCTAssertEqual(InvoiceLog.safeDetail(unsafe), "")
        }
        let stored = Data(#"[{"event":"app.started","date":0,"detail":"private data"},{"event":"private.event","date":0,"detail":"count=42"}]"#.utf8)
        defaults.set(stored, forKey: InvoiceLog.key)
        let restored = InvoiceLog.lines(defaults: defaults)
        XCTAssertEqual(restored.count, 1)
        XCTAssertFalse(restored.joined().contains("private"))
        XCTAssertLessThanOrEqual(InvoiceLog.summary(lines: Array(repeating: lines[0], count: 500)).count, 3_000)
    }

    func testDiagnosticArchiveContainsExactlyThePreview() throws {
        let text = "2026-01-10T10:30:00Z  Hello\n诊断测试\n"
        try withDirectory { dir in
            let zip = dir.appendingPathComponent("diagnostic.zip")
            try InvoiceLog.archive(text).write(to: zip)
            let proc = Process(), pipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            proc.arguments = ["-p", zip.path]
            proc.standardOutput = pipe
            try proc.run()
            let extracted = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            XCTAssertEqual(proc.terminationStatus, 0)
            XCTAssertEqual(extracted, Data(text.utf8))
        }
    }

    func testUninstallDefaultsPreserveEverythingAndNeverTargetLegacyDataOrWorkspace() throws {
        try withDirectory { root in
            let fm = FileManager.default
            let workspace = root.appendingPathComponent("workspace", isDirectory: true)
            try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
            for name in ["workspace-v2.json", "assistant-conversations.json", "records.json", "settings.json", "invoice.pdf"] {
                try Data("fixture".utf8).write(to: root.appendingPathComponent(name))
            }
            var options = InvoiceUninstallPlan()
            XCTAssertTrue(try options.files(in: root, workspace: workspace).isEmpty)
            XCTAssertTrue(options.changes.isEmpty)
            options.keepChats = false
            XCTAssertEqual(try options.files(in: root, workspace: workspace).map(\.url.lastPathComponent), ["assistant-conversations.json"])
            options.keepLedger = false
            XCTAssertEqual(try options.files(in: root, workspace: workspace).count, 2)
            XCTAssertThrowsError(try options.files(in: root, workspace: root))
            let chat = root.appendingPathComponent("assistant-conversations.json")
            try fm.removeItem(at: chat)
            try fm.createSymbolicLink(at: chat, withDestinationURL: root.appendingPathComponent("records.json"))
            XCTAssertThrowsError(try options.files(in: root, workspace: workspace))
        }
    }

    func testUninstallPreferencesAreIndependentOfUsageLogKeychainAndNotes() throws {
        let suite = "invoice.uninstall." + UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let fixtures = ["ia.language", "ia.apiUsage.v1", InvoiceLog.key, "ia.memory", "ia.instructions",
                        "InvoiceAssistant.v2.ai.keyEndpoint", "invoice.secretary.workspace.location", "otherApp"]
        for key in fixtures { d.set("fixture", forKey: key) }
        var options = InvoiceUninstallPlan()
        XCTAssertTrue(options.preferenceKeys(in: d).isEmpty)
        options.keepPreferences = false
        XCTAssertEqual(Set(options.preferenceKeys(in: d)).intersection(fixtures), ["ia.language"])
        options.keepLog = false
        options.keepUsage = false
        XCTAssertEqual(Set(options.preferenceKeys(in: d)).intersection(fixtures), ["ia.language", "ia.apiUsage.v1", InvoiceLog.key])
    }
}
