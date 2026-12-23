import Foundation

public enum CompressionMode: String, CaseIterable, Sendable, Identifiable, Codable {
    case quality, targetSize
    public var id: String { rawValue }
    public var displayName: String { self == .quality ? "按画质转换" : "按目标体积压缩" }
}

public enum VideoEncoderMode: String, CaseIterable, Sendable, Identifiable, Codable {
    case auto, hardware, software
    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "自动选择"
        case .hardware: return "硬件加速（VideoToolbox）"
        case .software: return "软件编码（x264）"
        }
    }
}

public enum VideoQuality: String, CaseIterable, Sendable, Identifiable {
    case high, balanced, small
    public var id: String { rawValue }
    public var crf: Int { switch self { case .high: return 20; case .balanced: return 23; case .small: return 28 } }
    public var displayName: String {
        switch self { case .high: return "高画质"; case .balanced: return "均衡"; case .small: return "小体积" }
    }
}

public struct ConversionOptions: Sendable, Equatable {
    // 图片
    public var imageQuality: Double = 0.88
    public var svgLongestSide: Int? = nil
    public var maxDimension: Int? = nil
    public var preserveMetadata = true
    // 智能目标体积压缩（支持 MP4、JPG、WebP、HEIC、AVIF）
    public var compressionMode: CompressionMode = .quality
    public var targetFileSizeMB: Double = 10
    public var targetSizeBytes: Int64? {
        guard compressionMode == .targetSize, targetFileSizeMB.isFinite, targetFileSizeMB > 0 else { return nil }
        return max(4096, Int64((targetFileSizeMB * 1024 * 1024).rounded()))
    }
    // 视频
    public var videoQuality: VideoQuality = .balanced
    public var videoEncoderMode: VideoEncoderMode = .auto
    /// 短边上限，nil 表示保持原始分辨率
    public var maxVideoShortSide: Int? = nil
    // MP4 默认导出全片，独立保留动图和视频的选择。
    public var trimMP4 = false
    public var mp4Clip = ClipSelection()
    public var imageClip: ClipSelection {
        get { ClipSelection(start: clipStart, end: clipEnd) }
        set { clipStart = newValue.start; clipEnd = newValue.end }
    }
    // GIF
    public var clipStart: Double = 0
    /// nil 表示自动取前 5 秒
    public var clipEnd: Double? = nil
    public var gifResolution = 720
    public var gifFPS = 15
    public var gifHighQuality = true
    // 音频
    public var audioBitrate = 192
    public var sampleRate: Int? = nil
    // PDF
    public var ocrForceAllPages = false
    public var pdfDPI = 200
    public var pdfLongImage = false
    public var pdfFitA4 = false

    public init() {}

    public static let maxGIFLength: Double = 60
}

public struct ConversionRequest: Sendable {
    public var inputs: [URL]
    public var target: MediaFormat
    public var outputDirectory: URL
    public var options: ConversionOptions
    /// 输出文件的基础名（不含扩展名），默认取第一个输入文件名
    public var outputBaseName: String?
    /// 成功时附带给用户的说明
    public var notes = ConversionNotes()

    public init(inputs: [URL], target: MediaFormat, outputDirectory: URL,
                options: ConversionOptions = .init(), outputBaseName: String? = nil) {
        self.inputs = inputs
        self.target = target
        self.outputDirectory = outputDirectory
        self.options = options
        self.outputBaseName = outputBaseName
    }

    public var baseName: String {
        outputBaseName ?? inputs.first?.deletingPathExtension().lastPathComponent ?? "output"
    }
}

public enum ConversionError: LocalizedError, Equatable {
    case unsupported(String)
    case engineUnavailable(String)
    case failed(String)
    case automationDenied(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let s): return "不支持的转换：\(s)"
        case .engineUnavailable(let s): return s
        case .failed(let s): return s
        case .automationDenied(let app):
            return "没有控制 \(app) 的权限。请到「系统设置 → 隐私与安全性 → 自动化」中允许格转控制 \(app)，然后重试。"
        }
    }
}

public typealias ProgressHandler = @Sendable (_ fraction: Double, _ stage: String) -> Void

public protocol ConversionEngine: Sendable {
    var id: String { get }
    var displayName: String { get }
    var isAvailable: Bool { get }
    func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool
    func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL]
}

public enum OutputLocator {
    /// 返回不会覆盖已有文件的输出路径，例如 `name.jpg`、`name (1).jpg`
    public static func uniqueURL(in dir: URL, baseName: String, ext: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(baseName).appendingPathExtension(ext)
        var i = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName) (\(i))").appendingPathExtension(ext)
            i += 1
        }
        return candidate
    }

    public static func uniqueDirectory(in dir: URL, name: String) -> URL {
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent(name, isDirectory: true)
        var i = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(name) (\(i))", isDirectory: true)
            i += 1
        }
        return candidate
    }

    public static func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FormatCraft-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

public struct ClipSelection: Sendable, Equatable {
    public var start: Double
    public var end: Double?

    public init(start: Double = 0, end: Double? = nil) {
        self.start = start
        self.end = end
    }

    public func upperBound(duration: Double?) -> Double {
        let value = end ?? (start + 5)
        return min(value, duration ?? value)
    }

    public enum Edit { case start, end, move }

    /// 使用拖动开始时的区间计算，避免重复叠加位移。首次拖动即固定另一端。
    public func editing(_ edit: Edit, value: Double, duration: Double?, limit: Double) -> ClipSelection {
        guard value.isFinite else { return self }
        let total = duration ?? .greatestFiniteMagnitude
        let minimum = min(0.05, total)
        let upper = upperBound(duration: duration)
        switch edit {
        case .start:
            return ClipSelection(start: max(0, upper - limit, min(value, upper - minimum)), end: upper)
        case .end:
            return ClipSelection(start: start, end: min(total, start + limit, max(start + minimum, value)))
        case .move:
            let length = upper - start
            let next = max(0, min(value, total - length))
            return ClipSelection(start: next, end: min(total, next + length))
        }
    }
}
