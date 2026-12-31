import Foundation
import CryptoKit

struct InvoiceFileStamp: Codable, Equatable {
    let modified: Date
    let size: Int
    let created: Date?

    static let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isHiddenKey,
        .contentModificationDateKey, .creationDateKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey
    ]

    static func read(_ url: URL) throws -> Self? {
        guard url.isFileURL, InvoiceInbox.extensions.contains(url.pathExtension.lowercased()) else { return nil }
        let file = try URL(fileURLWithPath: url.path).resourceValues(forKeys: keys)
        guard file.isRegularFile == true, file.isHidden != true, file.isSymbolicLink != true, file.isAliasFile != true,
              file.ubiquitousItemDownloadingStatus != .notDownloaded,
              let modified = file.contentModificationDate, let size = file.fileSize else { return nil }
        return Self(modified: modified, size: size, created: file.creationDate)
    }
}

struct InvoiceInbox: Codable, Equatable {
    static let extensions = Set(["pdf", "png", "jpg", "jpeg", "tif", "tiff", "heic", "doc", "docx"])
    static let intervalRange = 10...86_400
    var directory: String
    var enabled = false
    var interval = 60
    var seen: [String: InvoiceFileStamp] = [:]
    var lastChecked: Date?
    var safeInterval: Int { min(Self.intervalRange.upperBound, max(Self.intervalRange.lowerBound, interval)) }

    func preview(dates: ClosedRange<Date>? = nil) throws -> InvoiceInboxPreview {
        let files = try listing().filter { dates?.contains($0.value.modified) != false }
        return InvoiceInboxPreview(directory: directory, files: files)
    }

    func listing() throws -> [String: InvoiceFileStamp] {
        let root = URL(fileURLWithPath: directory, isDirectory: true).standardizedFileURL
        guard root.path != "/", directory == root.path, root.resolvingSymlinksInPath().path == directory,
              try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw SecretaryFileError("收票目录已失效，请重新选择。")
        }
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var files: [String: InvoiceFileStamp] = [:]
        for url in urls {
            if let stamp = try? InvoiceFileStamp.read(url) { files[url.lastPathComponent] = stamp }
        }
        return files
    }

    func candidates(_ files: [String: InvoiceFileStamp], includeExisting: Bool, dates: ClosedRange<Date>? = nil,
                    now: Date = Date()) -> [URL] {
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        return files.keys.sorted().compactMap { name in
            guard let stamp = files[name], dates?.contains(stamp.modified) != false else { return nil }
            // Ignore files still being copied. A later tick will see the final size and timestamp.
            if !includeExisting && (seen[name] == stamp || now.timeIntervalSince(stamp.modified) < 3) { return nil }
            return root.appendingPathComponent(name)
        }
    }
}

/// A manual scan can only use the directory and file versions the user reviewed.
struct InvoiceInboxPreview: Equatable {
    let directory: String
    let files: [String: InvoiceFileStamp]

    func restricting(to names: Set<String>) -> Self {
        Self(directory: directory, files: files.filter { names.contains($0.key) })
    }

    func retainedSelection(_ previous: Self, selected: Set<String>) -> Set<String> {
        guard directory == previous.directory else { return [] }
        return selected.filter { files[$0] != nil && files[$0] == previous.files[$0] }
    }

    func checkedURLs(in inbox: InvoiceInbox, listing: [String: InvoiceFileStamp]) throws -> [URL] {
        guard directory == inbox.directory, !files.isEmpty,
              files.allSatisfy({ listing[$0.key] == $0.value }) else {
            throw SecretaryFileError("选中的文件或目录已变化，请刷新预览后重新选择。")
        }
        return inbox.candidates(files, includeExisting: true)
    }
}

struct WorkbenchProgress {
    let title: String
    let completed: Int
    let total: Int
}

struct WorkbenchIssue: Identifiable {
    let id = UUID()
    let name: String
    let reason: String
}

