import Foundation

/// Filters are independent of the physical folder. A grouping path narrows the
/// visible result without changing an invoice's category or location.
struct InvoiceFilter: Equatable {
    enum Verification: String, CaseIterable { case any = "全部", checked = "已核对", unchecked = "未核对" }
    enum Original: String, CaseIterable { case any = "全部", present = "有原件", missing = "缺原件" }
    enum Review: String, CaseIterable { case any = "全部", reviewed = "已复核", waiting = "待复核" }
    var vendor = ""
    var from = ""
    var through = ""
    var minimum = ""
    var maximum = ""
    var verification: Verification = .any
    var original: Original = .any
    var review: Review = .any
    var noAmount = false

    static func dateKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func day(_ key: String) -> Date? {
        let pieces = key.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard pieces.count == 3, (1...9999).contains(pieces[0]) else { return nil }
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])
        guard let day = calendar.date(from: components), calendar.date(day, matchesComponents: components) else { return nil }
        return day
    }

    static func amount(_ raw: String) -> Decimal? {
        guard raw.range(of: #"^-?[0-9]{1,12}(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }

    var error: String? {
        if !from.isEmpty && !through.isEmpty && from > through { return "结束日期不能早于开始日期。" }
        if !noAmount {
            if [minimum, maximum].contains(where: { !$0.isEmpty && Self.amount($0) == nil }) { return "请输入有效金额，最多 2 位小数。" }
            if let low = Self.amount(minimum), let high = Self.amount(maximum), low > high { return "金额下限不能大于上限。" }
        }
        return nil
    }

    func matches(_ row: Invoice, checked: Set<String>) -> Bool {
        if !vendor.isEmpty && row.vendor != vendor { return false }
        if verification != .any && checked.contains(row.id) != (verification == .checked) { return false }
        if review != .any && (row.status == "已复核") != (review == .reviewed) { return false }
        if !from.isEmpty || !through.isEmpty {
            guard let day = Self.day(row.date) else { return false }
            let key = Self.dateKey(day)
            if (!from.isEmpty && key < from) || (!through.isEmpty && key > through) { return false }
        }
        if noAmount {
            if row.amount != nil { return false }
        } else if !minimum.isEmpty || !maximum.isEmpty {
            guard let value = row.amount, value.isFinite else { return false }
            let amount = Decimal((value * 100).rounded()) / 100
            if !minimum.isEmpty, let low = Self.amount(minimum), amount < low { return false }
            if !maximum.isEmpty, let high = Self.amount(maximum), amount > high { return false }
        }
        if original != .any && Self.hasOriginal(row) != (original == .present) { return false }
        return true
    }

    static func hasOriginal(_ row: Invoice) -> Bool {
        !row.filePath.isEmpty && FileManager.default.isReadableFile(atPath: row.filePath)
    }
}

enum InvoiceDimension: String, CaseIterable, Identifiable {
    case month = "月份", vendor = "商户", category = "费用类别", date = "日期"
    var id: String { rawValue }

    func key(_ row: Invoice) -> String {
        switch self {
        case .vendor: return row.vendor.isEmpty ? "未识别商户" : row.vendor
        case .category: return row.category.isEmpty ? "待分类" : row.category
        case .month, .date:
            guard let date = InvoiceFilter.day(row.date) else { return "未识别日期" }
            return String(InvoiceFilter.dateKey(date).prefix(self == .month ? 7 : 10))
        }
    }

    static func decode(_ raw: String) -> [Self] {
        var seen = Set<String>()
        return raw.split(separator: ",").compactMap {
            let key = String($0)
            return seen.insert(key).inserted ? Self(rawValue: key) : nil
        }
    }

    static func resolve(_ rows: [Invoice], levels: [Self], path: [String]) -> [Invoice] {
        guard path.count <= levels.count else { return [] }
        guard !path.isEmpty else { return rows }
        return rows.filter { row in
            zip(levels, path).allSatisfy { $0.0.key(row) == $0.1 }
        }
    }
}

struct InvoiceArchiveRule: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var enabled = true
    var field = "商户"
    var comparison = "包含"
    var value = ""
    var category = ""
    var folderID = ""

    static let fields = ["商户", "票号", "摘要", "票面文字", "文件名", "类别", "金额"]
    var comparisons: [String] { field == "金额" ? ["等于", "不少于", "不高于"] : ["包含", "不包含", "等于"] }
    private var pattern: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    func validate(in ledger: Ledger) throws {
        guard !id.isEmpty, Self.fields.contains(field), comparisons.contains(comparison), !pattern.isEmpty, value.count <= 500 else {
            throw SecretaryFileError("请检查规则条件，匹配文字应为 1 至 500 个字符。")
        }
        if field == "金额" && InvoiceFilter.amount(pattern) == nil { throw SecretaryFileError("规则金额应为有效数字，最多 2 位小数。") }
        guard category.isEmpty || categories.contains(category), !category.isEmpty || !folderID.isEmpty else {
            throw SecretaryFileError("请选择费用类别或归档文件夹。")
        }
        if enabled && !folderID.isEmpty && !ledger.folders.contains(where: { $0.id == folderID && $0.category == nil }) {
            throw SecretaryFileError("目标文件夹不可用，请重新选择自建文件夹或停用此规则。")
        }
    }

    func matches(_ row: Invoice) -> Bool {
        guard enabled, !pattern.isEmpty else { return false }
        let actual: String
        switch field {
        case "金额":
            guard let value = row.amount, value.isFinite, let number = InvoiceFilter.amount(pattern) else { return false }
            let amount = Decimal((value * 100).rounded()) / 100
            switch comparison {
            case "等于": return amount == number
            case "不少于": return amount >= number
            case "不高于": return amount <= number
            default: return false
            }
        case "商户": actual = row.vendor
        case "票号": actual = row.invoiceNo
        case "摘要": actual = row.summary
        case "票面文字": actual = row.text
        case "文件名": actual = row.fileName
        case "类别": actual = row.category
        default: return false
        }
        // Unknown is not a negative match: blank OCR must not unexpectedly file an invoice.
        guard !actual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch comparison {
        case "包含": return actual.localizedCaseInsensitiveContains(pattern)
        case "不包含": return !actual.localizedCaseInsensitiveContains(pattern)
        case "等于": return actual.localizedCaseInsensitiveCompare(pattern) == .orderedSame
        default: return false
        }
    }
}

