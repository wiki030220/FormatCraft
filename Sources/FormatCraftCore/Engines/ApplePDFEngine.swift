import Foundation
import PDFKit
import CoreGraphics
import UniformTypeIdentifiers

/// 基于 PDFKit / CoreGraphics：PDF → 图片（逐页/长图）、图片 → PDF、PDF → 基础 DOCX
public struct ApplePDFEngine: ConversionEngine {
    public let id = "pdfkit"
    public let displayName = "macOS PDFKit（内置）"
    public let isAvailable = true

    public init() {}

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard !inputs.isEmpty else { return false }
        if target == .pdf { return inputs.allSatisfy { AppleImageEngine.sources.contains($0) } }
        guard inputs == [.pdf] else { return false }
        return [.png, .jpg, .docx].contains(target)
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        switch request.target {
        case .pdf: return [try imagesToPDF(request, progress: progress)]
        case .png, .jpg:
            return request.options.pdfLongImage
                ? [try pdfToLongImage(request, progress: progress)]
                : try pdfToImages(request, progress: progress)
        case .docx: return [try await pdfToDocx(request, progress: progress)]
        default: throw ConversionError.unsupported("PDF → \(request.target.displayName)")
        }
    }

    // MARK: - PDF → 图片

    static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw ConversionError.failed("无法打开 PDF：\(url.lastPathComponent)") }
        if doc.isLocked { throw ConversionError.failed("PDF 已加密，请先解除密码后再转换。") }
        guard doc.pageCount > 0 else { throw ConversionError.failed("PDF 没有页面") }
        return doc
    }

    static func pageSize(_ page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? b : CGSize(width: b.height, height: b.width)
    }

    static func render(_ page: PDFPage, scale: CGFloat) throws -> CGImage {
        let size = pageSize(page)
        let w = max(1, Int((size.width * scale).rounded()))
        let h = max(1, Int((size.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.failed("页面过大，无法渲染，请降低 DPI 后重试。")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ConversionError.failed("页面渲染失败") }
        return img
    }

    func writeImage(_ img: CGImage, _ url: URL, _ target: MediaFormat, _ o: ConversionOptions) throws {
        try ImageLoader.write(img, to: url, type: target == .jpg ? .jpeg : .png,
                              quality: target == .jpg ? o.imageQuality : nil)
    }

    func pdfToImages(_ request: ConversionRequest, progress: @escaping ProgressHandler) throws -> [URL] {
        let doc = try Self.openPDF(request.inputs[0])
        let scale = CGFloat(request.options.pdfDPI) / 72
        let ext = request.target.outputExtension
        if doc.pageCount == 1, let page = doc.page(at: 0) {
            let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: ext)
            try writeImage(try Self.render(page, scale: scale), out, request.target, request.options)
            return [out]
        }
        let folder = OutputLocator.uniqueDirectory(in: request.outputDirectory, name: "\(request.baseName)_页面")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let digits = max(2, String(doc.pageCount).count)
        var outputs: [URL] = []
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let page = doc.page(at: i) else { continue }
            progress(Double(i) / Double(doc.pageCount), "渲染第 \(i + 1)/\(doc.pageCount) 页")
            let name = "\(request.baseName)_\(String(format: "%0\(digits)d", i + 1))"
            let out = folder.appendingPathComponent(name).appendingPathExtension(ext)
            try autoreleasepool { try writeImage(try Self.render(page, scale: scale), out, request.target, request.options) }
            outputs.append(out)
        }
        progress(1, "完成")
        return [folder]
    }

    /// 长图：所有页面纵向拼接。超出安全尺寸时自动降低缩放比例。
    func pdfToLongImage(_ request: ConversionRequest, progress: @escaping ProgressHandler) throws -> URL {
        let doc = try Self.openPDF(request.inputs[0])
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        let sizes = pages.map(Self.pageSize)
        let maxW = sizes.map(\.width).max() ?? 1
        let totalH = sizes.map(\.height).reduce(0, +)
        var scale = CGFloat(request.options.pdfDPI) / 72
        let maxSide: CGFloat = 60_000, maxPixels: CGFloat = 250_000_000
        scale = min(scale, maxSide / totalH, maxSide / maxW, sqrt(maxPixels / (maxW * totalH)))
        let W = Int((maxW * scale).rounded()), H = Int((totalH * scale).rounded())
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.failed("长图过大，请降低 DPI 或改用逐页导出。")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        var y = CGFloat(H)
        for (i, page) in pages.enumerated() {
            try Task.checkCancellation()
            progress(Double(i) / Double(pages.count) * 0.9, "拼接第 \(i + 1)/\(pages.count) 页")
            try autoreleasepool {
                let img = try Self.render(page, scale: scale)
                let w = CGFloat(img.width), h = CGFloat(img.height)
                y -= h
                ctx.draw(img, in: CGRect(x: (CGFloat(W) - w) / 2, y: y, width: w, height: h))
            }
        }
        guard let long = ctx.makeImage() else { throw ConversionError.failed("长图生成失败") }
        progress(0.95, "保存长图")
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: "\(request.baseName)_长图",
                                          ext: request.target.outputExtension)
        try writeImage(long, out, request.target, request.options)
        progress(1, "完成")
        return out
    }

    // MARK: - 图片 → PDF

    func imagesToPDF(_ request: ConversionRequest, progress: @escaping ProgressHandler) throws -> URL {
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: "pdf")
        guard let consumer = CGDataConsumer(url: out as CFURL),
              let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw ConversionError.failed("无法创建 PDF 文件")
        }
        let a4 = CGSize(width: 595.28, height: 841.89)
        do {
            for (i, url) in request.inputs.enumerated() {
                try Task.checkCancellation()
                progress(Double(i) / Double(request.inputs.count), "添加第 \(i + 1)/\(request.inputs.count) 张")
                try autoreleasepool {
                    let img = try ImageLoader.normalized(ImageLoader.loadOriented(url, maxDimension: 6000), opaque: true)
                    let iw = CGFloat(img.width), ih = CGFloat(img.height)
                    var box: CGRect, drawRect: CGRect
                    if request.options.pdfFitA4 {
                        let page = iw > ih ? CGSize(width: a4.height, height: a4.width) : a4
                        box = CGRect(origin: .zero, size: page)
                        let margin: CGFloat = 24
                        let s = min((page.width - 2 * margin) / iw, (page.height - 2 * margin) / ih)
                        let w = iw * s, h = ih * s
                        drawRect = CGRect(x: (page.width - w) / 2, y: (page.height - h) / 2, width: w, height: h)
                    } else {
                        // 按 144 DPI 换算为点，保证页面尺寸合理
                        box = CGRect(x: 0, y: 0, width: iw / 2, height: ih / 2)
                        drawRect = box
                    }
                    let boxData = withUnsafeBytes(of: &box) { Data($0) } as CFData
                    ctx.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                    ctx.interpolationQuality = .high
                    ctx.draw(img, in: drawRect)
                    ctx.endPDFPage()
                }
            }
            ctx.closePDF()
        } catch {
            ctx.closePDF()
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        progress(1, "完成")
        return out
    }

    // MARK: - PDF → DOCX（基础文本提取）

    func pdfToDocx(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> URL {
        let doc = try Self.openPDF(request.inputs[0])
        var pages: [[String]] = []
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            progress(Double(i) / Double(doc.pageCount) * 0.8, "提取第 \(i + 1)/\(doc.pageCount) 页文字")
            let text = doc.page(at: i)?.string ?? ""
            pages.append(text.components(separatedBy: .newlines))
        }
        if pages.allSatisfy({ $0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }) {
            throw ConversionError.failed("这个 PDF 没有可提取的文字（可能是扫描件）。扫描件转文字需要 OCR，将在后续版本支持。")
        }
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: "docx")
        progress(0.9, "生成 DOCX")
        try await DocxWriter.write(pages: pages, to: out)
        progress(1, "完成")
        return out
    }
}

