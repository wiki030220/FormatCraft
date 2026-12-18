import Foundation

public struct MarkdownEngine: ConversionEngine {
    public let id = "markdown"
    public let displayName = "格转 Markdown"
    public let isAvailable = true
    public init() {}

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        let formats: [MediaFormat] = [.html, .pdf, .docx]
        guard inputs.count == 1 else { return false }
        return (inputs[0] == .md && formats.contains(target)) || (target == .md && formats.contains(inputs[0]))
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard request.inputs.count == 1, let source = MediaFormat.detect(request.inputs[0]),
              canConvert(from: [source], to: request.target) else { throw ConversionError.unsupported("Markdown") }
        let input = request.inputs[0]
        let folder = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ext = request.target.outputExtension
        let file = folder.appendingPathComponent("result." + ext)
        try Task.checkCancellation()
        progress(0.1, "读取 \(source.displayName)")
        if source == .md {
            let blocks = try MarkdownBlock.parse(String(contentsOf: input, encoding: .utf8))
            guard !blocks.isEmpty else { throw ConversionError.failed("Markdown 中没有可转换的正文。") }
            try Task.checkCancellation()
            progress(0.45, "排版 \(request.target.displayName)")
            switch request.target {
            case .docx: try await MarkdownWord.write(blocks, to: file)
            case .pdf: try MarkdownPDF.write(blocks, to: file)
            case .html:
                try MarkdownHTML.render(blocks, title: request.baseName).write(to: file, atomically: true, encoding: .utf8)
            default: throw ConversionError.unsupported(request.target.displayName)
            }
        } else {
            let text: String
            switch source {
            case .docx: text = try await MarkdownWord.read(input)
            case .pdf: text = try MarkdownPDF.read(input)
            case .html: text = try MarkdownHTML.read(input)
            default: throw ConversionError.unsupported(source.displayName)
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ConversionError.failed("没有找到可转换的正文。")
            }
            progress(0.85, "写入 Markdown")
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try Task.checkCancellation()
        let output = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: ext)
        try FileManager.default.moveItem(at: file, to: output)
        progress(1, "完成")
        return [output]
    }
}

struct MarkdownRun {
    let text: String
    let bold: Bool
    let italic: Bool
    let code: Bool
    let link: String?

    static func safeLink(_ value: String?) -> String? {
        guard let value, !value.isEmpty, !value.contains("\\"),
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: value) else { return nil }
        if let scheme = url.scheme, !["http", "https", "mailto"].contains(scheme.lowercased()) { return nil }
        return url.absoluteString
    }
}

struct MarkdownBlock {
    enum Kind { case heading(Int), paragraph, bullet, numbered(Int), quote, code }
    let kind: Kind
    var runs: [MarkdownRun]
    var text: String { runs.map(\.text).joined() }

    static func parse(_ source: String) throws -> [MarkdownBlock] {
        let document = try AttributedString(markdown: source.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}")))
        var blocks: [MarkdownBlock] = []
        var previous: Int?
        for run in document.runs {
            let components = run.presentationIntent?.components ?? []
            if blocks.isEmpty || previous != components.first?.identity {
                previous = components.first?.identity
                var kind: Kind = .paragraph
                var ordinal = 1
                for component in components {
                    switch component.kind {
                    case .header(let level): kind = .heading(level)
                    case .codeBlock: kind = .code
                    case .listItem(let n): ordinal = n
                    case .unorderedList: kind = .bullet
                    case .orderedList: kind = .numbered(ordinal)
                    case .blockQuote: kind = .quote
                    default: break
                    }
                }
                blocks.append(MarkdownBlock(kind: kind, runs: []))
            }
            let style = run.inlinePresentationIntent ?? []
            let text = style.contains(.lineBreak) ? "\n" : String(document.characters[run.range])
            blocks[blocks.count-1].runs.append(MarkdownRun(text: text, bold: style.contains(.stronglyEmphasized),
                italic: style.contains(.emphasized), code: style.contains(.code),
                link: MarkdownRun.safeLink(run.link?.absoluteString)))
        }
        return blocks
    }
}