struct InvoiceRuleHit: Identifiable {
    var id: String { original.id }
    let position: Int
    let original: Invoice
    let result: Invoice
    var changed: Bool { original.category != result.category || original.folderId != result.folderId }
}

extension Ledger {
    func validateArchiveRules(_ rules: [InvoiceArchiveRule]) throws {
        guard rules.count <= 100, Set(rules.map(\.id)).count == rules.count else {
            throw SecretaryFileError("最多保存 100 条规则，各条标识不能重复。")
        }
        for (index, rule) in rules.enumerated() {
            do { try rule.validate(in: self) }
            catch { throw SecretaryFileError("第 \(index + 1) 条：" + error.localizedDescription) }
        }
    }

    func ruleHit(for row: Invoice, using rules: [InvoiceArchiveRule]) -> InvoiceRuleHit? {
        guard let index = rules.firstIndex(where: { $0.matches(row) }) else { return nil }
        let rule = rules[index]
        guard (try? rule.validate(in: self)) != nil else { return nil }
        var result = row
        if !rule.category.isEmpty { result.category = rule.category }
        if !rule.folderID.isEmpty {
            result.folderId = rule.folderID
        } else if row.folderId == "root" || folders.contains(where: { $0.id == row.folderId && $0.category != nil }) {
            result.folderId = standardFolderID(result.category) ?? "root"
        }
        return InvoiceRuleHit(position: index + 1, original: row, result: result)
    }

    mutating func ensureArchiveFolder(_ id: String) {
        if let name = standardCategoryFolders.first(where: { $0.0 == id })?.1, !folders.contains(where: { $0.id == id }) {
            folders.append(Folder(id: id, name: name, category: name))
        }
    }

    mutating func applyArchiveHits(_ hits: [InvoiceRuleHit], rules: [InvoiceArchiveRule]) throws {
        try validateArchiveRules(rules)
        let indexes = rows.enumerated().reduce(into: [String:Int]()) { $0[$1.element.id] = $1.offset }
        guard hits.allSatisfy({ hit in
            guard let index = indexes[hit.id], rows[index] == hit.original else { return false }
            return ruleHit(for: rows[index], using: rules)?.result == hit.result
        }) else { throw SecretaryFileError("匹配内容已变化，请重新试跑。") }
        for hit in hits where hit.changed {
            guard let index = indexes[hit.id] else { continue }
            ensureArchiveFolder(hit.result.folderId)
            rows[index] = hit.result
            rows[index].status = "待复核"
            checked.remove(hit.id)
        }
    }
}

extension Store {
    func saveArchiveRules(_ rules: [InvoiceArchiveRule]) throws {
        try book.validateArchiveRules(rules)
        var next = book
        next.archiveRules = rules
        try commitLedger(next)
        InvoiceLog.record("rules.saved", detail: "count=\(rules.count)")
    }
}
