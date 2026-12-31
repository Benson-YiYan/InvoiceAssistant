import Foundation
import AppKit
import UniformTypeIdentifiers

struct SecretaryFileDraft: Codable, Equatable {
    var name: String
    var content: String
}

struct SecretaryFileError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum SecretaryFiles {
    static let inputFormats: Set<String> = ["txt", "md", "csv", "tsv", "json", "rtf", "doc", "docx", "pptx", "xlsx",
                                           "pdf", "jpg", "jpeg", "png", "heic", "tif", "tiff"]
    static let outputFormats: Set<String> = ["txt", "md", "csv", "pdf", "docx", "xlsx", "pptx"]
    static let pathKey = "invoice.secretary.workspace.location"
    static var root: URL {
        if invoiceLaunchCheck { return dataURL.appendingPathComponent("Workspace", isDirectory: true) }
        if let path = UserDefaults.standard.string(forKey: pathKey), path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        let made = docs.appendingPathComponent("CodexMade", isDirectory: true)
        let base = (try? made.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? made : docs
        return base.appendingPathComponent("发票小秘书工作区", isDirectory: true)
    }
    static var workspace: SecretaryDirectory { SecretaryDirectory(root: root) }

    @MainActor static func pickAttachments() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = inputFormats.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.message = "选择文档、表格、演示文稿或图片。发送时仅引用提取出的文字，最多 10 个文件。"
        panel.prompt = "添加"
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func relativePath(_ url: URL) -> String? { workspace.relativePath(url) }
    static func resolve(_ relativePath: String) -> URL? { workspace.resolve(relativePath) }
    static func workspaceURLs() throws -> [URL] { try workspace.files() }
    static func generate(_ draft: SecretaryFileDraft) throws -> URL { try workspace.generate(draft) }
    static func savePDF(_ url: URL) throws -> URL {
        guard url.pathExtension.lowercased() == "pdf" else { throw SecretaryFileError("请选择 PDF 文件。") }
        let directory = workspace
        try directory.ensure()
        return try directory.copy(url, into: directory.root)
    }
    static func validate(_ draft: SecretaryFileDraft) throws {
        try SecretaryDirectory.validateName(draft.name)
        guard outputFormats.contains((draft.name as NSString).pathExtension.lowercased()) else {
            throw SecretaryFileError("请使用 TXT、Markdown、CSV、PDF、Word（.docx）、Excel（.xlsx）或 PowerPoint（.pptx）格式。")
        }
        guard !draft.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.content.utf8.count <= 500_000, draft.content.count <= 160_000,
              draft.content.range(of: #"[\x00-\x08\x0b\x0c\x0e-\x1f\x{fffe}\x{ffff}]"#, options: .regularExpression) == nil else {
            throw SecretaryFileError("内容为空、包含无效字符或超过 16 万字，请分批生成。")
        }
    }
}

/// Only absolute URLs from the user or the app may identify a workspace.
/// Assistant actions can refer only to validated workspace-relative entries.
struct SecretaryDirectory {
    let root: URL
    private let fm = FileManager.default

    static func validateName(_ name: String) throws {
        guard !name.isEmpty, name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              name.utf8.count <= 240, !name.hasPrefix("."), !name.hasSuffix("."),
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil,
              name.range(of: #"[\x{202a}-\x{202e}\x{2066}-\x{2069}]"#, options: .regularExpression) == nil else {
            throw SecretaryFileError("请填写有效名称，不可包含路径、隐藏前缀或控制字符。")
        }
    }

