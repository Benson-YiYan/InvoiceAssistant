import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Only structured events are retained. Never redact by trying to guess which
/// substrings of a raw error message, invoice, prompt or URL might be sensitive.
enum InvoiceLog {
    private static let lock = NSLock()
    static let key = "ia.runtimeLog.v1"
    static let maxRows = 500
    private static let stages = [
        "app": "应用", "ai": "AI 连接", "chat": "小秘书", "import": "导入", "review": "复核",
        "workspace": "工作区", "automation": "自动整理", "rules": "规则", "invoice": "发票",
        "export": "导出", "settings": "设置", "memory": "记忆", "ocr": "文字识别", "watch": "文件夹监听",
        "update": "检查更新", "download": "下载更新", "install": "安装更新", "balance": "账户余额",
        "backup": "备份", "diagnostics": "诊断"
    ]
    private static let actions = [
        "started": "开始", "completed": "完成", "failed": "失败", "cancelled": "已取消", "saved": "已保存",
        "opened": "已打开", "stopped": "已停止", "skipped": "已跳过", "changed": "已更改", "loaded": "已加载",
        "ready": "就绪", "deleted": "已移除"
    ]
    struct Entry: Codable {
        let date: Date
        let event: String
        let detail: String

        init?(_ event: String, detail: String, date: Date = Date()) {
            guard InvoiceLog.label(event) != nil else { return nil }
            self.date = date
            self.event = event
            self.detail = InvoiceLog.safeDetail(detail)
        }

        var line: String? {
            guard let label = InvoiceLog.label(event), date.timeIntervalSince1970.isFinite,
                  (0...4_102_444_800).contains(date.timeIntervalSince1970) else { return nil }
            let facts = InvoiceLog.safeDetail(detail)
            return "\(date.ISO8601Format())  \(label)" + (facts.isEmpty ? "" : " · \(facts)")
        }
    }

    static func label(_ event: String) -> String? {
        guard event.utf8.count < 48 else { return nil }
        let parts = event.components(separatedBy: ".")
        guard parts.count == 2, let stage = stages[parts[0]], let action = actions[parts[1]] else { return nil }
        return invoiceText(stage) + " · " + invoiceText(action)
    }

    static func safeDetail(_ value: String) -> String {
        guard !value.isEmpty, value.utf8.count <= 96,
              value.range(of: #"^(?:HTTP [1-5][0-9]{2}|(?:(?:NSURLErrorDomain|NSCocoaErrorDomain|NSPOSIXErrorDomain|code) |code=)-?[0-9]{1,6}|(?:count|ok|failed|skipped|duplicates|total|errors)=[0-9]{1,6}(?:[,; ]+(?:count|ok|failed|skipped|duplicates|total|errors)=[0-9]{1,6}){0,4})\z"#, options: .regularExpression) != nil
        else { return "" }
        return value
    }

    static func record(_ event: String, detail: String = "") {
        append(event, detail: detail, defaults: .standard)
    }

    static func append(_ event: String, detail: String, defaults: UserDefaults) {
        guard let item = Entry(event, detail: detail) else { return }
        lock.lock()
        defer { lock.unlock() }
        var items = read(defaults)
        items.append(item)
        if let data = try? JSONEncoder().encode(items.suffix(maxRows)) { defaults.set(data, forKey: key) }
    }

    private static func read(_ defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: key), data.count <= 512_000,
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return Array(entries.suffix(maxRows))
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func lines(defaults: UserDefaults = .standard) -> [String] {
        lock.lock()
        let items = read(defaults)
        lock.unlock()
        return items.reversed().compactMap(\.line)
    }

    static func summary() -> String { summary(lines: lines()) }

    static func summary(lines: [String]) -> String {
        var report = ""
        for line in lines {
            let addition = (report.isEmpty ? "" : "\n") + line
            guard report.count + addition.count <= 3000 else { break }
            report += addition
        }
        return report.isEmpty ? invoiceText("暂无运行记录。") : report
    }

    static func report() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let mac = ProcessInfo.processInfo.operatingSystemVersion
        let provider = ["codex": "Codex", "api": "API", "harness": "DeepSeek Harness"][savedAI().provider] ?? "—"
        let short = version.range(of: #"^[0-9]{1,6}(\.[0-9]{1,6}){2}\z"#, options: .regularExpression) == nil ? "—" : version
        return """
        \(invoiceText("发票小秘书")) \(short) · macOS \(mac.majorVersion).\(mac.minorVersion).\(mac.patchVersion)
        \(invoiceText("AI 服务类型")): \(provider)
        \(invoiceText("运行记录（UTC，最新在前，最多 500 条）"))

        """ + lines().joined(separator: "\n")
    }

    /// The archive contains exactly the text shown in the preview, without
    /// user account metadata, other files, or the path of the staging folder.
    static func archive(_ report: String) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        try Data(report.utf8).write(to: dir.appendingPathComponent("diagnostics.txt"), options: .withoutOverwriting)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = dir
        zip.arguments = ["-X", "-q", "diagnostics.zip", "diagnostics.txt"]
        zip.environment = ["PATH": "/usr/bin:/bin"]
        zip.standardError = FileHandle.nullDevice
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: dir.appendingPathComponent("diagnostics.zip"))
    }
}

struct InvoiceDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @LocalState private var report = ""
    @LocalState private var status = ""
    @LocalState private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("运行记录与诊断").font(.title2.bold())
                Spacer()
                Button("刷新") { refresh() }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("下方就是复制和导出的全部内容。只在本机保留最近 500 条记录，不含文件路径、票面、对话、密钥、账户余额或网址。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: report).textSelection(.enabled).font(.system(.callout, design: .monospaced))
                    .lineSpacing(4).padding(12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            if !status.isEmpty { Text(invoiceText(status)).font(.callout) }
            HStack {
                Button("清空记录…", role: .destructive) { clearing = true }
                Spacer()
                Button("复制诊断信息", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    status = NSPasteboard.general.setString(report, forType: .string) ? "已复制。" : "未能复制，请重试。"
                }
                Button("导出诊断包…", systemImage: "archivebox") { export() }
            }
        }
        .padding(22).frame(minWidth: 610, idealWidth: 720, minHeight: 390, idealHeight: 500)
        .onAppear { refresh() }
        .alert("清空所有运行记录？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { InvoiceLog.clear(); refresh() }
        } message: { Text("这不会删除发票、对话、文件或用量记录。已清空的运行记录无法恢复。") }
    }

    private func refresh() { report = InvoiceLog.report(); status = "" }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "InvoiceAssistant-Diagnostics-\(Int(Date().timeIntervalSince1970)).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try InvoiceLog.archive(report).write(to: url, options: .atomic)
            status = "已保存诊断包。"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { status = "未能导出诊断包，请检查保存位置或使用复制功能。" }
    }
}
