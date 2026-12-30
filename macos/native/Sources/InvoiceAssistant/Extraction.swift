import AppKit
import Foundation
import PDFKit
import Vision
import ImageIO

private struct ExtractionError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
    init(_ reason: String) { self.reason = reason }
}

private func recognizeInvoice(_ image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
}

private func invoiceText(_ url: URL) throws -> String {
    switch url.pathExtension.lowercased() {
    case "doc", "docx":
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
        task.arguments = ["-convert", "txt", "-encoding", "UTF-8", "-stdout", "-noload", url.path]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw ExtractionError("Word 文档无法读取，请检查文件或另存为 PDF。") }
        return String(decoding: data, as: UTF8.self)
    case "pdf":
        guard let pdf = PDFDocument(url: url), pdf.pageCount > 0, !pdf.isLocked else {
            throw ExtractionError("无法打开 PDF，请检查文件是否损坏或已加密。")
        }
        var pages: [String] = []
        for index in 0..<pdf.pageCount {
            let content: String = try autoreleasepool {
                guard let page = pdf.page(at: index) else { throw ExtractionError("无法读取第 \(index + 1) 页。") }
                let raw = page.string ?? ""
                let compact = raw.filter { !$0.isWhitespace }
                if compact.count >= 60 && (compact.contains("小写") || compact.contains("价税合计") || compact.contains("总金额")) { return raw }
                let rect = page.bounds(for: .cropBox)
                guard rect.width > 0, rect.height > 0 else { return raw }
                let scale = 3000 / max(rect.width, rect.height)
                let size = NSSize(width: rect.width * scale, height: rect.height * scale)
                guard let image = page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil) else { return raw }
                let ocr = try recognizeInvoice(image)
                return ocr.isEmpty ? raw : ocr
            }
            pages.append(content)
        }
        return pages.joined(separator: "\n")
    case "jpg", "jpeg", "png", "heic", "tif", "tiff":
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4200]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
            throw ExtractionError("图片无法读取。")
        }
        return try recognizeInvoice(image)
    default: throw ExtractionError("不支持此文件格式。")
    }
}

