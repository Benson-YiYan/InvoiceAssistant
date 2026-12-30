import AppKit
import PDFKit

private enum FormError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

// Work in integer fen for both the printed columns and the uppercase total.
private func capitalMoney(_ fen: Int64) -> String {
    let digits = Array("零壹贰叁肆伍陆柒捌玖")
    let units = ["", "拾", "佰", "仟"]
    let groups = ["", "万", "亿", "兆", "京"]
    let value = abs(fen)
    let yuan = value / 100
    var result = fen < 0 ? "负" : ""
    var zero = false, started = false
    let str = String(yuan)
    for (i, ch) in str.enumerated() {
        let position = str.count - i - 1
        let digit = ch.wholeNumberValue ?? 0
        if digit > 0 {
            if zero && started { result += "零" }
            result += String(digits[digit]) + units[position % 4]
            zero = false
            started = true
        } else { zero = true }
        if position % 4 == 0 && position > 0 {
            let end = str.index(str.startIndex, offsetBy: i + 1)
            if str[..<end].suffix(4).contains(where: { $0 != "0" }) {
                result += groups[position / 4]
            }
        }
    }
    if !started { result += "零" }
    result += "元"
    let jiao = Int(value / 10 % 10), cent = Int(value % 10)
    if jiao == 0 && cent == 0 { return result + "整" }
    if jiao > 0 { result += String(digits[jiao]) + "角" }
    else if started { result += "零" }
    if cent > 0 { result += String(digits[cent]) + "分" }
    return result
}

