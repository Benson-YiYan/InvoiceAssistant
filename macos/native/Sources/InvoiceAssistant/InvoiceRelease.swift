import CryptoKit
import Foundation

/// A package is trusted only after matching both the release metadata and
/// the bytes of the download. Never derive an installer path from a tag.
struct InvoiceRelease: Equatable, Codable, Sendable {
    let version: String
    let url: URL
    let digest: String
    let size: Int64
    let notes: String
    var assetID: Int64? = nil
    var apiDownloadURL: URL? {
        guard let assetID, assetID > 0 else { return nil }
        return URL(string: "https://api.github.com/repos/Benson-YiYan/InvoiceAssistant/releases/assets/\(assetID)")
    }
    var name: String { "InvoiceAssistant-\(version)-arm64.pkg" }
    static let api = URL(string: "https://api.github.com/repos/Benson-YiYan/InvoiceAssistant/releases?per_page=100")!
    private static let prefix = "https://github.com/Benson-YiYan/InvoiceAssistant/releases/download/"
    private static let maxSize: Int64 = 512 * 1_024 * 1_024

    enum Failure: LocalizedError {
        case unavailable, invalidRelease, untrusted, invalidFile, verify, cache, http(Int), network, install
        var errorDescription: String? {
            switch self {
            case .unavailable: return "当前为开发版本，请在正式安装的发票小秘书中检查更新。"
            case .invalidRelease: return "更新资料不完整，或缺少可验证的安装包。已停止更新。"
            case .untrusted: return "下载地址不属于指定的 GitHub 发布渠道，已停止更新。"
            case .invalidFile: return "安装包不完整，或文件大小与发布信息不符。请重新下载。"
            case .verify: return "安装包未通过 SHA-256 校验。请重新下载。"
            case .cache: return "无法安全保存安装包，请检查本机可用空间和缓存目录权限。"
            case .http(404): return "暂时找不到正式发布页或安装包，请稍后重试。"
            case .http(403), .http(429): return "GitHub 暂时限制了访问，请稍后重试。"
            case .http(let code): return "GitHub · HTTP \(code) · " + invoiceText("请稍后重试。")
            case .network: return "无法连接 GitHub，请检查网络后重试。"
            case .install: return "未能启动系统安装器。安装包已保留，可以重试或在访达中打开。"
            }
        }
    }

    private struct FeedItem: Decodable {
        struct Asset: Decodable {
            let id: Int64?
            let name: String
            let browser_download_url: String?
            let digest: String?
            let size: Int64?
        }
        let assets: [Asset]
        let body: String?
        let prerelease: Bool
        let draft: Bool
    }

    static func versionNumbers(_ text: String) -> [Int]? {
        guard text.utf8.count <= 20,
              text.range(of: #"^(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}\z"#,
                         options: .regularExpression) != nil else { return nil }
        return text.split(separator: ".").compactMap { Int($0) }
    }

    static func packageURL(_ raw: String, name: String) -> URL? {
        guard raw.hasPrefix(prefix), raw.utf8.count <= 512 else { return nil }
        let parts = raw.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == name,
              parts[0].range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z"#, options: .regularExpression) != nil,
              name.range(of: #"^InvoiceAssistant-[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}-arm64\.pkg\z"#,
                         options: .regularExpression) != nil else { return nil }
        return URL(string: raw)
    }

