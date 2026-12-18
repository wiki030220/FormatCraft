import Foundation

public enum OfficeEnginePreference: String, CaseIterable, Sendable, Identifiable {
    case iWork, libreOffice
    public var id: String { rawValue }
    public var displayName: String { self == .iWork ? "Apple iWork 优先" : "LibreOffice 优先" }
}

/// 根据输入/输出格式挑选引擎，并给出推荐目标格式
public struct EngineRegistry: Sendable {
    public let ffmpeg: FFmpegEngine
    public let image: AppleImageEngine
    public let vectorIcon = VectorIconEngine()
    public let ebook = EbookEngine()
    public let calibre: CalibreEngine
    public let ocr = OCREngine()
    public let markdown = MarkdownEngine()
    public let subtitle = SubtitleEngine()
    public let pdf: ApplePDFEngine
    public let iwork: IWorkEngine
    public let libreOffice: LibreOfficeEngine
    public var officePreference: OfficeEnginePreference

    public init(officePreference: OfficeEnginePreference = .iWork, calibre: CalibreEngine = .init()) {
        self.calibre = calibre
        let ff = FFmpegEngine()
        self.ffmpeg = ff
        self.image = AppleImageEngine(ffmpeg: ff.executable)
        self.pdf = ApplePDFEngine()
        self.iwork = IWorkEngine()
        self.libreOffice = LibreOfficeEngine()
        self.officePreference = officePreference
    }

    public var allEngines: [any ConversionEngine] { [ffmpeg, image, vectorIcon, pdf, ebook, calibre, ocr, markdown, subtitle, iwork, libreOffice] }

    /// 按优先级排列的候选引擎
    func ordered(for inputs: [MediaFormat], target: MediaFormat) -> [any ConversionEngine] {
        if inputs == [.epub] || target == .epub { return [calibre, ebook] }
        if target == .txt || target == .searchablePDF { return [ocr] }
        if target == .md || inputs == [.md] { return [markdown] }
        if inputs.first?.category == .subtitle { return [subtitle] }
        if inputs.count == 1, inputs[0].isOffice {
            return officePreference == .iWork ? [iwork, libreOffice] : [libreOffice, iwork]
        }
        if inputs == [.pdf], target == .docx { return [libreOffice, pdf] }
        return [ffmpeg, image, vectorIcon, pdf]
    }

    public func engine(for inputs: [MediaFormat], target: MediaFormat) -> (any ConversionEngine)? {
        ordered(for: inputs, target: target).first { $0.isAvailable && $0.canConvert(from: inputs, to: target) }
    }

    /// 单个文件可选的目标格式（第一个为默认推荐）
    public func targets(for source: MediaFormat) -> [MediaFormat] {
        let preferred: [MediaFormat]
        switch source.category {
        case .video: preferred = [.mp4, .gif, .mp3, .m4a, .wav, .webp, .apng, .png, .jpg]
        case .subtitle: preferred = [.srt, .vtt, .ass, .lrc]
        case .audio: preferred = [.mp3, .m4a, .wav, .flac]
        case .image:
            switch source {
            case .svg: preferred = [.png, .jpg]
            case .gif: preferred = [.mp4, .png, .jpg, .txt, .searchablePDF]
            default: preferred = [.jpg, .png, .pdf, .webp, .heic, .avif, .tiff, .ico, .icns, .txt, .searchablePDF]
            }
        case .document:
            switch source {
            case .epub: preferred = [.txt, .pdf, .mobi, .azw3]
            case .txt, .mobi, .azw3: preferred = [.epub]
            case .md: preferred = [.html, .pdf, .docx]
            case .html: preferred = [.md]
            case .pdf: preferred = [.png, .jpg, .docx, .md, .txt, .searchablePDF, .epub]
            case .docx: preferred = [.pdf, .md]
            default: preferred = [.pdf]
            }
        }
        return preferred.filter { engine(for: [source], target: $0) != nil }
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        let formats = try request.inputs.map { url -> MediaFormat in
            guard let f = MediaFormat.detect(url) else { throw ConversionError.unsupported(url.lastPathComponent) }
            return f
        }
        guard let engine = engine(for: formats, target: request.target) else {
            throw ConversionError.unsupported("\(formats.first?.displayName ?? "?") → \(request.target.displayName)")
        }
        try FileManager.default.createDirectory(at: request.outputDirectory, withIntermediateDirectories: true)
        return try await engine.convert(request, progress: progress)
    }
}
