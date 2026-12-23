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

        if let targetBytes = o.targetSizeBytes, [.jpg, .webp, .heic, .avif].contains(target) {
            try await encodeToTargetSize(
                image: image, input: input, output: out, target: target,
                targetBytes: targetBytes, preserveMetadata: o.preserveMetadata,
                notes: request.notes, progress: progress)
        } else {
            try await encodeSingle(image: image, input: input, output: out, target: target,
                                   quality: o.imageQuality, preserveMetadata: o.preserveMetadata)
        }
        progress(1, "完成")
        return [out]
    }

    private func encodeSingle(image: CGImage, input: URL, output: URL, target: MediaFormat,
                              quality: Double, preserveMetadata: Bool) async throws {
        if target == .webp {
            guard let ff = ffmpeg else { throw ConversionError.engineUnavailable("WebP 编码需要内置 FFmpeg") }
            let tmp = try OutputLocator.makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: tmp) }
            let png = tmp.appendingPathComponent("frame.png")
            try ImageLoader.write(image, to: png, type: .png)
            let r = try await ProcessRunner.run(ff, ["-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                                                     "-i", png.path, "-c:v", "libwebp",
                                                     "-quality", String(Int((quality * 100).rounded())),
                                                     "-frames:v", "1", output.path])
            guard r.status == 0 else { throw ConversionError.fromToolOutput(r.stderr, tool: "FFmpeg") }
        } else {
            guard let type = Self.utType(target) else { throw ConversionError.unsupported("图片 → \(target.displayName)") }
            let lossy = [.jpg, .heic, .avif].contains(target)
            try ImageLoader.write(image, to: output, type: type,
                                  quality: lossy ? quality : nil,
                                  metadata: preserveMetadata ? Self.metadata(of: input) : [:])
        }
    }

    /// 优先保持原分辨率并二分查找画质；若最低可接受画质仍超限，则逐步缩放分辨率并记录说明。
    private func encodeToTargetSize(image: CGImage, input: URL, output: URL, target: MediaFormat,
                                    targetBytes: Int64, preserveMetadata: Bool,
                                    notes: ConversionNotes, progress: @escaping ProgressHandler) async throws {
        let work = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: work) }
        let scales: [Double] = [1.0, 0.85, 0.70, 0.55, 0.40, 0.30]
        let origW = image.width, origH = image.height

        for (step, scale) in scales.enumerated() {
            try Task.checkCancellation()
            progress(0.2 + Double(step) * 0.12, step == 0 ? "二分查找画质" : "调整分辨率并压缩")
            let current: CGImage
            if scale >= 0.999 {
                current = image
            } else {
                let w = max(64, Int((Double(origW) * scale).rounded()))
                let h = max(64, Int((Double(origH) * scale).rounded()))
                current = try resize(image, width: w, height: h, opaque: target == .jpg)
            }

            // 先测试最低可接受画质（0.28），如果都超标直接进入下一档缩放
            let probeMin = work.appendingPathComponent("min_\(step).\(target.outputExtension)")
            try await encodeSingle(image: current, input: input, output: probeMin, target: target,
                                   quality: 0.28, preserveMetadata: preserveMetadata)
            if OutputPublisher.totalBytes(probeMin) > targetBytes {
                try? FileManager.default.removeItem(at: probeMin)
                continue
            }

            // 二分查找能满足 targetBytes 的最高画质
            var lo = 0.28, hi = 0.96
            var bestFile = probeMin
            for iter in 0..<6 {
                try Task.checkCancellation()
                let mid = (lo + hi) / 2
                let candidate = work.appendingPathComponent("try_\(step)_\(iter).\(target.outputExtension)")
                try await encodeSingle(image: current, input: input, output: candidate, target: target,
                                       quality: mid, preserveMetadata: preserveMetadata)
                if OutputPublisher.totalBytes(candidate) <= targetBytes {
                    if bestFile != probeMin { try? FileManager.default.removeItem(at: bestFile) }
                    bestFile = candidate
                    lo = mid
                } else {
                    try? FileManager.default.removeItem(at: candidate)
                    hi = mid
                }
            }
            try FileManager.default.moveItem(at: bestFile, to: output)
            if scale < 0.999 {
                notes.add("为达到目标体积，图片分辨率已从 \(origW)×\(origH) 调整为 \(current.width)×\(current.height)。")
            }
            return
        }
        let targetStr = ByteCountFormatter.string(fromByteCount: targetBytes, countStyle: .file)
        throw ConversionError.failed("无法将该图片压缩至 \(targetStr) 以内，请适当提高目标大小。")
    }

    private func resize(_ image: CGImage, width: Int, height: Int, opaque: Bool) throws -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let info: UInt32 = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: info) else {
            throw ConversionError.failed("无法缩放图片")
        }
        if opaque { ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = ctx.makeImage() else { throw ConversionError.failed("图片缩放失败") }
        return scaled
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
