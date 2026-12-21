import Foundation
import ImageIO
import PDFKit
import AppKit

/// 一次读取素材属性，参数变化时先快速估算，后台抽样结果可进一步校正。
public struct SizeSource: Sendable {
    var width = 0.0
    var height = 0.0
    var duration = 0.0
    var fps = 30.0
    var channels = 0
    var sampleRate = 0.0
    var area = 0.0
    var pageCount = 0
    public private(set) var sourceBytes = 0.0

    public static func read(_ urls: [URL], source: MediaFormat, ffmpeg: URL?) async throws -> SizeSource {
        guard let first = urls.first else { throw ConversionError.failed("无输入文件") }
        var info = SizeSource()
        if source.category == .video || source.category == .audio || source == .gif {
            if let ffmpeg {
                let probe = try await ProcessRunner.run(ffmpeg, ["-hide_banner", "-nostdin", "-i", first.path])
                info = media(probe.stderr)
            }
        }
        if source == .pdf {
            let document = try ApplePDFEngine.openPDF(first)
            for i in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: i) else { continue }
                let size = ApplePDFEngine.pageSize(page)
                info.width = max(info.width, size.width)
                info.height += size.height
                info.area += size.width * size.height
                info.pageCount += 1
            }
        } else if source.category == .image {
            for url in urls {
                try Task.checkCancellation()
                let size: CGSize
                if source == .svg, let image = NSImage(contentsOf: url) {
                    size = image.size
                } else {
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                          let w = props[kCGImagePropertyPixelWidth] as? Int,
                          let h = props[kCGImagePropertyPixelHeight] as? Int else {
                        throw ConversionError.failed("无法读取图片尺寸")
                    }
                    size = CGSize(width: w, height: h)
                }
                info.width = size.width
                info.height = size.height
                let scale = min(1, 6000 / max(1, size.width, size.height))
                info.area += size.width * size.height * scale * scale
            }
        }
        for url in urls {
            try Task.checkCancellation()
            info.sourceBytes += Double((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return info
    }

    static func media(_ metadata: String) -> SizeSource {
        var info = SizeSource()
        info.duration = FFmpegEngine.parseDuration(metadata) ?? 0
        let streams = metadata.components(separatedBy: "\n").filter { $0.contains("Stream #") }
        if let video = streams.first(where: { $0.contains("Video:") }) {
            if let size = video.firstMatch(of: #/\b(\d{2,6})x(\d{2,6})\b/#) {
                info.width = Double(size.1) ?? 0
                info.height = Double(size.2) ?? 0
            }
            if let rate = video.firstMatch(of: #/([\d.]+) fps/#), let fps = Double(rate.1), fps > 0 {
                info.fps = fps
            }
        }
        if let audio = streams.first(where: { $0.contains("Audio:") }),
           let layout = audio.firstMatch(of: #/(\d+) Hz, ([^,]+)/#) {
            info.sampleRate = Double(layout.1) ?? 0
            let name = layout.2
            if name == "mono" { info.channels = 1 }
            else if name == "stereo" { info.channels = 2 }
            else if let surround = name.firstMatch(of: #/(\d+)\.(\d+)/#) {
                info.channels = (Int(surround.1) ?? 0) + (Int(surround.2) ?? 0)
            } else { info.channels = Int(name.prefix(while: \.isNumber)) ?? 2 }
        }
        return info
    }

    public struct Estimate: Sendable {
        public let lower: Int64
        public let upper: Int64
        public let detail: String

        /// 对跨度较大的压缩率区间使用几何平均值，作为抽样前的初值。
        public var bytes: Int64 {
            lower == upper ? lower : Int64(sqrt(Double(lower) * Double(upper)).rounded())
        }

        public func change(from original: Double) -> (bytes: Int64, percent: Double)? {
            guard original > 0, original < Double(Int64.max) else { return nil }
            let delta = bytes - Int64(original)
            return (delta, Double(delta) / original * 100)
        }
    }

    public func estimate(source: MediaFormat, target: MediaFormat, options o: ConversionOptions) -> Estimate? {
        // 压缩率是经验区间，不能当作强制码率或文件大小上限。
        func range(_ low: Double, _ high: Double, _ detail: String) -> Estimate? {
            guard low.isFinite, high.isFinite, low > 0, high >= low, high < Double(Int64.max) else { return nil }
            return Estimate(lower: max(1, Int64(low)), upper: max(1, Int64(high)), detail: detail)
        }
        func pixels(_ area: Double, _ detail: String) -> Estimate? {
            let quality = pow(2, (o.imageQuality - 0.8) * 4)
            let factors: (Double, Double)
            switch target {
            case .jpg: factors = (0.09 * quality, 0.42 * quality)
            case .webp, .heic, .avif: factors = (0.055 * quality, 0.28 * quality)
            case .png, .apng, .ico, .icns: factors = (0.35, 2.8)
            case .tiff: factors = (2, 4)
            case .gif: factors = o.gifHighQuality ? (0.18, 0.85) : (0.12, 0.6)
            case .pdf: factors = (0.3, 2.7)
            default: return nil
            }
            return range(area * factors.0, area * factors.1, detail)
        }
        if target.category == .audio {
            guard duration > 0, channels > 0 else { return nil }
            if target == .mp3 || target == .m4a {
                let bytes = Double(o.audioBitrate) * 125 * duration
                return range(bytes, bytes, "\(o.audioBitrate) kbps")
            }
            let rate = o.sampleRate.map(Double.init) ?? sampleRate
            let pcm = rate * 2 * Double(channels) * duration
            if target == .wav { return range(pcm + 44, pcm + 44, "16 位 PCM") }
            if target == .flac { return range(pcm * 0.4, pcm * 0.95, "无损压缩") }
            return nil
        }
        guard width > 0, height > 0, width.isFinite, height.isFinite else { return nil }
        let short = min(width, height), long = max(width, height)
        if target == .mp4 {
            let scale = min(1, Double(o.maxVideoShortSide ?? Int.max) / short)
            let length = o.trimMP4 && source != .gif ? o.mp4Clip.upperBound(duration: duration) - o.mp4Clip.start : duration
            guard length > 0, duration > 0 else { return nil }
            let rawRate = width * height * fps
            let sourceRate = max(0, sourceBytes * 8 / duration - (channels > 0 ? 192000 : 0))
            let complexity = sourceRate > 0 ? min(0.16, max(0.035, sourceRate / rawRate)) : 0.08
            let video = rawRate * scale * scale * complexity * pow(2, (23 - Double(o.videoQuality.crf)) / 6)
            let audio = channels > 0 && source != .gif ? 192000.0 : 0
            return range((video * 0.45 + audio) * length / 8, (video * 1.9 + audio) * length / 8, "H.264 · 可变码率")
        }
        if source.category == .video {
            let length = o.imageClip.upperBound(duration: duration > 0 ? duration : nil) - o.clipStart
            guard length > 0 else { return nil }
            let scale = min(1, Double(o.gifResolution) / short, Double(o.gifResolution * 16 / 9) / long)
            let frames = max(1, (length * Double(o.gifFPS)).rounded())
            let detail = String(format: "%.0f 帧合计", frames)
            return pixels(width * height * scale * scale * frames, detail)
        }
        if source == .pdf {
            guard target == .png || target == .jpg else { return nil }
            var scale = Double(o.pdfDPI) / 72
            if o.pdfLongImage {
                scale = min(scale, 60_000 / long, sqrt(250_000_000 / (width * height)))
            }
            return pixels((o.pdfLongImage ? width * height : area) * scale * scale, "\(pageCount) 页合计")
        }
        guard source.category == .image else { return nil }
        if target == .pdf { return pixels(area, "图片合计") }
        if target == .ico { return pixels(16*16 + 24*24 + 32*32 + 48*48 + 64*64 + 128*128 + 256*256, "7 种尺寸") }
        if target == .icns { return pixels(5 * (16*16 + 32*32 + 128*128 + 256*256 + 512*512), "含 Retina") }
        let scale = source == .svg ? (o.svgLongestSide.map(Double.init) ?? long) / long :
            min(1, Double(o.maxDimension ?? Int.max) / long)
        return pixels(width * height * scale * scale, String(format: "%.0f × %.0f", width * scale, height * scale))
    }
}
