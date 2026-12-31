import AppKit
import Foundation
import CoreText

enum SecretaryDocument {
    static func render(_ draft: SecretaryFileDraft) throws -> Data {
        let text = draft.content.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        switch (draft.name as NSString).pathExtension.lowercased() {
        case "txt", "md": return Data(text.utf8)
        case "pdf": return try pdf(text)
        case "docx": return try word(text)
        case "pptx": return try presentation(text)
        case "csv": return try csv(table(text, delimiter: ","))
        case "xlsx": return try excel(workbookTables(text))
        default: throw SecretaryFileError("无法生成这种格式。")
        }
    }

    private static func pdf(_ text: String) throws -> Data {
        let output = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw SecretaryFileError("无法创建 PDF。")
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 6
        style.lineBreakMode = .byCharWrapping
        let value = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style, .foregroundColor: NSColor.black
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(value)
        let path = CGPath(rect: page.insetBy(dx: 46, dy: 50), transform: nil)
        var position = 0
        while position < value.length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: position, length: 0), path, nil)
            let count = CTFrameGetVisibleStringRange(frame).length
            guard count > 0 else { throw SecretaryFileError("PDF 排版失败，请调整内容。") }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            position += count
        }
        context.closePDF()
        return output as Data
    }

    /// Handle quoted separators, embedded newlines and doubled quotes. Limit
    /// dimensions before expanding the table into its Office representation.
    static func table(_ text: String, delimiter: Character) throws -> [[String]] {
        var rows = [[String]](), row = [String](), cell = ""
        var quoted = false, afterQuote = false, count = 0
        func pushCell() throws {
            guard cell.utf16.count <= 32767, row.count < 128, count < 50000 else {
                throw SecretaryFileError("每行最多 128 列，单元格最多 32767 个字符，整表最多 5 万格。")
            }
            row.append(cell)
            count += 1; cell = ""; afterQuote = false
        }
        func pushRow() throws {
            try pushCell()
            guard rows.count < 5000 else { throw SecretaryFileError("每份表格最多 5000 行。") }
            rows.append(row); row = []
        }
        for ch in text {
            if quoted {
                if ch == "\"" { quoted = false; afterQuote = true }
                else { cell.append(ch) }
            } else if ch == delimiter { try pushCell() }
            else if ch == "\n" { try pushRow() }
            else if ch == "\"" && (afterQuote || cell.isEmpty) {
                if afterQuote { cell.append(ch) }
                quoted = true; afterQuote = false
            } else if afterQuote {
                if ch != " " { throw SecretaryFileError("表格引号或分隔符有误，请检查后重试。") }
            } else { cell.append(ch) }
        }
        guard !quoted else { throw SecretaryFileError("表格中有不成对的引号。") }
        if !cell.isEmpty || !row.isEmpty || afterQuote { try pushRow() }
        guard !rows.isEmpty else { throw SecretaryFileError("没有可写入的表格数据。") }
        return rows
    }

    private static func isNumber(_ value: String) -> Bool {
        value.utf8.count <= 16 && value.filter(\.isNumber).count <= 15 &&
        value.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?$"#, options: .regularExpression) != nil
    }

    static func csv(_ rows: [[String]]) -> Data {
        func safe(_ s: String) -> String {
            let first = s.trimmingCharacters(in: .whitespacesAndNewlines).first
            let escape = first.map { "=+-@".contains($0) && !isNumber(s) } ?? false
            return "\"" + (escape ? "'" : "") + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return Data(("\u{feff}" + rows.map { $0.map(safe).joined(separator: ",") }.joined(separator: "\r\n")).utf8)
    }

    private static func xml(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static let schema = "http://schemas.openxmlformats.org/"
    private static func relationships(_ entries: [(String, String)]) -> String {
        var body = "<Relationships xmlns=\"\(schema)package/2006/relationships\">"
        for (index, entry) in entries.enumerated() {
            body += "<Relationship Id=\"rId\(index + 1)\" Type=\"\(schema)officeDocument/2006/relationships/\(entry.0)\" Target=\"\(entry.1)\"/>"
        }
        return body + "</Relationships>"
    }

    /// The archive layout, XML tags, and relationships are all app-controlled.
    /// The document text is only inserted into escaped, non-executable nodes.
    private static func package(main: String, types: [String: String], parts: [String: String]) throws -> Data {
        var files = parts
        var typesXML = """
        <Types xmlns="\(schema)package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        """
        for (name, type) in types {
            typesXML += "<Override PartName=\"/\(name)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(type)+xml\"/>"
        }
        files["[Content_Types].xml"] = typesXML + "</Types>"
        files["_rels/.rels"] = relationships([("officeDocument", main)])
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        for (path, xml) in files {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: url)
        }
        let zip = Process()
        zip.currentDirectoryURL = base
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-X", "document.zip"] + files.keys.sorted()
        zip.standardInput = FileHandle.nullDevice
        zip.standardOutput = FileHandle.nullDevice
        zip.standardError = FileHandle.nullDevice
        try zip.run(); zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw SecretaryFileError("Office 文件打包失败。") }
        return try Data(contentsOf: base.appendingPathComponent("document.zip"))
    }

    private static func word(_ text: String) throws -> Data {
        var body = ""
        for line in text.components(separatedBy: "\n") {
            let marks = line.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(marks) && line.dropFirst(marks).first == " "
            let value = heading ? String(line.dropFirst(marks + 1)) : line
            let font = heading ? "<w:b/><w:color w:val=\"204776\"/><w:sz w:val=\"\(38 - marks * 2)\"/>" : "<w:sz w:val=\"23\"/>"
            let content = value.components(separatedBy: "\t").map { "<w:t xml:space=\"preserve\">\(xml($0))</w:t>" }.joined(separator: "<w:tab/>")
            body += "<w:p><w:pPr><w:spacing w:after=\"120\"/></w:pPr><w:r><w:rPr>\(font)</w:rPr>\(content)</w:r></w:p>"
        }
        let main = "word/document.xml"
        let document = """
        <w:document xmlns:w="\(schema)wordprocessingml/2006/main">
        <w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1200" w:bottom="1200" w:left="1350" w:right="1350" w:header="600" w:footer="600" w:gutter="0"/></w:sectPr></w:body>
        </w:document>
        """
        return try package(main: main, types: [main: "wordprocessingml.document.main"], parts: [main: document])
    }

    static func workbookTables(_ text: String) throws -> [(String, [[String]])] {
        let rows = try table(text, delimiter: text.contains("\t") ? "\t" : ",")
        guard text.hasPrefix("#sheet:") else { return [("明细", rows)] }
        // Parse the entire TSV first. A line break and "#sheet:" inside a
        // quoted invoice description must not create another worksheet.
        var result = [(String, [[String]])](), seen = Set<String>()
        for row in rows {
            if row.count == 1, let marker = row.first, marker.hasPrefix("#sheet:") {
                let name = String(marker.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, name.utf16.count <= 31, !name.hasPrefix("'"), !name.hasSuffix("'"),
                      name.rangeOfCharacter(from: CharacterSet(charactersIn: ":\\/?*[]").union(.controlCharacters)) == nil,
                      seen.insert(name.lowercased()).inserted, result.count < 12 else {
                    throw SecretaryFileError("工作表名称无效或重复。最多 12 张表，名称最多 31 个字符。")
                }
                result.append((name, []))
            } else {
                guard !result.isEmpty else { throw SecretaryFileError("请将 #sheet:表名 单独放在一行。") }
                result[result.count - 1].1.append(row)
            }
        }
        guard !result.isEmpty, result.allSatisfy({ !$0.1.isEmpty }) else { throw SecretaryFileError("每张工作表都需要有内容。") }
        return result
    }

    private static func worksheet(_ rows: [[String]]) -> String {
        func column(_ n: Int) -> String {
            var number = n, result = ""
            while number > 0 {
                number -= 1
                result = String(UnicodeScalar(65 + number % 26)!) + result
                number /= 26
            }
            return result
        }
        let namespace = schema + "spreadsheetml/2006/main"
        let headings = rows.first ?? []
        func columns(matching pattern: String) -> Set<Int> {
            Set(headings.enumerated().compactMap { index, header in
                header.range(of: pattern, options: .regularExpression) == nil ? nil : index
            })
        }
        let idColumns = columns(matching: #"票号|发票代码|编号|税号|识别号|凭证号|订单号|账号|卡号|电话|(?i:invoice\s*(?:no|id|number))"#)
        let moneyColumns = columns(matching: #"金额|单价|总价|价税合计|税额|元[）)]?$|(?i:\b(?:amount|price|total|cost)\b)"#)
        var data = "", widths = [Int: Int]()
        for (y, row) in rows.enumerated() {
            data += "<row r=\"\(y + 1)\">"
            for (x, value) in row.enumerated() {
                let address = column(x + 1) + String(y + 1)
                widths[x] = max(widths[x] ?? (moneyColumns.contains(x) ? 18 : 12), min(48, value.prefix(50).reduce(3) { $0 + ($1.isASCII ? 1 : 2) }))
                if y > 0 && !idColumns.contains(x) && isNumber(value) {
                    let style = moneyColumns.contains(x) ? " s=\"1\"" : ""
                    data += "<c r=\"\(address)\" t=\"n\"\(style)><v>\(value)</v></c>"
                } else {
                    let style = y == 0 ? " s=\"2\"" : ""
                    data += "<c r=\"\(address)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(xml(value))</t></is></c>"
                }
            }
            data += "</row>"
        }
        let cols = widths.keys.sorted().map { x in "<col min=\"\(x+1)\" max=\"\(x+1)\" width=\"\(widths[x] ?? 12)\" customWidth=\"1\"/>" }.joined()
        return """
        <worksheet xmlns="\(namespace)"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>
        <sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>
        <cols>\(cols)</cols><sheetData>\(data)</sheetData>
        <pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.2" footer="0.2"/>
        <pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/>
        </worksheet>
        """
    }
    private static func excel(_ tables: [(String, [[String]])]) throws -> Data {
        let namespace = schema + "spreadsheetml/2006/main"
        let main = "xl/workbook.xml", style = "xl/styles.xml"
        var types = [main: "spreadsheetml.sheet.main", style: "spreadsheetml.styles"]
        var parts = [String:String](), targets = [(String,String)]()
        var sheets = "", titles = ""
        for (index, table) in tables.enumerated() {
            let n = index + 1, target = "worksheets/sheet\(n).xml"
            let name = xml(table.0).replacingOccurrences(of: "\"", with: "&quot;")
            let formulaName = xml(table.0.replacingOccurrences(of: "'", with: "''"))
            sheets += "<sheet name=\"\(name)\" sheetId=\"\(n)\" r:id=\"rId\(n)\"/>"
            titles += "<definedName name=\"_xlnm.Print_Titles\" localSheetId=\"\(index)\">'\(formulaName)'!$1:$1</definedName>"
            targets.append(("worksheet", target))
            parts["xl/" + target] = worksheet(table.1)
            types["xl/" + target] = "spreadsheetml.worksheet"
        }
        let workbook = """
        <workbook xmlns="\(namespace)" xmlns:r="\(schema)officeDocument/2006/relationships">
        <sheets>\(sheets)</sheets>
        <definedNames>\(titles)</definedNames>
        </workbook>
        """
        let styles = """
        <styleSheet xmlns="\(namespace)">
        <fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font></fonts>
        <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF204776"/><bgColor indexed="64"/></patternFill></fill></fills>
        <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
        <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
        <cellXfs count="3">
        <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
        <xf numFmtId="4" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
        <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/>
        </cellXfs>
        <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
        </styleSheet>
        """
        parts[main] = workbook; parts[style] = styles
        parts["xl/_rels/workbook.xml.rels"] = relationships(targets + [("styles", "styles.xml")])
        return try package(main: main, types: types, parts: parts)
    }
}

// One plain-text slide per block. No embedded objects, links, macros, external
// resources or executable model output are inserted into an Office package.
private extension SecretaryDocument {
    static func presentation(_ text: String) throws -> Data {
        var slides = [[String]](), block = [String]()
        for line in text.components(separatedBy: "\n") + ["---"] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" {
                if !block.isEmpty { slides.append(block); block = [] }
            } else if !trimmed.isEmpty {
                let prefix = block.isEmpty ? #"^#{1,6}\s+"# : #"^[-*•]\s+"#
                block.append(trimmed.replacingOccurrences(of: prefix, with: "", options: .regularExpression))
            }
        }
        guard (1...40).contains(slides.count), slides.allSatisfy({ slide in
            slide.count <= 9 && (slide.first?.count ?? 0) <= 65 && slide.dropFirst().allSatisfy { $0.count <= 160 }
        }) else { throw SecretaryFileError("演示文稿最多 40 页，每页标题不超过 65 字，最多 8 个要点，每个要点不超过 160 字。") }
        let ns = "xmlns:p=\"\(schema)presentationml/2006/main\" xmlns:a=\"\(schema)drawingml/2006/main\" xmlns:r=\"\(schema)officeDocument/2006/relationships\""
        let tree = """
        <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
        <p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
        """
        let mapping = "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"
        let main = "ppt/presentation.xml", master = "ppt/slideMasters/slideMaster1.xml"
        let layout = "ppt/slideLayouts/slideLayout1.xml", theme = "ppt/theme/theme1.xml"
        var types = [main: "presentationml.presentation.main", master: "presentationml.slideMaster",
                     layout: "presentationml.slideLayout", theme: "theme"]
        var parts = [String: String]()
        parts[master] = """
        <p:sldMaster \(ns)><p:cSld><p:spTree>\(tree)</p:spTree></p:cSld>
        <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
        <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
        <p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>
        """
        parts["ppt/slideMasters/_rels/slideMaster1.xml.rels"] = relationships([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")])
        parts[layout] = "<p:sldLayout \(ns) type=\"blank\" preserve=\"1\"><p:cSld name=\"空白\"><p:spTree>\(tree)</p:spTree></p:cSld>\(mapping)</p:sldLayout>"
        parts["ppt/slideLayouts/_rels/slideLayout1.xml.rels"] = relationships([("slideMaster", "../slideMasters/slideMaster1.xml")])
        parts[theme] = slideTheme()
        var ids = "", rels = [("slideMaster", "slideMasters/slideMaster1.xml")]
        for (i, rows) in slides.enumerated() {
            let target = "slides/slide\(i + 1).xml", name = "ppt/" + target
            ids += "<p:sldId id=\"\(i + 256)\" r:id=\"rId\(i + 2)\"/>"
            rels.append(("slide", target))
            types[name] = "presentationml.slide"
            parts["ppt/slides/_rels/slide\(i + 1).xml.rels"] = relationships([("slideLayout", "../slideLayouts/slideLayout1.xml")])
            let body = try slideContent(rows, page: i + 1, total: slides.count)
            parts[name] = """
            <p:sld \(ns)><p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FAFCFF"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>
            <p:spTree>\(tree)\(body)</p:spTree></p:cSld>\(mapping)</p:sld>
            """
        }
        parts[main] = """
        <p:presentation \(ns)><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>
        <p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx="12192000" cy="6858000" type="screen16x9"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """
        parts["ppt/_rels/presentation.xml.rels"] = relationships(rels)
        return try package(main: main, types: types, parts: parts)
    }

    static func slideContent(_ lines: [String], page: Int, total: Int) throws -> String {
        func box(_ id: Int, _ label: String, _ lines: [String], _ y: Int, _ height: Int, _ size: Int, _ color: String, bold: Bool = false) -> String {
            let paragraphs = lines.map { line in
                """
                <a:p><a:pPr><a:spcAft><a:spcPts val="600"/></a:spcAft></a:pPr>
                <a:r><a:rPr lang="zh-CN" sz="\(size * 100)" b="\(bold ? 1 : 0)"><a:solidFill><a:srgbClr val="\(color)"/></a:solidFill>
                <a:latin typeface="Aptos"/><a:ea typeface="Microsoft YaHei"/></a:rPr><a:t>\(xml(line))</a:t></a:r></a:p>
                """
            }.joined()
            return """
            <p:sp><p:nvSpPr><p:cNvPr id="\(id)" name="\(label)"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="762000" y="\(y * 12700)"/><a:ext cx="10668000" cy="\(height * 12700)"/></a:xfrm>
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>
            <p:txBody><a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0"><a:normAutofit/></a:bodyPr>
            <a:lstStyle/>\(paragraphs)</p:txBody></p:sp>
            """
        }
        let title = lines[0]
        let bullets = lines.dropFirst().map { "•  " + $0 }
        var content = box(2, "标题", [title], 38, 88, title.count <= 23 ? 33 : 23, "163A63", bold: true)
        if !bullets.isEmpty {
            let units = bullets.map { line in line.reduce(0) { $0 + ($1.isASCII ? 1 : 2) } }
            let font = stride(from: 22, through: 12, by: -1).first { size in
                let perLine = 1580 / size
                let count = units.reduce(0) { $0 + ($1 + perLine - 1) / perLine }
                return count * size * 14 / 10 + units.count * 6 <= 336
            }
            guard let font else { throw SecretaryFileError("演示文稿第 \(page) 页内容过多，请拆成多页。") }
            content += box(3, "要点", bullets, 132, 340, font, "303F51")
        }
        content += box(4, "页码", ["\(page)  /  \(total)"], 491, 28, 12, "4574A5", bold: true)
        return content
    }

    static func slideTheme() -> String {
        let palette = [("dk1","15293E"), ("lt1","FFFFFF"), ("dk2","254465"), ("lt2","F2F6FC"),
                       ("accent1","1B65B1"), ("accent2","158472"), ("accent3","DEA94E"), ("accent4","5D54AD"),
                       ("accent5","568FA1"), ("accent6","993D57"), ("hlink","1266C1"), ("folHlink","6740A6")]
        let colors = palette.map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let fonts = "<a:latin typeface=\"Aptos\"/><a:ea typeface=\"Microsoft YaHei\"/><a:cs typeface=\"Arial\"/>"
        let fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let fills = String(repeating: fill, count: 3)
        let strokes = [6350, 12700, 19050].map { "<a:ln w=\"\($0)\">\(fill)<a:prstDash val=\"solid\"/></a:ln>" }.joined()
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        return """
        <a:theme xmlns:a="\(schema)drawingml/2006/main" name="发票小秘书"><a:themeElements>
        <a:clrScheme name="蓝色">\(colors)</a:clrScheme>
        <a:fontScheme name="办公"><a:majorFont>\(fonts)</a:majorFont><a:minorFont>\(fonts)</a:minorFont></a:fontScheme>
        <a:fmtScheme name="办公"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(strokes)</a:lnStyleLst>
        <a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme>
        </a:themeElements></a:theme>
        """
    }
}
