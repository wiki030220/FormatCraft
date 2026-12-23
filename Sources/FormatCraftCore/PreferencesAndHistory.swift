import Foundation

// MARK: - 转换结果统计

public struct ConversionResult: Sendable, Equatable {
    public var outputs: [URL]
    public var inputBytes: Int64
    public var outputBytes: Int64
    public var elapsedSeconds: Double
    public var notes: [String]

    public init(outputs: [URL], inputBytes: Int64, outputBytes: Int64, elapsedSeconds: Double, notes: [String] = []) {
        self.outputs = outputs
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.elapsedSeconds = elapsedSeconds
        self.notes = notes
    }

    public var deltaBytes: Int64 { outputBytes - inputBytes }

    public var changePercent: Double? {
        guard inputBytes > 0 else { return nil }
        return Double(outputBytes - inputBytes) / Double(inputBytes) * 100
    }
}

// MARK: - 批量应用兼容参数

public extension ConversionOptions {
    /// 只把与 `(sourceCategory, target)` 兼容的通用参数复制到当前选项，
    /// 绝不复制单文件剪辑起止时间或特定页面的 OCR 开关。
    func applyingCompatible(from template: ConversionOptions, sourceCategory: FormatCategory, target: MediaFormat) -> ConversionOptions {
        var next = self
        if target == .mp4 {
            next.videoQuality = template.videoQuality
            next.videoEncoderMode = template.videoEncoderMode
            next.maxVideoShortSide = template.maxVideoShortSide
            next.compressionMode = template.compressionMode
            next.targetFileSizeMB = template.targetFileSizeMB
        } else if sourceCategory == .video && target.category == .image {
            next.gifResolution = template.gifResolution
            next.gifFPS = template.gifFPS
            next.gifHighQuality = template.gifHighQuality
            if target == .jpg || target == .webp { next.imageQuality = template.imageQuality }
        } else if [.mp3, .m4a, .wav, .flac].contains(target) {
            next.audioBitrate = template.audioBitrate
            next.sampleRate = template.sampleRate
        } else if sourceCategory == .document && (target == .png || target == .jpg) {
            next.pdfDPI = template.pdfDPI
            next.pdfLongImage = template.pdfLongImage
            if target == .jpg { next.imageQuality = template.imageQuality }
        } else if sourceCategory == .image && target == .pdf {
            next.pdfFitA4 = template.pdfFitA4
        } else if sourceCategory == .image && target.category == .image {
            next.imageQuality = template.imageQuality
            next.maxDimension = template.maxDimension
            next.preserveMetadata = template.preserveMetadata
            next.svgLongestSide = template.svgLongestSide
            if [.jpg, .webp, .heic, .avif].contains(target) {
                next.compressionMode = template.compressionMode
                next.targetFileSizeMB = template.targetFileSizeMB
            }
        }
        return next
    }
}

// MARK: - 参数记忆

public struct RememberedPreset: Codable, Sendable, Equatable {
    public var imageQuality: Double = 0.88
    public var maxDimension: Int? = nil
    public var preserveMetadata: Bool = true
    public var svgLongestSide: Int? = nil
    public var videoQualityRaw: String = VideoQuality.balanced.rawValue
    public var maxVideoShortSide: Int? = nil
    public var gifResolution: Int = 720
    public var gifFPS: Int = 15
    public var gifHighQuality: Bool = true
    public var audioBitrate: Int = 192
    public var sampleRate: Int? = nil
    public var pdfDPI: Int = 200
    public var pdfLongImage: Bool = false
    public var pdfFitA4: Bool = false

    public init() {}

    public init(from options: ConversionOptions) {
        imageQuality = options.imageQuality
        maxDimension = options.maxDimension
        preserveMetadata = options.preserveMetadata
        svgLongestSide = options.svgLongestSide
        videoQualityRaw = options.videoQuality.rawValue
        maxVideoShortSide = options.maxVideoShortSide
        gifResolution = options.gifResolution
        gifFPS = options.gifFPS
        gifHighQuality = options.gifHighQuality
        audioBitrate = options.audioBitrate
        sampleRate = options.sampleRate
        pdfDPI = options.pdfDPI
        pdfLongImage = options.pdfLongImage
        pdfFitA4 = options.pdfFitA4
    }

