import AppKit
import SwiftUI

enum SecretaryMarkdownBlock: Equatable {
    case prose(String)
    case heading(String, Int)
    case code(String, String)
    case table([String], [[String]])

    static func parse(_ text: String) -> [Self] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks = [Self](), prose = [String](), i = 0
        func flush() {
            let value = prose.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !value.isEmpty { blocks.append(.prose(value)) }
            prose.removeAll(keepingCapacity: true)
        }
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let marker = String(line.prefix(while: { $0 == line.first }))
                let language = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
                i += 1
                let start = i
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces) != marker { i += 1 }
                blocks.append(.code(language, lines[start..<i].joined(separator: "\n")))
                i += 1
                continue
            }
            let level = line.prefix(while: { $0 == "#" }).count
            if (1...6).contains(level), line.dropFirst(level).first == " " {
                flush()
                blocks.append(.heading(String(line.dropFirst(level + 1)), level))
                i += 1
                continue
            }
            if line.contains("|"), i + 1 < lines.count, lines[i + 1].contains("|") {
                let header = cells(line), separators = cells(lines[i + 1])
                if (2...12).contains(header.count), header.count == separators.count,
                   separators.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) {
                    flush()
                    i += 2
                    let firstRow = i
                    var rows = [[String]]()
                    while i < lines.count, lines[i].contains("|") {
                        let row = cells(lines[i])
                        guard row.count == header.count else { break }
                        rows.append(row)
                        i += 1
                        // Bound each eager SwiftUI grid without dropping long reports.
                        if rows.count == 60 {
                            blocks.append(.table(header, rows))
                            rows.removeAll(keepingCapacity: true)
                        }
                    }
                    if !rows.isEmpty || i == firstRow { blocks.append(.table(header, rows)) }
                    continue
                }
            }
            prose.append(lines[i])
            i += 1
        }
        flush()
        return blocks
    }

    private static func cells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var row = [String](), value = "", escaped = false
        for ch in trimmed {
            if escaped {
                if ch != "|" { value.append("\\") }
                value.append(ch)
                escaped = false
            } else if ch == "\\" { escaped = true }
            else if ch == "|" {
                row.append(value.trimmingCharacters(in: .whitespaces))
                value.removeAll(keepingCapacity: true)
            } else { value.append(ch) }
        }
        if escaped { value.append("\\") }
        row.append(value.trimmingCharacters(in: .whitespaces))
        if trimmed.first == "|" { row.removeFirst() }
        if trimmed.last == "|" && row.last == "" { row.removeLast() }
        return row
    }
}

/// Render replies as native, selectable text. No browser, remote image loading,
/// executable HTML or non-HTTPS link actions.
struct SecretaryMarkdown: View, Equatable {
    let text: String
    let size: CGFloat
    var body: some View {
        let blocks = SecretaryMarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case let .heading(value, level):
                    inline(value).font(.system(size: size + CGFloat(max(1, 6 - level)), weight: .semibold))
                case .prose(let value):
                    inline(value).lineSpacing(5)
                case let .code(language, value):
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(verbatim: language.isEmpty ? invoiceText("代码") : language).lineLimit(1).foregroundStyle(.secondary)
                            Spacer()
                            Button("复制代码", systemImage: "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(value, forType: .string)
                            }.buttonStyle(.link)
                        }.font(.callout)
                        ScrollView(.horizontal) {
                            Text(verbatim: value).font(.system(size: size - 1, design: .monospaced)).fixedSize()
                        }
                    }.padding(11).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                case let .table(header, rows):
                    ScrollView(.horizontal) {
                        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                            gridRow(header).fontWeight(.semibold).background(Color.accentColor.opacity(0.11))
                            ForEach(rows.indices, id: \.self) { i in
                                gridRow(rows[i]).background(i % 2 == 0 ? Color.clear : Color.secondary.opacity(0.06))
                            }
                        }.monospacedDigit().overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                    }
                }
            }
        }
        .font(.system(size: size)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil ? .systemAction : .discarded
        })
    }

    private func inline(_ value: String) -> Text {
        let styled = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(styled ?? AttributedString(value))
    }
    private func gridRow(_ cells: [String]) -> some View {
        GridRow {
            ForEach(cells.indices, id: \.self) { column in
                inline(cells[column]).padding(.horizontal, 10).padding(.vertical, 7)
            }
        }
    }
}
