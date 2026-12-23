import XCTest
import PDFKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import FormatCraftCore

final class EngineTests: XCTestCase {
    var dir: URL!
    let registry = EngineRegistry()

    override func setUpWithError() throws {
        dir = try OutputLocator.makeTempDirectory()
        try XCTSkipUnless(registry.ffmpeg.isAvailable, "需要 Vendor/bin/ffmpeg")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: helpers

    func ff(_ args: [String]) async throws {
        let r = try await ProcessRunner.run(registry.ffmpeg.executable!, ["-hide_banner", "-loglevel", "error", "-y"] + args)
        XCTAssertEqual(r.status, 0, r.stderr)
    }

    func makeVideo(_ name: String) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        try await ff(["-f", "lavfi", "-i", "testsrc=size=640x360:rate=25:duration=2",
                      "-f", "lavfi", "-i", "sine=frequency=440:duration=2", "-shortest", url.path])
        return url
    }

    func makeImage(_ name: String, type: UTType, w: Int = 300, h: Int = 200) throws -> URL {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 0.6))
        ctx.fill(CGRect(x: 20, y: 20, width: w / 2, height: h / 2))
        let url = dir.appendingPathComponent(name)
        try ImageLoader.write(ctx.makeImage()!, to: url, type: type, quality: 0.9)
        return url
    }

    func makePDF(pages: Int) throws -> URL {
        let url = dir.appendingPathComponent("doc.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
        for i in 0..<pages {
            ctx.beginPDFPage(nil)
            let attr = [NSAttributedString.Key.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Hello Page \(i + 1)", attributes: attr))
            ctx.textPosition = CGPoint(x: 40, y: 300)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    func convert(_ inputs: [URL], _ target: MediaFormat, _ opts: ConversionOptions = .init()) async throws -> [URL] {
        let out = dir.appendingPathComponent("out", isDirectory: true)
        return try await registry.convert(ConversionRequest(inputs: inputs, target: target, outputDirectory: out, options: opts)) { _, _ in }
    }

    func header(_ url: URL, _ n: Int = 12) throws -> [UInt8] {
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        return [UInt8](h.readData(ofLength: n))
    }

    func size(_ url: URL) throws -> Int { try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }

    // MARK: video / audio

    func testVideoToMP4AndAudio() async throws {
        let mkv = try await makeVideo("clip.mkv")
        let mp4 = try await convert([mkv], .mp4).first!
        XCTAssertEqual(Array(try header(mp4)[4..<8]), Array("ftyp".utf8))
        let dur = try await registry.ffmpeg.probeDuration(registry.ffmpeg.executable!, mp4)
        XCTAssertEqual(dur ?? 0, 2, accuracy: 0.2)

        let mp3 = try await convert([mkv], .mp3).first!
        let h = try header(mp3, 3)
        XCTAssertTrue(h == Array("ID3".utf8) || h[0] == 0xFF)
        XCTAssertGreaterThan(try size(mp3), 10_000)
    }

    func testVideoToGIFClip() async throws {
        let mov = try await makeVideo("clip.mov")
        var o = ConversionOptions()
        o.clipStart = 0.5; o.clipEnd = 1.8; o.gifResolution = 360; o.gifFPS = 10
        let gif = try await convert([mov], .gif, o).first!
        XCTAssertEqual(Array(try header(gif, 6)), Array("GIF89a".utf8))
        let src = CGImageSourceCreateWithURL(gif as CFURL, nil)!
        let frames = CGImageSourceGetCount(src)
        XCTAssertTrue((11...15).contains(frames), "frames=\(frames)")
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 360)
    }

    func testFLACToMP3() async throws {
        let flac = dir.appendingPathComponent("song.flac")
        try await ff(["-f", "lavfi", "-i", "sine=frequency=330:duration=2", "-metadata", "title=测试", flac.path])
        var o = ConversionOptions(); o.audioBitrate = 320
        let mp3 = try await convert([flac], .mp3, o).first!
        XCTAssertEqual(mp3.pathExtension, "mp3")
        XCTAssertGreaterThan(try size(mp3), 40_000)
    }

    // MARK: images

    func testHEICAndWebPToJPGPNG() async throws {
        let heic = try makeImage("photo.heic", type: .heic)
        let jpg = try await convert([heic], .jpg).first!
        XCTAssertEqual(Array(try header(jpg, 2)), [0xFF, 0xD8])
        let img = try ImageLoader.loadOriented(jpg)
        XCTAssertEqual(img.width, 300); XCTAssertEqual(img.height, 200)

        let png = try makeImage("src.png", type: .png)
        let webp = try await convert([png], .webp).first!
        XCTAssertEqual(Array(try header(webp)[8..<12]), Array("WEBP".utf8))
        let back = try await convert([webp], .png).first!
        XCTAssertEqual(Array(try header(back, 4)), [0x89, 0x50, 0x4E, 0x47])

        var o = ConversionOptions(); o.maxDimension = 150
        let small = try await convert([heic], .png, o).first!
        XCTAssertEqual(try ImageLoader.loadOriented(small).width, 150)
    }

    // MARK: PDF

    func testPDFToImagesAndLongImage() async throws {
        let pdf = try makePDF(pages: 2)
        var o = ConversionOptions(); o.pdfDPI = 144
        let folder = try await convert([pdf], .png, o).first!
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(files.count, 2)
        let page = try ImageLoader.loadOriented(folder.appendingPathComponent(files[0]))
        XCTAssertEqual(page.width, 600); XCTAssertEqual(page.height, 800)

        o.pdfLongImage = true
        let long = try await convert([pdf], .jpg, o).first!
        let li = try ImageLoader.loadOriented(long)
        XCTAssertEqual(li.width, 600); XCTAssertEqual(li.height, 1600)
    }

    func testImagesToPDF() async throws {
        let a = try makeImage("a.png", type: .png)
        let b = try makeImage("b.heic", type: .heic, w: 200, h: 300)
        let pdf = try await convert([a, b], .pdf).first!
        let merged = PDFDocument(url: pdf)!
        XCTAssertEqual(merged.pageCount, 2)
        XCTAssertEqual(merged.page(at: 1)!.bounds(for: .mediaBox).size, CGSize(width: 100, height: 150))
        var o = ConversionOptions(); o.pdfFitA4 = true
        let a4 = try await convert([a], .pdf, o).first!
        let bounds = PDFDocument(url: a4)!.page(at: 0)!.bounds(for: .mediaBox)
        XCTAssertEqual(bounds.width, 841.89, accuracy: 1) // 横图 → 横向 A4
    }

    func testPDFToDocxBuiltin() async throws {
        let pdf = try makePDF(pages: 2)
        let docx = try await registry.pdf.convert(
            ConversionRequest(inputs: [pdf], target: .docx, outputDirectory: dir)) { _, _ in }.first!
        XCTAssertEqual(Array(try header(docx, 2)), Array("PK".utf8))
        let r = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-p", docx.path, "word/document.xml"])
        XCTAssertTrue(r.stdout.contains("Hello Page 2"), r.stdout)
    }

    // MARK: routing

    func testTargetsAndRouting() {
        XCTAssertEqual(registry.targets(for: .mkv).first, .mp4)
        XCTAssertTrue(registry.targets(for: .heic).starts(with: [.jpg, .png]))
        XCTAssertEqual(registry.targets(for: .flac).first, .mp3)
        XCTAssertEqual(Array(registry.targets(for: .pdf).prefix(3)), [.png, .jpg, .docx])
        XCTAssertEqual(MediaFormat.detect(URL(fileURLWithPath: "/a/IMG.HEIF")), .heic)
        XCTAssertEqual(MediaFormat.detect(URL(fileURLWithPath: "/a/x.CR2")), .raw)
        XCTAssertEqual(FFmpegEngine.parseDuration("  Duration: 00:01:02.50, start"), 62.5)
    }
}

extension EngineTests {
    func testAnimatedAndSequenceExports() async throws {
        let video = try await makeVideo("50% clip.mov")
        var options = ConversionOptions()
        options.clipStart = 0.5
        options.clipEnd = 1.5
        options.gifFPS = 10
        for format in [MediaFormat.webp, .apng, .png, .jpg] {
            XCTAssertTrue(registry.targets(for: .mov).contains(format))
            let output = try await convert([video], format, options)[0]
            if format == .webp || format == .apng {
                let data = try Data(contentsOf: output)
                XCTAssertNotNil(data.range(of: Data((format == .webp ? "ANMF" : "acTL").utf8)))
            } else {
                let frames = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
                XCTAssertEqual(frames.count, 10)
                XCTAssertEqual(frames.first, "000001.\(format.rawValue)")
                let frame = output.appendingPathComponent(frames[0])
                XCTAssertNotNil(CGImageSourceCreateWithURL(frame as CFURL, nil))
            }
        }
    }

    func testSubtitleRoundTrips() async throws {
        let file = dir.appendingPathComponent("双语.SRT")
        let source = "1\r\n00:00:01,230 --> 00:00:02,500\r\n你好, 世界\r\nHello & Hi\r\n"
        try source.write(to: file, atomically: true, encoding: .utf16)
        for format in [MediaFormat.srt, .vtt, .ass, .lrc] {
            XCTAssertEqual(Set(registry.targets(for: format)), Set([MediaFormat.srt, .ass, .vtt, .lrc]).subtracting([format]))
        }
        for format in [MediaFormat.ass, .vtt, .lrc] {
            let converted = try await convert([file], format)[0]
            let result = try await convert([converted], .srt)[0]
            let text = try String(contentsOf: result, encoding: .utf8)
            XCTAssertTrue(text.contains(format == .lrc ? "00:00:01,230 --> 00:00:04,230" : "00:00:01,230 --> 00:00:02,500"))
            XCTAssertTrue(text.contains(format == .lrc ? "你好, 世界 Hello &amp; Hi" : "你好, 世界\nHello &amp; Hi"))
        }
    }

    func testLyricTimingAndInvalidInput() async throws {
        let file = dir.appendingPathComponent("song.lrc")
        try "[ar:Artist]\n[00:05.00][00:01.50]重复\n[00:03.00]\n".write(to: file, atomically: true, encoding: .utf8)
        let result = try await convert([file], .vtt)[0]
        let text = try String(contentsOf: result, encoding: .utf8)
        XCTAssertEqual(text, "WEBVTT\n\n00:00:01.500 --> 00:00:03.000\n重复\n\n00:00:05.000 --> 00:00:08.000\n重复\n\n")
        try "无时间轴".write(to: file, atomically: true, encoding: .utf8)
        do {
            _ = try await convert([file], .srt)
            XCTFail("无时间轴应报错")
        } catch ConversionError.failed { }
    }
}

extension EngineTests {
    func testSVGRendering() async throws {
        let svg = dir.appendingPathComponent("shape.SVG")
        try #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 80 40"><rect width="40" height="40" fill="red"/></svg>"#
            .write(to: svg, atomically: true, encoding: .utf8)
        XCTAssertEqual(registry.targets(for: .svg), [.png, .jpg])
        for format in [MediaFormat.png, .jpg] {
            var options = ConversionOptions()
            if format == .jpg { options.svgLongestSide = 320 }
            let output = try await convert([svg], format, options)[0]
            let image = try ImageLoader.loadOriented(output)
            XCTAssertEqual(image.width, format == .png ? 80 : 320)
            XCTAssertEqual(image.height, image.width / 2)
            let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 4 * image.width, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let left = image.height / 2 * context.bytesPerRow + image.width
            let right = left + 2 * image.width
            XCTAssertGreaterThan(bytes[left], 230)
            XCTAssertLessThan(bytes[left+1], 25)
            if format == .png {
                XCTAssertEqual(bytes[right+3], 0)
            } else {
                XCTAssertTrue((0..<3).allSatisfy { bytes[right+$0] > 240 })
            }
        }
    }

    func testMultiSizeIcons() async throws {
        let png = try makeImage("icon.png", type: .png, w: 512, h: 256)
        for format in [MediaFormat.ico, .icns] {
            XCTAssertTrue(registry.targets(for: .png).contains(format))
            XCTAssertFalse(registry.targets(for: .jpg).contains(format))
            let url = try await convert([png], format)[0]
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            var sizes = Set<Int>()
            for index in 0..<CGImageSourceGetCount(source) {
                let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
                XCTAssertEqual(frame.width, frame.height)
                sizes.insert(frame.width)
            }
            let expected: Set<Int> = format == .ico ? [16, 24, 32, 48, 64, 128, 256] : [16, 32, 64, 128, 256, 512, 1024]
            XCTAssertEqual(sizes, expected)
        }
    }
}

extension EngineTests {
    func testMarkdownHTMLAndWord() async throws {
        let md = dir.appendingPathComponent("文档 & 示例.markdown")
        try "# 你好 World\n\n段落 **重点** [网站](https://example.org/page)\n\n- 第一项\n- 第二项\n\n> 引用\n\n    print(42)\n"
            .write(to: md, atomically: true, encoding: .utf8)
        XCTAssertEqual(registry.targets(for: .md), [.html, .pdf, .docx])
        XCTAssertNil(registry.engine(for: [.xlsx], target: .md))
        for target in [MediaFormat.html, .docx] {
            XCTAssertTrue(registry.targets(for: target).contains(.md))
            let file = try await convert([md], target)[0]
            let output = try await convert([file], .md)[0]
            XCTAssertNotEqual(output, md)
            let result = try String(contentsOf: output, encoding: .utf8)
            for expected in ["# 你好 World", "**重点**", "[网站](https://example.org/page)", "- 第一项", "> 引用", "print(42)"] {
                XCTAssertTrue(result.contains(expected), "\(target) 缺少 \(expected)：\(result)")
            }
        }
    }

    func testMarkdownHTMLStaticContent() async throws {
        let html = dir.appendingPathComponent("page.htm")
        try #"<html><head><title>hidden</title></head><body><h2>标题</h2><p>Apple &amp; Pear <a href="javascript:alert(1)">label</a></p><script>alert(2)</script></body></html>"#
            .write(to: html, atomically: true, encoding: .utf8)
        let file = try await convert([html], .md)[0]
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("## 标题"))
        XCTAssertTrue(text.contains("Apple & Pear"))
        XCTAssertTrue(text.contains("label"))
        XCTAssertFalse(text.contains("alert"))
        XCTAssertFalse(text.contains("hidden"))
    }

    func testMarkdownPDFPagination() async throws {
        let md = dir.appendingPathComponent("article.md")
        let content = "# FirstPage\n\n" + String(repeating: "中文段落 Paragraph\n\n", count: 90) + "LastPage"
        try content.write(to: md, atomically: true, encoding: .utf8)
        let pdf = try await convert([md], .pdf)[0]
        let document = try XCTUnwrap(PDFDocument(url: pdf))
        XCTAssertGreaterThan(document.pageCount, 1)
        let output = try await convert([pdf], .md)[0]
        let text = try String(contentsOf: output, encoding: .utf8)
        for part in ["FirstPage", "中文段落", "---", "LastPage"] { XCTAssertTrue(text.contains(part), part) }
        let image = try makeImage("scan.png", type: .png)
        let scan = try await convert([image], .pdf)[0]
        do {
            _ = try await convert([scan], .md)
            XCTFail("纯图片 PDF 不应生成空文档")
        } catch ConversionError.failed(let reason) { XCTAssertTrue(reason.contains("OCR")) }
    }
}

extension EngineTests {
    func testVisionOCRAndSearchLayer() async throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 500))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        let font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 72, nil)
        for (i, value) in ["Document Search", "中文文字识别"].enumerated() {
            ctx.textPosition = CGPoint(x: 100, y: 310 - i * 160)
            let line = NSAttributedString(string: value, attributes: [.font: font])
            CTLineDraw(CTLineCreateWithAttributedString(line), ctx)
        }
        let input = dir.appendingPathComponent("scan.png")
        try ImageLoader.write(XCTUnwrap(ctx.makeImage()), to: input, type: .png)
        let txt = try await convert([input], .txt)[0]
        let result = try String(contentsOf: txt, encoding: .utf8)
        XCTAssertTrue(result.contains("Search"), result)
        XCTAssertTrue(result.contains("中文"), result)

        let scan = try await convert([input], .pdf)[0]
        let original = try ApplePDFEngine.openPDF(scan)
        XCTAssertTrue((original.string ?? "").isEmpty)
        let pdf = try await convert([scan], .searchablePDF)[0]
        XCTAssertEqual(MediaFormat.detect(pdf), .pdf)
        let doc = try ApplePDFEngine.openPDF(pdf)
        let page = try XCTUnwrap(doc.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 600, height: 250))
        XCTAssertFalse(doc.findString("Search", withOptions: []).isEmpty, doc.string ?? "")
        XCTAssertTrue(doc.string?.contains("中文") == true, doc.string ?? "")
        let before = try ApplePDFEngine.render(XCTUnwrap(original.page(at: 0)), scale: 1)
        let after = try ApplePDFEngine.render(page, scale: 1)
        let a = try XCTUnwrap(before.dataProvider?.data) as Data
        let b = try XCTUnwrap(after.dataProvider?.data) as Data
        XCTAssertEqual(a, b, "不可见文字层不应改变页面外观")
        let merged = try await convert([input, input], .searchablePDF)[0]
        let pages = try ApplePDFEngine.openPDF(merged)
        XCTAssertEqual(pages.pageCount, 2)
        XCTAssertEqual(pages.findString("Search", withOptions: []).count, 2)
    }

    func testOCRExistingTextAndBlankScan() async throws {
        XCTAssertTrue(registry.targets(for: .pdf).contains(.searchablePDF))
        XCTAssertTrue(registry.targets(for: .jpg).contains(.txt))
        XCTAssertNil(registry.engine(for: [.docx], target: .txt))
        let pdf = try makePDF(pages: 2)
        let txt = try await convert([pdf], .txt)[0]
        XCTAssertEqual(try String(contentsOf: txt, encoding: .utf8), "Hello Page 1\n\nHello Page 2")
        let copy = try await convert([pdf], .searchablePDF)[0]
        let doc = try ApplePDFEngine.openPDF(copy)
        XCTAssertEqual(doc.findString("Hello", withOptions: []).count, 2)
        var options = ConversionOptions()
        options.ocrForceAllPages = true
        let forced = try await convert([pdf], .searchablePDF, options)[0]
        let reread = try ApplePDFEngine.openPDF(forced)
        XCTAssertEqual(reread.findString("Hello", withOptions: []).count, 2, reread.string ?? "")
        let blank = try makeImage("blank.png", type: .png)
        do {
            _ = try await convert([blank], .txt)
            XCTFail("无文字图片不应生成空文件")
        } catch ConversionError.failed(let reason) { XCTAssertTrue(reason.contains("未识别")) }
    }
}

