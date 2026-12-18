import AppKit
import CoreText
import PDFKit

enum MarkdownPDF {
    static func write(_ blocks: [MarkdownBlock], to url: URL) throws {
        let text = NSMutableAttributedString(string: "")
        for block in blocks {
            try Task.checkCancellation()
            append(block, to: text)
        }
        guard !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConversionError.failed("没有可排版的文字。")
        }

        var sheet = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        let path = CGPath(rect: sheet.insetBy(dx: 54, dy: 54), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        guard let context = CGContext(url as CFURL, mediaBox: &sheet, nil) else {
            throw ConversionError.failed("无法创建 PDF。")
        }
        defer { context.closePDF() }
        var position = 0
        while position < text.length {
            try Task.checkCancellation()
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: position, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { throw ConversionError.failed("PDF 排版失败，无法容纳下一行。") }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            position += visible.length
        }
    }

    private static func append(_ block: MarkdownBlock, to text: NSMutableAttributedString) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.paragraphSpacing = 9
        var size: CGFloat = 12
        var heading = false
        var monospace = false
        var prefix = ""
        switch block.kind {
        case .heading(let level):
            size = max(13, 26 - CGFloat(level) * 2.5)
            heading = true
            style.paragraphSpacingBefore = 10
        case .bullet: prefix = "•  "
        case .numbered(let number): prefix = "\(number).  "
        case .quote:
            prefix = "›  "
            style.firstLineHeadIndent = 12
            style.headIndent = 24
        case .code:
            monospace = true
            size = 10
            style.headIndent = 12
            style.firstLineHeadIndent = 12
            style.paragraphSpacing = 2
        case .paragraph: break
        }
        if !prefix.isEmpty && style.headIndent == 0 {
            style.headIndent = 20
            style.paragraphSpacing = 4
        }
        let start = text.length
        if !prefix.isEmpty {
            text.append(NSAttributedString(string: prefix, attributes: [.font: NSFont.systemFont(ofSize: size)]))
        }
        for run in block.runs {
            let weight: NSFont.Weight = heading || run.bold ? .bold : .regular
            let font = monospace || run.code
                ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                : NSFont.systemFont(ofSize: size, weight: weight)
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if run.italic { attributes[.obliqueness] = 0.18 }
            if run.link != nil {
                attributes[.foregroundColor] = NSColor(srgbRed: 0.08, green: 0.31, blue: 0.65, alpha: 1)
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            text.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: text.length - start))
    }

    /// 保留文字层的阅读顺序，用 Markdown 分隔页，不猜测标题等级。
    static func read(_ url: URL) throws -> String {
        let document = try ApplePDFEngine.openPDF(url)
        var pages = [String]()
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let raw = document.page(at: index)?.string else { continue }
            let lines = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: \.isNewline).map { line -> String in
                    let literal = line.replacingOccurrences(of: "&", with: "&amp;")
                        .replacingOccurrences(of: "<", with: "&lt;")
                    if literal.hasPrefix("• ") { return "- " + literal.dropFirst(2) }
                    return literal
                }
            if !lines.isEmpty { pages.append(lines.joined(separator: "  \n")) }
        }
        guard !pages.isEmpty else {
            throw ConversionError.failed("PDF 中没有可提取的文字。扫描件请先进行 OCR 识别。")
        }
        return pages.joined(separator: "\n\n---\n\n") + "\n"
    }
}
