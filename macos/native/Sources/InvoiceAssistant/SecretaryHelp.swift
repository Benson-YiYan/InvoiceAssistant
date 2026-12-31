import AppKit
import ServiceManagement
import SwiftUI

struct SecretaryHelpView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ia.bodySize") private var bodySize = 15.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("发票小秘书使用指南").font(.title2.bold())
                    Text("从导入第一张发票到生成报销材料").foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    tip("tray.and.arrow.down", "导入和批量处理",
                        "在「发票工作台」导入 PDF、图片或 Word，也可以手工登记。按住 ⌘ 点选多张，或右键选「多选」。顶部会显示所选合计。右键可批量移动、导出或删除记录，删除记录会保留磁盘原件。")
                    tip("checklist", "复核前，先看选了哪些票",
                        "「AI 复核」优先使用选中的发票，没选时使用当前文件夹及子目录。开始前可取消勾选。遇到同金额的票，到「逐笔核对」按日期、票号区分。")
                    tip("plus.circle", "给小秘书选票、加附件",
                        "点输入框旁的「+」→「选择发票范围」，再用「选择发票」指定其中几张。只想问附件时选「不引用发票」。拖入文件或点「上传附件」即可，附件不会自动入库。")
                    tip("folder", "引用工作区，生成文件",
                        "先写问题，再点「+」→「按问题查找工作区文件」，预览后选用。试着说：“按类别汇总这些发票，生成 Excel。”生成的文件可在工作区打开或另存。")
                    tip("person.crop.circle.badge.checkmark", "决定哪些事要先问你",
                        "到「个性化设置」→「工具与审批」，分别设置生成文件、添加记忆和应用分类建议是否需要确认。开启后，在回复里查看建议，再决定是否执行。")
                    tip("lock.shield", "AI 和资料范围",
                        "在「AI 设置」选择服务。复核会发送勾选票据的识别文字；聊天会按设置带入票据、附件文字和历史消息。切换范围不会清空对话，处理另一批资料时可新建对话。「+」里能单独禁止本次联网搜索或引用工作区。")
                    tip("arrow.triangle.2.circlepath", "检查更新",
                        "从侧栏打开「检查更新」，查看新版说明，点「下载更新」。校验通过后，可稍后安装或立即打开系统安装器。请先保存编辑内容，按 macOS 提示完成授权。")
                    tip("waveform.path.ecg", "运行记录与诊断",
                        "在「个性化设置」→「外观与操作」查看运行记录。先预览，再复制或导出诊断包。诊断包不包含发票、对话或密钥。")
                    tip("chart.bar", "费用与用量",
                        "在「AI 设置」点「查看用量记录」可查费用。使用 DeepSeek 或 OpenRouter 官方接口时，还可以手动查询账户余额。")
                }.padding(22)
            }
        }.frame(minWidth: 540, idealWidth: 640, minHeight: 400, idealHeight: 555)
    }

    private func tip(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(.tint)
                .frame(width: 35, height: 35).background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(invoiceText(title)).font(.system(size: bodySize + 1, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(invoiceText(detail)).font(.system(size: bodySize)).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Never take an arbitrary URL from settings, a conversation, or a file picker.
/// Recreate this identity at confirmation time to catch a changed installation.
private struct SecretaryInstalledApp: Equatable {
    private static let identifier = "com.benson.invoiceassistant.native"
    private static let appName = "发票小秘书.app"
    private static let executableName = "InvoiceAssistant"
    let url: URL
    private let bundleIdentity: FileIdentity
    private let binaryIdentity: FileIdentity
    private let infoIdentity: FileIdentity

    private struct FileIdentity: Equatable {
        let device: UInt64
        let inode: UInt64
        let changed: Date

        init?(_ url: URL, type: FileAttributeType) {
            guard url.isFileURL, url.path == url.standardizedFileURL.path,
                  url.path == url.resolvingSymlinksInPath().path,
                  let properties = try? url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey]),
                  properties.isAliasFile != true, properties.isSymbolicLink != true,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == type,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let changed = attributes[.modificationDate] as? Date else { return nil }
            self.device = device.uint64Value
            self.inode = inode.uint64Value
            self.changed = changed
        }
    }

    @MainActor static func current() -> Self? {
        let fm = FileManager.default, main = Bundle.main, running = NSRunningApplication.current
        let app = main.bundleURL
        let allowed = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                       fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
        guard allowed.contains(where: { $0.appendingPathComponent(appName).path == app.path }),
              main.bundleIdentifier == identifier, running.bundleIdentifier == identifier,
              running.bundleURL?.path == app.path,
              let bundleIdentity = FileIdentity(app, type: .typeDirectory) else { return nil }

        let executable = app.appendingPathComponent("Contents/MacOS/" + executableName)
        let info = app.appendingPathComponent("Contents/Info.plist")
        guard main.executableURL?.path == executable.path, running.executableURL?.path == executable.path,
              let binaryIdentity = FileIdentity(executable, type: .typeRegular), fm.isExecutableFile(atPath: executable.path),
              let infoIdentity = FileIdentity(info, type: .typeRegular),
              let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == identifier,
              plist["CFBundleExecutable"] as? String == executableName,
              plist["CFBundlePackageType"] as? String == "APPL" else { return nil }

        for directory in [dataURL, SecretaryFiles.root] {
            let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
            guard path != app.path, !path.hasPrefix(app.path + "/") else { return nil }
        }
        return Self(url: app, bundleIdentity: bundleIdentity, binaryIdentity: binaryIdentity, infoIdentity: infoIdentity)
    }
}

/// Only the application's two v2 data files are eligible. Never enumerate
/// the workspace, invoices, legacy data, notes, bookmarks or Keychain.
struct InvoiceUninstallPlan: Equatable {
    var keepLedger = true
    var keepChats = true
    var keepPreferences = true
    var keepUsage = true
    var keepLog = true

    var fileNames: [String] {
        var names = [String]()
        if !keepLedger { names.append("workspace-v2.json") }
        if !keepChats { names.append("assistant-conversations.json") }
        return names
    }

    struct DataFile: Equatable {
        let url: URL
        let inode: UInt64
        let device: UInt64
        let changed: Date
    }

    func files(in directory: URL, workspace: URL) throws -> [DataFile] {
        guard !fileNames.isEmpty else { return [] }
        let fm = FileManager.default
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        guard directory.isFileURL, directory.standardizedFileURL.path == directory.path,
              directory.path == directory.resolvingSymlinksInPath().path,
              !directory.path.hasPrefix(root + "/"), directory.path != root, root != "/"
        else { throw CocoaError(.fileWriteNoPermission) }
        return try fileNames.compactMap { name in
            let url = directory.appendingPathComponent(name, isDirectory: false)
            guard fm.fileExists(atPath: url.path) else { return nil }
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let flags = try url.resourceValues(forKeys: [.isAliasFileKey, .isSymbolicLinkKey])
            guard url.path == url.resolvingSymlinksInPath().path,
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  flags.isAliasFile != true, flags.isSymbolicLink != true,
                  let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
                  let device = (attrs[.systemNumber] as? NSNumber)?.uint64Value,
                  let changed = attrs[.modificationDate] as? Date else { throw CocoaError(.fileWriteNoPermission) }
            return DataFile(url: url, inode: inode, device: device, changed: changed)
        }
    }

    func preferenceKeys(in defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { key in
            if key == InvoiceLog.key { return !keepLog }
            if key == "ia.apiUsage.v1" { return !keepUsage }
            // Preserve legacy notes and the workspace location even when
            // clearing preferences; they belong to the user's own documents.
            guard !keepPreferences else { return false }
            if key.hasPrefix("ia.apiRates.v1.") || key.hasPrefix("ia.notifications.") || key.hasPrefix("ia.update.") || key.hasPrefix("ia.approveOperation.") || key.hasPrefix("ia.onboarding.") { return true }
            return ["ia.appearance", "ia.tint", "ia.bodySize", "ia.startPage", "ia.enter", "ia.showChats",
                    "ia.assistantName", "ia.userName", "ia.language", "ia.style", "ia.historyTurns", "ia.autoWeb",
                    "ia.interfaceLanguage", "ia.autoWorkspace", "ia.compressHistory", "ia.includeOCR", "ia.includeRules",
                    "ia.includeMemory", "ia.approveMemory", "ia.approveFile", "ia.approveClassification", "ia.fileType",
                    "ia.reviewPrompt", "ia.workbench.groupLevels", "ia.menuBar", "InvoiceAssistant.v2.ai"].contains(key)
        }
    }

    var changes: [String] {
        var changes = [String]()
        if !keepLedger { changes.append(invoiceText("工作台记录与规则")) }
        if !keepChats { changes.append(invoiceText("对话记录")) }
        if !keepPreferences { changes.append(invoiceText("个性化及 AI 设置")) }
        if !keepUsage { changes.append(invoiceText("费用与用量记录")) }
        if !keepLog { changes.append(invoiceText("运行记录")) }
        return changes
    }
}

private struct SecretaryRemoval {
    let app: SecretaryInstalledApp
    let options: InvoiceUninstallPlan
    let files: [InvoiceUninstallPlan.DataFile]
}

@MainActor struct SecretaryUninstallSettings: View {
    @ObservedObject private var updater = InvoiceUpdater.shared
    @LocalState private var options = InvoiceUninstallPlan()
    @LocalState private var pending: SecretaryRemoval?
    @LocalState private var busy = false
    @LocalState private var warning = ""
    private var manual: String { invoiceText("请退出应用，在访达中确认安装位置，再手动将“发票小秘书.app”移到废纸篓。") }

    var body: some View {
        WorkspaceCard("卸载应用") {
            Text("将当前应用移到废纸篓并移除登录项。发票原件、旧版数据、钥匙串、工作区文件和记忆始终保留。")
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("卸载时保留的项目") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("工作台记录与规则", isOn: $options.keepLedger)
                    Toggle("对话记录", isOn: $options.keepChats)
                    Toggle("个性化及 AI 设置", isOn: $options.keepPreferences)
                    Toggle("费用与用量记录", isOn: $options.keepUsage)
                    Toggle("运行记录", isOn: $options.keepLog)
                    Text("默认全部保留。取消勾选后，记录文件会移到废纸篓；设置、用量和运行记录将直接清除，无法恢复。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
            Button("卸载发票小秘书…", systemImage: "trash", role: .destructive) {
                warning = ""
                guard let app = SecretaryInstalledApp.current() else {
                    warning = invoiceText("无法确认当前应用的身份或安装位置。") + "\n" + manual; return
                }
                do {
                    pending = SecretaryRemoval(app: app, options: options, files: try options.files(in: dataURL, workspace: SecretaryFiles.root))
                } catch { warning = invoiceText("无法安全识别待移除的记录文件，请选择保留记录。") }
            }
            if !warning.isEmpty {
                Text(warning).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(busy || updater.busy)
        .alert("将发票小秘书移到废纸篓并退出？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { request in
            Button("取消", role: .cancel) {}
            Button("移到废纸篓并退出", role: .destructive) { remove(request) }
        } message: { request in
            let changes = request.options.changes
            let text = changes.isEmpty
                ? invoiceText("保留所有数据和设置。清空废纸篓前可恢复应用。")
                : invoiceText("同时移除以下项目：") + changes.joined(separator: "、") + "\n" +
                    invoiceText("记录文件移到废纸篓；移除的设置、用量和运行记录不可恢复。")
            Text(verbatim: text + "\n\n" + request.app.url.path)
        }
    }

    private func remove(_ request: SecretaryRemoval) {
        guard !busy, !updater.busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            let login = SMAppService.mainApp
            let hasLogin = login.status == .enabled || login.status == .requiresApproval
            do {
                if hasLogin { try await login.unregister() }
            } catch {
                warning = invoiceText("未能移除登录项，已停止卸载。请先在系统设置中关闭登录项。")
                return
            }
            let fm = FileManager.default
            do {
                guard !updater.busy, let current = SecretaryInstalledApp.current(), current == request.app,
                      try request.options.files(in: dataURL, workspace: SecretaryFiles.root) == request.files else {
                    throw CocoaError(.fileWriteNoPermission)
                }
                // Never discard data if macOS denies permission to trash the app.
                try fm.trashItem(at: current.url, resultingItemURL: nil)
            } catch {
                if hasLogin { try? login.register() }
                warning = invoiceText("未能确认并移走应用，已保留所有记录。") + "\n" + manual
                return
            }
            var kept = false
            for file in request.files {
                do {
                    let remaining = try request.options.files(in: dataURL, workspace: SecretaryFiles.root)
                    guard remaining.contains(file) else { kept = true; continue }
                    try fm.trashItem(at: file.url, resultingItemURL: nil)
                } catch { kept = true }
            }
            let defaults = UserDefaults.standard
            for key in request.options.preferenceKeys(in: defaults) { defaults.removeObject(forKey: key) }
            if kept {
                let alert = NSAlert()
                alert.messageText = invoiceText("应用已移到废纸篓，部分记录未移除。")
                alert.informativeText = invoiceText("记录文件有变化或无法移动，已留在原处。发票原件和工作区没有改动。")
                alert.runModal()
            }
            NSApp.terminate(nil)
        }
    }
}
