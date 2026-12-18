import Foundation
import NaturalLanguage

/// 无需第三方工具的纯文字转换。
public struct EbookEngine: ConversionEngine {
    public let id = "ebook"
    public let displayName = "格转电子书"
    public let isAvailable = true
    public init() {}

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        inputs.count == 1 && ((inputs[0] == .epub && [.txt, .pdf].contains(target)) ||
            (target == .epub && [.txt, .pdf].contains(inputs[0])))
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard request.inputs.count == 1, let source = MediaFormat.detect(request.inputs[0]),
              canConvert(from: [source], to: request.target) else { throw ConversionError.unsupported("电子书") }
        let input = request.inputs[0]
        let temp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("book." + request.target.outputExtension)
        try Task.checkCancellation()
        progress(0.05, "读取正文")
        let text: String
        switch source {
        case .epub: text = try await EPUBReader.read(input)
        case .pdf:
            let doc = try ApplePDFEngine.openPDF(input)
            var pages = [String]()
            for i in 0..<doc.pageCount {
                try Task.checkCancellation()
                pages.append(doc.page(at: i)?.string ?? "")
            }
            text = pages.joined(separator: "\n\n")
        default:
            let data = try Data(contentsOf: input)
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            guard let decoded = String(data: data, encoding: utf16 ? .utf16 : .utf8) else {
                throw ConversionError.failed("请使用 UTF-8 或带 BOM 的 UTF-16 文本。")
            }
            text = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConversionError.failed(source == .pdf ? "PDF 没有文字层，请先导出可搜索 PDF。" : "没有可转换的文字。")
        }
        progress(0.55, "生成 \(request.target.displayName)")
        try Task.checkCancellation()
        switch request.target {
        case .epub: try await writeEPUB(text, title: request.baseName, to: file)
        case .pdf:
            let blocks = text.split(whereSeparator: \.isNewline).map {
                MarkdownBlock(kind: .paragraph, runs: [MarkdownRun(text: String($0), bold: false,
                    italic: false, code: false, link: nil)])
            }
            try MarkdownPDF.write(blocks, to: file)
        default: try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return try Self.finish(file, request, progress)
    }

    static func finish(_ file: URL, _ request: ConversionRequest, _ progress: ProgressHandler) throws -> [URL] {
        try Task.checkCancellation()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
            throw ConversionError.failed("未生成有效的电子书转换结果。")
        }
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: request.target.outputExtension)
        try FileManager.default.moveItem(at: file, to: out)
        progress(1, "完成")
        return [out]
    }

    private func writeEPUB(_ text: String, title: String, to file: URL) async throws {
        let root = file.deletingLastPathComponent()
        func save(_ path: String, _ body: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: url, atomically: true, encoding: .utf8)
        }
        try save("mimetype", "application/epub+zip")
        try save("META-INF/container.xml", """
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles><rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """)
        let escaped = DocxWriter.escape(title)
        let language = NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(4096)))?.rawValue ?? "und"
        var items = "", spine = "", links = "", body = ""
        var number = 0
        func flush() throws {
            guard !body.isEmpty else { return }
            number += 1
            let name = "part\(number)"
            let label = number == 1 ? escaped : "\(escaped) · \(number)"
            items += "<item id=\"\(name)\" href=\"\(name).xhtml\" media-type=\"application/xhtml+xml\"/>"
            spine += "<itemref idref=\"\(name)\"/>"
            links += "<li><a href=\"\(name).xhtml\">\(label)</a></li>"
            try save("EPUB/\(name).xhtml", """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>\(label)</title></head>
            <body>\(body)</body></html>
            """)
            body = ""
        }
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            body += "<p>\(DocxWriter.escape(String(line)))</p>\n"
            if body.utf8.count >= 180_000 { try flush() }
        }
        try flush()
        try save("EPUB/nav.xhtml", """
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>目录</title></head><body><nav epub:type="toc"><ol>\(links)</ol></nav></body></html>
        """)
        try save("EPUB/book.opf", """
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">urn:uuid:\(UUID().uuidString)</dc:identifier>
        <dc:title>\(escaped)</dc:title><dc:language>\(language)</dc:language>
        <meta property="dcterms:modified">\(ISO8601DateFormatter().string(from: Date()))</meta>
        </metadata><manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
        \(items)</manifest><spine>\(spine)</spine></package>
        """)
        // EPUB 要求 mimetype 是 ZIP 首项，无额外字段且不压缩。
        for args in [["-X0q", file.path, "mimetype"], ["-Xqr", file.path, "META-INF", "EPUB"]] {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"), args, currentDirectory: root)
            guard result.status == 0 else { throw ConversionError.failed("EPUB 打包失败：\(result.stderr.suffix(300))") }
        }
    }
}

public struct CalibreEngine: ConversionEngine {
    public let id = "calibre"
    public let displayName = "Calibre"
    public let executable: URL?
    public var isAvailable: Bool { executable != nil }

    public init(executable: URL? = CalibreEngine.locate()) { self.executable = executable }

    public static func locate() -> URL? {
        let app = "calibre.app/Contents/MacOS/ebook-convert"
        let paths = ["/Applications/" + app, NSHomeDirectory() + "/Applications/" + app,
                     "/opt/homebrew/bin/ebook-convert", "/usr/local/bin/ebook-convert"]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        let formats: [MediaFormat] = [.mobi, .azw3, .pdf, .txt]
        guard inputs.count == 1 else { return false }
        return (inputs[0] == .epub && formats.contains(target)) || (target == .epub && formats.contains(inputs[0]))
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard let executable else { throw ConversionError.engineUnavailable("请安装 Calibre 后重新打开格转。") }
        guard request.inputs.count == 1, let source = MediaFormat.detect(request.inputs[0]),
              canConvert(from: [source], to: request.target) else { throw ConversionError.unsupported("Calibre") }
        let temp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent("result." + request.target.outputExtension)
        progress(0.05, "Calibre 转换中")
        let result = try await ProcessRunner.run(executable, [request.inputs[0].path, file.path])
        guard result.status == 0 else {
            throw ConversionError.failed("Calibre 转换失败：" + (result.stderr.isEmpty ? result.stdout : result.stderr).suffix(400))
        }
        return try EbookEngine.finish(file, request, progress)
    }
}
