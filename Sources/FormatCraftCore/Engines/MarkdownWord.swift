import Foundation

enum MarkdownWord {
    private static let relationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static func write(_ blocks: [MarkdownBlock], to url: URL) async throws {
        let tmp = try OutputLocator.makeTempDirectory()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: tmp) }
        func save(_ xml: String, _ path: String) throws {
            let dest = tmp.appendingPathComponent(path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try xml.write(to: dest, atomically: true, encoding: .utf8)
        }
        try save("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """, "[Content_Types].xml")
        try save("""
        <Relationships xmlns="\(relationships)">
        <Relationship Id="rId1" Type="\(office)/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """, "_rels/.rels")

        var body = "", links = [String]()
        for block in blocks {
            try Task.checkCancellation()
            var paragraph = "", prefix = "", base = ""
            switch block.kind {
            case .heading(let level):
                paragraph = "<w:keepNext/><w:outlineLvl w:val=\"\(level-1)\"/>"
                base = "<w:b/><w:sz w:val=\"\(max(24, 46-level*4))\"/>"
            case .bullet: prefix = "• "
            case .numbered(let n): prefix = "\(n). "
            case .code: paragraph = "<w:pStyle w:val=\"Code\"/><w:shd w:fill=\"F3F4F6\"/>"
            case .quote: paragraph = "<w:pStyle w:val=\"Quote\"/><w:ind w:left=\"480\"/>"
            case .paragraph: break
            }
            body += "<w:p><w:pPr>\(paragraph)</w:pPr>"
            if !prefix.isEmpty { body += "<w:r><w:t xml:space=\"preserve\">\(prefix)</w:t></w:r>" }
            for run in block.runs {
                var style = base
                if run.bold && base.isEmpty { style += "<w:b/>" }
                if run.italic { style += "<w:i/>" }
                if run.code { style = "<w:rFonts w:ascii=\"Menlo\" w:hAnsi=\"Menlo\"/>" + style }
                let text = run.text.components(separatedBy: "\n").map {
                    "<w:t xml:space=\"preserve\">\(DocxWriter.escape($0))</w:t>"
                }.joined(separator: "<w:br/>")
                if let link = MarkdownRun.safeLink(run.link) {
                    let id = "rId\(links.count + 1)"
                    links.append("<Relationship Id=\"\(id)\" Type=\"\(office)/hyperlink\" Target=\"\(DocxWriter.escape(link))\" TargetMode=\"External\"/>")
                    style += "<w:color w:val=\"145BB8\"/><w:u w:val=\"single\"/>"
                    body += "<w:hyperlink r:id=\"\(id)\"><w:r><w:rPr>\(style)</w:rPr>\(text)</w:r></w:hyperlink>"
                } else {
                    body += "<w:r><w:rPr>\(style)</w:rPr>\(text)</w:r>"
                }
            }
            body += "</w:p>"
        }
        if !links.isEmpty {
            try save("<Relationships xmlns=\"\(relationships)\">\(links.joined())</Relationships>", "word/_rels/document.xml.rels")
        }
        try save("""
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="\(office)">
        <w:body>\(body)<w:sectPr/></w:body></w:document>
        """, "word/document.xml")
        let archive = tmp.appendingPathComponent("result.docx")
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"),
            ["-X", "-q", "-r", archive.path, "[Content_Types].xml", "_rels", "word"], currentDirectory: tmp)
        guard result.status == 0 else { throw ConversionError.failed("DOCX 打包失败：\(result.stderr)") }
        try fm.moveItem(at: archive, to: url)
    }

    static func read(_ url: URL) async throws -> String {
        let tmp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        // 仅提取正文和可选的关系表，避免通过有长度限制的 stdout 读取正文。
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/unzip"),
            ["-q", "-n", "-j", url.path, "word/document.xml", "word/_rels/document.xml.rels", "-d", tmp.path])
        func parse(_ name: String) -> XMLElement? {
            let file = tmp.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let data = try? Data(contentsOf: file),
                  let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
            else { return nil }
            return xml.rootElement()
        }
        guard [0, 1].contains(result.status), let root = parse("document.xml"), root.localName == "document" else {
            throw ConversionError.failed("无法读取 DOCX 正文，请检查文件是否损坏或加密。")
        }
        var links = [String: String]()
        for rel in parse("document.xml.rels")?.elements ?? [] {
            if let id = rel.value("Id"), let target = MarkdownRun.safeLink(rel.value("Target")) { links[id] = target }
        }
        let paragraphs = try root.nodes(forXPath: ".//*[local-name()='p']").compactMap { $0 as? XMLElement }
        var output = [String]()
        for p in paragraphs {
            try Task.checkCancellation()
            let props = p.child("pPr")
            let style = props?.child("pStyle")?.value("val")?.lowercased() ?? ""
            let outline = Int(props?.child("outlineLvl")?.value("val") ?? "")
            let heading = outline.flatMap { (0...5).contains($0) ? $0 + 1 : nil }
                ?? ((style.hasPrefix("heading") || style.hasPrefix("标题")) ? Int(style.suffix(1)) : nil)
            let code = style == "code" || style == "sourcecode"
            var text = p.elements.map { inline($0, links: links, plain: code, heading: heading != nil) }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if code {
                text = "    " + text.replacingOccurrences(of: "\n", with: "\n    ")
            } else if let heading {
                text = String(repeating: "#", count: min(6, heading)) + " " + text
            } else if style == "quote" {
                text = "> " + text.replacingOccurrences(of: "\n", with: "\n> ")
            } else if text.hasPrefix("• ") {
                text = "- " + text.dropFirst(2)
            } else if props?.child("numPr") != nil {
                text = "- " + text
            }
            output.append(text)
        }
        guard !output.isEmpty else { throw ConversionError.failed("DOCX 中没有可提取的正文。") }
        return output.joined(separator: "\n\n") + "\n"
    }

    private static func inline(_ node: XMLElement, links: [String: String], plain: Bool, heading: Bool) -> String {
        switch node.localName {
        case "t": return node.stringValue ?? ""
        case "br", "cr": return plain ? "\n" : "  \n"
        case "tab": return "\t"
        case "r", "hyperlink", "ins", "smartTag", "sdt", "sdtContent":
            var text = node.elements.map { inline($0, links: links, plain: plain, heading: heading) }.joined()
            guard !plain, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
            if let props = node.child("rPr") {
                if props.child("rFonts")?.value("ascii") == "Menlo" { return "\u{60}\(text)\u{60}" }
                if props.enabled("b") && !heading { text = "**\(text)**" }
                if props.enabled("i") { text = "*\(text)*" }
            }
            if node.localName == "hyperlink", let id = node.value("id"), let link = links[id] {
                return "[\(text)](\(link))"
            }
            return text
        default: return ""
        }
    }
}

private extension XMLElement {
    var elements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }
    func child(_ name: String) -> XMLElement? { elements.first { $0.localName == name } }
    func value(_ name: String) -> String? { attributes?.first { $0.localName == name }?.stringValue }
    func enabled(_ name: String) -> Bool {
        guard let tag = child(name) else { return false }
        return !["0", "false", "off"].contains(tag.value("val") ?? "")
    }
}
