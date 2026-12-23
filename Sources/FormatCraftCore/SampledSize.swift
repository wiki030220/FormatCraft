import Foundation

extension SizeSource {
    /// 只使用本地媒体引擎，所有样本写入独立临时目录，不触碰用户的保存位置。
    public func sampledEstimate(inputs: [URL], source: MediaFormat, target: MediaFormat,
                                options: ConversionOptions, registry: EngineRegistry) async throws -> Estimate? {
        if let targetBytes = options.targetSizeBytes,
           (target == .mp4 || [.jpg, .webp, .heic, .avif].contains(target)) {
            return Estimate(lower: targetBytes, upper: targetBytes, detail: "目标体积上限")
        }
        guard let input = inputs.first, let base = estimate(source: source, target: target, options: options),
              base.lower != base.upper else { return nil }
        let cacheKey = SampleEstimateCache.key(inputs: inputs, target: target, options: options)
        if let cached = SampleEstimateCache.shared.get(cacheKey) { return cached }
        try Task.checkCancellation()
        let folder = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bytes: Double
        let method: String
        if source.category == .video && (target == .mp4 || target.category == .image) {
            guard duration > 0 else { return nil }
            bytes = try await videoSample(input, target, options, folder, registry)
            method = "片段抽样"
        } else if source == .pdf && [.png, .jpg].contains(target) {
            let pdf = try ApplePDFEngine.openPDF(input)
            let count = min(3, pdf.pageCount)
            var sampleBytes = 0.0, sampleArea = 0.0
            var scale = Double(options.pdfDPI) / 72
            if options.pdfLongImage {
                scale = min(scale, 60_000 / max(width, height), sqrt(250_000_000 / (width * height)))
            }
            for i in 0..<count {
                try Task.checkCancellation()
                guard let page = pdf.page(at: (2*i+1) * pdf.pageCount / (2*count)) else { return nil }
                let size = ApplePDFEngine.pageSize(page)
                guard size.width * size.height * scale * scale <= 12_000_000 else { return nil }
                let url = folder.appendingPathComponent("\(i).\(target.outputExtension)")
                try autoreleasepool {
                    let image = try ApplePDFEngine.render(page, scale: scale)
                    try registry.pdf.writeImage(image, url, target, options)
                }
                sampleBytes += try Self.byteCount(url)
                sampleArea += size.width * size.height
            }
            bytes = sampleBytes * area / sampleArea
            method = "页面抽样"
        } else if source.category == .image && target != .mp4 {
            guard inputs.count <= 4, area <= 20_000_000 else { return nil }
            if source == .svg && (options.svgLongestSide.map(Double.init) ?? max(width, height)) > 4096 { return nil }
            if source != .svg && width * height > 20_000_000 && options.maxDimension == nil { return nil }
            let request = ConversionRequest(inputs: inputs, target: target, outputDirectory: folder,
                                            options: options, outputBaseName: "preview")
            let files = try await registry.convert(request) { _, _ in }
            guard let first = files.first else { return nil }
            bytes = try Self.byteCount(first)
            method = "本地试编码"
        } else { return nil }
        try Task.checkCancellation()
        guard bytes.isFinite, bytes >= 1, bytes < Double(Int64.max) else { return nil }
        let value = Int64(bytes.rounded())
        let result = Estimate(lower: value, upper: value, detail: method + " · " + base.detail)
        SampleEstimateCache.shared.set(cacheKey, value: result)
        return result
    }

    private func videoSample(_ input: URL, _ target: MediaFormat, _ options: ConversionOptions,
                             _ folder: URL, _ registry: EngineRegistry) async throws -> Double {
        let mp4 = target == .mp4
        let selected = mp4 ? (options.trimMP4 ? options.mp4Clip : ClipSelection(start: 0, end: duration)) : options.imageClip
        let length = selected.upperBound(duration: duration) - selected.start
        guard length > 0 else { throw ConversionError.failed("片段为空") }
        // 按时长与分辨率分段，4K 以上视频收紧单段时长，避免长时间阻塞。
        let is4K = width * height > 3_000_000
        let count = is4K ? (length > 15 ? 2 : 1) : (length > 12 ? 3 : (length > 5 ? 2 : 1))
        let rate = mp4 ? fps : Double(options.gifFPS)
        let budget = mp4 ? min(is4K ? 1.0 : 2.0, 60 / max(1, fps)) : min(1.0, 12 / max(1, rate))
        let seconds = min(length / Double(count), budget)
        var total = 0.0
        for i in 0..<count {
            try Task.checkCancellation()
            let offset = (Double(i) + 0.5) * length / Double(count) - seconds / 2
            let start = selected.start + max(0, offset)
            let range = ClipSelection(start: start, end: start + seconds)
            var sample = options
            if mp4 {
                sample.trimMP4 = true
                sample.mp4Clip = range
            } else {
                sample.imageClip = range
            }
            let request = ConversionRequest(inputs: [input], target: target, outputDirectory: folder,
                                            options: sample, outputBaseName: "part-\(i)")
            let urls = try await registry.ffmpeg.convert(request) { _, _ in }
            guard let output = urls.first else { throw ConversionError.failed("无样本") }
            total += try Self.byteCount(output)
        }
        if mp4 { return total * length / (seconds * Double(count)) }
        let frames = max(1, (length * rate).rounded())
        return total * frames / (max(1, (seconds * rate).rounded()) * Double(count))
    }

    private static func byteCount(_ url: URL) throws -> Double {
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values.isDirectory == true {
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])
            return try files.reduce(0.0) { try $0 + Double($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        }
        return Double(values.fileSize ?? 0)
    }
}

/// 线程安全的抽样结果缓存，避免来回切换任务或参数时重复试编码。
final class SampleEstimateCache: @unchecked Sendable {
    static let shared = SampleEstimateCache()
    private let lock = NSLock()
    private var storage: [String: SizeSource.Estimate] = [:]

    static func key(inputs: [URL], target: MediaFormat, options: ConversionOptions) -> String {
        let files = inputs.map { url -> String in
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return "\(url.path)#\(v?.fileSize ?? 0)#\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }.joined(separator: "|")
        return "\(files)=>\(target.rawValue):\(options)"
    }

    func get(_ k: String) -> SizeSource.Estimate? {
        lock.lock(); defer { lock.unlock() }
        return storage[k]
    }

    func set(_ k: String, value: SizeSource.Estimate) {
        lock.lock(); defer { lock.unlock() }
        if storage.count >= 64 { storage.removeAll(keepingCapacity: true) }
        storage[k] = value
    }
}
