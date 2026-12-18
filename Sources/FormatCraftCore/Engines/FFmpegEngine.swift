import Foundation

/// 基于内置 FFmpeg 的音视频、动图与序列帧转换
public struct FFmpegEngine: ConversionEngine {
    public let id = "ffmpeg"
    public let displayName = "FFmpeg（内置）"
    public let executable: URL?

    public init(executable: URL? = FFmpegEngine.locate()) {
        self.executable = executable
    }

    public var isAvailable: Bool {
        guard let executable else { return false }
        return FileManager.default.isExecutableFile(atPath: executable.path)
    }

    /// 查找顺序：App 包内 Resources/bin/ffmpeg → 环境变量 FORMATCRAFT_FFMPEG → 开发目录 Vendor/bin/ffmpeg
    public static func locate() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent("bin/ffmpeg")) }
        if let env = ProcessInfo.processInfo.environment["FORMATCRAFT_FFMPEG"] { candidates.append(URL(fileURLWithPath: env)) }
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent("Vendor/bin/ffmpeg"))
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    static let videoTargets: Set<MediaFormat> = [.mp4, .gif, .webp, .apng, .png, .jpg]
    static let audioTargets: Set<MediaFormat> = [.mp3, .m4a, .wav, .flac]

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard inputs.count == 1, let src = inputs.first else { return false }
        switch src.category {
        case .video: return Self.videoTargets.contains(target) || Self.audioTargets.contains(target)
        case .audio: return Self.audioTargets.contains(target) && src != target
        case .image: return src == .gif && target == .mp4
        case .document, .subtitle: return false
        }
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard let ff = executable, isAvailable else {
            throw ConversionError.engineUnavailable("找不到内置 FFmpeg，请重新安装格转。")
        }
        guard let input = request.inputs.first else { throw ConversionError.failed("没有输入文件") }
        let o = request.options
        progress(0, "读取媒体信息")
        let duration = try await probeDuration(ff, input)

        let sequence = request.target == .png || request.target == .jpg
        let out: URL
        if sequence {
            out = OutputLocator.uniqueDirectory(in: request.outputDirectory,
                                                name: "\(request.baseName) - \(request.target.displayName) 序列帧")
            // 创建成功后才允许失败清理，避免并发任务误删已有目录。
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: false)
        } else {
            out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName,
                                          ext: request.target.outputExtension)
        }
        do {
            switch request.target {
            case .gif, .webp, .apng, .png, .jpg:
                try await makeClip(ff, input: input, output: out, target: request.target,
                                   options: o, duration: duration, progress: progress)
            case .mp4:
                let filter = "scale=w='\(Self.evenExpr("iw", o.maxVideoShortSide))':h='\(Self.evenExpr("ih", o.maxVideoShortSide))',setsar=1"
                let isGIF = MediaFormat.detect(input) == .gif
                var args = [String]()
                var outputDuration = duration
                if o.trimMP4 && !isGIF {
                    let start = o.mp4Clip.start
                    let length = o.mp4Clip.upperBound(duration: duration) - start
                    guard start.isFinite, start >= 0, length.isFinite, length > 0 else {
                        throw ConversionError.failed("请检查片段的起点和终点。")
                    }
                    args += ["-ss", String(start), "-t", String(length), "-abort_on", "empty_output"]
                    outputDuration = length
                }
                args += ["-i", input.path, "-map", "0:v:0"]
                if !isGIF { args += ["-map", "0:a:0?"] }
                args += ["-vf", filter,
                         "-c:v", "libx264", "-preset", "medium", "-crf", String(o.videoQuality.crf),
                         "-pix_fmt", "yuv420p",
                         "-c:a", "aac", "-b:a", "192k",
                         "-map_metadata", "0", "-movflags", "+faststart"]
                try await runFFmpeg(ff, args + [out.path], total: outputDuration, stage: "转换为 MP4", progress: progress)
            case .mp3, .m4a, .wav, .flac:
                var args = ["-i", input.path, "-vn", "-map", "0:a:0", "-map_metadata", "0"]
                switch request.target {
                case .mp3: args += ["-c:a", "libmp3lame", "-b:a", "\(o.audioBitrate)k", "-id3v2_version", "3"]
                case .m4a: args += ["-c:a", "aac", "-b:a", "\(o.audioBitrate)k", "-movflags", "+faststart"]
                case .wav: args += ["-c:a", "pcm_s16le"]
                default: args += ["-c:a", "flac"]
                }
                if let sr = o.sampleRate { args += ["-ar", String(sr)] }
                try await runFFmpeg(ff, args + [out.path], total: duration, stage: "提取/转换音频", progress: progress)
            default:
                throw ConversionError.unsupported("FFmpeg → \(request.target.displayName)")
            }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        progress(1, "完成")
        return [out]
    }

    /// 生成保持比例、不放大、宽高为偶数的缩放表达式
    static func evenExpr(_ dim: String, _ shortSide: Int?) -> String {
        guard let s = shortSide else { return "trunc(\(dim)/2)*2" }
        return "trunc(\(dim)*min(1,\(s)/min(iw,ih))/2)*2"
    }

    func makeClip(_ ff: URL, input: URL, output: URL, target: MediaFormat,
                  options o: ConversionOptions, duration: Double?, progress: @escaping ProgressHandler) async throws {
        let start = max(0, o.clipStart)
        var end = o.clipEnd ?? (start + 5)
        if let d = duration, d > 0 { end = min(end, d) }
        guard end > start else { throw ConversionError.failed("视频片段无效：结束时间必须大于开始时间。") }
        guard end - start <= ConversionOptions.maxGIFLength + 0.001 else {
            throw ConversionError.failed("视频片段最长 60 秒，请缩短后再试。")
        }
        let len = end - start
        let r = o.gifResolution
        let long = Int(Double(r) * 16 / 9)
        let scale = "scale=w='if(gte(iw,ih),min(iw,\(long)),min(iw,\(r)))':h='if(gte(iw,ih),min(ih,\(r)),min(ih,\(long)))':force_original_aspect_ratio=decrease:flags=lanczos,setsar=1"
        let inputArgs = ["-ss", String(start), "-t", String(len), "-i", input.path]
        let filter = "fps=\(o.gifFPS),\(scale)"
        if target != .gif {
            var args = inputArgs + ["-map", "0:v:0", "-an", "-vf", filter, "-abort_on", "empty_output"]
            let quality = min(1, max(0, o.imageQuality))
            switch target {
            case .webp:
                args += ["-c:v", "libwebp_anim", "-quality", String(quality * 100), "-loop", "0", output.path]
            case .apng:
                args += ["-c:v", "apng", "-f", "apng", "-plays", "0", output.path]
            case .png, .jpg:
                if target == .jpg {
                    args += ["-q:v", String(Int((31 - quality * 29).rounded()))]
                }
                // image2 会解析整个路径中的百分号，文件夹名里的百分号需转义。
                let folder = output.path.replacingOccurrences(of: "%", with: "%%")
                args += ["-f", "image2", "\(folder)/%06d.\(target.outputExtension)"]
            default:
                throw ConversionError.unsupported(target.displayName)
            }
            try await runFFmpeg(ff, args, total: len, stage: "导出 \(target.displayName)", progress: progress)
            return
        }

        let dither = o.gifHighQuality ? "sierra2_4a" : "bayer:bayer_scale=3"
        let tmp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let palette = tmp.appendingPathComponent("palette.png")

        progress(0.02, "生成调色板")
        try await runFFmpeg(ff, inputArgs + [
                                 "-vf", "\(filter),palettegen=max_colors=256:stats_mode=diff",
                                 "-frames:v", "1", palette.path],
                            total: nil, stage: "生成调色板", progress: { _, _ in })
        try await runFFmpeg(ff, inputArgs + ["-i", palette.path,
                                 "-filter_complex", "[0:v]\(filter)[v];[v][1:v]paletteuse=dither=\(dither)",
                                 "-an", "-loop", "0", output.path],
                            total: len, stage: "生成 GIF", progress: progress)
    }

    func runFFmpeg(_ ff: URL, _ args: [String], total: Double?, stage: String,
                   progress: @escaping ProgressHandler) async throws {
        let full = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-progress", "pipe:1", "-nostats"] + args
        let result = try await ProcessRunner.run(ff, full) { line in
            guard let total, total > 0, line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="),
                  let us = Double(line.split(separator: "=").last ?? "") else { return }
            progress(min(0.99, max(0, us / 1_000_000 / total)), stage)
        }
        guard result.status == 0 else {
            let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ConversionError.failed("转换失败：" + (msg.isEmpty ? "FFmpeg 退出码 \(result.status)" : String(msg.suffix(800))))
        }
    }

    /// 通过 `ffmpeg -i` 的输出解析时长（秒）
    public func probeDuration(_ ff: URL, _ input: URL) async throws -> Double? {
        let r = try await ProcessRunner.run(ff, ["-hide_banner", "-nostdin", "-i", input.path])
        return Self.parseDuration(r.stderr)
    }

    static func parseDuration(_ text: String) -> Double? {
        guard let range = text.range(of: #"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)"#, options: .regularExpression) else { return nil }
        let parts = text[range].dropFirst("Duration: ".count).split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }
}