    func ensure() throws {
        guard root.isFileURL, root.path != "/", root.standardizedFileURL.path == root.resolvingSymlinksInPath().path else {
            throw SecretaryFileError("工作区路径无效或包含符号链接，请重新选择。")
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try check(root, directory: true)
    }

    /// Validate every existing path component, including Finder aliases. A
    /// directory chosen yesterday may since have been replaced by a link.
    func check(_ url: URL, directory: Bool) throws {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard url.isFileURL, base != "/", root.resolvingSymlinksInPath().path == base,
              (path == base && directory) || path.hasPrefix(base + "/"),
              path == url.resolvingSymlinksInPath().path else {
            throw SecretaryFileError("无法访问工作区之外的项目或符号链接。")
        }
        let parts = url.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count)
        var item = root
        for part in parts {
            try Self.validateName(part)
            item = item.appendingPathComponent(part)
            let info = try item.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isPackageKey])
            if info.isSymbolicLink == true || info.isAliasFile == true || info.isPackage == true {
                throw SecretaryFileError("工作区不能引用链接、替身或应用程序包。")
            }
        }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true, (directory ? values.isDirectory == true : values.isRegularFile == true) else {
            throw SecretaryFileError("工作区项目已移动或类型不符。")
        }
    }

    func relativePath(_ url: URL) -> String? {
        guard (try? check(url, directory: false)) != nil else { return nil }
        return url.standardizedFileURL.pathComponents.dropFirst(root.standardizedFileURL.pathComponents.count).joined(separator: "/")
    }

    func resolve(_ relativePath: String) -> URL? {
        var url = root
        for part in relativePath.components(separatedBy: "/") {
            guard (try? Self.validateName(part)) != nil else { return nil }
            url.appendPathComponent(part)
        }
        guard self.relativePath(url) == relativePath else { return nil }
        return url
    }

    func entries(in directory: URL) throws -> [URL] {
        try check(directory, directory: true)
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles])
            .filter { (try? check($0, directory: $0.hasDirectoryPath)) != nil }
            .sorted { a, b in
                if a.hasDirectoryPath != b.hasDirectoryPath { return a.hasDirectoryPath }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
    }

    func files() throws -> [URL] {
        try ensure()
        var stack = [root], files = [URL](), scanned = 0
        while let current = stack.popLast(), files.count < 500, scanned < 1000 {
            scanned += 1
            for entry in try entries(in: current) {
                if entry.hasDirectoryPath { stack.append(entry) }
                else if SecretaryFiles.inputFormats.contains(entry.pathExtension.lowercased()) { files.append(entry) }
                if files.count == 500 { break }
            }
        }
        return files
    }

    func create(_ name: String, in folder: URL) throws {
        try Self.validateName(name)
        try check(folder, directory: true)
        try fm.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: false)
    }

    func rename(_ old: URL, to name: String) throws {
        try Self.validateName(name)
        try check(old, directory: old.hasDirectoryPath)
        guard old.standardizedFileURL.path != root.standardizedFileURL.path else { throw SecretaryFileError("不可重命名工作区根目录。") }
        if !old.hasDirectoryPath && old.pathExtension.lowercased() != (name as NSString).pathExtension.lowercased() {
            throw SecretaryFileError("请保留原来的文件扩展名。")
        }
        try fm.moveItem(at: old, to: old.deletingLastPathComponent().appendingPathComponent(name))
    }

    func trash(_ url: URL) throws {
        try check(url, directory: url.hasDirectoryPath)
        guard url.standardizedFileURL.path != root.standardizedFileURL.path else { throw SecretaryFileError("不可删除工作区根目录。") }
        try fm.trashItem(at: url, resultingItemURL: nil)
    }

    private func unique(_ name: String, in folder: URL, write: (URL) throws -> Void) throws -> URL {
        try Self.validateName(name)
        try check(folder, directory: true)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for n in 1...1000 {
            let candidate = n == 1 ? name : "\(stem) (\(n))" + (ext.isEmpty ? "" : "." + ext)
            try Self.validateName(candidate)
            let dest = folder.appendingPathComponent(candidate)
            do { try write(dest); return dest }
            catch {
                let ns = error as NSError
                if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.Code.fileWriteFileExists.rawValue { continue }
                throw error
            }
        }
        throw SecretaryFileError("文件重名过多，请选择其他名称。")
    }

    func copy(_ url: URL, into folder: URL) throws -> URL {
        guard !SecretaryNotes.isPrivate(url), SecretaryFiles.inputFormats.contains(url.pathExtension.lowercased()) else {
            throw SecretaryFileError("工作区不支持此格式。")
        }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true, values.isAliasFile != true else {
            throw SecretaryFileError("只能导入普通文件。")
        }
        return try unique(url.lastPathComponent, in: folder) { try fm.copyItem(at: url, to: $0) }
    }

    func generate(_ draft: SecretaryFileDraft, in folder: URL? = nil) throws -> URL {
        try SecretaryFiles.validate(draft)
        try ensure()
        let data = try SecretaryDocument.render(draft)
        return try unique(draft.name, in: folder ?? root) { try data.write(to: $0, options: .withoutOverwriting) }
    }

    /// Copy into a new, dedicated directory. Never grant workspace access to
    /// unrelated files in the selected parent. Keep the old copy recoverable.
    func relocate(to parent: URL) throws -> URL {
        try ensure()
        let dest = parent.appendingPathComponent("发票小秘书工作区", isDirectory: true)
        guard parent.isFileURL, parent.standardizedFileURL.path == parent.resolvingSymlinksInPath().path,
              !parent.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
              parent.standardizedFileURL.path != root.standardizedFileURL.path, !fm.fileExists(atPath: dest.path) else {
            throw SecretaryFileError("请选择工作区以外、不含同名文件夹的位置。")
        }
        try fm.createDirectory(at: dest, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try SecretaryNotes.copyForMigration(from: self, to: dest)
            var queue = [(root, dest)]
            while let (old, new) = queue.popLast() {
                for entry in try fm.contentsOfDirectory(at: old, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
                    try check(entry, directory: entry.hasDirectoryPath)
                    let output = new.appendingPathComponent(entry.lastPathComponent)
                    if entry.hasDirectoryPath {
                        try fm.createDirectory(at: output, withIntermediateDirectories: false)
                        queue.append((entry, output))
                    } else { try fm.copyItem(at: entry, to: output) }
                }
            }
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        return dest
    }
}
