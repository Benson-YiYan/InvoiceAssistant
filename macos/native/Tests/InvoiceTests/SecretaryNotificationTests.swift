import Foundation
import XCTest
@testable import InvoiceAssistant

final class SecretaryNotificationTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func policy() throws -> SecretaryNotificationPolicy {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "InvoiceNotifications." + UUID().uuidString))
        return SecretaryNotificationPolicy(defaults)
    }

    private func time(_ hour: Int, _ minute: Int = 0) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval((hour * 60 + minute) * 60))
    }

    func testDefaultIsOffAndForegroundAlwaysSuppressesAlerts() throws {
        var p = try policy()
        XCTAssertFalse(p.enabled)
        XCTAssertFalse(p.quiet)
        XCTAssertFalse(p.allows(foreground: false, at: time(12), calendar: utc))
        p.enabled = true
        XCTAssertTrue(p.allows(foreground: false, at: time(23), calendar: utc))
        XCTAssertFalse(p.allows(foreground: true, at: time(12), calendar: utc))
    }

    func testOvernightQuietHoursUseLocalTimeIncludingMidnight() throws {
        var p = try policy()
        p.enabled = true
        p.quiet = true
        XCTAssertTrue(p.allows(foreground: false, at: time(21, 59), calendar: utc))
        XCTAssertFalse(p.allows(foreground: false, at: time(22), calendar: utc))
        XCTAssertFalse(p.allows(foreground: false, at: time(0), calendar: utc))
        XCTAssertFalse(p.allows(foreground: false, at: time(7, 59), calendar: utc))
        XCTAssertTrue(p.allows(foreground: false, at: time(8), calendar: utc))
        var local = utc
        local.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        XCTAssertFalse(p.allows(foreground: false, at: time(14), calendar: local))
        XCTAssertTrue(p.allows(foreground: false, at: time(0), calendar: local))
    }

    func testDaytimeQuietHoursAndEqualTimes() throws {
        var p = try policy()
        p.enabled = true
        p.quiet = true
        p.start = 12 * 60 + 15
        p.end = 13 * 60 + 30
        XCTAssertTrue(p.allows(foreground: false, at: time(12, 14), calendar: utc))
        XCTAssertFalse(p.allows(foreground: false, at: time(12, 15), calendar: utc))
        XCTAssertFalse(p.allows(foreground: false, at: time(13, 29), calendar: utc))
        XCTAssertTrue(p.allows(foreground: false, at: time(13, 30), calendar: utc))
        p.end = p.start
        for hour in 0..<24 {
            XCTAssertFalse(p.allows(foreground: false, at: time(hour), calendar: utc))
        }
    }

    func testOnlyFixedTaskNamesCanAppearInNotifications() {
        XCTAssertEqual(SecretaryNotifications.safeTitle("小秘书已回复"), "小秘书已回复")
        XCTAssertEqual(SecretaryNotifications.safeTitle("发票导入完成：模拟商户 99.00 元"), "后台任务已完成")
        XCTAssertEqual(SecretaryNotifications.safeTitle("机密资料.pdf"), "后台任务已完成")
    }
}
