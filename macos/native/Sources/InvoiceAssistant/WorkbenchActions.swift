import Foundation

extension Folder {
    var displayName: String { name == category ? invoiceText(name) : name }
}

enum WorkbenchSelection {
    static func context(_ clicked: String, selected: Set<String>, visible: Set<String>) -> Set<String> {
        guard visible.contains(clicked) else { return [] }
        return selected.contains(clicked) ? selected.intersection(visible) : [clicked]
    }

    static func toggle(_ clicked: String, selected: Set<String>, order: [String], anchor: String?, shift: Bool) -> Set<String> {
        var ids = selected.intersection(order)
        guard let index = order.firstIndex(of: clicked) else { return ids }
        if shift, let anchor, let start = order.firstIndex(of: anchor) {
            ids.formUnion(order[min(index, start)...max(index, start)])
        } else if !ids.insert(clicked).inserted {
            ids.remove(clicked)
        }
        return ids
    }

    static func folders(_ proposed: Set<String>, previous: Set<String>) -> Set<String> {
        guard !proposed.isEmpty else { return ["root"] }
        guard proposed.count > 1, proposed.contains("root") else { return proposed }
        return previous.contains("root") ? proposed.subtracting(["root"]) : ["root"]
    }
}

struct WorkbenchRemoval {
    let rowIDs: Set<String>
    let folderIDs: Set<String>
    let title: String
    let description: String

    init(rows: [Invoice]) {
        rowIDs = Set(rows.map(\.id))
        folderIDs = []
        title = String(format: invoiceText("删除 %lld 张发票？"), Int64(rowIDs.count))
        description = rows.prefix(3).map {
            let name = $0.vendor.isEmpty ? $0.fileName : $0.vendor
            let value = $0.amount == nil ? invoiceText("待补金额") : "¥ \(money([$0]))"
            return "\(name.prefix(28)) · \(value)"
        }.joined(separator: "\n") + (rows.count > 3 ? "\n…" : "")
    }

    init?(folders: Set<String>, ledger: Ledger) {
        guard !folders.contains("root"), !folders.isEmpty else { return nil }
        let selected = ledger.folders.filter { folders.contains($0.id) }
        guard selected.count == folders.count else { return nil }
        let branch = ledger.workbenchBranch(folders)
        folderIDs = branch
        rowIDs = Set(ledger.rows.filter { branch.contains($0.folderId) }.map(\.id))
        title = String(format: invoiceText("删除 %lld 个文件夹及其中 %lld 张发票？"), Int64(branch.count), Int64(rowIDs.count))
        let names = selected.prefix(3).map { String($0.displayName.prefix(24)) }.joined(separator: "、")
        let standard = ledger.folders.contains { branch.contains($0.id) && $0.category != nil }
        description = names + (folders.count > 3 ? "…" : "") + " " + invoiceText("（含子文件夹）")
            + (standard ? "\n" + invoiceText("以后自动分类时会按需重建标准分类目录。") : "")
    }
}

extension Ledger {
    func workbenchBranch(_ ids: Set<String>) -> Set<String> {
        var descendants = ids
        let children = Dictionary(grouping: folders, by: \.parentId)
        var queue = Array(ids)
        while let item = queue.popLast() {
            for folder in children[item] ?? [] where descendants.insert(folder.id).inserted {
                queue.append(folder.id)
            }
        }
        return descendants
    }

    func workbenchPath(_ id: String) -> [Folder] {
        var key = id, path = [Folder](), seen = Set<String>()
        while key != "root", seen.insert(key).inserted, let item = folders.first(where: { $0.id == key }) {
            path.append(item)
            key = item.parentId
        }
        return path.reversed()
    }

    var workbenchDestinations: [(id: String, title: String)] {
        folders.map { item in
            (id: item.id, title: workbenchPath(item.id).map(\.displayName).joined(separator: " › "))
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    mutating func removeFromWorkbench(_ request: WorkbenchRemoval) -> Bool {
        guard !request.folderIDs.contains("root") else { return false }
        if !request.folderIDs.isEmpty {
            // A changed subtree must be reviewed again, never silently orphan new records.
            guard let latest = WorkbenchRemoval(folders: request.folderIDs, ledger: self),
                  latest.folderIDs == request.folderIDs, latest.rowIDs == request.rowIDs else { return false }
        }
        rows.removeAll { request.rowIDs.contains($0.id) }
        folders.removeAll { request.folderIDs.contains($0.id) }
        checked.subtract(request.rowIDs)
        var removed = removedHashes ?? []
        for id in request.rowIDs {
            if let hash = hashes.removeValue(forKey: id) { removed.insert(hash) }
        }
        removedHashes = removed
        if let rules = archiveRules {
            archiveRules = rules.map { rule in
                var updated = rule
                if request.folderIDs.contains(rule.folderID) { updated.enabled = false }
                return updated
            }
        }
        return true
    }

    mutating func moveWorkbenchRows(_ ids: Set<String>, into destination: String) {
        let folder = folders.first { $0.id == destination }
        guard destination == "root" || folder != nil else { return }
        for i in rows.indices where ids.contains(rows[i].id) {
            rows[i].folderId = destination
            if let category = folder?.category, categories.contains(category), category != rows[i].category {
                rows[i].category = category
                rows[i].status = "待复核"
                checked.remove(rows[i].id)
            }
        }
    }
}
