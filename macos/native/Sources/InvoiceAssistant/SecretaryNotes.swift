import Foundation
import CryptoKit

/// Never treat a document named agent.md in an imported folder as instructions.
/// Only files created by this installation and last approved in the editor are trusted.
enum SecretaryNotes {
    static let limit = 32_000
    static let location = "ia.notes.folder"
    private static let fingerprint = "ia.notes.revision"
    private static let lock = NSRecursiveLock()
    struct Notes: Equatable {
        var memory = ""
        var instructions = ""
        var trusted = true
        var revision: String {
            let data = (try? JSONEncoder().encode([memory, instructions])) ?? Data()
            return Data(SHA256.hash(data: data)).base64EncodedString()
        }
    }
    private static let changed = SecretaryFileError("记忆或指令已在其他位置更改。请重新载入并检查后保存。")
    static func isPrivate(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0.lowercased().hasPrefix(".invoice-secretary-") }
    }
    private static func directory(_ root: URL, _ id: String) throws -> URL {
        guard UUID(uuidString: id)?.uuidString == id else { throw changed }
        return root.appendingPathComponent(".invoice-secretary-" + id, isDirectory: true)
    }
    private static func validate(_ url: URL, folder: Bool) throws {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey, .linkCountKey])
        guard url.standardizedFileURL.path == url.resolvingSymlinksInPath().path,
              info.isSymbolicLink != true, info.isAliasFile != true,
              folder ? info.isDirectory == true : (info.isRegularFile == true && info.linkCount == 1 &&
                (info.fileSize ?? Int.max) <= 500_000) else { throw changed }
    }
    static func read(in workspace: SecretaryDirectory = SecretaryFiles.workspace, defaults: UserDefaults = .standard) throws -> Notes {
        lock.lock(); defer { lock.unlock() }
        guard let id = defaults.string(forKey: location) else {
            return Notes(memory: defaults.string(forKey: "ia.memory") ?? "", instructions: defaults.string(forKey: "ia.instructions") ?? "")
        }
        let dir = try directory(workspace.root, id)
        try workspace.check(workspace.root, directory: true)
        try validate(dir, folder: true)
        func readFile(_ name: String) throws -> String {
            let file = dir.appendingPathComponent(name)
            try validate(file, folder: false)
            return try String(contentsOf: file, encoding: .utf8)
        }
        var pair = Notes(memory: try readFile("memory.md"), instructions: try readFile("agent.md"))
        pair.trusted = pair.revision == defaults.string(forKey: fingerprint)
        return pair
    }
    static func current() -> Notes {
        guard let pair = try? read(), pair.trusted else { return Notes(trusted: false) }
        return pair
    }
    static func save(_ pair: Notes, replacing previous: Notes?, in workspace: SecretaryDirectory = SecretaryFiles.workspace,
                     defaults: UserDefaults = .standard) throws {
        lock.lock(); defer { lock.unlock() }
        guard pair.memory.count <= limit, pair.instructions.count <= limit,
              pair.memory.utf8.count <= 500_000, pair.instructions.utf8.count <= 500_000 else {
            throw SecretaryFileError("记忆和指令各最多 32000 字。")
        }
        try workspace.ensure()
        if let previous {
            guard try read(in: workspace, defaults: defaults) == previous else { throw changed }
        } else if (try? read(in: workspace, defaults: defaults)) != nil { throw changed }
        let fm = FileManager.default
        let oldID = defaults.string(forKey: location)
        let id = UUID().uuidString, dir = try directory(workspace.root, id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try validate(dir, folder: true)
            // Publish the two files together, so a failed second write cannot
            // activate a new instruction with a different generation of notes.
            try Data(pair.memory.utf8).write(to: dir.appendingPathComponent("memory.md"), options: .withoutOverwriting)
            try Data(pair.instructions.utf8).write(to: dir.appendingPathComponent("agent.md"), options: .withoutOverwriting)
            if let previous, try read(in: workspace, defaults: defaults) != previous { throw changed }
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
        defaults.set(pair.revision, forKey: fingerprint)
        defaults.set(id, forKey: location)
        defaults.removeObject(forKey: "ia.memory")
        defaults.removeObject(forKey: "ia.instructions")
        if previous?.trusted == true, let oldID, let old = try? directory(workspace.root, oldID),
           (try? validate(old, folder: true)) != nil,
           let names = try? fm.contentsOfDirectory(atPath: old.path), Set(names) == ["agent.md", "memory.md"] {
            for name in names { try? fm.removeItem(at: old.appendingPathComponent(name)) }
            try? fm.removeItem(at: old)
        }
    }
    static func append(_ line: String) throws {
        let initial = try read()
        guard initial.trusted else { throw changed }
        let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw SecretaryFileError("记忆内容为空。") }
        var updated = initial
        updated.memory += (updated.memory.isEmpty ? "" : "\n") + value
        try save(updated, replacing: initial)
        InvoiceLog.record("memory.saved")
    }
    static func copyForMigration(from workspace: SecretaryDirectory, to dest: URL) throws {
        lock.lock(); defer { lock.unlock() }
        guard workspace.root.standardizedFileURL.path == SecretaryFiles.root.standardizedFileURL.path,
              let id = UserDefaults.standard.string(forKey: location) else { return }
        guard try read(in: workspace).trusted else { throw changed }
        let dir = try directory(dest, id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in ["memory.md", "agent.md"] {
            let source = try directory(workspace.root, id).appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: dir.appendingPathComponent(name))
        }
        guard try read(in: SecretaryDirectory(root: dest)).trusted else { throw changed }
    }
}
