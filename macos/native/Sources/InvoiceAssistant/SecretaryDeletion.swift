import SwiftUI

struct SecretaryDeletedBatch: Codable, Identifiable {
    var id = UUID().uuidString
    var date = Date()
    var rows: [Invoice]
    var checked: Set<String>
    var hashes: [String: String]
}

extension Store {
    var secretaryRecoveryFolder: URL { url.deletingLastPathComponent().appendingPathComponent("deleted-invoice-records", isDirectory: true) }
    func secretaryDeletedBatches(onUnreadable: ((Int) -> Void)? = nil) throws -> [SecretaryDeletedBatch] {
        let directory = secretaryRecoveryFolder
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        guard directory.path == directory.resolvingSymlinksInPath().path else { throw SecretaryOperations.invalid }
        var skipped = 0
        let batches: [SecretaryDeletedBatch] = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            .filter { $0.pathExtension == "json" }.compactMap { file in
                var valid = false
                defer { if !valid { skipped += 1 } }
                guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 30_000_000,
                      let bytes = try? Data(contentsOf: file),
                      let batch = try? JSONDecoder().decode(SecretaryDeletedBatch.self, from: bytes) else { return nil }
                let ids = Set(batch.rows.map(\.id))
                guard UUID(uuidString: batch.id)?.uuidString == batch.id, file.lastPathComponent == batch.id + ".json",
                      !batch.rows.isEmpty, batch.rows.count <= 200, ids.count == batch.rows.count,
                      batch.checked.isSubset(of: ids), Set(batch.hashes.keys).isSubset(of: ids) else { return nil }
                valid = true
                return batch
            }.sorted { $0.date > $1.date }
        onUnreadable?(skipped)
        return batches
    }
    func archiveSecretaryDeletion(_ rows: [Invoice]) throws {
        guard !blocked, !busy, !scanRunning, !rows.isEmpty else { throw SecretaryOperations.invalid }
        let ids = Set(rows.map(\.id))
        guard ids.count == rows.count, rows.allSatisfy({ row in book.rows.contains(row) }) else { throw SecretaryOperations.stale }
        let batch = SecretaryDeletedBatch(rows: rows, checked: book.checked.intersection(ids), hashes: book.hashes.filter { ids.contains($0.key) })
        let folder = secretaryRecoveryFolder
        guard folder.path == folder.resolvingSymlinksInPath().path else { throw SecretaryOperations.invalid }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent(batch.id + ".json")
        let data = try JSONEncoder().encode(batch)
        guard data.count <= 30_000_000 else { throw SecretaryFileError("本批记录太大，请分批删除。") }
        try data.write(to: file, options: .withoutOverwriting)
        var next = book
        guard next.removeFromWorkbench(WorkbenchRemoval(rows: rows)) else { throw SecretaryOperations.stale }
        do { try commitLedger(next) }
        catch { try? FileManager.default.removeItem(at: file); throw error }
        InvoiceLog.record("workspace.changed", detail: "count=\(rows.count)")
    }
    func restoreSecretaryDeletion(_ id: String) throws {
        guard !blocked, !busy, !scanRunning,
              let batch = try secretaryDeletedBatches().first(where: { $0.id == id }) else { throw SecretaryOperations.stale }
        guard !batch.rows.isEmpty, batch.rows.allSatisfy({ row in
            !book.rows.contains(where: { $0.id == row.id }) && !duplicate(row, book.rows) &&
            (batch.hashes[row.id].map { !book.hashes.values.contains($0) } ?? true)
        }) else {
            throw SecretaryFileError("账本已含相同票据，请先核对重复记录；本批未恢复。")
        }
        let file = secretaryRecoveryFolder.appendingPathComponent(batch.id + ".json")
        let restored = secretaryRecoveryFolder.appendingPathComponent(batch.id + ".restored")
        var next = book
        let folderIDs = Set(next.folders.map(\.id)).union(["root"])
        next.rows += batch.rows.map { row in var row = row; if !folderIDs.contains(row.folderId) { row.folderId = "root" }; return row }
        next.checked.formUnion(batch.checked)
        next.hashes.merge(batch.hashes) { current, _ in current }
        next.removedHashes = (next.removedHashes ?? []).subtracting(batch.hashes.values)
        // Commit first: a crash must never hide the only restorable copy.
        // A left-over backup is harmless; duplicate checks prevent replay.
        try commitLedger(next)
        try? FileManager.default.moveItem(at: file, to: restored)
    }
}

struct SecretaryDeletionRecoveryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: Store
    @LocalState private var batches = [SecretaryDeletedBatch]()
    @LocalState private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("恢复小秘书删除的发票记录").font(.title2.bold())
            Text("原件不受影响。恢复会保留票据金额和核对状态；原文件夹已删除时放回根目录。")
                .foregroundStyle(.secondary)
            if batches.isEmpty { ContentUnavailableView("没有待恢复记录", systemImage: "tray") }
            else {
                List(batches) { batch in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(batch.date.formatted())
                            Text("\(batch.rows.count) 张 · ¥ \(money(batch.rows))").monospacedDigit()
                        }
                        Spacer()
                        Button("恢复") {
                            do { try store.restoreSecretaryDeletion(batch.id); load() }
                            catch { self.error = error.localizedDescription }
                        }.disabled(store.busy || store.scanRunning || store.blocked)
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 620, height: 450).onAppear { load() }
    }
    private func load() {
        do {
            error = ""
            batches = try store.secretaryDeletedBatches { skipped in
                if skipped > 0 { error = "\(skipped) 个恢复备份无法读取，已跳过；其他批次仍可恢复。" }
            }.filter { batch in !batch.rows.allSatisfy { store.book.rows.contains($0) } }
        }
        catch { self.error = error.localizedDescription }
    }
}
