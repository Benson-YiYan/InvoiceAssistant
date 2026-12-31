import SwiftUI
import AppKit

enum WorkspacePage: String, CaseIterable, Identifiable {
    case assistant = "小秘书", reports = "发票工作台", mailAgent = "逐笔核对", mailbox = "报销规则", ai = "AI 设置", personal = "个性化设置", general = "检查更新"
    var title: String { rawValue }
    var id: String { rawValue }
    var icon: String { switch self { case .assistant: "bubble.left.and.text.bubble.right"; case .reports: "tray"; case .mailAgent: "checklist"; case .mailbox: "list.bullet.clipboard"; case .ai: "sparkles"; case .personal: "slider.horizontal.3"; case .general: "arrow.triangle.2.circlepath" } }
}

struct WorkspaceNavigationRow: View {
    @ObservedObject private var updater = InvoiceUpdater.shared
    @AppStorage("ia.interfaceLanguage") private var language = "zh-Hans"
    let page: WorkspacePage
    let selected: Bool
    var body: some View {
        Label {
            HStack {
                Text(invoiceText(page.title, language)).fontWeight(selected ? .semibold : .regular)
                if page == .general && updater.available != nil {
                    Circle().fill(.orange).frame(width: 8, height: 8).help(invoiceText("可用更新", language))
                }
            }
        } icon: {
            Image(systemName: page.icon)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .frame(width: 20)
        }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .id(page.id)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(invoiceText(page.title, language))
            .accessibilityValue(page == .general && updater.available != nil ? invoiceText("可用更新", language) : "")
            .accessibilityIdentifier("workspace-nav-" + page.id)
    }
}

struct WorkspaceNavigationList: View {
    @Binding var selection: WorkspacePage?
    var body: some View {
        ScrollView {
            VStack(spacing: 3) {
                ForEach(WorkspacePage.allCases) { page in
                    Button { selection = page } label: {
                        WorkspaceNavigationRow(page: page, selected: selection == page)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == page ? .isSelected : [])
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
        }
    }
}

struct WorkspaceCard<Content: View>: View {
    @AppStorage("ia.interfaceLanguage") private var language = "zh-Hans"
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(invoiceText(title, language)).font(.headline).accessibilityIdentifier("workspace-card-" + title)
            content
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
    }
}