extension EngineTests {
    func testNativeEbookConversions() async throws {
        let local = EngineRegistry(calibre: CalibreEngine(executable: nil))
        func run(_ url: URL, _ format: MediaFormat) async throws -> URL {
            try await local.convert(ConversionRequest(inputs: [url], target: format, outputDirectory: dir)) { _, _ in }[0]
        }
        XCTAssertEqual(local.targets(for: .epub), [.txt, .pdf])
        XCTAssertEqual(local.targets(for: .txt), [.epub])
        XCTAssertEqual(local.engine(for: [.pdf], target: .txt)?.id, "vision")
        XCTAssertTrue(local.targets(for: .azw3).isEmpty)
        let input = dir.appendingPathComponent("书名 & Title.txt")
        let sample = "第一章 <开始> & Hello\n\n第二章 World"
        try sample.write(to: input, atomically: true, encoding: .utf16)
        let book = try await run(input, .epub)
        let bytes = try header(book, 58)
        XCTAssertEqual(Array(bytes[8..<10]), [0, 0])
        XCTAssertEqual(String(decoding: bytes.dropFirst(30), as: UTF8.self), "mimetypeapplication/epub+zip")
        let text = try await run(book, .txt)
        XCTAssertNotEqual(text, input)
        XCTAssertEqual(try String(contentsOf: text, encoding: .utf8), sample)
        let pdf = try await run(book, .pdf)
        let document = try ApplePDFEngine.openPDF(pdf)
        XCTAssertTrue(document.string?.contains("第二章 World") == true)
        let rebuilt = try await run(pdf, .epub)
        let output = try await EPUBReader.read(rebuilt)
        XCTAssertTrue(output.contains("Hello"))
        XCTAssertTrue(output.contains("World"))
    }