private struct WorkbenchImport {
    var inserted = 0
    var skipped = 0
    var failures = [WorkbenchIssue]()
    var processed = [String: InvoiceFileStamp]()
    var message: String {
        "新增 \(inserted) 笔，跳过 \(skipped) 笔，失败 \(failures.count) 笔。"
    }
}

enum WorkbenchReader {
    /// Avoid loading the entire document into memory or running OCR on known duplicates.
    static func read(_ url: URL, known: Set<String> = [], inbox: String? = nil,
                     expected: InvoiceFileStamp? = nil) throws -> (row: Invoice?, hash: String) {
        if let inbox {
            guard url.deletingLastPathComponent().standardizedFileURL.path == inbox,
                  url.resolvingSymlinksInPath().path == url.path,
                  let expected, try InvoiceFileStamp.read(url) == expected else {
                throw SecretaryFileError("文件位置或内容已改变，暂未导入。")
            }
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: bytes)
        }
        let hash = Data(hasher.finalize()).base64EncodedString()
        if known.contains(hash) { return (nil, hash) }
        let row = try extractInvoice(url)
        if let expected, try InvoiceFileStamp.read(url) != expected {
            throw SecretaryFileError("识别期间文件发生变化，请稍后重试。")
        }
        return (row, hash)
    }
}

extension Ledger {
    /// The old single directory remains the selected source for older ledgers.
    /// An explicit empty array means the user removed every monitoring source.
    var watchSources: [InvoiceInbox] {
        let sources = inboxes ?? inbox.map { [$0] } ?? []
        var seen = Set<String>()
        return sources.filter { !$0.directory.isEmpty && seen.insert($0.directory).inserted }
    }

    mutating func storeInbox(_ source: InvoiceInbox, selecting: Bool = false) {
        var sources = watchSources
        if let index = sources.firstIndex(where: { $0.directory == source.directory }) { sources[index] = source }
        else { sources.append(source) }
        inboxes = sources
        if selecting || inbox == nil || inbox?.directory == source.directory { inbox = source }
    }

    mutating func removeInbox(_ path: String) {
        inboxes = watchSources.filter { $0.directory != path }
        if inbox?.directory == path { inbox = inboxes?.first }
    }

    mutating func acceptInvoice(_ record: Invoice, hash: String, folder: String, scanning: Bool) throws -> Bool {
        guard folder == "root" || folders.contains(where: { $0.id == folder }) else {
            throw SecretaryFileError("目标文件夹已不存在，请重新选择。")
        }
        guard !hashes.values.contains(hash), !scanning || removedHashes?.contains(hash) != true else { return false }
        if scanning {
            let compact = record.text.filter { !$0.isWhitespace }
            guard record.error.isEmpty, !record.invoiceNo.isEmpty || compact.contains("发票") || compact.contains("价税合计") else {
                throw SecretaryFileError("未确认是发票，请检查原件后手动导入。")
            }
        }
        if !record.filePath.isEmpty, let existing = rows.first(where: { $0.filePath == record.filePath }),
           let previous = hashes[existing.id], previous != hash {
            throw SecretaryFileError("同路径的原件内容已变更，请核对旧记录后再导入。")
        }
        guard !duplicate(record, rows) else { return false }
        var row = record
        row.folderId = folder
        if let hit = ruleHit(for: row, using: archiveRules ?? []) {
            row = hit.result
        } else if folder == "root" || folders.contains(where: { $0.id == folder && $0.category != nil }) {
            row.folderId = standardFolderID(row.category) ?? folder
        }
        ensureArchiveFolder(row.folderId)
        rows.append(row)
        hashes[row.id] = hash
        removedHashes?.remove(hash)
        return true
    }
}

extension Store {
    var watchEnabled: Bool { book.inbox?.enabled == true }
    var watchDirectory: String { book.inbox?.directory ?? "" }
    var watchSources: [InvoiceInbox] { book.watchSources }
    var enabledWatchSources: Int { watchSources.filter(\.enabled).count }

