import AppKit
import SwiftUI
import UserNotifications

struct SecretaryNotificationPolicy {
    static let enabledKey = "ia.notifications.enabled"
    static let quietKey = "ia.notifications.quiet"
    static let startKey = "ia.notifications.quietStart"
    static let endKey = "ia.notifications.quietEnd"
    static let defaultStart = 22 * 60
    static let defaultEnd = 8 * 60

    var enabled: Bool
    var quiet: Bool
    var start: Int
    var end: Int

    init(_ defaults: UserDefaults = .standard) {
        enabled = defaults.bool(forKey: Self.enabledKey)
        quiet = defaults.bool(forKey: Self.quietKey)
        start = defaults.object(forKey: Self.startKey) as? Int ?? Self.defaultStart
        end = defaults.object(forKey: Self.endKey) as? Int ?? Self.defaultEnd
    }

    func allows(foreground: Bool, at date: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Bool {
        guard enabled, !foreground else { return false }
        guard quiet else { return true }
        guard (0..<1440).contains(start), (0..<1440).contains(end), start != end else { return false }
        let time = calendar.dateComponents([.hour, .minute], from: date)
        guard let hour = time.hour, let minute = time.minute else { return false }
        let now = hour * 60 + minute
        // The start is quiet; the end is the first minute when alerts resume.
        return start < end ? (now < start || now >= end) : (now >= end && now < start)
    }
}

enum SecretaryNotifications {
    private static let headings = ["小秘书已回复", "AI 复核完成", "发票导入完成", "文件生成完成", "批量整理完成"]
    @MainActor static func install() {
        guard isApp, !invoiceLaunchCheck else { return }
        UNUserNotificationCenter.current().delegate = InvoiceNotificationDelegate.shared
    }
    // Never let a filename, model reply, merchant, amount or error reach the lock screen.
    static func safeTitle(_ value: String) -> String {
        headings.first { key in key == value || ["en", "es", "en-GB"].contains { invoiceText(key, $0) == value } } ?? "后台任务已完成"
    }

    static var isApp: Bool { Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil }

    @MainActor private static var shouldPost: Bool {
        let foreground = NSApp.isActive && NSApp.windows.contains {
            ($0.isMainWindow || $0.isKeyWindow) && $0.isVisible && !$0.isMiniaturized
        }
        return SecretaryNotificationPolicy().allows(foreground: foreground)
    }

    @MainActor static func finished(_ title: String) {
        guard isApp, shouldPost else { return }
        let heading = safeTitle(title)
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional, shouldPost else { return }
            let content = UNMutableNotificationContent()
            content.title = invoiceText(heading)
            content.body = invoiceText("打开「发票小秘书」查看结果。")
            content.userInfo = ["page": heading == "小秘书已回复" || heading == "文件生成完成" ? WorkspacePage.assistant.rawValue : WorkspacePage.reports.rawValue]
            content.sound = .default
            let notification = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            try? await center.add(notification)
        }
    }
}

private final class InvoiceNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = InvoiceNotificationDelegate()
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let page = response.notification.request.content.userInfo["page"] as? String ?? WorkspacePage.reports.rawValue
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            for window in NSApp.windows where window.contentView != nil { window.makeKeyAndOrderFront(nil) }
            NotificationCenter.default.post(name: .init("ia.navigate"), object: page)
        }
        completionHandler()
    }
}

struct SecretaryNotificationSettings: View {
    @AppStorage(SecretaryNotificationPolicy.enabledKey) private var enabled = false
    @AppStorage(SecretaryNotificationPolicy.quietKey) private var quiet = false
    @AppStorage(SecretaryNotificationPolicy.startKey) private var start = SecretaryNotificationPolicy.defaultStart
    @AppStorage(SecretaryNotificationPolicy.endKey) private var end = SecretaryNotificationPolicy.defaultEnd
    @LocalState private var requesting = false
    @LocalState private var notice = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        WorkspaceCard("通知与免打扰") {
            Toggle("后台任务完成通知", isOn: Binding(get: { enabled }, set: changeNotifications))
                .accessibilityIdentifier("secretary-notifications")
                .disabled(requesting)
            Text("仅在窗口不在前台时提醒，不显示发票信息或对话内容。")
                .font(.callout).foregroundStyle(.secondary)
            if requesting { Text("正在等待系统授权…").font(.callout).foregroundStyle(.secondary) }
            if !notice.isEmpty { Text(notice).font(.callout).foregroundStyle(.orange) }
            Toggle("启用免打扰时间", isOn: $quiet)
            if quiet {
                HStack(spacing: 20) {
                    DatePicker("开始时间", selection: clock($start), displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: clock($end), displayedComponents: .hourAndMinute)
                }
                // Only hours and minutes are stored. A fixed time zone for the picker
                // keeps every time selectable even on a daylight-saving transition day.
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
                Text(start == end ? "起止时间相同，全天免打扰。" :
                     "按电脑本地时间生效，支持跨午夜。期间任务照常运行，静音通知不补发。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: phase) {
            guard phase == .active, enabled, !requesting, SecretaryNotifications.isApp else { return }
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !Task.isCancelled, enabled, !requesting else { return }
            notice = (status == .authorized || status == .provisional) ? "" : deniedMessage
        }
    }

    private var deniedMessage: String { "请在「系统设置 → 通知 → 发票小秘书」中允许通知，再开启提醒。" }

    private func changeNotifications(_ value: Bool) {
        notice = ""
        guard value else { enabled = false; return }
        guard SecretaryNotifications.isApp else { notice = "请从安装好的 Mac 应用开启通知。"; return }
        guard !requesting else { return }
        requesting = true
        // Only a deliberate off → on action may cause the system permission prompt.
        Task { @MainActor in
            defer { requesting = false }
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                enabled = granted
                if !granted { notice = deniedMessage }
            } catch {
                enabled = false
                notice = "未能开启系统通知，请在系统设置中检查通知权限。"
            }
        }
    }

    private func clock(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: {
            Date(timeIntervalSinceReferenceDate: Double(min(1439, max(0, minutes.wrappedValue))) * 60)
        }, set: { date in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            minutes.wrappedValue = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        })
    }
}