private func captures(_ pattern: String, in text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        guard let range = Range($0.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}

private func seller(_ text: String) -> String {
    let cleaned = text.replacingOccurrences(of: #"[ \t\r]+"#, with: "", options: .regularExpression)
    let names = captures(#"(?<!项目)名称:\n?([^\n:]{2,90})"#, in: cleaned).map {
        $0.replacingOccurrences(of: #"(统一社会信用代码|纳税人识别号|销售方|购买方|销$|购$).*"#, with: "", options: .regularExpression)
    }
    if names.count >= 2, names[1].count >= 3 {
        if names[1].range(of: #"^[A-Z0-9]{15,20}$"#, options: .regularExpression) == nil { return names[1] }
        let lines = cleaned.components(separatedBy: .newlines)
        if let pos = lines.firstIndex(of: names[1]), let sellerLine = lines.dropFirst(pos+1).first(where: {
            $0.count > 2 && !$0.contains("识别号") && !$0.contains("信用代码") && !$0.hasPrefix("项目名称") && $0.range(of:"[一-龥]",options:.regularExpression) != nil
        }) { return sellerLine }
        return ""
    }
    if let explicit = captures(#"(?:销售方|销方)(?:信息)?(?:名称)?:([^\n]{3,80})"#, in: cleaned).first { return explicit }
    if cleaned.contains("名称:销"), let value = captures(#"(?:^|\n)(?:名称:)?([^\n:]{3,55}(?:公司|酒店|宾馆|店|加油站))(?=\n|统一社会|$)"#, in: cleaned).first { return value }
    let sellers = captures(#"(?:^|\n)(?:名称:)?([^\n:]{3,55}(?:公司|酒店|宾馆|商行|餐厅|店|酒家|商场|事务所))(?=\n|统一社会|$)"#, in: cleaned)
    return sellers.count >= 2 ? sellers[1] : ""
}

private func invoiceAmount(_ compact: String) -> Double? {
    let total = #"(-?[0-9]{1,10}(?:\.[0-9]{1,2})?)(?![0-9./])"#
    // Some PDF producers put the numeric total before the 小写 label, others after it.
    let patterns = [
        #"小写\)?:?[壹贰叁肆伍陆柒捌玖拾佰仟万亿零元圆角分整正负]{0,40}[¥￥]?"# + total,
        #"[¥￥]"# + total + #"\(?小写"#,
        #"价税合计[^0-9]{0,50}[¥￥]"# + total,
        #"(?:价税合计|应付金额|合计金额|总金额|实付金额|实付|应付总额):?[¥￥]?"# + total
    ]
    for pattern in patterns {
        if let raw = captures(pattern, in: compact.replacingOccurrences(of: ",", with: "")).last, let amount = Double(raw) { return amount }
    }
    return nil
}

func classifyInvoice(_ text: String) -> String {
    let normalized = text.precomposedStringWithCompatibilityMapping
    let compact = normalized.filter { !$0.isWhitespace }
    func found(_ pattern: String) -> Bool { compact.range(of: pattern, options: .regularExpression) != nil }
    if found("餐饮费|餐费|餐饮服务|餐饮\\*") {
        let name = seller(normalized)
        if name.contains("广州") { return "业务推广费" }
        if !name.isEmpty { return "差旅费" }
        return "其他"
    }
    if found("住宿费|住宿服务|客房费|房费|航空运输|铁路运输|火车票|机票|高铁票") { return "差旅费" }
    if found("客运服务|出租汽车|网约车|汽油|加油费|停车费|通行费|修理修配|汽车维修") { return "交通费用" }
    if found("白酒|葡萄酒|黄酒|啤酒|茶叶") { return "业务招待费" }
    var office = 0, promo = 0
    for line in normalized.components(separatedBy: .newlines) where line.contains("*") {
        if line.range(of: #"\s-\d+\.\d+"#, options: .regularExpression) != nil { continue }
        if line.range(of: "纸制品|纸品|纸巾|卫生纸|抽纸|办公|文具|清洁|日用|洗涤|电子设备|印刷|培训|图书|快递|邮政|通信|邮箱增值|工作服", options: .regularExpression) != nil { office += 1 }
        else if line.range(of: "食品|饮料|饮品|水果|蔬菜|乳制品|谷物|肉制品|糖果|熟肉|豆制品|广告|宣传", options: .regularExpression) != nil { promo += 1 }
    }
    if office != promo { return office > promo ? "办公费" : "业务推广费" }
    if found("办公用品|办公服务|通信服务|培训费|邮寄费|快递费|邮箱服务|印刷费|工作服") { return "办公费" }
    if found("广告费|宣传费|推广服务") { return "业务推广费" }
    return "其他"
}

func extractInvoice(_ url: URL) throws -> Invoice {
    let raw = try invoiceText(url).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { throw ExtractionError("未提取到文字。请检查清晰度，图片型 Word 可另存为 PDF 后导入。") }
    return parseInvoiceText(raw, url: url)
}

func parseInvoiceText(_ raw: String, url: URL) -> Invoice {
    let text = raw.precomposedStringWithCompatibilityMapping
    let compact = text.filter { !$0.isWhitespace }
    var record = Invoice(id: UUID().uuidString, fileName: url.lastPathComponent)
    record.filePath = url.path
    record.fileType = url.pathExtension.uppercased()
    record.text = raw
    record.vendor = seller(text)
    record.invoiceNo = captures(#"发票(?:号码|号):?(?:开票日期:?)?([0-9]{20}|[0-9]{8})(?![0-9])"#, in: compact).first
        ?? captures(#"(?<![0-9])([0-9]{20})(?=20[0-9]{2}年|[^0-9]|$)"#, in: compact).first ?? ""
    let dates = captures(#"(20[0-9]{2}[年./-][0-9]{1,2}[月./-][0-9]{1,2})"#, in: compact)
    if let first = dates.first {
        let parts = first.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        if parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) {
            record.date = String(format: "%04d-%02d-%02d", parts[0], parts[1], parts[2])
        }
    }
    record.amount = invoiceAmount(compact)
    record.category = classifyInvoice(text)
    if record.category == "其他" { record.category = "待分类" }
    record.status = "待复核"
    record.summary = text.components(separatedBy: .newlines).first(where: { $0.contains("*") && !$0.contains("****") }).map { String($0.prefix(72)) } ?? ""
    if compact.contains("付款通知书") && !compact.contains("发票号码") {
        record.error = "疑似付款通知书，请确认是否为发票。"
        record.amount = nil
    }
    return record
}