    public func toOptions() -> ConversionOptions {
        var o = ConversionOptions()
        o.imageQuality = imageQuality
        o.maxDimension = maxDimension
        o.preserveMetadata = preserveMetadata
        o.svgLongestSide = svgLongestSide
        o.videoQuality = VideoQuality(rawValue: videoQualityRaw) ?? .balanced
        o.maxVideoShortSide = maxVideoShortSide
        o.gifResolution = gifResolution
        o.gifFPS = gifFPS
        o.gifHighQuality = gifHighQuality
        o.audioBitrate = audioBitrate
        o.sampleRate = sampleRate
        o.pdfDPI = pdfDPI
        o.pdfLongImage = pdfLongImage
        o.pdfFitA4 = pdfFitA4
        return o
    }
}

public struct ParameterMemory: Codable, Sendable, Equatable {
    public var preferredTargets: [String: String] = [:]
    public var presets: [String: RememberedPreset] = [:]

    public init() {}

    private static func key(category: FormatCategory, target: MediaFormat) -> String {
        "\(category.rawValue)->\(target.rawValue)"
    }

    public mutating func record(source: MediaFormat, target: MediaFormat, options: ConversionOptions) {
        preferredTargets[source.rawValue] = target.rawValue
        presets[Self.key(category: source.category, target: target)] = RememberedPreset(from: options)
    }

    public func preferredTarget(for source: MediaFormat, available: [MediaFormat]) -> MediaFormat? {
        guard let raw = preferredTargets[source.rawValue],
              let fmt = MediaFormat(rawValue: raw),
              available.contains(fmt) else { return nil }
        return fmt
    }

    public func options(for source: MediaFormat, target: MediaFormat) -> ConversionOptions {
        let base = ConversionOptions()
        guard let preset = presets[Self.key(category: source.category, target: target)] else { return base }
        return base.applyingCompatible(from: preset.toOptions(), sourceCategory: source.category, target: target)
    }
}

// MARK: - 本地转换历史

public struct HistoryRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let date: Date
    public let sourceName: String
    public let sourcePaths: [String]
    public let sourceFormat: MediaFormat
    public let targetFormat: MediaFormat
    public let inputBytes: Int64
    public let outputBytes: Int64
    public let outputPaths: [String]
    public let elapsedSeconds: Double
    public let succeeded: Bool
    public let errorMessage: String?
    public let notes: [String]

    public init(id: UUID = UUID(), date: Date = Date(), sourceName: String, sourcePaths: [String],
                sourceFormat: MediaFormat, targetFormat: MediaFormat, inputBytes: Int64,
                outputBytes: Int64, outputPaths: [String], elapsedSeconds: Double,
                succeeded: Bool, errorMessage: String? = nil, notes: [String] = []) {
        self.id = id
        self.date = date
        self.sourceName = sourceName
        self.sourcePaths = sourcePaths
        self.sourceFormat = sourceFormat
        self.targetFormat = targetFormat
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.outputPaths = outputPaths
        self.elapsedSeconds = elapsedSeconds
        self.succeeded = succeeded
        self.errorMessage = errorMessage
        self.notes = notes
    }

    public var changePercent: Double? {
        guard succeeded, inputBytes > 0, outputBytes > 0 else { return nil }
        return Double(outputBytes - inputBytes) / Double(inputBytes) * 100
    }

    public var deltaBytes: Int64 { outputBytes - inputBytes }
}

public struct HistoryStore: Sendable {
    public let fileURL: URL
    public let maxCount: Int

    public init(fileURL: URL = HistoryStore.defaultURL(), maxCount: Int = 100) {
        self.fileURL = fileURL
        self.maxCount = maxCount
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FormatCraft", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    public func load() -> [HistoryRecord] {
        guard let data = try? Data(contentsOf: fileURL),
              let items = try? JSONDecoder().decode([HistoryRecord].self, from: data) else { return [] }
        return items
    }

    public func save(_ items: [HistoryRecord]) {
        let trimmed = Array(items.prefix(maxCount))
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(trimmed) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
