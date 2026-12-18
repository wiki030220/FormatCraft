import Foundation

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
    // 视频
    public var videoQuality: VideoQuality = .balanced
    /// 短边上限，nil 表示保持原始分辨率
    public var maxVideoShortSide: Int? = nil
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
