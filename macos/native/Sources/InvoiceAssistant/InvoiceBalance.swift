import Foundation
import SwiftUI

/// Account-wide balances, not a deduction of this application's expenses.
/// The request URL is an application constant, never derived from the user's
/// server or a response. Do not send a gateway's key to its upstream provider.
enum InvoiceBillingProvider: String {
    case deepSeek = "DeepSeek"
    case openRouter = "OpenRouter"

    init?(settings: AppSettings) {
        guard settings.provider == "api", settings.endpoint.utf8.count < 2048,
              let url = URLComponents(string: settings.endpoint), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == 443 else { return nil }
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        switch url.percentEncodedHost?.lowercased() {
        case "api.deepseek.com" where ["", "/v1", "/chat/completions", "/v1/chat/completions"].contains(path):
            self = .deepSeek
        case "openrouter.ai" where ["/api/v1", "/api/v1/chat/completions"].contains(path):
            self = .openRouter
        default: return nil
        }
    }

    var endpoint: URL {
        switch self {
        case .deepSeek: return URL(string: "https://api.deepseek.com/user/balance")!
        case .openRouter: return URL(string: "https://openrouter.ai/api/v1/credits")!
        }
    }

    struct Balance: Equatable {
        let currency: String
        let total: Decimal
        var granted: Decimal?
        var toppedUp: Decimal?
    }

    private static let limit = 65_536
    private struct Amount: Decodable {
        let value: Decimal
        init(from decoder: Decoder) throws {
            let source = try decoder.singleValueContainer()
            if let text = try? source.decode(String.self) {
                guard text.range(of: #"^-?[0-9]{1,18}(?:\.[0-9]{1,18})?\z"#, options: .regularExpression) != nil,
                      let parsed = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { throw Failure.response }
                value = parsed
            } else { value = try source.decode(Decimal.self) }
            guard value.isFinite, abs(value) <= 1_000_000_000_000_000_000 else { throw Failure.response }
        }
    }

    private struct Credits: Decodable {
        struct Account: Decodable { let total_credits: Amount; let total_usage: Amount }
        let data: Account
    }

    private struct DeepSeekAccount: Decodable {
        struct Account: Decodable {
            let currency: String
            let total_balance, granted_balance, topped_up_balance: Amount
        }
        let balance_infos: [Account]
    }

    func parse(_ data: Data) throws -> [Balance] {
        guard data.count <= Self.limit else { throw Failure.response }
        let decoder = JSONDecoder()
        switch self {
        case .openRouter:
            let account = try decoder.decode(Credits.self, from: data).data
            guard account.total_credits.value >= 0, account.total_usage.value >= 0 else { throw Failure.response }
            return [Balance(currency: "USD", total: account.total_credits.value - account.total_usage.value)]
        case .deepSeek:
            let entries = try decoder.decode(DeepSeekAccount.self, from: data).balance_infos
            guard (1...2).contains(entries.count), Set(entries.map(\.currency)).count == entries.count,
                  entries.allSatisfy({ ["CNY", "USD"].contains($0.currency) }) else { throw Failure.response }
            return entries.map {
                Balance(currency: $0.currency, total: $0.total_balance.value,
                        granted: $0.granted_balance.value, toppedUp: $0.topped_up_balance.value)
            }
        }
    }

    enum Failure: LocalizedError {
        case credentials, response, network, http(Int)
        var errorDescription: String? {
            switch self {
            case .credentials: return "请先保存该官方地址和对应的 API 密钥。"
            case .response: return "服务商未返回有效的账户余额。"
            case .network: return "暂时无法连接余额接口，请稍后重试。"
            case .http(401): return "余额接口未接受当前 API 密钥。"
            case .http(403): return "当前密钥没有查询余额的权限，不影响正常使用推理服务。"
            case .http(429): return "查询次数过多，请稍后重试。"
            case .http(let code): return invoiceText("余额查询失败") + " · HTTP \(code)"
            }
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func query(savedEndpoint: String) async throws -> [Balance] {
        let saved = savedAI()
        guard saved.endpoint == savedEndpoint, Self(settings: saved) == self else { throw Failure.credentials }
        let key = try invoiceAPIKey(for: savedEndpoint).trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.utf8.count <= 16_384,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.credentials }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (body, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw Failure.response }
            guard http.statusCode == 200 else { throw Failure.http(http.statusCode) }
            guard http.expectedContentLength <= Self.limit else { throw Failure.response }
            var content = Data()
            for try await byte in body {
                guard content.count < Self.limit else { throw Failure.response }
                content.append(byte)
            }
            do { return try parse(content) } catch { throw Failure.response }
        } catch let error as Failure { throw error }
        catch { throw Failure.network }
    }
}

struct InvoiceBalanceView: View {
    let settings: AppSettings
    @LocalState private var querying = false
    @LocalState private var balances = [InvoiceBillingProvider.Balance]()
    @LocalState private var checked: Date?
    @LocalState private var notice = ""
    @LocalState private var task: Task<Void, Never>?

    var body: some View {
        WorkspaceCard("账户余额") {
            if let provider = InvoiceBillingProvider(settings: settings) {
                HStack {
                    Text(verbatim: provider.rawValue).font(.headline)
                    Spacer()
                    if querying { ProgressView().controlSize(.small) }
                    Button("查询账户余额") { lookup(provider) }.disabled(querying)
                }
                Text("仅在点击时使用已保存的密钥查询官方接口，不调用模型。余额可能包含其他应用的消费，不计入发票费用。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if provider == .openRouter {
                    Text("OpenRouter 需要余额查询权限，请勿为查询余额而把推理密钥替换成管理密钥。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !notice.isEmpty { Text(invoiceText(notice)).foregroundStyle(.orange) }
                ForEach(balances, id: \.currency) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(invoiceText("可用余额") + "　\(item.currency) \(amount(item.total))").font(.headline)
                        if let granted = item.granted, let paid = item.toppedUp {
                            Text(invoiceText("赠送余额") + " \(amount(granted))　" + invoiceText("充值余额") + " \(amount(paid))")
                        }
                    }.monospacedDigit().textSelection(.enabled)
                }
                if let checked { Text(invoiceText("查询时间") + " · " + checked.formatted()).font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("仅支持已保存的 DeepSeek 和 OpenRouter 官方 API 地址。不会查询第三方中转服务、Codex 或 Harness 余额。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { task?.cancel(); task = nil }
    }

    private func amount(_ value: Decimal) -> String { NSDecimalNumber(decimal: value).stringValue }

    private func lookup(_ provider: InvoiceBillingProvider) {
        querying = true; notice = ""; balances = []; checked = nil
        InvoiceLog.record("balance.started")
        task = Task { @MainActor in
            defer { querying = false }
            do {
                let result = try await provider.query(savedEndpoint: settings.endpoint)
                guard !Task.isCancelled else { return }
                balances = result
                checked = Date()
                InvoiceLog.record("balance.completed")
            } catch {
                guard !Task.isCancelled else { return }
                notice = error.localizedDescription
                let detail: String
                if case InvoiceBillingProvider.Failure.http(let code) = error { detail = "HTTP \(code)" } else { detail = "" }
                InvoiceLog.record("balance.failed", detail: detail)
            }
        }
    }
}
