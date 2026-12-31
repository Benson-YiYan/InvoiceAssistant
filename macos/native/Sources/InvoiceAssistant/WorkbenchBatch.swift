import Foundation

enum WorkbenchBatchMode: String {
    case review = "AI 复核", recognize = "补识别原件"
}

extension Ledger {
    /// A retry fills gaps only. It must not replace manually checked values,
    /// silently accept a changed source file, or mutate another invoice.
    mutating func supplement(_ record: Invoice, from source: Invoice, hash: String) throws {
        guard let index = rows.firstIndex(where: { $0.id == record.id }), rows[index] == record else {
            throw SecretaryFileError("记录已更改，请重新选票。")
        }
        guard hashes[record.id] == nil || hashes[record.id] == hash,
              !hashes.contains(where: { $0.key != record.id && $0.value == hash }),
              record.invoiceNo.isEmpty || source.invoiceNo.isEmpty || record.invoiceNo == source.invoiceNo else {
            throw SecretaryFileError("原件内容已变更、与其他记录相同，或识别的票号与登记不符，未修改。")
        }
        var row = record
        row.text = source.text
        if row.vendor.isEmpty { row.vendor = source.vendor }
        if row.date.isEmpty { row.date = source.date }
        if row.invoiceNo.isEmpty { row.invoiceNo = source.invoiceNo }
        if row.summary.isEmpty { row.summary = source.summary }
        if row.amount == nil { row.amount = source.amount }
        guard !duplicate(row, rows) else { throw SecretaryFileError("新识别的票号与已有记录重复。") }
        row.error = source.error
        if row != record {
            row.status = "待复核"
            checked.remove(row.id)
        }
        rows[index] = row
        hashes[row.id] = hash
    }

    mutating func acceptReview(_ result: Invoice, original: Invoice) throws {
        guard let index = rows.firstIndex(where: { $0.id == original.id }), rows[index] == original,
              original.id == result.id else { throw SecretaryFileError("记录已更改，请重新选票。") }
        var row = result
        row.amount = original.amount ?? result.amount
        row.invoiceNo = original.invoiceNo.isEmpty ? result.invoiceNo : original.invoiceNo
        guard !duplicate(row, rows) else { throw SecretaryFileError("复核得到的票号与已有记录重复，未修改。") }
        if let id = standardFolderID(row.category),
           original.folderId == "root" || folders.contains(where: { $0.id == original.folderId && $0.category != nil }) {
            ensureArchiveFolder(id)
            row.folderId = id
        }
        row.status = "AI 已整理，待复核"
        rows[index] = row
        checked.remove(row.id)
    }
}

extension Store {
    func startBatch(_ batch: [Invoice], mode: WorkbenchBatchMode) {
        guard !batch.isEmpty, !blocked, !busy, !scanRunning, batchTask == nil else {
            note = "无法开始，请检查任务状态和所选发票。"; return
        }
        busy = true
        batchProgress = WorkbenchProgress(title: mode.rawValue, completed: 0, total: batch.count)
        workbenchIssues = []
        batchTask = Task { @MainActor in
            await processBatch(batch, mode: mode, review: { row, rules in try await aiReview(row, rules: rules) })
            batchProgress = nil
            busy = false
            batchTask = nil
        }
    }

    func processBatch(_ batch: [Invoice], mode: WorkbenchBatchMode,
                      review: (Invoice, String) async throws -> Invoice) async {
        let log = mode == .review ? "review" : "ocr"
        InvoiceLog.record(log + ".started", detail: "count=\(batch.count)")
        let rules = book.rules
        var done = 0, issues = [WorkbenchIssue]()
        for (index, row) in batch.enumerated() {
            guard !Task.isCancelled else { break }
            batchProgress = WorkbenchProgress(title: mode.rawValue, completed: index, total: batch.count)
            do {
                guard book.rows.contains(row) else { throw SecretaryFileError("记录已变更，已跳过。") }
                let next: Ledger
                switch mode {
                case .review:
                    let result = try await review(row, rules)
                    try Task.checkCancellation()
                    var update = book
                    try update.acceptReview(result, original: row)
                    next = update
                case .recognize:
                    guard !row.filePath.isEmpty else { throw SecretaryFileError("未关联电子原件。") }
                    let parsed = try await Task.detached(priority: .utility) {
                        try WorkbenchReader.read(URL(fileURLWithPath: row.filePath))
                    }.value
                    try Task.checkCancellation()
                    guard let source = parsed.row else { throw SecretaryFileError("原件无法读取。") }
                    var update = book
                    try update.supplement(row, from: source, hash: parsed.hash)
                    next = update
                }
                try commitLedger(next)
                done += 1
            } catch {
                if Task.isCancelled { break }
                issues.append(WorkbenchIssue(name: row.fileName, reason: error.localizedDescription))
            }
        }
        let remaining = batch.count - done - issues.count
        workbenchIssues = issues
        note = (Task.isCancelled ? "已停止。" : "") + "完成 \(done) 笔，失败 \(issues.count) 笔，未处理 \(remaining) 笔。"
        InvoiceLog.record(log + (Task.isCancelled ? ".cancelled" : ".completed"), detail: "count=\(done)")
        if !issues.isEmpty { InvoiceLog.record(log + ".failed", detail: "count=\(issues.count)") }
        if done > 0 && !Task.isCancelled { SecretaryNotifications.finished(mode == .review ? "AI 复核完成" : "批量整理完成") }
    }
}