    func selectInbox(_ path: String) {
        guard !scanRunning, !busy, !blocked, let source = watchSources.first(where: { $0.directory == path }) else { return }
        do {
            var next = book
            next.storeInbox(source, selecting: true)
            try commitLedger(next)
        } catch { note = error.localizedDescription }
    }

    func removeInbox(_ path: String) {
        guard !scanRunning, !busy, !blocked else { return }
        do {
            var next = book
            next.removeInbox(path)
            try commitLedger(next)
            scheduleInboxChecks()
            scanStatus = "已移除收票来源，目录和发票文件保持不变。"
        } catch { note = error.localizedDescription }
    }

    /// Selecting a folder is a baseline operation. Historical imports always require a distinct click.
    func chooseInbox(_ directory: URL) async throws {
        guard !scanRunning && !busy else { throw SecretaryFileError("请等待当前任务完成。") }
        scanRunning = true
        defer { scanRunning = false }
        let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
        if let existing = watchSources.first(where: { $0.directory == path }) {
            var next = book
            next.storeInbox(existing, selecting: true)
            try commitLedger(next)
            return
        }
        guard watchSources.count < 20 else { throw SecretaryFileError("最多添加 20 个收票目录。") }
        var inbox = InvoiceInbox(directory: path)
        inbox.seen = try await Task.detached(priority: .utility) { try InvoiceInbox(directory: path).listing() }.value
        var next = book
        next.storeInbox(inbox, selecting: true)
        try commitLedger(next)
        scheduleInboxChecks()
        scanStatus = "已选定目录，\(inbox.seen.count) 份已有文件不会自动导入。"
        InvoiceLog.record("watch.changed", detail: "count=\(inbox.seen.count)")
    }

    func setWatchEnabled(_ enabled: Bool) {
        guard var inbox = book.inbox, !inbox.directory.isEmpty else {
            note = "请先在「报销规则 → 自动收票」选择目录。"; return
        }
        guard !scanRunning, !busy, !blocked, enabled != inbox.enabled else { return }
        inbox.enabled = enabled
        updateInbox(inbox)
    }

    func setWatchInterval(_ seconds: Int) {
        guard !scanRunning, !busy, !blocked, var inbox = book.inbox, InvoiceInbox.intervalRange.contains(seconds), seconds != inbox.interval else { return }
        inbox.interval = seconds
        updateInbox(inbox)
    }

    private func updateInbox(_ inbox: InvoiceInbox) {
        do {
            var next = book
            next.storeInbox(inbox)
            try commitLedger(next)
            scheduleInboxChecks()
            scanStatus = inbox.enabled ? "自动收票已开启。" : "自动收票已暂停。"
            InvoiceLog.record(inbox.enabled ? "watch.started" : "watch.stopped", detail: "count=\(inbox.interval)")
        } catch { note = error.localizedDescription }
    }

