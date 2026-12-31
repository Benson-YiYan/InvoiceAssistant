import Foundation

// The same keys are used by SwiftUI's localized literals and by menus whose
// labels come from a model. Never translate the underlying stored values.
let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let files = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
var strings = [String:[String]]()
for file in files {
    let input = try String(contentsOf: file, encoding: .utf8)
    for (n, line) in input.split(whereSeparator: \.isNewline).enumerated() {
        let columns = line.components(separatedBy: "|")
        guard [3,4].contains(columns.count), columns.allSatisfy({ !$0.isEmpty }) else {
            fatalError("Invalid localization: \(file.lastPathComponent):\(n+1)")
        }
        if strings[columns[0]] == nil {
            strings[columns[0]] = columns.count == 4 ? columns : columns + [columns[1]]
        }
    }
}
guard strings.count >= 100 else { fatalError("Incomplete localization resources") }
for (index, language) in ["zh-Hans","en","es","en-GB"].enumerated() {
    let folder = destination.appendingPathComponent(language + ".lproj", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let translations = strings.mapValues { $0[index] }
    let data = try PropertyListSerialization.data(fromPropertyList: translations, format: .binary, options: 0)
    try data.write(to: folder.appendingPathComponent("Localizable.strings"), options: .atomic)
}
print("Localized \(strings.count) entries in 4 interface languages.")
