import SwiftUI
import PDFKit
struct EditView:View{
 @Environment(\.dismiss) var dismiss
 @LocalState var row:Invoice
 var accept:(Invoice)->Void
 @LocalState var amount=""
 var valid:Bool{amount.range(of:#"^-?\d{1,10}(\.\d{1,2})?$"#,options:.regularExpression) != nil}
 var body:some View{
 VStack(alignment:.leading,spacing:16){
 Text(invoiceText(row.filePath.isEmpty ? "手工登记":"复核发票")).font(.title.bold())
 if !row.error.isEmpty{Text(row.error).foregroundStyle(.orange)}
 Form{
 TextField("销售方",text:$row.vendor)
 TextField("开票日期",text:$row.date,prompt:Text("YYYY-MM-DD"))
 TextField("金额（元）",text:$amount)
 TextField("发票号码",text:$row.invoiceNo)
 Picker("费用类别",selection:$row.category){ForEach(categories+(categories.contains(row.category) ? []:[row.category]),id:\.self){Text(invoiceText($0)).tag($0)}}
 TextField("摘要",text:$row.summary,axis:.vertical)
 }.textFieldStyle(.roundedBorder)
 if !row.text.isEmpty{DisclosureGroup("查看识别文字"){ScrollView{Text(row.text).textSelection(.enabled)}.frame(height:150)}}
 HStack{Button("取消"){dismiss()};Spacer();Button("保存"){row.amount=Double(amount);row.status="已复核";row.error="";row.invoiceNo=row.invoiceNo.trimmingCharacters(in:.whitespaces);accept(row);dismiss()}.disabled(!valid).keyboardShortcut(.defaultAction)}
 }.padding(24).frame(width:510).onAppear{amount=row.amount.map{String(format:"%.2f",$0)} ?? ""}
 }
}
func readRules(_ url:URL)throws->String{
 if url.pathExtension.lowercased()=="pdf"{guard let t=PDFDocument(url:url)?.string,!t.isEmpty else{throw CocoaError(.fileReadCorruptFile)};return t}
 if url.pathExtension.lowercased() != "pptx"{return try String(contentsOf:url,encoding:.utf8)}
 let proc=Process(),pipe=Pipe()
 proc.executableURL=URL(fileURLWithPath:"/usr/bin/unzip");proc.arguments=["-p",url.path,"ppt/slides/slide[0-9]*.xml"];proc.standardOutput=pipe
 try proc.run();let d=pipe.fileHandleForReading.readDataToEndOfFile();proc.waitUntilExit()
 guard proc.terminationStatus==0 else{throw CocoaError(.fileReadCorruptFile)}
 let text=String(decoding:d,as:UTF8.self)
 let parts=text.matches(of: #/<a:t[^>]*>([^<]*)<\/a:t>/#).map{String($0.1)}.joined(separator:" ")
 guard !parts.isEmpty else{throw CocoaError(.fileReadCorruptFile)};return parts
}
@MainActor struct UpdateView: View {
    @ObservedObject private var updater = InvoiceUpdater.shared
    @LocalState private var pending: InvoiceRelease?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("检查更新").font(.largeTitle.bold())
                if !updater.installNotice.isEmpty {
                    WorkspaceCard("上次安装结果") {
                        Text(updater.installNotice).textSelection(.enabled)
                        Button("知道了") { updater.dismissInstallNotice() }
                    }
                }
                WorkspaceCard(invoiceText("发票小秘书") + " · Mac \(updater.currentVersion)") {
                    HStack {
                        Text(invoiceText(updater.status)).textSelection(.enabled)
                            .foregroundStyle(updater.failed ? Color.orange : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if updater.checking || updater.verifying || updater.installing {
                            ProgressView().controlSize(.small)
                        }
                        Button("检查更新") { updater.check(manual: true) }
                            .disabled(updater.busy).buttonStyle(.borderedProminent)
                    }
                    if let date = updater.lastCheck {
                        Text(invoiceText("上次检查") + " · " + date.formatted()).font(.callout).foregroundStyle(.secondary)
                    }
                    Divider()
                    Toggle("自动检查更新", isOn: $updater.automatic)
                    Text("每小时检查一次 GitHub 正式版。仅在你点击后下载，安装前会再次确认。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let release = updater.available {
                    WorkspaceCard(invoiceText("可用更新") + " · \(release.version)") {
                        Text(verbatim: release.name + "　" + size(release.size)).foregroundStyle(.secondary)
                        if updater.downloading || updater.paused {
                            ProgressView(value: Double(updater.received), total: Double(release.size))
                            Text(verbatim: "\(size(updater.received)) / \(size(release.size))　\(updater.received * 100 / release.size)%")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        actions(release)
                        Divider()
                        Text("更新内容").font(.headline)
                        Text(verbatim: release.notes.isEmpty ? invoiceText("此版本没有提供更新说明。") : release.notes)
                            .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .alert("安装并重新打开发票小秘书？", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { release in
            Button("稍后安装", role: .cancel) { updater.deferInstall() }
            Button("打开安装器并退出") { updater.install(release) }
        } message: { release in
            Text(verbatim: release.version + "\n" + invoiceText("请先保存正在编辑的内容。应用将退出，请在 macOS 安装器中完成授权。安装成功后将自动重新打开；如果取消安装，可手动打开原版。"))
        }
    }

    @ViewBuilder private func actions(_ release: InvoiceRelease) -> some View {
        if updater.downloading {
            Button("取消下载", role: .cancel) { updater.cancel() }
        } else if let file = updater.ready {
            HStack {
                Button("安装并重新打开") { pending = release }.buttonStyle(.borderedProminent)
                Button("稍后安装") { updater.deferInstall() }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }.disabled(updater.busy)
        } else if !updater.busy {
            HStack {
                Button(invoiceText(updater.paused ? "继续下载" : (updater.failed ? "重试下载" : "下载更新"))) {
                    updater.download()
                }.buttonStyle(.borderedProminent)
                if updater.paused { Button("重新下载") { updater.download(fresh: true) } }
            }
        }
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
