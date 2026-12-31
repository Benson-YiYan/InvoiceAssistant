import SwiftUI

enum InvoiceOnboarding {
    static let completedKey = "ia.onboarding.v1.completed"
    static let show = Notification.Name("ia.showGuide")
}

private struct InvoiceOnboardingModifier: ViewModifier {
    @AppStorage(InvoiceOnboarding.completedKey) private var completed = false
    @LocalState private var showing = false
    @LocalState private var checked = false
    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !checked else { return }
                checked = true
                if !invoiceLaunchCheck && !completed { showing = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: InvoiceOnboarding.show)) { _ in
                if !invoiceLaunchCheck { showing = true }
            }
            .sheet(isPresented: $showing) {
                InvoiceGettingStarted { destination in
                    completed = true
                    showing = false
                    if let destination {
                        NotificationCenter.default.post(name: .init("ia.navigate"), object: destination.rawValue)
                    }
                }
            }
    }
}

extension View {
    func invoiceOnboarding() -> some View { modifier(InvoiceOnboardingModifier()) }
}

private struct InvoiceGettingStarted: View {
    var finish: (WorkspacePage?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("欢迎使用发票小秘书", systemImage: "doc.text.magnifyingglass").font(.largeTitle.bold())
            Text("3 步开始整理发票").foregroundStyle(.secondary)
            GroupBox {
                VStack(alignment: .leading, spacing: 18) {
                    step("1", "准备发票", "在发票工作台导入 PDF、图片或 Word，也可以设置多个自动收票目录。")
                    step("2", "选择你使用的 AI", "在 AI 设置中选择 API、已安装的 Codex 或 DeepSeek Harness，保存后可测试连接。")
                    step("3", "和小秘书一起核对", "用输入框的「+」选择发票范围、附件和工作区资料，核对金额、分类，再生成报销资料。")
                }.padding(12)
            }
            Text("需要时可从「帮助」菜单重新打开这份指南。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("稍后再说") { finish(nil) }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("先设置 AI") { finish(.ai) }
                Button("开始使用") { finish(.assistant) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(28).frame(width: 660)
    }
    private func step(_ number: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(.headline).frame(width: 28, height: 28).background(Color.accentColor.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(invoiceText(title)).font(.headline)
                Text(invoiceText(detail)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
