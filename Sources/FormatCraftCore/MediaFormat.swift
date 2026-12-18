import Foundation

public enum FormatCategory: String, CaseIterable, Sendable {
    case video, image, audio, document, subtitle

    public var displayName: String {
        switch self {
        case .video: return "视频"
        case .image: return "图片"
        case .audio: return "音频"
        case .subtitle: return "字幕"
        case .document: return "文档"
        }
    }

    public var symbol: String {
        switch self {
        case .video: return "film"
        case .image: return "photo"
        case .audio: return "waveform"
        case .subtitle: return "captions.bubble"
        case .document: return "doc.richtext"
        }
    }
}

public enum MediaFormat: String, CaseIterable, Sendable, Codable, Identifiable {
    // 视频
    case mp4, mov, mkv, avi, flv, webm, m4v, gif
    // 音频
    case mp3, m4a, wav, aac, flac, ape, ogg, opus, aiff, wma, amr
    // 图片
    case svg, ico, icns, jpg, apng, png, heic, webp, avif, tiff, bmp, raw, psd
    case srt, ass, vtt, lrc
    // 文档
    case epub, mobi, azw3, txt, md, html, pdf, docx, xlsx, pptx, doc, xls, ppt
    case searchablePDF

    public var id: String { rawValue }

    public var category: FormatCategory {
        switch self {
        case .mp4, .mov, .mkv, .avi, .flv, .webm, .m4v: return .video
        case .mp3, .m4a, .wav, .aac, .flac, .ape, .ogg, .opus, .aiff, .wma, .amr: return .audio
        case .srt, .ass, .vtt, .lrc: return .subtitle
        case .svg, .ico, .icns, .jpg, .apng, .png, .heic, .webp, .avif, .tiff, .bmp, .raw, .psd, .gif: return .image
        case .epub, .mobi, .azw3, .txt, .searchablePDF, .md, .html, .pdf, .docx, .xlsx, .pptx, .doc, .xls, .ppt: return .document
        }
    }

    /// 可识别的文件扩展名（小写）。第一个为输出时使用的扩展名。
    public var fileExtensions: [String] {
        switch self {
        case .searchablePDF: return ["pdf"]
        case .md: return ["md", "markdown", "mdown"]
        case .html: return ["html", "htm"]
        case .jpg: return ["jpg", "jpeg", "jpe"]
        case .heic: return ["heic", "heif", "hif"]
        case .tiff: return ["tiff", "tif"]
        case .aiff: return ["aiff", "aif"]
        case .raw: return ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw"]
        case .m4a: return ["m4a", "alac"]
        case .opus: return ["opus"]
        case .ogg: return ["ogg", "oga"]
        default: return [rawValue]
        }
    }

    public var outputExtension: String { fileExtensions[0] }

    public var displayName: String {
        switch self {
        case .searchablePDF: return "可搜索 PDF"
        case .m4a: return "M4A (AAC)"
        case .raw: return "RAW"
        case .heic: return "HEIC"
        default: return rawValue.uppercased()
        }
    }

    public var isOffice: Bool {
        [.docx, .xlsx, .pptx, .doc, .xls, .ppt].contains(self)
    }

    public static func detect(_ url: URL) -> MediaFormat? {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return nil }
        return allCases.first { $0 != .searchablePDF && $0.fileExtensions.contains(ext) }
    }
}