/// 最小可用的 OOXML（.docx）写入器
public enum DocxWriter {
    public static func write(pages: [[String]], to url: URL) async throws {
        let tmp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default
        try fm.createDirectory(at: tmp.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tmp.appendingPathComponent("word"), withIntermediateDirectories: true)

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        var body = ""
        for (i, lines) in pages.enumerated() {
            for line in lines {
                let t = escape(line)
                body += t.isEmpty ? "<w:p/>" : "<w:p><w:r><w:t xml:space=\"preserve\">\(t)</w:t></w:r></w:p>"
            }
            if i < pages.count - 1 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
        }
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body)<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>
        """
        try contentTypes.write(to: tmp.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try rels.write(to: tmp.appendingPathComponent("_rels/.rels"), atomically: true, encoding: .utf8)
        try document.write(to: tmp.appendingPathComponent("word/document.xml"), atomically: true, encoding: .utf8)

        let zipOut = tmp.appendingPathComponent("out.docx")
        let r = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"),
                                            ["-X", "-q", "-r", zipOut.path, "[Content_Types].xml", "_rels", "word"],
                                            currentDirectory: tmp)
        guard r.status == 0 else { throw ConversionError.failed("DOCX 打包失败：\(r.stderr)") }
        try fm.moveItem(at: zipOut, to: url)
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                // 去掉 XML 不允许的控制字符
                if scalar.value >= 0x20 && scalar.value != 0xFFFE && scalar.value != 0xFFFF { out.unicodeScalars.append(scalar) }
            }
        }
        return out.trimmingCharacters(in: .newlines)
    }
}
