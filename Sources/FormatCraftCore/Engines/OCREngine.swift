import Foundation
import Vision
import PDFKit
import CoreText

public struct OCREngine: ConversionEngine {
    public let id = "vision"
    public let displayName = "macOS Vision OCR"
    public let isAvailable = true
    public init() {}

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard !inputs.isEmpty, target == .txt || target == .searchablePDF else { return false }
        return inputs == [.pdf] || inputs.allSatisfy { AppleImageEngine.sources.contains($0) }
    }

    private struct Line {
        let text: String
        let box: CGRect
    }

    private func recognize(_ image: CGImage) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Line(text: text, box: observation.boundingBox)
        }
    }

    // Vision 和 PDF 都以左下角为原点。将每行的基线和宽度对齐到识别框。
    private func overlay(_ lines: [Line], in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setTextDrawingMode(.invisible)
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 20, nil)
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        for line in lines {
            let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(text, &ascent, &descent, nil))
            guard width > 0, ascent + descent > 0, !line.box.isEmpty else { continue }
            let sx = line.box.width * rect.width / width
            let sy = line.box.height * rect.height / (ascent + descent)
            context.textMatrix = CGAffineTransform(scaleX: sx, y: sy)
            context.textPosition = CGPoint(x: rect.minX + line.box.minX * rect.width,
                                           y: rect.minY + line.box.minY * rect.height + descent * sy)
            CTLineDraw(text, context)
        }
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        let sources = request.inputs.compactMap(MediaFormat.detect)
        guard sources.count == request.inputs.count, canConvert(from: sources, to: request.target) else {
            throw ConversionError.unsupported("OCR")
        }
        let document = sources == [.pdf] ? try ApplePDFEngine.openPDF(request.inputs[0]) : nil
        let count = document?.pageCount ?? sources.count
        let temp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let ext = request.target.outputExtension
        let file = temp.appendingPathComponent("result." + ext)
        let pdf: CGContext?
        if request.target == .searchablePDF {
            guard let writer = CGContext(file as CFURL, mediaBox: nil, nil) else {
                throw ConversionError.failed("无法创建可搜索 PDF。")
            }
            pdf = writer
        } else { pdf = nil }
        var pages = [String]()
        do {
            defer { pdf?.closePDF() }
            for i in 0..<count {
                try Task.checkCancellation()
                progress(Double(i) / Double(count), "识别第 \(i+1)/\(count) 页")
                let text = try autoreleasepool { () throws -> String in
                    if let document {
                        guard let page = document.page(at: i) else { throw ConversionError.failed("无法读取第 \(i+1) 页。") }
                        let size = ApplePDFEngine.pageSize(page)
                        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
                            throw ConversionError.failed("第 \(i+1) 页尺寸无效。")
                        }
                        let rect = CGRect(origin: .zero, size: size)
                        if !request.options.ocrForceAllPages,
                           let original = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !original.isEmpty {
                            if let pdf {
                                beginPage(pdf, rect)
                                page.draw(with: .cropBox, to: pdf)
                                pdf.endPDFPage()
                            }
                            return original
                        }
                        let scale = min(300.0 / 72, 4096 / max(size.width, size.height))
                        let image = try ApplePDFEngine.render(page, scale: scale)
                        return try scan(image, rect: rect, pdf: pdf, original: request.options.ocrForceAllPages ? nil : page)
                    }
                    let image = try ImageLoader.normalized(ImageLoader.loadOriented(request.inputs[i], maxDimension: 4096), opaque: true)
                    let rect = CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
                    return try scan(image, rect: rect, pdf: pdf, original: nil)
                }
                pages.append(text)
            }
        }
        try Task.checkCancellation()
        guard pages.contains(where: { !$0.isEmpty }) else {
            throw ConversionError.failed("未识别到文字，请使用清晰、方向正确的扫描件。")
        }
        if pdf == nil {
            try pages.joined(separator: "\n\n").write(to: file, atomically: true, encoding: .utf8)
        }
        let name = request.baseName + (pdf == nil ? "" : " - OCR")
        let output = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: name, ext: ext)
        try FileManager.default.moveItem(at: file, to: output)
        progress(1, "完成")
        return [output]
    }

    private func beginPage(_ context: CGContext, _ rect: CGRect) {
        var box = rect
        let data = withUnsafeBytes(of: &box) { Data($0) } as CFData
        context.beginPDFPage([kCGPDFContextMediaBox as String: data] as CFDictionary)
    }

    private func scan(_ image: CGImage, rect: CGRect, pdf: CGContext?, original: PDFPage?) throws -> String {
        let lines = try recognize(image)
        if let pdf {
            beginPage(pdf, rect)
            if let original {
                pdf.saveGState()
                original.draw(with: .cropBox, to: pdf)
                pdf.restoreGState()
            } else {
                pdf.draw(image, in: rect)
            }
            overlay(lines, in: rect, context: pdf)
            pdf.endPDFPage()
        }
        return lines.map(\.text).joined(separator: "\n")
    }
}
