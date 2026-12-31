import SwiftUI
import ServiceManagement

/// AppKit can report the existing insertion state while SwiftUI updates the
/// scene. Rewriting the same AppStorage value feeds back into the app graph.
func invoiceMenuInsertionBinding(_ state: Binding<Bool>) -> Binding<Bool> {
    Binding(get: { state.wrappedValue }, set: { value in
        guard state.wrappedValue != value else { return }
        state.wrappedValue = value
    })
}

@MainActor private func activateInvoiceWindow(_ open: OpenWindowAction, page: WorkspacePage? = nil, inbox: Bool = false) {
    open(id: "main")
    NSApp.activate(ignoringOtherApps: true)
    DispatchQueue.main.async {
        if inbox { NotificationCenter.default.post(name: .init("ia.openInbox"), object: nil) }
        else if let page { NotificationCenter.default.post(name: .init("ia.navigate"), object: page.rawValue) }
    }
}

struct InvoiceCommands: Commands {
    @Environment(\.openWindow) private var open
    let language: String
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(invoiceText("检查更新", language) + "…") {
                activateInvoiceWindow(open, page: .general)
                InvoiceUpdater.shared.check(manual: true)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button(invoiceText("个性化设置", language) + "…") {
                activateInvoiceWindow(open, page: .personal)
            }.keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu(invoiceText("前往", language)) {
            ForEach(Array(WorkspacePage.allCases.enumerated()), id: \.element.id) { index, page in
                Button(invoiceText(page.rawValue, language)) { activateInvoiceWindow(open, page: page) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .command)
            }
        }
        CommandGroup(replacing: .help) {
            Button(invoiceText("开始使用指南", language)) {
                activateInvoiceWindow(open)
                DispatchQueue.main.async { NotificationCenter.default.post(name: InvoiceOnboarding.show, object: nil) }
            }
        }
    }
}

struct InvoiceMenu: View {
    @ObservedObject var store: Store
    @ObservedObject private var updater = InvoiceUpdater.shared
    @Environment(\.openWindow) private var open
    var body: some View {
        Button("显示发票小秘书") { activateInvoiceWindow(open) }
        Button("小秘书") { activateInvoiceWindow(open, page: .assistant) }
        Button("发票工作台") { activateInvoiceWindow(open, page: .reports) }
        Button("逐笔核对") { activateInvoiceWindow(open, page: .mailAgent) }
        Divider()
        Button("自动收票设置…") { activateInvoiceWindow(open, inbox: true) }
        if !store.watchSources.isEmpty {
            Menu("收票目录状态") {
                ForEach(store.watchSources, id: \.directory) { source in
                    Menu(URL(fileURLWithPath: source.directory).lastPathComponent) {
                        Text(source.directory)
                        Text(invoiceText(source.enabled ? "正在自动收票" : "自动收票已暂停"))
                        Text(invoiceText("检查间隔") + "：\(source.safeInterval) " + invoiceText("秒"))
                        Text(invoiceText("最近检查") + "：" + (source.lastChecked?.formatted(date: .abbreviated, time: .shortened) ?? invoiceText("尚未检查")))
                        Button("打开收票目录") { NSWorkspace.shared.open(URL(fileURLWithPath: source.directory, isDirectory: true)) }
                        Button("查看收票设置") { activateInvoiceWindow(open, inbox: true) }
                    }
                }
            }
        }
        Toggle("自动收票", isOn: Binding(get: { store.watchEnabled }, set: { store.setWatchEnabled($0) }))
            .disabled(store.watchDirectory.isEmpty || store.blocked || store.scanRunning || store.busy)
        Button("立即扫描收票目录") { Task { await store.scanInbox(includeExisting: false) } }
            .disabled(store.watchDirectory.isEmpty || store.blocked || store.scanRunning || store.busy)
        if !store.scanStatus.isEmpty { Text(store.scanStatus) }
        Button("预览历史收票…") { activateInvoiceWindow(open, inbox: true) }
        Button("打开工作区", systemImage: "folder") {
            do { try SecretaryFiles.workspace.ensure(); NSWorkspace.shared.open(SecretaryFiles.root) }
            catch { store.note = error.localizedDescription }
        }
        Toggle("后台任务完成通知", isOn: Binding(get: {
            UserDefaults.standard.bool(forKey: SecretaryNotificationPolicy.enabledKey)
        }, set: { enabled in
            if enabled { activateInvoiceWindow(open, page: .personal) }
            else { UserDefaults.standard.set(false, forKey: SecretaryNotificationPolicy.enabledKey) }
        }))
        Divider()
        Button("个性化设置") { activateInvoiceWindow(open, page: .personal) }
        Button("开始使用指南") {
            activateInvoiceWindow(open)
            DispatchQueue.main.async { NotificationCenter.default.post(name: InvoiceOnboarding.show, object: nil) }
        }
        Button(updater.available == nil ? invoiceText("检查更新") : invoiceText("查看可用更新")) {
            activateInvoiceWindow(open, page: .general)
            if updater.available == nil { updater.check(manual: true) }
        }.disabled(updater.installing)
        Button("退出发票小秘书") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct InvoiceStartupControls: View {
    @AppStorage("ia.menuBar") private var menu = false
    @LocalState private var status = SMAppService.mainApp.status
    @LocalState private var error = ""
    @LocalState private var busy = false
    var body: some View {
        Toggle("在菜单栏显示发票小秘书", isOn: $menu)
        Toggle("登录 Mac 时自动打开", isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: setLogin))
            .disabled(busy)
        if status == .requiresApproval {
            Button("在系统设置中允许登录项") { SMAppService.openSystemSettingsLoginItems() }
        }
        if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.callout) }
        Text("菜单栏可随时打开工作台、暂停收票或手动扫描。关闭窗口后仍可使用；按 ⌘Q 完全退出。")
            .font(.callout).foregroundStyle(.secondary)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                status = SMAppService.mainApp.status
            }
    }
    private func setLogin(_ enabled: Bool) {
        busy = true; error = ""
        Task { @MainActor in
            defer { status = SMAppService.mainApp.status; busy = false }
            do {
                if enabled { try SMAppService.mainApp.register() }
                else { try await SMAppService.mainApp.unregister() }
            } catch { self.error = "登录项设置失败：" + error.localizedDescription }
        }
    }
}

func invoiceText(_ key: String, _ locale: String? = nil) -> String {
    let language = locale ?? UserDefaults.standard.string(forKey: "ia.interfaceLanguage") ?? "zh-Hans"
    guard language != "zh-Hans", let path = Bundle.main.path(forResource: language, ofType: "lproj"),
          let bundle = Bundle(path: path) else { return key }
    return bundle.localizedString(forKey: key, value: key, table: nil)
}
