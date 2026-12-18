import Foundation

enum EPUBReader {
    private static let invalid = ConversionError.failed("无法读取 EPUB 正文，请检查文件是否损坏或加密。")

    static func read(_ url: URL) async throws -> String {
        let container = try await document(url, path: "META-INF/container.xml")
        guard let opf = try container.nodes(forXPath: "//*[local-name()='rootfile']/@full-path").first?.stringValue
        else { throw invalid }
        let package = try await document(url, path: opf)
        let base = opf.split(separator: "/").dropLast().map(String.init)
        var manifest = [String: String]()
        for case let item as XMLElement in try package.nodes(forXPath: "//*[local-name()='manifest']/*[local-name()='item']") {
            guard let id = item.attribute(forName: "id")?.stringValue,
                  let href = item.attribute(forName: "href")?.stringValue,
                  let type = item.attribute(forName: "media-type")?.stringValue,
                  ["application/xhtml+xml", "text/html"].contains(type) else { continue }
            manifest[id] = href
        }

        var chapters = [String]()
        let spine = try package.nodes(forXPath: "//*[local-name()='spine']/*[local-name()='itemref']/@idref")
        for id in spine {
            try Task.checkCancellation()
            guard let href = manifest[id.stringValue ?? ""] else { continue }
            let path = try resolve(href, base: base)
            let chapter = try await document(url, path: path)
            guard let body = try chapter.nodes(forXPath: "//*[local-name()='body']").first else { throw invalid }
            let content = text(body).trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty { chapters.append(content) }
        }
        guard !chapters.isEmpty else { throw ConversionError.failed("EPUB 中没有可提取的文字，图片书需要先进行 OCR。") }
        return chapters.joined(separator: "\n\n")
    }

    private static func resolve(_ href: String, base: [String]) throws -> String {
        guard let parts = URLComponents(string: href), parts.scheme == nil, parts.host == nil,
              !parts.path.hasPrefix("/"), !parts.path.isEmpty else { throw invalid }
        var result = base
        for part in parts.path.split(separator: "/") {
            if part == ".." {
                guard result.popLast() != nil else { throw invalid }
            } else if part != "." {
                result.append(String(part))
            }
        }
        return result.joined(separator: "/")
    }

    private static func document(_ url: URL, path: String) async throws -> XMLDocument {
        // 每次只取一个文件，丢弃目录，拒绝 unzip 选项、匹配符和符号链接。
        let parts = path.components(separatedBy: "/")
        guard !path.hasPrefix("-"), !parts.contains(where: { ["", ".", ".."].contains($0) }),
              path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\*?[\0")) == nil,
              let name = parts.last else { throw invalid }
        let folder = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/unzip"),
            ["-q", "-n", "-j", url.path, path, "-d", folder.path])
        let file = folder.appendingPathComponent(name)
        guard result.status == 0,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let data = try? Data(contentsOf: file),
              let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
        else { throw invalid }
        return xml
    }

    private static let blocks: Set<String> = [
        "p", "div", "section", "article", "blockquote", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6"
    ]

    private static func text(_ node: XMLNode) -> String {
        if node.kind == .text {
            return (node.stringValue ?? "").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        guard node.kind == .element else { return "" }
        let tag = node.localName?.lowercased() ?? ""
        switch tag {
        case "script", "style", "svg", "rt", "rp", "iframe": return ""
        case "br": return "\n"
        case "pre": return (node.stringValue ?? "") + "\n"
        default: break
        }
        var content = ""
        for child in node.children ?? [] {
            let value = text(child)
            if value == " " && (content.isEmpty || content.hasSuffix("\n")) { continue }
            content += value
        }
        if tag == "td" || tag == "th" { return content + "\t" }
        if blocks.contains(tag) && !content.hasSuffix("\n") { content += "\n" }
        return content
    }
}