    func acceptsDownload(_ target: URL?) -> Bool {
        guard let target else { return false }
        if target.absoluteString == url.absoluteString || target == apiDownloadURL { return true }
        guard let parts = URLComponents(url: target, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.fragment == nil, let host = parts.percentEncodedHost,
              ["release-assets.githubusercontent.com", "objects.githubusercontent.com",
               "github-releases.githubusercontent.com"].contains(host.lowercased()) else { return false }
        return true
    }

    static func latest(_ data: Data, current: String) throws -> Self? {
        guard let currentNumbers = versionNumbers(current) else { throw Failure.unavailable }
        guard data.count <= 8_388_608,
              let feed = try? JSONDecoder().decode([FeedItem].self, from: data) else { throw Failure.invalidRelease }
        var best = currentNumbers
        var result: Self?
        for release in feed where !release.draft && !release.prerelease {
            for asset in release.assets {
                guard asset.name.hasPrefix("InvoiceAssistant-"), asset.name.hasSuffix("-arm64.pkg") else { continue }
                let version = String(asset.name.dropFirst("InvoiceAssistant-".count).dropLast("-arm64.pkg".count))
                guard let candidate = versionNumbers(version), best.lexicographicallyPrecedes(candidate) else { continue }
                best = candidate
                result = nil
                guard let raw = asset.browser_download_url, let url = packageURL(raw, name: asset.name),
                      let size = asset.size, (1...maxSize).contains(size), let digest = asset.digest,
                      digest.range(of: #"^sha256:[0-9a-fA-F]{64}\z"#, options: .regularExpression) != nil else { continue }
                result = Self(version: version, url: url, digest: String(digest.dropFirst(7)).lowercased(),
                              size: size, notes: String((release.body ?? "").prefix(12_000)).trimmingCharacters(in: .whitespacesAndNewlines), assetID: asset.id)
            }
        }
        // Do not silently offer an older release when the newest one failed validation.
        if best != currentNumbers && result == nil { throw Failure.invalidRelease }
        return result
    }

    func verify(_ file: URL) throws {
        let fileManager = FileManager.default
        guard file.isFileURL, file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
              let attrs = try? fileManager.attributesOfItem(atPath: file.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.int64Value == size,
              (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { throw Failure.invalidFile }
        let stream = try FileHandle(forReadingFrom: file)
        defer { try? stream.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try stream.read(upToCount: 256 * 1_024), !data.isEmpty {
            try Task.checkCancellation()
            count += Int64(data.count)
            guard count <= size else { throw Failure.invalidFile }
            hash.update(data: data)
        }
        guard count == size else { throw Failure.invalidFile }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == digest else { throw Failure.verify }
    }

    func cacheFile() throws -> URL {
        try Self.cacheDirectory().appendingPathComponent(name)
    }

    static func cacheDirectory(create: Bool = true) throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: create)
            .resolvingSymlinksInPath()
        let dir = base.appendingPathComponent("com.benson.invoiceassistant.native.updates", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            guard create else { throw Failure.cache }
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let attrs = try fm.attributesOfItem(atPath: dir.path)
        guard dir.resolvingSymlinksInPath().path == dir.path,
              attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw Failure.cache }
        return dir
    }
}

/// Only a paused URLSession transfer can be restored, and only after the fresh
/// release feed agrees with every byte-verification field of this checkpoint.
struct InvoiceResumeCheckpoint: Codable {
    let release: InvoiceRelease
    let data: Data
    let received: Int64
    let saved: Date
    static let maxData = 1_048_576
    private static let fileName = "paused-download.json"

    func validated(for candidate: InvoiceRelease, now: Date = Date()) throws -> Data {
        guard release.version == candidate.version, release.url == candidate.url,
              release.digest == candidate.digest, release.size == candidate.size,
              release.assetID == candidate.assetID,
              (0...604_800).contains(now.timeIntervalSince(saved)),
              (1...Self.maxData).contains(data.count), (0...candidate.size).contains(received),
              let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let original = object["NSURLSessionResumeOriginalRequest"] as? Data,
              let request = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSURLRequest.self, from: original),
              let requestURL = request.url, requestURL == candidate.url || requestURL == candidate.apiDownloadURL,
              Self.safe(request) else { throw InvoiceRelease.Failure.invalidFile }
        if let raw = object["NSURLSessionResumeCurrentRequest"] {
            guard let archive = raw as? Data,
                  let current = try NSKeyedUnarchiver.unarchivedObject(ofClass: NSURLRequest.self, from: archive),
                  candidate.acceptsDownload(current.url), Self.safe(current) else { throw InvoiceRelease.Failure.untrusted }
        }
        if let name = object["NSURLSessionResumeInfoTempFileName"] {
            guard let name = name as? String, name.hasPrefix("CFNetworkDownload_"),
                  name == (name as NSString).lastPathComponent, name.utf8.count <= 240 else { throw InvoiceRelease.Failure.cache }
        }
        if let path = object["NSURLSessionResumeInfoLocalPath"] {
            guard let path = path as? String else { throw InvoiceRelease.Failure.cache }
            let file = URL(fileURLWithPath: path).standardizedFileURL
            let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
            guard file.path == file.resolvingSymlinksInPath().path,
                  file.path.hasPrefix(temporary), file.lastPathComponent.hasPrefix("CFNetworkDownload_") else {
                throw InvoiceRelease.Failure.cache
            }
        }
        return data
    }

    private static func safe(_ request: NSURLRequest) -> Bool {
        request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil &&
        !(request.allHTTPHeaderFields ?? [:]).keys.contains {
            ["authorization", "cookie", "proxy-authorization"].contains($0.lowercased())
        }
    }

    static func read() -> Self? {
        guard let directory = try? InvoiceRelease.cacheDirectory(create: false) else { return nil }
        let url = directory.appendingPathComponent(fileName)
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .linkCountKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.linkCount == 1,
              (info.fileSize ?? Int.max) <= 2_000_000,
              let bytes = try? Data(contentsOf: url), let checkpoint = try? JSONDecoder().decode(Self.self, from: bytes),
              (try? checkpoint.validated(for: checkpoint.release)) != nil else { return nil }
        return checkpoint
    }

    func write() throws {
        _ = try validated(for: release)
        let file = try InvoiceRelease.cacheDirectory().appendingPathComponent(Self.fileName)
        if FileManager.default.fileExists(atPath: file.path) {
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .linkCountKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, info.linkCount == 1 else { throw InvoiceRelease.Failure.cache }
        }
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func clear() {
        guard let dir = try? InvoiceRelease.cacheDirectory(create: false) else { return }
        let file = dir.appendingPathComponent(fileName)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .linkCountKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.linkCount == 1 else { return }
        try? FileManager.default.removeItem(at: file)
    }
}

/// The only allowed redirect is the release asset's own HTTPS handoff to
/// GitHub's CDN. The API feed does not follow redirects.
final class InvoiceUpdateSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let release: InvoiceRelease?
    let progress: @Sendable (Int64) -> Void
    let completion: @Sendable (Result<URL, Error>, Data?) -> Void

    init(release: InvoiceRelease? = nil, progress: @escaping @Sendable (Int64) -> Void = { _ in },
         completion: @escaping @Sendable (Result<URL, Error>, Data?) -> Void = { _, _ in }) {
        self.release = release
        self.progress = progress
        self.completion = completion
    }

    func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = release == nil ? 45 : 1_800
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(release?.acceptsDownload(request.url) == true ? request : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let release else { return }
        guard totalBytesWritten <= release.size else {
            completion(.failure(InvoiceRelease.Failure.invalidFile), nil)
            downloadTask.cancel()
            return
        }
        progress(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let release, let response = downloadTask.response as? HTTPURLResponse,
              release.acceptsDownload(response.url) else {
            completion(.failure(InvoiceRelease.Failure.untrusted), nil); return
        }
        guard response.statusCode == 200 || response.statusCode == 206 else {
            completion(.failure(InvoiceRelease.Failure.http(response.statusCode)), nil); return
        }
        // URLSession deletes its file as soon as this method returns. Hold a
        // private randomly named staging file while the UI verifies it.
        do {
            let path = try release.cacheFile().deletingLastPathComponent()
                .appendingPathComponent("\(UUID().uuidString).partial")
            try FileManager.default.moveItem(at: location, to: path)
            completion(.success(path), nil)
        } catch { completion(.failure(InvoiceRelease.Failure.cache), nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        completion(.failure(error), resumeData)
    }
}
