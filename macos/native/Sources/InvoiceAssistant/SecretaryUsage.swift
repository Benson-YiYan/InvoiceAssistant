import SwiftUI
import Foundation
import CryptoKit

enum SecretaryUsage {
    private static let lock = NSLock()
    private static let totalsKey = "ia.apiUsage.v1"
    private static let ratePrefix = "ia.apiRates.v1."

    struct Rates: Codable {
        let currency: String
        let input: Decimal
        let output: Decimal
    }

    struct Summary: Codable, Identifiable {
        let id: String
        let model: String
        var provider: String?
        var calls = 0
        var input: Int64 = 0
        var output: Int64 = 0
        var unknownTokens = 0
        var actual = [String: Decimal]()
        var actualCalls = 0
        var estimated = [String: Decimal]()
        var estimatedCalls = 0
        var lastUsed = Date()

        mutating func add(_ usage: [String: Any], rates: Rates?) {
            calls += 1
            lastUsed = Date()
            let sent = SecretaryUsage.tokens(usage["prompt_tokens"] ?? usage["input_tokens"])
            let received = SecretaryUsage.tokens(usage["completion_tokens"] ?? usage["output_tokens"])
            input += sent ?? 0
            output += received ?? 0
            if sent == nil || received == nil { unknownTokens += 1 }
            if let cost = SecretaryUsage.amount(usage["cost"]),
               let currency = SecretaryUsage.currency(usage["cost_currency"] as? String ?? usage["currency"] as? String ?? "") {
                actual[currency, default: 0] += cost
                actualCalls += 1
            } else if let rates, let sent, let received {
                let estimate = (Decimal(sent) * rates.input + Decimal(received) * rates.output) / 1_000_000
                estimated[rates.currency, default: 0] += estimate
                estimatedCalls += 1
            }
        }
    }

