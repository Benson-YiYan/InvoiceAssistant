import SwiftUI

struct SecretaryFilePreview: View {
    @LocalState var draft: SecretaryFileDraft
    let confirm: (SecretaryFileDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @LocalState private var error = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("确认生成文件").font(.title2.bold())
            TextField("文件名（含扩展名）", text: $draft.name).textFieldStyle(.roundedBorder)
            Text("可以直接修改下方内容。文件将保存到工作区，遇到同名文件会自动改名。").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $draft.content).font(.system(.body, design: .monospaced)).border(.secondary.opacity(0.3))
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("生成文件") {
                    do { try SecretaryFiles.validate(draft); confirm(draft) }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 680, height: 500)
    }
}

struct SecretaryMemoryPreview: View {
    @LocalState var text: String
    let confirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("添加到长期记忆").font(.title2.bold())
            Text("可修改后添加，已有的记忆将保留。").foregroundStyle(.secondary)
            TextEditor(text: $text).border(.secondary.opacity(0.3))
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("添加记忆") { confirm(text) }.keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 540, height: 290)
    }
}

func invoiceSpreadsheet(_ rows: [Invoice]) throws -> SecretaryFileDraft {
    guard !rows.isEmpty else { throw aiError("请先选择发票。") }
    func quoted(_ field: String) -> String { "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    var lines = ["开票日期\t销售方\t发票号码\t费用类别\t金额（元）\t摘要\t文件名"]
    for row in rows {
        let fields = [row.date, row.vendor, row.invoiceNo, row.category, row.amount == nil ? "" : money([row]), row.summary, row.fileName]
        lines.append(fields.map(quoted).joined(separator: "\t"))
    }
    let missing = rows.filter { $0.amount == nil }.count
    lines.append("已知金额合计\t\(rows.count) 张\t\t\t\(money(rows))\t\(missing) 张缺少金额")
    return SecretaryFileDraft(name: "发票明细.xlsx", content: lines.joined(separator: "\n"))
}

func invoiceWorkbook(_ rows: [Invoice]) throws -> SecretaryFileDraft {
    let main = try invoiceSpreadsheet(rows)
    let groups = Dictionary(grouping: rows) { categories.contains($0.category) ? $0.category : "待分类" }
    var summary = ["#sheet:分类汇总", "费用类别\t张数\t已知金额（元）\t缺少金额张数"]
    var pages = [String]()
    for category in categories {
        guard let batch = groups[category], !batch.isEmpty else { continue }
        summary.append("\(category)\t\(batch.count)\t\(money(batch))\t\(batch.filter { $0.amount == nil }.count)")
        pages.append("#sheet:" + category + "\n" + (try invoiceSpreadsheet(batch)).content)
    }
    summary.append("合计\t\(rows.count)\t\(money(rows))\t\(rows.filter { $0.amount == nil }.count)")
    let first = ["#sheet:明细", main.content] + summary
    // Avoid reducing the maximum exportable batch just because detail tabs
    // repeat the main sheet's data.
    for content in [(first + pages).joined(separator: "\n"), first.joined(separator: "\n")] {
        if content.count <= 160_000, content.utf8.count <= 500_000,
           (try? SecretaryDocument.workbookTables(content)) != nil {
            return SecretaryFileDraft(name: main.name, content: content)
        }
    }
    return main
}