private struct InvoiceCanvas {
    let context: CGContext
    static let blue = NSColor(srgbRed: 0.12, green: 0.29, blue: 0.48, alpha: 1)
    func page(_ body: () throws -> Void) rethrows {
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState(); context.endPDFPage() }
        try body()
    }
    func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat,
              _ size: CGFloat = 11, _ color: NSColor = .black, _ align: NSTextAlignment = .center) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: size)
        (value as NSString).draw(in: CGRect(x: x, y: y - size * 0.8, width: width, height: size * 1.6),
                                 withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
    func rule(_ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        context.setStrokeColor(Self.blue.cgColor)
        context.setLineWidth(0.65)
        context.move(to: CGPoint(x: x, y: y))
        context.addLine(to: CGPoint(x: x2, y: y2))
        context.strokePath()
    }
    func proof(_ rows: [Invoice]) throws {
        var sums = [String: Int64](), total: Int64 = 0
        var seen = Set<String>()
        for row in rows {
            let number = row.invoiceNo.trimmingCharacters(in: .whitespacesAndNewlines)
            if !number.isEmpty && !seen.insert(number).inserted {
                throw FormError.invalid("票号 \(number) 重复，请先核对后再生成支付证明单。")
            }
            guard let amount = row.amount, amount.isFinite, abs(amount) < 1e12 else {
                throw FormError.invalid("请先核对金额：\(row.fileName)")
            }
            let cents = NSDecimalNumber(decimal: Decimal(amount) * 100)
                .rounding(accordingToBehavior: NSDecimalNumberHandler(roundingMode: .plain, scale: 0,
                    raiseOnExactness: false, raiseOnOverflow: false, raiseOnUnderflow: false, raiseOnDivideByZero: false)).int64Value
            let category = row.category.isEmpty ? "未分类" : row.category
            sums[category, default: 0] += cents
            total += cents
            guard abs(total) < 100_000_000_000_000, abs(sums[category] ?? 0) < 100_000_000_000_000 else {
                throw FormError.invalid("合计金额超出表格范围，请分批打印。")
            }
        }
        let order = ["办公费", "业务推广费", "业务招待费", "差旅费", "交通费用"]
        let names = order.filter { sums[$0] != nil } + sums.keys.filter { !order.contains($0) }.sorted()
        let missing = rows.filter { $0.filePath.isEmpty || !FileManager.default.isReadableFile(atPath: $0.filePath) }.count
        let date = DateFormatter()
        date.dateFormat = "yyyy 年 M 月 d 日"
        let blue = Self.blue
        for start in stride(from: 0, to: names.count, by: 5) {
            let chunk = names[start..<min(start+5, names.count)]
            let subtotal = chunk.reduce(Int64(0)) { $0 + (sums[$1] ?? 0) }
            page {
                text("支  付  证  明  单", 0, 390, 595, 21, blue)
                text(date.string(from: Date()), 0, 359, 595, 11)
                text("待审核  ·  \(start/5+1) / \((names.count+4)/5)", 23, 359, 145, 10, blue, .left)
                text("第                 号", 456, 359, 115, 10, blue)
                for y: CGFloat in [342,312,284,256,228,200,172,135,79] { rule(23,y,572,y) }
                for x: CGFloat in [23,572] { rule(x,342,x,79) }
                for x: CGFloat in [224,277,326,399] { rule(x,342,x,172) }
                text("事 由 或 品 名", 23, 326, 201, 11, blue)
                text("数量",224,326,53,11,blue); text("单位",277,326,49,11,blue)
                text("单价",326,326,73,11,blue); text("金额（元）",399,326,173,11,blue)
                for (i, name) in chunk.enumerated() {
                    let y = CGFloat(297 - 28*i)
                    text(name,31,y,185,12)
                    text(String(format: "%.2f",Double(sums[name] ?? 0)/100),405,y,153,12,.black,.right)
                }
                text(names.count > 5 ? "本页合计（大写）" : "合计金额（大写）",24,152,102,10,blue)
                let words = capitalMoney(subtotal)
                text(words,129,152,285,min(12,280/CGFloat(words.count)),.black,.left)
                text(String(format:"￥ %.2f", Double(subtotal)/100),416,152,144,12,.black,.right)
                for x: CGFloat in [93,285,360] { rule(x,135,x,79) }
                text("受款人",23,116,70,10,blue); text("及地址",23,98,70,10,blue)
                text("未能取得",285,116,75,10,blue); text("单据原因",285,98,75,10,blue)
                for (i, label) in ["主管","会计","出纳","记账","证明人","经手人"].enumerated() {
                    text(label,23+CGFloat(i)*91,59,80,10,blue,.left)
                }
                let summary = String(format:"整批 %d 笔  ·  合计 ￥%.2f",rows.count,Double(total)/100)
                let notice = missing > 0 ? "其中 \(missing) 笔缺少可读取的电子原件，请核实纸质凭证及用途" : "请核实费用用途及报销资格"
                text(summary + "  ·  " + notice,23,24,549,9,missing > 0 ? .brown : blue)
            }
        }
    }

    // One A4 sheet holds two landscape A5 slots. Render original PDF vectors rather than thumbnails.
    func sheets(_ rows: [Invoice]) throws {
        var slot = 0
        defer { if slot % 2 != 0 { context.endPDFPage() } }
        func drawSlot(_ render: (CGRect) -> Void) {
            if slot % 2 == 0 { context.beginPDFPage(nil); rule(15,421,580,421) }
            let box = CGRect(x: 19, y: slot % 2 == 0 ? 439 : 18, width: 557, height: 385)
            context.saveGState(); context.clip(to: box)
            render(box)
            context.restoreGState()
            slot += 1
            if slot % 2 == 0 { context.endPDFPage() }
        }
        for row in rows.sorted(by: { $0.category < $1.category }) {
            let url = URL(fileURLWithPath: row.filePath)
            let name = row.fileName.isEmpty ? row.vendor : row.fileName
            guard !row.filePath.isEmpty, FileManager.default.isReadableFile(atPath: row.filePath) else {
                throw FormError.invalid("缺少电子原件：\(name)。请选择有原件的发票排版。")
            }
            if url.pathExtension.lowercased() == "pdf" {
                guard let doc = CGPDFDocument(url as CFURL), !doc.isEncrypted || doc.isUnlocked,
                      doc.allowsPrinting, doc.numberOfPages > 0 else {
                    throw FormError.invalid("PDF 无法读取或禁止打印：\(name)")
                }
                for n in 1...doc.numberOfPages {
                    guard let original = doc.page(at: n) else { throw FormError.invalid("无法读取：\(name) 第 \(n) 页") }
                    drawSlot { box in
                        let bounds = original.getBoxRect(.cropBox)
                        let portrait = (bounds.height > bounds.width) != (original.rotationAngle % 180 != 0)
                        context.concatenate(original.getDrawingTransform(.cropBox, rect: box, rotate: portrait ? 90 : 0, preserveAspectRatio: true))
                        context.drawPDFPage(original)
                    }
                }
            } else if let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 {
                drawSlot { box in
                    let size = image.size
                    context.translateBy(x: box.midX, y: box.midY)
                    if size.height > size.width { context.rotate(by: .pi/2) }
                    let scale = min(box.width / max(size.width,size.height),box.height / min(size.width,size.height))
                    let w = size.width*scale, h = size.height*scale
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                    image.draw(in: CGRect(x:-w/2,y:-h/2,width:w,height:h))
                    NSGraphicsContext.restoreGraphicsState()
                }
            } else { throw FormError.invalid("无法排版：\(name)。请先将文档转换为 PDF。") }
        }
    }
}

func exportPDF(_ rows: [Invoice], proof: Bool) throws -> URL {
    guard !rows.isEmpty else { throw FormError.invalid("请先选择发票。") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = folder.appendingPathComponent(proof ? "支付证明单.pdf" : "发票打印排版.pdf")
    do {
        var bounds = CGRect(x: 0, y: 0, width: 595, height: proof ? 421 : 842)
        guard let pdf = CGContext(url as CFURL, mediaBox: &bounds, nil) else { throw FormError.invalid("无法创建 PDF。") }
        defer { pdf.closePDF() }
        let canvas = InvoiceCanvas(context: pdf)
        if proof { try canvas.proof(rows) } else { try canvas.sheets(rows) }
        return url
    } catch {
        try? FileManager.default.removeItem(at: folder)
        throw error
    }
}
