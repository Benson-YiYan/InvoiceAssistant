import AppKit
import Foundation
import SwiftUI

@MainActor final class InvoiceUpdater: ObservableObject {
    static let shared = InvoiceUpdater()
    static let automaticKey = "ia.update.automatic"
    static let checkedKey = "ia.update.lastCheck"
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"

    @Published private(set) var available: InvoiceRelease?
    @Published private(set) var checking = false
    @Published private(set) var downloading = false
    @Published private(set) var verifying = false
    @Published private(set) var installing = false
    @Published private(set) var received: Int64 = 0
    @Published private(set) var ready: URL?
    @Published private(set) var paused = false
    @Published private(set) var failed = false
    @Published private(set) var installNotice = ""
    @Published private(set) var status = "从 GitHub 正式发布版本中查找 Apple 芯片安装包。"
    @Published private(set) var lastCheck: Date? = UserDefaults.standard.object(forKey: checkedKey) as? Date
    @Published var automatic: Bool = UserDefaults.standard.object(forKey: automaticKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(automatic, forKey: Self.automaticKey)
            if automatic { check(manual: false) }
        }
    }
    var busy: Bool { checking || downloading || verifying || installing }
    private var timer: Timer?
    private var transfer: URLSessionDownloadTask?
    private var transferID: UUID?
    private var session: URLSession?
    private var resumeData: Data?
    private var checkpointOnDisk = false
    private var finishingTermination = false

    private init() {
        if !invoiceLaunchCheck { installNotice = InvoiceInstallReceipt.notice(current: currentVersion) }
    }

    func dismissInstallNotice() {
        installNotice = ""
        InvoiceInstallReceipt.clear()
    }

    func start() {
        guard timer == nil else { return }
        check(manual: automatic && InvoiceResumeCheckpoint.read() != nil)
        timer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.check(manual: false) }
        }
        timer?.tolerance = 60
    }

    func check(manual: Bool) {
        guard !busy else { return }
        installNotice = InvoiceInstallReceipt.notice(current: currentVersion)
        if !manual {
            guard automatic, !paused else { return }
            if let lastCheck, (0..<3_590).contains(Date().timeIntervalSince(lastCheck)) { return }
        }
        checking = true; failed = false
        status = "正在检查 Mac 版更新…"
        InvoiceLog.record("update.started")
        Task {
            defer { checking = false }
            do {
                let current = currentVersion
                let release = try await Task.detached(priority: .utility) {
                    try await Self.fetch(current: current)
                }.value
                let now = Date()
                lastCheck = now
                UserDefaults.standard.set(now, forKey: Self.checkedKey)
                if available != release { resetTransfer(clearCheckpoint: false) }
                available = release
                if let release {
                    let cached = await Task.detached(priority: .utility) { () -> URL? in
                        guard let url = try? release.cacheFile(), (try? release.verify(url)) != nil else { return nil }
                        return url
                    }.value
                    ready = cached
                    status = cached == nil ? "发现新版本。" : "安装包已校验，可随时安装。"
                    if cached == nil, let checkpoint = InvoiceResumeCheckpoint.read(),
                       let data = try? checkpoint.validated(for: release) {
                        resumeData = data; received = checkpoint.received; paused = true
                        checkpointOnDisk = true
                        status = "已恢复上次暂停的下载。点击「继续下载」后继续。"
                    } else { InvoiceResumeCheckpoint.clear() }
                } else { InvoiceResumeCheckpoint.clear(); status = "当前已是最新的 Mac 正式版。" }
                InvoiceLog.record("update.completed", detail: release == nil ? "count=0" : "count=1")
            } catch {
                if case InvoiceRelease.Failure.invalidRelease = error { available = nil; resetTransfer() }
                fail(error, stage: "update")
            }
        }
    }

    nonisolated private static func fetch(current: String) async throws -> InvoiceRelease? {
        guard InvoiceRelease.versionNumbers(current) != nil else { throw InvoiceRelease.Failure.unavailable }
        let client = InvoiceUpdateSession().makeSession()
        defer { client.invalidateAndCancel() }
        var request = URLRequest(url: InvoiceRelease.api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("InvoiceAssistant-Mac/\(current)", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await client.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == InvoiceRelease.api else { throw InvoiceRelease.Failure.untrusted }
        guard http.statusCode == 200 else { throw InvoiceRelease.Failure.http(http.statusCode) }
        guard http.expectedContentLength <= 8_388_608 else { throw InvoiceRelease.Failure.invalidRelease }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 8_388_608 else { throw InvoiceRelease.Failure.invalidRelease }
            data.append(byte)
        }
        return try InvoiceRelease.latest(data, current: current)
    }

    func download(fresh: Bool = false, useAPI: Bool = false) {
        guard !busy, let release = available, ready == nil else { return }
        if fresh || resumeData == nil { resetTransfer() }
        let id = UUID()
        transferID = id
        paused = false; failed = false; downloading = true
        status = resumeData == nil ? "正在下载安装包…" : "正在继续下载…"
        InvoiceLog.record("download.started")
        let delegate = InvoiceUpdateSession(release: release) { [weak self] written in
            Task { @MainActor [weak self] in
                guard let self, self.transferID == id, self.downloading else { return }
                self.received = max(0, written)
            }
        } completion: { [weak self] result, data in
            Task { @MainActor [weak self] in
                guard let self, self.transferID == id else {
                    if case .success(let staging) = result { try? FileManager.default.removeItem(at: staging) }
                    return
                }
                self.transferID = nil
                self.transfer = nil
                self.session?.finishTasksAndInvalidate(); self.session = nil
                self.downloading = false
                switch result {
                case .failure(let error):
                    self.keepCheckpoint(data, release: release)
                    if self.resumeData == nil, !useAPI, release.apiDownloadURL != nil,
                       self.available == release {
                        self.download(useAPI: true)
                        self.status = "正在通过 GitHub 官方备用下载接口重试…"
                        return
                    }
                    self.fail(error, stage: "download")
                case .success(let staging):
                    await self.accept(staging: staging, release: release)
                }
            }
        }
        let client = delegate.makeSession()
        let task: URLSessionDownloadTask
        if let resumeData { task = client.downloadTask(withResumeData: resumeData) }
        else {
            var request = URLRequest(url: useAPI ? (release.apiDownloadURL ?? release.url) : release.url)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            request.setValue("InvoiceAssistant-Mac/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            task = client.downloadTask(with: request)
        }
        resumeData = nil
        session = client; transfer = task
        task.resume()
    }

    func cancel() {
        guard downloading, let task = transfer else { return }
        transferID = nil; transfer = nil; downloading = false
        session?.finishTasksAndInvalidate(); session = nil
        status = "下载已取消，可重新下载。"
        InvoiceLog.record("download.cancelled")
        let candidate = available
        task.cancel { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self, self.available == candidate, !self.busy, self.ready == nil else { return }
                self.keepCheckpoint(data, release: candidate)
                self.status = self.paused ? (self.checkpointOnDisk ? "下载已暂停，重新打开应用后仍可继续。" : "下载已暂停，但无法保存进度。请在本次运行期间继续下载。") : "下载已取消，可重新下载。"
            }
        }
    }

    /// NSApplication waits until URLSession has handed us its restart data.
    /// This is used only for normal Quit; forced process termination cannot be
    /// intercepted by an application.
    func prepareForTermination() -> Bool {
        if finishingTermination { return true }
        guard downloading, let task = transfer else { return false }
        finishingTermination = true
        let candidate = available
        transferID = nil; transfer = nil; downloading = false
        session?.finishTasksAndInvalidate(); session = nil
        task.cancel { [weak self] data in
            Task { @MainActor [weak self] in
                guard let self, self.finishingTermination else { return }
                self.keepCheckpoint(data, release: candidate)
                self.finishTermination()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            // A broken system transfer should not prevent the user quitting.
            self?.finishTermination()
        }
        return true
    }

    private func finishTermination() {
        guard finishingTermination else { return }
        finishingTermination = false
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    private func keepCheckpoint(_ data: Data?, release: InvoiceRelease?) {
        resumeData = nil; paused = false; checkpointOnDisk = false
        guard let data, let release else { InvoiceResumeCheckpoint.clear(); return }
        let checkpoint = InvoiceResumeCheckpoint(release: release, data: data, received: min(received, release.size), saved: Date())
        guard (try? checkpoint.validated(for: release)) != nil else { InvoiceResumeCheckpoint.clear(); return }
        resumeData = data; paused = true
        // A session-only continuation remains possible if this Mac cannot write
        // the checkpoint. Never discard a valid in-memory transfer on disk error.
        do { try checkpoint.write(); checkpointOnDisk = true }
        catch { InvoiceResumeCheckpoint.clear() }
    }

    private func resetTransfer(clearCheckpoint: Bool = true) {
        received = 0; ready = nil; resumeData = nil; paused = false; checkpointOnDisk = false
        if clearCheckpoint { InvoiceResumeCheckpoint.clear() }
    }

    private func accept(staging: URL, release: InvoiceRelease) async {
        verifying = true; status = "正在校验安装包…"
        defer { verifying = false }
        do {
            let file = try await Task.detached(priority: .utility) {
                let fm = FileManager.default
                defer { try? fm.removeItem(at: staging) }
                try release.verify(staging)
                let destination = try release.cacheFile()
                if fm.fileExists(atPath: destination.path) {
                    guard destination.resolvingSymlinksInPath().path == destination.path,
                          (try fm.attributesOfItem(atPath: destination.path))[.type] as? FileAttributeType == .typeRegular
                    else { throw InvoiceRelease.Failure.cache }
                    _ = try fm.replaceItemAt(destination, withItemAt: staging)
                } else { try fm.moveItem(at: staging, to: destination) }
                return destination
            }.value
            received = release.size; ready = file
            InvoiceResumeCheckpoint.clear()
            status = "安装包已通过 SHA-256 校验。可以现在安装，也可稍后回到这里安装。"
            InvoiceLog.record("download.completed")
        } catch { resetTransfer(); fail(error, stage: "download") }
    }

    func deferInstall() {
        guard ready != nil, !busy else { return }
        status = "已保留安装包。准备好后，回到「检查更新」点「安装并重新打开」。"
    }

    func install(_ confirmed: InvoiceRelease) {
        guard !busy, let release = available, release == confirmed, let file = ready else { return }
        installing = true; failed = false; status = "正在重新校验安装包…"
        InvoiceLog.record("install.started")
        Task {
            defer { installing = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    guard try release.cacheFile() == file else { throw InvoiceRelease.Failure.cache }
                    try release.verify(file)
                }.value
            } catch {
                resetTransfer()
                fail(error as? InvoiceRelease.Failure ?? .invalidFile, stage: "install")
                return
            }
            do {
                status = "正在打开 macOS 安装器…"
                let installer = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app", isDirectory: true)
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: installer, configuration: .init())
                try InvoiceUpdateRelaunch.schedule(version: release.version)
                InvoiceInstallReceipt.begin(target: release.version, previous: currentVersion)
                InvoiceLog.record("install.opened")
                NSApp.terminate(nil)
            } catch { fail(InvoiceRelease.Failure.install, stage: "install") }
        }
    }

    private func fail(_ error: Error, stage: String) {
        let reason = (error as? InvoiceRelease.Failure) ?? (error is CocoaError ? .cache : .network)
        failed = true; status = reason.localizedDescription
        let detail: String
        if case .http(let code) = reason { detail = "HTTP \(code)" }
        else { detail = "code=\((error as NSError).code)" }
        InvoiceLog.record(stage + ".failed", detail: detail)
    }
}

