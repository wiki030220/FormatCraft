import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// 加载图片：自动应用 EXIF 方向，可按最大边缩放（不放大）
public enum ImageLoader {
    public static func loadOriented(_ url: URL, maxDimension: Int? = nil) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else {
            throw ConversionError.failed("无法读取图片：\(url.lastPathComponent)")
        }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let native = max(w, h)
        var limit = native > 0 ? native : 16384
        if let m = maxDimension, m > 0 { limit = min(limit, m) }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit
        ]
        if let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return img }
        if let img = CGImageSourceCreateImageAtIndex(src, 0, nil) { return img }
        throw ConversionError.failed("无法解码图片：\(url.lastPathComponent)")
    }

    /// 绘制到 sRGB 位图；opaque 时用白底填充透明区域（JPG 需要）
    public static func normalized(_ image: CGImage, opaque: Bool) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info: UInt32 = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: info) else {
            throw ConversionError.failed("无法创建图像缓冲区（图片可能过大）")
        }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        if opaque { ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(rect) }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: rect)
        guard let out = ctx.makeImage() else { throw ConversionError.failed("图像处理失败") }
        return out
    }

    public static func write(_ image: CGImage, to url: URL, type: UTType,
                             quality: Double? = nil, metadata: [CFString: Any] = [:]) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ConversionError.failed("系统不支持写入 \(type.preferredFilenameExtension ?? type.identifier)")
        }
        var props = metadata
        if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ConversionError.failed("写入图片失败：\(url.lastPathComponent)") }
    }
}

/// 基于 ImageIO / CoreGraphics 的图片互转。WebP 编码借助内置 FFmpeg（libwebp）。
public struct AppleImageEngine: ConversionEngine {
    public let id = "imageio"
    public let displayName = "macOS ImageIO（内置）"
    public let isAvailable = true
    let ffmpeg: URL?

    public init(ffmpeg: URL? = FFmpegEngine.locate()) { self.ffmpeg = ffmpeg }

    public static let sources: Set<MediaFormat> = [.jpg, .png, .heic, .webp, .avif, .tiff, .bmp, .raw, .psd, .gif]
    public static let targets: [MediaFormat] = [.jpg, .png, .heic, .webp, .avif, .tiff]

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard inputs.count == 1, let src = inputs.first, Self.sources.contains(src) else { return false }
        if target == .webp && ffmpeg == nil { return false }
        return Self.targets.contains(target) && target != src
    }

    static func utType(_ f: MediaFormat) -> UTType? {
        switch f {
        case .jpg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .avif: return UTType("public.avif")
        case .tiff: return .tiff
        default: return nil
        }
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard let input = request.inputs.first else { throw ConversionError.failed("没有输入文件") }
        let o = request.options
        let target = request.target
        progress(0.1, "解码图片")
        let raw = try ImageLoader.loadOriented(input, maxDimension: o.maxDimension)
        let opaque = (target == .jpg)
        let image = try ImageLoader.normalized(raw, opaque: opaque)
        try Task.checkCancellation()
        progress(0.6, "编码 \(target.displayName)")
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: target.outputExtension)

        if target == .webp {
            guard let ff = ffmpeg else { throw ConversionError.engineUnavailable("WebP 编码需要内置 FFmpeg") }
            let tmp = try OutputLocator.makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: tmp) }
            let png = tmp.appendingPathComponent("frame.png")
            try ImageLoader.write(image, to: png, type: .png)
            let r = try await ProcessRunner.run(ff, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                                                     "-i", png.path, "-c:v", "libwebp",
                                                     "-quality", String(Int(o.imageQuality * 100)),
                                                     "-frames:v", "1", out.path])
            guard r.status == 0 else { throw ConversionError.failed("WebP 编码失败：\(r.stderr.suffix(500))") }
        } else {
            guard let type = Self.utType(target) else { throw ConversionError.unsupported("图片 → \(target.displayName)") }
            let lossy = [.jpg, .heic, .avif].contains(target)
            try ImageLoader.write(image, to: out, type: type,
                                  quality: lossy ? o.imageQuality : nil,
                                  metadata: o.preserveMetadata ? Self.metadata(of: input) : [:])
        }
        progress(1, "完成")
        return [out]
    }

    /// 保留 EXIF / GPS / IPTC 等信息，但方向重置为正向（像素已旋转）
    static func metadata(of url: URL) -> [CFString: Any] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return [:] }
        var out: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let v = props[key] { out[key] = v }
        }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        return out
    }
}