    // The identifier distinguishes gateways sharing one model name. Store no endpoint,
    // authentication material, request text, response text or raw usage dictionaries.
    static func identity(_ settings: AppSettings) -> String? {
        if ["codex", "harness"].contains(settings.provider) {
            let model = selectedModel(settings)
            return SHA256.hash(data: Data([settings.provider, model].joined(separator: "\u{0}").utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        guard settings.provider == "api", !settings.model.isEmpty,
              let url = URLComponents(string: settings.endpoint), let host = url.host, !host.isEmpty,
              let scheme = url.scheme, ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") { path.removeLast("/chat/completions".count) }
        let parts = [scheme, host.lowercased(), url.port.map(String.init) ?? "", path, settings.model]
        let data = Data(parts.joined(separator: "\u{0}").utf8)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func selectedModel(_ settings: AppSettings) -> String {
        let raw = settings.provider == "codex" ? settings.codexModel : (settings.provider == "harness" ? settings.harnessModel : settings.model)
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "默认模型" : safeModel(value)
    }

    static func providerName(_ provider: String?) -> String {
        switch provider { case "codex": "Codex CLI"; case "harness": "DeepSeek Harness"; default: "API" }
    }

    private static func safeModel(_ value: String) -> String {
        guard !value.lowercased().hasPrefix("sk-"),
              value.range(of: #"^[a-zA-Z0-9_./:+-]{1,120}$"#, options: .regularExpression) != nil,
              !value.contains("://") else { return "自定义模型" }
        return value
    }

    static func amount(_ raw: Any?) -> Decimal? {
        let text: String
        if let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() {
            guard value.doubleValue.isFinite, value.doubleValue >= 0, value.doubleValue <= 1e12 else { return nil }
            return value.decimalValue
        } else if let value = raw as? String {
            text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        } else { return nil }
        guard text.range(of: #"^[0-9]{1,12}([.][0-9]{1,12})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func tokens(_ raw: Any?) -> Int64? {
        guard let value = amount(raw), value <= 1_000_000_000_000 else { return nil }
        let integer = NSDecimalNumber(decimal: value).int64Value
        return Decimal(integer) == value ? integer : nil
    }

    static func currency(_ value: String) -> String? {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return code.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) == nil ? nil : code
    }

    static func rate(_ key: String, defaults: UserDefaults = .standard) -> Rates? {
        guard let data = defaults.data(forKey: ratePrefix + key) else { return nil }
        return try? JSONDecoder().decode(Rates.self, from: data)
    }

    static func setRate(_ rates: Rates?, key: String) throws {
        if let rates { UserDefaults.standard.set(try JSONEncoder().encode(rates), forKey: ratePrefix + key) }
        else { UserDefaults.standard.removeObject(forKey: ratePrefix + key) }
    }

    static func read(defaults: UserDefaults = .standard) throws -> [Summary] {
        guard let data = defaults.data(forKey: totalsKey) else { return [] }
        return try JSONDecoder().decode([Summary].self, from: data)
    }

    static func record(_ settings: AppSettings, usage: [String: Any]?, defaults: UserDefaults = .standard) {
        guard let key = identity(settings) else { return }
        lock.lock()
        defer { lock.unlock() }
        // Preserve an unreadable ledger for recovery. Metering failure must not lose the user's reply.
        guard var summaries = try? read(defaults: defaults) else { return }
        if !summaries.contains(where: { $0.id == key }) {
            summaries.append(Summary(id: key, model: selectedModel(settings), provider: settings.provider))
        }
        guard let index = summaries.firstIndex(where: { $0.id == key }) else { return }
        let measured = settings.provider == "api" ? usage ?? [:] : (usage ?? [:]).filter {
            ["input_tokens", "output_tokens", "prompt_tokens", "completion_tokens"].contains($0.key)
        }
        summaries[index].add(measured, rates: settings.provider == "api" ? rate(key, defaults: defaults) : nil)
        if let data = try? JSONEncoder().encode(summaries) { defaults.set(data, forKey: totalsKey) }
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: totalsKey)
    }
}

struct SecretaryUsageSettings: View {
    let settings: AppSettings
    @LocalState private var currency = "CNY"
    @LocalState private var input = ""
    @LocalState private var output = ""
    @LocalState private var notice = ""
    @LocalState private var showUsage = false
    private var identity: String? { SecretaryUsage.identity(settings) }

    var body: some View {
        WorkspaceCard("费用与用量") {
            if settings.provider == "api" {
                HStack {
                    Text("币种")
                    TextField("CNY", text: $currency).frame(width: 78)
                    Spacer()
                    Button("保存单价") { save() }.disabled(identity == nil)
                }
                HStack {
                    Text("每百万输入 Token")
                    TextField("输入单价", text: $input)
                    Text("每百万输出 Token")
                    TextField("输出单价", text: $output)
                }
                Text("单价仅对当前 API 地址和模型生效。两项均留空再保存可关闭估算，历史记录不重算。")
                    .font(.callout).foregroundStyle(.secondary)
                if identity == nil { Text("请先填写基础地址和模型名称。").font(.callout).foregroundStyle(.secondary) }
                if !notice.isEmpty { Text(invoiceText(notice)).font(.callout) }
            }
            HStack {
                Button("查看用量记录") { showUsage = true }.accessibilityIdentifier("ai-usage-records")
                Text("统计成功返回的 API、Codex 和 Harness 调用，含连接测试。启动器未提供的 Token 显示为未知，订阅费用不估算。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: identity, initial: true) { _, id in
            let rates = id.flatMap { SecretaryUsage.rate($0) }
            currency = rates?.currency ?? "CNY"
            input = rates.map { NSDecimalNumber(decimal: $0.input).stringValue } ?? ""
            output = rates.map { NSDecimalNumber(decimal: $0.output).stringValue } ?? ""
            notice = ""
        }
        .sheet(isPresented: $showUsage) { SecretaryUsageHistory(active: identity, settings: settings) }
    }

    private func save() {
        guard let identity else { return }
        do {
            if input.isEmpty && output.isEmpty {
                try SecretaryUsage.setRate(nil, key: identity)
                notice = "已关闭此模型的费用估算。"
                return
            }
            guard let code = SecretaryUsage.currency(currency),
                  let sent = SecretaryUsage.amount(input), let received = SecretaryUsage.amount(output) else {
                notice = "请填写 3 位币种代码和 2 个非负单价，例如 CNY、2.5、4。"
                return
            }
            currency = code
            try SecretaryUsage.setRate(.init(currency: code, input: sent, output: received), key: identity)
            notice = "单价已保存，将用于后续调用。"
        } catch { notice = error.localizedDescription }
    }
}

private struct SecretaryUsageHistory: View {
    @Environment(\.dismiss) private var dismiss
    let active: String?
    let settings: AppSettings
    @LocalState private var summaries = [SecretaryUsage.Summary]()
    @LocalState private var error = ""
    @LocalState private var clearing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("费用与用量记录").font(.title2.bold())
                Spacer()
                Button("刷新") { load() }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("按服务地址和模型分别统计。优先采用接口明确返回币种的费用，其余按当时的单价估算。不同币种分别列出，未知费用不表示免费。")
                .font(.callout).foregroundStyle(.secondary)
            if !error.isEmpty { Text(invoiceText(error)).foregroundStyle(.red) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    InvoiceBalanceView(settings: settings)
                    if summaries.isEmpty {
                        ContentUnavailableView("暂无用量记录", systemImage: "chart.bar")
                    } else {
                        ForEach(summaries) { item in
                            WorkspaceCard(SecretaryUsage.providerName(item.provider) + " · " + invoiceText(item.model) + (active == item.id ? " · " + invoiceText("当前模型") : " · \(item.id.prefix(6))")) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(invoiceText("调用次数") + " \(item.calls)")
                                    if item.unknownTokens == item.calls {
                                        Text("Token 用量未知").foregroundStyle(.secondary)
                                    } else {
                                        Text(invoiceText(item.unknownTokens > 0 ? "已知输入" : "输入") + " \(item.input) Token　" + invoiceText(item.unknownTokens > 0 ? "已知输出" : "输出") + " \(item.output) Token")
                                    }
                                    Text(invoiceText("用量不完整") + " \(item.unknownTokens)　" + invoiceText("费用未知") + " \(item.calls - item.actualCalls - item.estimatedCalls)")
                                        .foregroundStyle(.secondary)
                                    Text(invoiceText("服务商返回") + " (\(item.actualCalls))　" + costs(item.actual))
                                    Text(invoiceText("本机估算") + " (\(item.estimatedCalls))　" + costs(item.estimated))
                                    Text(invoiceText("最近调用") + "　" + item.lastUsed.formatted(date: .abbreviated, time: .shortened))
                                        .font(.callout).foregroundStyle(.secondary)
                                }.monospacedDigit().textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            Button("清空用量记录…", role: .destructive) { clearing = true }.disabled(summaries.isEmpty)
        }
        .padding(24).frame(width: 690, height: 540)
        .onAppear { load() }
        .alert("清空所有调用用量记录？", isPresented: $clearing) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { SecretaryUsage.clear(); load() }
        } message: { Text("已设置的单价会保留。此操作无法撤销。") }
    }

    private func load() {
        do { summaries = try SecretaryUsage.read().sorted { $0.lastUsed > $1.lastUsed }; error = "" }
        catch { self.error = "用量记录无法读取，原数据已保留。" }
    }

    private func costs(_ amounts: [String: Decimal]) -> String {
        guard !amounts.isEmpty else { return "—" }
        return amounts.keys.sorted().map { "\($0) " + NSDecimalNumber(decimal: amounts[$0] ?? 0).stringValue }.joined(separator: "　")
    }
}