    func testEPUBSpineAndLongText() async throws {
        let input = dir.appendingPathComponent("long.txt")
        let text = "FirstChapter\n" + String(repeating: "正文 paragraph abcdefg\n", count: 10500) + "LastChapter"
        try text.write(to: input, atomically: true, encoding: .utf8)
        let book = try await EbookEngine().convert(.init(inputs: [input], target: .epub, outputDirectory: dir)) { _, _ in }[0]
        let all = try await EPUBReader.read(book)
        XCTAssertTrue(all.hasPrefix("FirstChapter") && all.hasSuffix("LastChapter"))
        XCTAssertEqual(all.components(separatedBy: "正文").count, 10501)
        let folder = dir.appendingPathComponent("EPUB")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let opf = """
        <package><manifest>
        <item id="a" href="part1.xhtml" media-type="application/xhtml+xml"/>
        <item id="b" href="part2.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="b"/><itemref idref="a"/></spine></package>
        """
        try opf.write(to: folder.appendingPathComponent("book.opf"), atomically: true, encoding: .utf8)
        let zip = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-q", book.path, "EPUB/book.opf"], currentDirectory: dir)
        XCTAssertEqual(zip.status, 0)
        let reversed = try await EPUBReader.read(book)
        XCTAssertLessThan(try XCTUnwrap(reversed.range(of: "LastChapter")).lowerBound,
                          try XCTUnwrap(reversed.range(of: "FirstChapter")).lowerBound)
    }