    func scheduleInboxChecks() {
        watchTask?.cancel()
        watchTask = nil
        guard enabledWatchSources > 0, !blocked else { return }
        watchTask = Task { @MainActor [weak self] in
            var checked = [String: Date]()
            while !Task.isCancelled {
                guard let sources = self?.watchSources.filter(\.enabled), !sources.isEmpty else { break }
                for source in sources {
                    guard !Task.isCancelled else { break }
                    let now = Date()
                    if let last = checked[source.directory], now.timeIntervalSince(last) < Double(source.safeInterval) { continue }
                    guard self?.scanRunning == false, self?.busy == false else { continue }
                    await self?.scanInbox(includeExisting: false, directory: source.directory)
                    checked[source.directory] = now
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
            }
        }
    }

    func scanInbox(includeExisting: Bool, selection: InvoiceInboxPreview? = nil, directory: String? = nil) async {
        let requested = directory ?? selection?.directory ?? watchDirectory
        guard !scanRunning && !busy && !blocked, let inbox = watchSources.first(where: { $0.directory == requested }), includeExisting || inbox.enabled else {
            if includeExisting { scanStatus = "请等待当前任务完成，或检查账本状态。" }
            return
        }
        scanRunning = true
        defer { scanRunning = false }
        do {
            let listing = try await Task.detached(priority: .utility) { try inbox.listing() }.value
            guard !Task.isCancelled && watchSources.contains(where: { $0.directory == inbox.directory }) else { return }
            let urls: [URL]
            if includeExisting {
                guard let selection else { scanStatus = "请预览并勾选要补扫的文件。"; note = scanStatus; return }
                urls = try selection.checkedURLs(in: inbox, listing: listing)
            } else {
                urls = inbox.candidates(listing, includeExisting: false)
            }
            if urls.isEmpty {
                var next = book
                var checked = inbox
                checked.lastChecked = Date()
                next.storeInbox(checked)
                try commitLedger(next)
                if includeExisting { scanStatus = "此范围内没有支持的文件。"; note = scanStatus }
                return
            }
            let result = await importFiles(urls, folder: "root", inbox: inbox, stamps: listing)
            guard let current = watchSources.first(where: { $0.directory == inbox.directory }) else { return }
            var next = book
            // Retain only observed entries. Manual date-limited scans must not mark unrelated files as seen.
            var seen = current.seen.filter { listing[$0.key] != nil }
            seen.merge(result.processed) { _, new in new }
            var updated = current
            updated.seen = seen
            updated.lastChecked = Date()
            next.storeInbox(updated)
            try commitLedger(next)
            if Task.isCancelled {
                scanStatus = "已停止。" + result.message
                if includeExisting { note = scanStatus; workbenchIssues = result.failures }
                InvoiceLog.record("watch.stopped", detail: "count=\(result.inserted)")
            } else {
                scanStatus = result.message
                if includeExisting || result.inserted > 0 || !result.failures.isEmpty { finishImport(result) }
            }
        } catch {
            scanStatus = "收票检查失败：" + error.localizedDescription
            if includeExisting { note = scanStatus }
            InvoiceLog.record("watch.failed", detail: "code=\((error as NSError).code)")
        }
    }

    func ingest(_ urls: [URL], folder: String) async {
        guard !busy && !scanRunning && !blocked else { note = "请等待当前任务完成，或检查账本状态。"; return }
        busy = true
        defer { busy = false; batchProgress = nil }
        let result = await importFiles(urls, folder: folder)
        finishImport(result)
    }

    private func finishImport(_ result: WorkbenchImport) {
        workbenchIssues = result.failures
        note = result.message
        InvoiceLog.record("import.completed", detail: "count=\(result.inserted)")
        if !result.failures.isEmpty { InvoiceLog.record("import.failed", detail: "count=\(result.failures.count)") }
        if result.inserted > 0 { SecretaryNotifications.finished("发票导入完成") }
    }

    private func importFiles(_ urls: [URL], folder: String, inbox: InvoiceInbox? = nil,
                             stamps: [String: InvoiceFileStamp] = [:]) async -> WorkbenchImport {
        var result = WorkbenchImport()
        var known = Set(book.hashes.values)
        if inbox != nil { known.formUnion(book.removedHashes ?? []) }
        for (index, url) in urls.enumerated() {
            if Task.isCancelled { break }
            let name = url.lastPathComponent
            let stamp = stamps[name]
            if inbox != nil { scanStatus = "正在收票 \(index + 1) / \(urls.count)" }
            else { note = "正在识别 \(index + 1) / \(urls.count) · " + name }
            do {
                let parsed = try await Task.detached(priority: .utility) { [known] in
                    try WorkbenchReader.read(url, known: known, inbox: inbox?.directory, expected: stamp)
                }.value
                guard !Task.isCancelled else { break }
                if let row = parsed.row {
                    var next = book
                    if try next.acceptInvoice(row, hash: parsed.hash, folder: folder, scanning: inbox != nil) {
                        try commitLedger(next)
                        result.inserted += 1
                    } else { result.skipped += 1 }
                } else { result.skipped += 1 }
                known.insert(parsed.hash)
            } catch {
                result.failures.append(WorkbenchIssue(name: name, reason: error.localizedDescription))
            }
            if let stamp { result.processed[name] = stamp }
        }
        return result
    }
}
