import Foundation

/// 以毫秒和纯文本作为中间格式，不携带排版或特效。
public struct SubtitleEngine: ConversionEngine {
    public let id = "subtitle"
    public let displayName = "格转字幕"
    public let isAvailable = true
    public init() {}

    private struct Cue {
        let start: Int
        let end: Int
        let text: String
    }

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        inputs.count == 1 && inputs[0].category == .subtitle && target.category == .subtitle && inputs[0] != target
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard request.inputs.count == 1, let source = MediaFormat.detect(request.inputs[0]),
              canConvert(from: [source], to: request.target) else { throw ConversionError.unsupported("字幕格式") }
        progress(0, "解析字幕")
        let data = try Data(contentsOf: request.inputs[0])
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let raw = String(data: data, encoding: utf16 ? .utf16 : .utf8) else {
            throw ConversionError.failed("请将字幕保存为 UTF-8 或带 BOM 的 UTF-16。")
        }
        let lines = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let cues: [Cue]
        switch source {
        case .lrc: cues = try lyrics(lines)
        case .ass: cues = try dialogue(lines)
        default: cues = try timedBlocks(lines)
        }
        guard !cues.isEmpty else { throw ConversionError.failed("没有找到有效的字幕或歌词时间轴。") }
        try Task.checkCancellation()
        progress(0.6, "写入字幕")
        let result = render(cues, request.target)
        let url = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName,
                                          ext: request.target.outputExtension)
        try Task.checkCancellation()
        try Data(result.utf8).write(to: url, options: .withoutOverwriting)
        progress(1, "完成")
        return [url]
    }

    private var invalid: ConversionError { .failed("字幕时间或文本格式错误，请检查源文件。") }

    private func milliseconds(_ value: String, lyric: Bool = false) throws -> Int {
        let parts = value.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == "." || $0 == "," })
        guard (1...2).contains(parts.count) else { throw invalid }
        let fields = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count) else { throw invalid }
        var seconds = 0
        for (index, field) in fields.enumerated() {
            guard field.count <= 6, field.allSatisfy(\.isNumber), let number = Int(field),
                  number < 60 || (index == 0 && (lyric || fields.count == 3)) else { throw invalid }
            seconds = seconds * 60 + number
        }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 3, let ms = Int((fraction + "000").prefix(3)), ms >= 0 else { throw invalid }
        return seconds * 1000 + ms
    }

    private func timedBlocks(_ lines: [String]) throws -> [Cue] {
        var cues = [Cue]()
        for block in lines.split(whereSeparator: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            if let first = block.first, first == "NOTE" || first.hasPrefix("NOTE ") || first == "STYLE" || first == "REGION" { continue }
            guard let i = block.firstIndex(where: { $0.contains("-->") }) else { continue }
            let pair = block[i].components(separatedBy: "-->")
            guard pair.count == 2, let endToken = pair[1].split(whereSeparator: \.isWhitespace).first else { throw invalid }
            let start = try milliseconds(pair[0])
            let end = try milliseconds(String(endToken))
            let text = block[(i+1)...].joined(separator: "\n")
                .replacingOccurrences(of: #"</?(?:b|i|u|font|c|v|lang|ruby|rt)(?:[ .][^>]*)?>"#, with: "", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
            guard end > start, !text.isEmpty, !text.contains("-->") else { throw invalid }
            cues.append(Cue(start: start, end: end, text: text))
        }
        return cues
    }

    private func dialogue(_ lines: [String]) throws -> [Cue] {
        var cues = [Cue]()
        var count = 10, startIndex = 1, endIndex = 2
        var events = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { events = line.lowercased() == "[events]" }
            if events && line.lowercased().hasPrefix("format:") {
                let names = line.dropFirst(7).lowercased().components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                guard let s = names.firstIndex(of: "start"), let e = names.firstIndex(of: "end"),
                      names.last == "text" else { throw invalid }
                count = names.count
                startIndex = s
                endIndex = e
            }
            guard line.lowercased().hasPrefix("dialogue:") else { continue }
            let fields = line.dropFirst(9).split(separator: ",", maxSplits: count-1, omittingEmptySubsequences: false)
            guard fields.count == count else { throw invalid }
            let start = try milliseconds(String(fields[startIndex]))
            let end = try milliseconds(String(fields[endIndex]))
            guard end > start else { throw invalid }
            let text = String(fields[count-1]).replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { cues.append(Cue(start: start, end: end, text: text)) }
        }
        return cues
    }

    private func lyrics(_ lines: [String]) throws -> [Cue] {
        var entries = [Int: [String]]()
        var offset = 0
        for line in lines {
            var rest = line.trimmingCharacters(in: .whitespaces)[...]
            var times = [Int]()
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                if tag.lowercased().hasPrefix("offset:"), let value = Int32(tag.dropFirst(7)) {
                    offset = Int(value)
                } else if tag.first?.isNumber == true && tag.contains(":") {
                    times.append(try milliseconds(tag, lyric: true))
                } else { break }
                rest = rest[rest.index(after: close)...]
            }
            for time in times { entries[time, default: []].append(rest.trimmingCharacters(in: .whitespaces)) }
        }
        let times = entries.keys.sorted()
        var cues = [Cue]()
        for (i, time) in times.enumerated() {
            let text = (entries[time] ?? []).filter { !$0.isEmpty }.joined(separator: "\n")
            let start = max(0, time - offset)
            let end = (i+1 < times.count ? times[i+1] : time+3000) - offset
            if !text.isEmpty && end > start { cues.append(Cue(start: start, end: end, text: text)) }
        }
        return cues
    }

    private func render(_ cues: [Cue], _ format: MediaFormat) -> String {
        func stamp(_ ms: Int) -> String {
            let s = ms / 1000
            switch format {
            case .lrc: return String(format: "[%02ld:%02ld.%02ld]", s/60, s%60, ms%1000/10)
            case .ass: return String(format: "%ld:%02ld:%02ld.%02ld", s/3600, s/60%60, s%60, ms%1000/10)
            default:
                let clock = String(format: "%02ld:%02ld:%02ld", s/3600, s/60%60, s%60)
                return clock + (format == .srt ? "," : ".") + String(format: "%03ld", ms%1000)
            }
        }
        var output = format == .vtt ? "WEBVTT\n\n" : ""
        if format == .ass {
            output = """
            [Script Info]
            ScriptType: v4.00+
            PlayResX: 1280
            PlayResY: 720

            [V4+ Styles]
            Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
            Style: Default,PingFang SC,42,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,0,0,0,0,100,100,0,0,1,2,1,2,20,20,30,1

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

            """
        }
        for (index, cue) in cues.enumerated() {
            let start = stamp(cue.start)
            switch format {
            case .lrc: output += start + cue.text.replacingOccurrences(of: "\n", with: " ") + "\n"
            case .ass:
                let end = stamp(max(cue.end, (cue.start/10 + 1)*10))
                output += "Dialogue: 0,\(start),\(end),Default,,0,0,0,," + cue.text.replacingOccurrences(of: "\n", with: "\\N") + "\n"
            default:
                if format == .srt { output += "\(index+1)\n" }
                let escaped = cue.text.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                output += "\(start) --> \(stamp(cue.end))\n\(escaped)\n\n"
            }
        }
        return output
    }
}