    func testCalibreAdapterRouting() async throws {
        // 用本地替身检查参数传递与输出落盘，不模拟电子书编码。
        let tool = dir.appendingPathComponent("ebook-convert")
        try "#!/bin/sh\n[ \"$#\" = 2 ] && [ -f \"$1\" ] || exit 1\nprintf '%s' \"$1\" > \"$2\"\n"
            .write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let local = EngineRegistry(calibre: CalibreEngine(executable: tool))
        for type in [MediaFormat.mobi, .azw3, .txt, .pdf] {
            XCTAssertEqual(local.engine(for: [.epub], target: type)?.id, "calibre")
            XCTAssertEqual(local.engine(for: [type], target: .epub)?.id, "calibre")
        }
        let input = dir.appendingPathComponent("格转 测试.mobi")
        try Data([1]).write(to: input)
        let output = try await local.convert(.init(inputs: [input], target: .epub, outputDirectory: dir)) { _, _ in }[0]
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), input.path)
    }
}

extension EngineTests {
    func testTimelineSelection() {
        let initial = ClipSelection()
        let left = initial.editing(.start, value: 2, duration: 120, limit: 60)
        XCTAssertEqual(left, ClipSelection(start: 2, end: 5))
        XCTAssertEqual(left.editing(.end, value: 90, duration: 120, limit: 60).end, 62)
        XCTAssertEqual(left.editing(.move, value: 119, duration: 120, limit: 60), ClipSelection(start: 117, end: 120))
        XCTAssertEqual(initial.editing(.start, value: 1, duration: 0.03, limit: 60).start, 0)
        XCTAssertEqual(left.editing(.end, value: 100, duration: 120, limit: .infinity).end, 100)
    }

