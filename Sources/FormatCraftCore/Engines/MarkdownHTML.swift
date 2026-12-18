import Foundation

enum MarkdownHTML {
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func render(_ blocks: [MarkdownBlock], title: String) -> String {
        var lines = [
            "<!doctype html>", "<html><head><meta charset=\"utf-8\"><title>\(escape(title))</title>",
            "<style>body{max-width:46em;margin:3em auto;padding:0 1em;font:17px/1.7 system-ui;overflow-wrap:anywhere}pre,blockquote{background:#f4f5f6;padding:1em;margin:1em 0}pre{white-space:pre-wrap}</style></head><body>"
        ]
        var list: String?
        for block in blocks {
            let tag: String?
            switch block.kind {
            case .bullet: tag = "ul"
            case .numbered: tag = "ol"
            default: tag = nil
            }
            if list != tag {
                if let list { lines.append("</\(list)>") }
                if let tag { lines.append("<\(tag)>") }
                list = tag
            }
            let body = block.runs.map { run in
                var html = escape(run.text).replacingOccurrences(of: "\n", with: "<br>")
                if run.code { html = "<code>\(html)</code>" }
                if run.bold { html = "<strong>\(html)</strong>" }
                if run.italic { html = "<em>\(html)</em>" }
                if let url = run.link { html = "<a href=\"\(escape(url))\">\(html)</a>" }
                return html
            }.joined()
            switch block.kind {
            case .heading(let level): lines.append("<h\(level)>\(body)</h\(level)>")
            case .bullet, .numbered: lines.append("<li>\(body)</li>")
            case .quote: lines.append("<blockquote>\(body)</blockquote>")
            case .paragraph: lines.append("<p>\(body)</p>")
            case .code: lines.append("<pre><code>\(escape(block.text))</code></pre>")
            }
        }
        if let list { lines.append("</\(list)>") }
        lines.append("</body></html>")
        return lines.joined(separator: "\n")
    }

    static func read(_ url: URL) throws -> String {
        // 只遍历静态 DOM，不打开浏览器、不执行脚本或加载远程资源。
        let source = try String(contentsOf: url, encoding: .utf8)
        let document = try XMLDocument(xmlString: source, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw ConversionError.failed("无法解析 HTML。") }
        return markdown(root).trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    private static func markdown(_ node: XMLNode) -> String {
        if node.kind == .text {
            return (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"([\\\x60*_\[\]<>])"#, with: #"\\$1"#, options: .regularExpression)
        }
        guard let element = node as? XMLElement else { return "" }
        let tag = element.localName?.lowercased() ?? ""
        let children = element.children ?? []
        switch tag {
        case "head", "script", "style", "noscript", "template", "iframe", "svg": return ""
        case "br": return "  \n"
        case "hr": return "\n\n---\n\n"
        case "pre":
            let code = (element.stringValue ?? "").trimmingCharacters(in: .newlines)
            var fence = String(repeating: "\u{60}", count: 3)
            while code.contains(fence) { fence += "\u{60}" }
            return "\n\n\(fence)\n\(code)\n\(fence)\n\n"
        case "code": return "\u{60}\(element.stringValue ?? "")\u{60}"
        case "ul", "ol":
            let items = children.filter { $0.localName == "li" }
            let rows = items.enumerated().map { index, item in
                (tag == "ul" ? "- " : "\(index+1). ") + markdown(item).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return "\n\n" + rows.joined(separator: "\n") + "\n\n"
        default: break
        }
        var content = ""
        for child in children {
            let part = markdown(child)
            if part == " " && (content.isEmpty || content.hasSuffix("\n")) { continue }
            if content.hasSuffix("\n\n") && part.hasPrefix("\n\n") { content += part.dropFirst(2) }
            else { content += part }
        }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        switch tag {
        case "p", "div", "section", "article", "tr": return "\n\n\(text)\n\n"
        case "td", "th": return text + " "
        case "h1", "h2", "h3", "h4", "h5", "h6":
            return "\n\n" + String(repeating: "#", count: Int(tag.dropFirst()) ?? 1) + " \(text)\n\n"
        case "b", "strong": return "**\(text)**"
        case "i", "em": return "*\(text)*"
        case "blockquote": return "\n\n> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n\n"
        case "a":
            guard let href = MarkdownRun.safeLink(element.attribute(forName: "href")?.stringValue) else { return content }
            return "[\(text)](\(href))"
        default: return content
        }
    }
}
