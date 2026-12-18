import AppKit
import ImageIO
import UniformTypeIdentifiers

public struct VectorIconEngine: ConversionEngine {
    public let id = "vector-icon"
    public let displayName = "macOS 矢量图与图标"
    public let isAvailable = true
    public init() {}

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        (inputs == [.svg] && [.png, .jpg].contains(target)) ||
        (inputs == [.png] && [.ico, .icns].contains(target))
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard request.inputs.count == 1, let source = MediaFormat.detect(request.inputs[0]),
              canConvert(from: [source], to: request.target) else { throw ConversionError.unsupported("矢量图或图标") }
        let input = request.inputs[0]
        let temp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let ext = request.target.outputExtension
        let file = temp.appendingPathComponent("result." + ext)
        progress(0.05, "读取图片")
        if source == .svg {
            let jpeg = request.target == .jpg
            let image = try rasterize(input, longest: request.options.svgLongestSide, opaque: jpeg)
            try Task.checkCancellation()
            progress(0.7, "编码图片")
            try ImageLoader.write(image, to: file, type: jpeg ? .jpeg : .png,
                                  quality: jpeg ? request.options.imageQuality : nil)
        } else {
            let image = try ImageLoader.loadOriented(input, maxDimension: request.target == .ico ? 256 : 1024)
            if request.target == .ico {
                try writeICO(image, to: file, progress: progress)
            } else {
                try await writeICNS(image, to: file, progress: progress)
            }
        }
        try Task.checkCancellation()
        let output = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: ext)
        try FileManager.default.moveItem(at: file, to: output)
        progress(1, "完成")
        return [output]
    }

    private func canvas(_ width: Int, _ height: Int) throws -> CGContext {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ConversionError.failed("无法创建画布，请减小输出尺寸。")
        }
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        return ctx
    }

    private func rasterize(_ url: URL, longest: Int?, opaque: Bool) throws -> CGImage {
        guard let image = NSImage(data: try Data(contentsOf: url)),
              image.size.width > 0, image.size.height > 0 else {
            throw ConversionError.failed("无法读取 SVG，请检查图形内容和尺寸。")
        }
        let native = max(image.size.width, image.size.height)
        let side = longest.map { CGFloat($0) } ?? native
        guard native.isFinite, side >= 1, side <= 8192 else {
            throw ConversionError.failed("SVG 输出最长边需在 1–8192 像素之间，请指定尺寸。")
        }
        let width = max(1, Int((image.size.width / native * side).rounded()))
        let height = max(1, Int((image.size.height / native * side).rounded()))
        let context = try canvas(width, height)
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if opaque {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        guard let result = context.makeImage() else { throw ConversionError.failed("SVG 渲染失败") }
        return result
    }

    private func square(_ image: CGImage, side: Int) throws -> CGImage {
        let context = try canvas(side, side)
        let scale = CGFloat(side) / CGFloat(max(image.width, image.height))
        let w = max(1, (CGFloat(image.width) * scale).rounded())
        let h = max(1, (CGFloat(image.height) * scale).rounded())
        context.draw(image, in: CGRect(x: floor((CGFloat(side)-w)/2), y: floor((CGFloat(side)-h)/2), width: w, height: h))
        guard let result = context.makeImage() else { throw ConversionError.failed("图标渲染失败") }
        return result
    }

    private func writeICNS(_ image: CGImage, to file: URL, progress: ProgressHandler) async throws {
        let folder = file.deletingPathExtension().appendingPathExtension("iconset")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (index, size) in [16, 32, 128, 256, 512].enumerated() {
            progress(0.1 + Double(index) * 0.15, "生成 \(size) pt 图标")
            for scale in 1...2 {
                try Task.checkCancellation()
                let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x.png" : ".png")
                try ImageLoader.write(square(image, side: size * scale), to: folder.appendingPathComponent(name), type: .png)
            }
        }
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                                                 ["-c", "icns", folder.path, "-o", file.path])
        guard result.status == 0 else { throw ConversionError.failed("ICNS 生成失败：\(result.stderr.suffix(300))") }
    }

    private func writeICO(_ image: CGImage, to file: URL, progress: ProgressHandler) throws {
        let sizes = [16, 24, 32, 48, 64, 128, 256]
        // ICONDIR 后跟每项 16 字节的小端目录，再依次写入透明 PNG 数据。
        var header = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
        var payload = Data()
        for (index, side) in sizes.enumerated() {
            try Task.checkCancellation()
            progress(0.1 + Double(index) / 9, "生成 \(side) px 图标")
            let png = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
                throw ConversionError.failed("无法创建图标编码器")
            }
            CGImageDestinationAddImage(dest, try square(image, side: side), nil)
            guard CGImageDestinationFinalize(dest) else { throw ConversionError.failed("图标编码失败") }
            let dimension = UInt8(side == 256 ? 0 : side)
            header.append(contentsOf: [dimension, dimension, 0, 0, 1, 0, 32, 0])
            for value in [png.length, 6 + sizes.count * 16 + payload.count] {
                withUnsafeBytes(of: UInt32(value).littleEndian) { header.append(contentsOf: $0) }
            }
            payload.append(png as Data)
        }
        try (header + payload).write(to: file)
    }
}