struct InvoiceInstallReceipt: Codable {
    let target: String
    let previous: String
    let started: Date
    var finished = false
    static let key = "ia.update.installReceipt"

    static func begin(target: String, previous: String) {
        store(Self(target: target, previous: previous, started: Date()))
    }
    private static func store(_ receipt: Self) {
        guard let data = try? JSONEncoder().encode(receipt), data.count <= 2_048 else { return }
        UserDefaults.standard.set(data, forKey: key)
        UserDefaults.standard.synchronize()
    }
    static func markFinished(target: String) {
        guard var receipt = read(), receipt.target == target else { return }
        receipt.finished = true; store(receipt)
    }
    static func read() -> Self? {
        guard let data = UserDefaults.standard.data(forKey: key), data.count <= 2_048,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              InvoiceRelease.versionNumbers(value.target) != nil,
              InvoiceRelease.versionNumbers(value.previous) != nil else { return nil }
        return value
    }
    static func notice(current: String) -> String { read()?.message(current: current) ?? "" }
    func message(current: String, now: Date = Date()) -> String {
        guard let installed = InvoiceRelease.versionNumbers(current), let expected = InvoiceRelease.versionNumbers(target) else { return "" }
        if !installed.lexicographicallyPrecedes(expected) { return invoiceText("上次更新已完成，当前版本：") + " " + current }
        if finished || now.timeIntervalSince(started) >= 1_800 {
            return invoiceText("上次更新未完成，可能已取消或安装失败。当前版本：") + " " + current + invoiceText("。可以重新安装已保留的安装包。")
        }
        return invoiceText("上次安装尚未确认完成，系统安装器可能仍在运行。当前版本：") + " " + current
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// A second instance of this exact executable only waits for the system
/// Installer. It has no installation, deletion, authorization or script API.
enum InvoiceUpdateRelaunch {
    private static let flag = "--invoice-relaunch"
    private static let appID = "com.benson.invoiceassistant.native"
    private static let app = URL(fileURLWithPath: "/Applications/发票小秘书.app", isDirectory: true)

    static func schedule(version: String) throws {
        guard InvoiceRelease.versionNumbers(version) != nil, Bundle.main.bundleIdentifier == appID,
              let executable = Bundle.main.executableURL, executable.lastPathComponent == "InvoiceAssistant",
              executable.resolvingSymlinksInPath().path == executable.path else { throw InvoiceRelease.Failure.install }
        let monitor = Process()
        monitor.executableURL = executable
        monitor.arguments = [flag, version, String(getpid())]
        monitor.standardInput = FileHandle.nullDevice
        monitor.standardOutput = FileHandle.nullDevice
        monitor.standardError = FileHandle.nullDevice
        try monitor.run()
    }

    @MainActor static func runIfNeeded() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == flag else { return }
        guard args.count == 4, Bundle.main.bundleIdentifier == appID, let parent = pid_t(args[3]), parent > 1,
              InvoiceRelease.versionNumbers(args[2]) != nil else { exit(1) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Cancellation of the system installer leaves the previous version in
        // place. In that case, time out without opening or modifying anything.
        let deadline = ProcessInfo.processInfo.systemUptime + 1_800
        while ProcessInfo.processInfo.systemUptime < deadline {
            if kill(parent, 0) == -1, errno == ESRCH, installedVersionIsReady(args[2]) {
                InvoiceInstallReceipt.markFinished(target: args[2])
                let open = Process()
                open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                open.arguments = [app.path]
                do { try open.run(); open.waitUntilExit(); exit(open.terminationStatus) }
                catch { exit(1) }
            }
            Thread.sleep(forTimeInterval: 2)
        }
        InvoiceInstallReceipt.markFinished(target: args[2])
        exit(0)
    }

    private static func installedVersionIsReady(_ version: String) -> Bool {
        let info = app.appendingPathComponent("Contents/Info.plist")
        let executable = app.appendingPathComponent("Contents/MacOS/InvoiceAssistant")
        guard [app, info, executable].allSatisfy({ $0.path == $0.resolvingSymlinksInPath().path }),
              FileManager.default.isExecutableFile(atPath: executable.path),
              let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == appID,
              plist["CFBundleExecutable"] as? String == "InvoiceAssistant",
              plist["CFBundlePackageType"] as? String == "APPL",
              plist["CFBundleShortVersionString"] as? String == version else { return false }
        let verifier = Process()
        verifier.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verifier.arguments = ["--verify", "--deep", "--strict", app.path]
        do { try verifier.run(); verifier.waitUntilExit(); return verifier.terminationStatus == 0 }
        catch { return false }
    }
}