    func testOptionalMP4Trim() async throws {
        let source = try await makeVideo("timeline.mp4")
        var options = ConversionOptions()
        options.clipEnd = 0.2
        options.trimMP4 = true
        options.mp4Clip = ClipSelection(start: 0.5, end: 1.3)
        let output = try await convert([source], .mp4, options)[0]
        let duration = try await registry.ffmpeg.probeDuration(registry.ffmpeg.executable!, output)
        XCTAssertEqual(duration ?? 0, 0.8, accuracy: 0.1)
        let audio = try await convert([output], .wav)[0]
        let audioDuration = try await registry.ffmpeg.probeDuration(registry.ffmpeg.executable!, audio)
        XCTAssertEqual(audioDuration ?? 0, 0.8, accuracy: 0.1)
    }
}

extension EngineTests {
    func testSizeEstimateAdjustments() async throws {
        let video = try await makeVideo("估算.mp4")
        let info = try await SizeSource.read([video], source: .mp4, ffmpeg: registry.ffmpeg.executable)
        var o = ConversionOptions()
        func estimate(_ target: MediaFormat) throws -> SizeSource.Estimate {
            try XCTUnwrap(info.estimate(source: .mp4, target: target, options: o))
        }
        let full = try estimate(.mp4)
        o.maxVideoShortSide = 180
        let small = try estimate(.mp4)
        XCTAssertLessThan(small.upper, full.upper)
        o.videoQuality = .high
        XCTAssertGreaterThan(try estimate(.mp4).upper, small.upper)
        o.trimMP4 = true
        o.mp4Clip = ClipSelection(start: 0.5, end: 1)
        XCTAssertLessThan(try estimate(.mp4).upper, small.upper)
        let gif = try estimate(.gif)
        o.clipEnd = 1
        XCTAssertEqual(try estimate(.gif).upper, gif.upper / 2, accuracy: 1)
        o.gifFPS = 10
        XCTAssertLessThan(try estimate(.gif).upper, gif.upper / 2)
        o.audioBitrate = 128
        XCTAssertEqual(try estimate(.mp3).lower, 32_000, accuracy: 500)
        o.audioBitrate = 256
        XCTAssertEqual(try estimate(.mp3).lower, 64_000, accuracy: 1000)
    }

