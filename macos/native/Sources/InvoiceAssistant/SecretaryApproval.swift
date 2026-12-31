import SwiftUI

enum SecretaryApproval: String, CaseIterable, Identifiable {
    case folders, edit, move, trash, copy, settings, rules, grouping, deletion
    var id: String { rawValue }
    var key: String { "ia.approveOperation." + rawValue }
    var title: String {
        switch self {
        case .folders: "新建工作区文件夹"
        case .edit: "编辑已有文件"
        case .move: "移动和重命名文件"
        case .trash: "文件移到废纸篓"
        case .copy: "复制发票原件"
        case .settings: "调整个性化设置"
        case .rules: "新增、修改和删除归档规则"
        case .grouping: "调整工作台分组"
        case .deletion: "删除发票记录"
        }
    }
    static func category(_ kind: String) -> Self? {
        switch kind {
        case "mkdir": .folders
        case "edit": .edit
        case "move", "rename": .move
        case "trash": .trash
        case "copyInvoices": .copy
        case "setting": .settings
        case "addRule", "editRule", "deleteRule": .rules
        case "groupInvoices": .grouping
        case "deleteInvoices": .deletion
        default: nil
        }
    }
    func required(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

struct SecretaryApprovalControls: View {
    var body: some View {
        ForEach(SecretaryApproval.allCases) { category in
            SecretaryApprovalToggle(category: category)
        }
    }
}

private struct SecretaryApprovalToggle: View {
    let category: SecretaryApproval
    @AppStorage private var required: Bool
    init(category: SecretaryApproval) {
        self.category = category
        _required = AppStorage(wrappedValue: true, category.key)
    }
    var body: some View { Toggle(invoiceText(category.title), isOn: $required) }
}

extension SecretaryOperations {
    static func validateGrouping(_ raw: String) throws {
        guard raw.isEmpty || InvoiceDimension.decode(raw).map(\.rawValue).joined(separator: ",") == raw else { throw invalid }
    }
    static func isWorkspaceOperation(_ kind: String) -> Bool {
        ["mkdir", "edit", "move", "rename", "trash", "copyInvoices"].contains(kind)
    }
}
