import AppKit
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
                        "从侧栏打开「检查更新」，点同名按钮查询 GitHub 正式版。有新版时，点「下载安装包并打开」，再按系统提示安装。")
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
                Text(title).font(.system(size: bodySize + 1, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(detail).font(.system(size: bodySize)).lineSpacing(4).textSelection(.enabled)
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

struct SecretaryUninstallSettings: View {
    @LocalState private var pending: SecretaryInstalledApp?
    @LocalState private var warning = ""
    private let manual = "请退出应用，在访达中确认安装位置，再手动将“发票小秘书.app”移到废纸篓。"

    var body: some View {
        WorkspaceCard("卸载应用") {
            Text("只将当前的“发票小秘书.app”移到废纸篓。发票原件、工作台记录、工作区文件、对话和设置都会保留。")
                .fixedSize(horizontal: false, vertical: true)
            Button("卸载发票小秘书…", systemImage: "trash", role: .destructive) {
                warning = ""
                guard let app = SecretaryInstalledApp.current() else {
                    warning = "无法确认当前应用的身份或安装位置。" + manual; return
                }
                pending = app
            }
            if !warning.isEmpty {
                Text(warning).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("将发票小秘书移到废纸篓并退出？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { app in
            Button("取消", role: .cancel) {}
            Button("移到废纸篓并退出", role: .destructive) {
                guard let current = SecretaryInstalledApp.current(), current == app else {
                    warning = "安装位置或应用内容已变化，已停止卸载。" + manual; return
                }
                do {
                    try FileManager.default.trashItem(at: current.url, resultingItemURL: nil)
                    NSApp.terminate(nil)
                } catch {
                    warning = "未能移到废纸篓：\(error.localizedDescription) " + manual
                }
            }
        } message: { app in
            Text("仅移走以下应用，保留所有发票、数据和设置。清空废纸篓前可恢复应用。\n\n\(app.url.path)")
        }
    }
}