    func testImageAndPDFEstimates() async throws {
        let image = try makeImage("photo.png", type: .png)
        let photo = try await SizeSource.read([image], source: .png, ffmpeg: nil)
        var o = ConversionOptions()
        let full = try XCTUnwrap(photo.estimate(source: .png, target: .jpg, options: o))
        o.maxDimension = 150
        let small = try XCTUnwrap(photo.estimate(source: .png, target: .jpg, options: o))
        XCTAssertEqual(small.upper, full.upper / 4, accuracy: 1)
        o.imageQuality = 0.5
        let low = try XCTUnwrap(photo.estimate(source: .png, target: .jpg, options: o))
        XCTAssertLessThan(low.upper, small.upper)
        let pdf = try await SizeSource.read([makePDF(pages: 2)], source: .pdf, ffmpeg: nil)
        o.pdfDPI = 150
        let a = try XCTUnwrap(pdf.estimate(source: .pdf, target: .png, options: o))
        o.pdfDPI = 300
        let b = try XCTUnwrap(pdf.estimate(source: .pdf, target: .png, options: o))
        XCTAssertEqual(b.upper, 4 * a.upper, accuracy: 4)
        XCTAssertNil(pdf.estimate(source: .pdf, target: .docx, options: o))
    }
}

extension EngineTests {
    func testSampledSizeAndSavings() async throws {
        let input = try makeImage("sample.png", type: .png)
        let source = try await SizeSource.read([input], source: .png, ffmpeg: nil)
        let result = try await source.sampledEstimate(inputs: [input], source: .png, target: .jpg,
                                                     options: .init(), registry: registry)
        let estimate = try XCTUnwrap(result)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["sample.png"])
        let output = try await convert([input], .jpg)[0]
        XCTAssertEqual(estimate.bytes, Int64(try size(output)))
        XCTAssertEqual(estimate.change(from: Double(estimate.bytes) * 2)?.percent, -50)
        XCTAssertEqual(estimate.change(from: Double(estimate.bytes) / 2)?.percent, 100)
        XCTAssertEqual(estimate.change(from: Double(estimate.bytes))?.bytes, 0)
        XCTAssertNil(estimate.change(from: 0))
    }

    func testVideoSampleAgainstExport() async throws {
        let input = dir.appendingPathComponent("movement.mp4")
        try await ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=6", "-preset", "ultrafast", input.path])
        let source = try await SizeSource.read([input], source: .mp4, ffmpeg: registry.ffmpeg.executable)
        for target in [MediaFormat.mp4, .gif, .jpg] {
            var options = ConversionOptions()
            options.maxVideoShortSide = 240
            options.clipStart = 1
            options.clipEnd = 4
            options.gifFPS = 10
            let result = try await source.sampledEstimate(inputs: [input], source: .mp4, target: target,
                                                         options: options, registry: registry)
            let estimate = try XCTUnwrap(result)
            let output = try await convert([input], target, options)[0]
            let files = target == .jpg ? try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil) : [output]
            let actual = try files.reduce(0) { try $0 + size($1) }
            print("Size check \(target): \(estimate.bytes) estimated vs \(actual) actual")
            XCTAssertEqual(Double(estimate.bytes) / Double(actual), 1, accuracy: 0.25)
        }
    }

    // MARK: Phase 3.1 安全与稳定性

    func testAtomicPublishAndConcurrentConflicts() async throws {
        let outDir = dir.appendingPathComponent("publish-out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let existing = outDir.appendingPathComponent("photo (1).jpg")
        try Data("keep".utf8).write(to: existing)

        let published: [URL] = try await withThrowingTaskGroup(of: URL.self) { group in
            for idx in 0..<6 {
                group.addTask {
                    let stage = try OutputPublisher.makeStaging(near: outDir)
                    defer { try? FileManager.default.removeItem(at: stage) }
                    let file = stage.appendingPathComponent("photo (1).jpg")
                    try Data("item-\(idx)".utf8).write(to: file)
                    return try OutputPublisher.publish(file, to: outDir)
                }
            }
            var urls: [URL] = []
            for try await url in group { urls.append(url) }
            return urls
        }
        XCTAssertEqual(Set(published.map(\.lastPathComponent)).count, 6)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")
        XCTAssertFalse(published.contains(existing))
    }

    func testCorruptAndMissingInputsLeaveCleanOutput() async throws {
        let outDir = dir.appendingPathComponent("clean-out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let corrupt = dir.appendingPathComponent("broken.mp4")
        try Data("not-a-valid-video".utf8).write(to: corrupt)

        do {
            _ = try await registry.convert(ConversionRequest(inputs: [corrupt], target: .mp3, outputDirectory: outDir)) { _, _ in }
            XCTFail("损坏文件应该失败")
        } catch {
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outDir.path), [])
        }

        let missing = dir.appendingPathComponent("gone.png")
        do {
            _ = try await registry.convert(ConversionRequest(inputs: [missing], target: .jpg, outputDirectory: outDir)) { _, _ in }
            XCTFail("缺失文件应该失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("无法读取源文件"))
        }

        let disconnected = URL(fileURLWithPath: "/Volumes/NonExistentDrive-FormatCraft/sub")
        do {
            try OutputPublisher.prepareOutputDirectory(disconnected)
            XCTFail("不可用外置路径应失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("不可用"))
        }
    }

    func testIWorkScriptOnlyClosesOpenedDocument() {
        XCTAssertTrue(IWorkEngine.script.contains("close d saving no"))
        XCTAssertFalse(IWorkEngine.script.lowercased().contains("quit"))
    }

    // MARK: Phase 3.2 批量兼容、参数记忆与历史

    func testCompatibleBatchApplyPreservesClips() {
        var template = ConversionOptions()
        template.videoQuality = .high
        template.maxVideoShortSide = 720
        template.trimMP4 = true
        template.mp4Clip = ClipSelection(start: 3, end: 9)
        template.clipStart = 2
        template.clipEnd = 6

        var target = ConversionOptions()
        target.mp4Clip = ClipSelection(start: 10, end: 20)
        target.trimMP4 = false

        let merged = target.applyingCompatible(from: template, sourceCategory: .video, target: .mp4)
        XCTAssertEqual(merged.videoQuality, .high)
        XCTAssertEqual(merged.maxVideoShortSide, 720)
        XCTAssertFalse(merged.trimMP4)
        XCTAssertEqual(merged.mp4Clip, ClipSelection(start: 10, end: 20))
    }

    func testParameterMemoryAndHistoryStore() throws {
        var mem = ParameterMemory()
        var opts = ConversionOptions()
        opts.imageQuality = 0.72
        opts.maxDimension = 1920
        opts.clipStart = 5
        mem.record(source: .heic, target: .jpg, options: opts)
        XCTAssertEqual(mem.preferredTarget(for: .heic, available: [.jpg, .png]), .jpg)
        let restored = mem.options(for: .heic, target: .jpg)
        XCTAssertEqual(restored.imageQuality, 0.72, accuracy: 0.001)
        XCTAssertEqual(restored.maxDimension, 1920)
        XCTAssertEqual(restored.clipStart, 0)

        let histFile = dir.appendingPathComponent("history.json")
        let store = HistoryStore(fileURL: histFile, maxCount: 3)
        let items = (0..<5).map { i in
            HistoryRecord(sourceName: "f\(i).png", sourcePaths: ["/tmp/f\(i).png"],
                          sourceFormat: .png, targetFormat: .jpg,
                          inputBytes: 1000, outputBytes: 400, outputPaths: ["/tmp/f\(i).jpg"],
                          elapsedSeconds: 0.5, succeeded: true)
        }
        store.save(items)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 3)
        XCTAssertEqual(loaded[0].changePercent ?? 0, -60, accuracy: 0.1)
    }

    // MARK: Phase 3.3 指定目标体积压缩

    func testTargetSizeVideoMP4() async throws {
        let input = dir.appendingPathComponent("target-src.mp4")
        try await ff(["-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=4",
                      "-f", "lavfi", "-i", "sine=frequency=440:duration=4", "-shortest",
                      "-preset", "ultrafast", input.path])
        var o = ConversionOptions()
        o.compressionMode = .targetSize
        o.targetFileSizeMB = 0.25 // ~256 KB
        let out = try await convert([input], .mp4, o).first!
        let actual = OutputPublisher.totalBytes(out)
        XCTAssertGreaterThan(actual, 20_000)
        XCTAssertLessThanOrEqual(actual, o.targetSizeBytes!)

        // 不可能达到的极小目标必须报错，不能标为成功
        o.targetFileSizeMB = 0.01
        do {
            _ = try await convert([input], .mp4, o)
            XCTFail("极小目标体积应该失败")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("目标体积过小"))
        }
    }

    func testTargetSizeImageJPGAndWebP() async throws {
        // 生成细节丰富的噪声图以便触发真实压缩与缩放
        let input = dir.appendingPathComponent("noisy.png")
        try await ff(["-f", "lavfi", "-i", "testsrc2=size=1200x900", "-frames:v", "1", input.path])
        var o = ConversionOptions()
        o.compressionMode = .targetSize
        o.targetFileSizeMB = 0.05 // ~51 KB
        let outDir = dir.appendingPathComponent("img-target", isDirectory: true)
        let reqJPG = ConversionRequest(inputs: [input], target: .jpg, outputDirectory: outDir, options: o)
        let jpg = try await registry.convert(reqJPG) { _, _ in }.first!
        XCTAssertLessThanOrEqual(OutputPublisher.totalBytes(jpg), o.targetSizeBytes!)

        let reqWebP = ConversionRequest(inputs: [input], target: .webp, outputDirectory: outDir, options: o)
        let webp = try await registry.convert(reqWebP) { _, _ in }.first!
        XCTAssertLessThanOrEqual(OutputPublisher.totalBytes(webp), o.targetSizeBytes!)
    }

    // MARK: Phase 3.4 硬件编码检测与回退

    func testVideoEncoderModesAndVersionSummary() async throws {
        let vt = FFmpegEngine.supportsVideoToolbox(registry.ffmpeg.executable)
        XCTAssertTrue(vt, "内置 FFmpeg 7.1 应支持 h264_videotoolbox")
        let ver = FFmpegEngine.versionSummary(registry.ffmpeg.executable)
        XCTAssertTrue(ver.contains("ffmpeg version"))

        let src = try await makeVideo("enc-src.mkv")
        for mode in [VideoEncoderMode.hardware, .software] {
            var o = ConversionOptions()
            o.videoEncoderMode = mode
            let out = try await convert([src], .mp4, o).first!
            XCTAssertEqual(Array(try header(out)[4..<8]), Array("ftyp".utf8))
            XCTAssertGreaterThan(OutputPublisher.totalBytes(out), 10_000)
        }
    }
}
