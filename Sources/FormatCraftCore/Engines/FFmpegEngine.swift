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

    /// 查找顺序：App 包内 Resources/bin/ffmpeg → 环境变量 FORMATCRAFT_FFMPEG → 开发目录 Vendor/bin/ffmpeg → Homebrew / 系统 PATH
    public static func locate() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent("bin/ffmpeg")) }
        if let env = ProcessInfo.processInfo.environment["FORMATCRAFT_FFMPEG"] { candidates.append(URL(fileURLWithPath: env)) }
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent("Vendor/bin/ffmpeg"))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/ffmpeg"))
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("ffmpeg"))
            }
        }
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
                var clipArgs = [String]()
                var outputDuration = duration
                if o.trimMP4 && !isGIF {
                    let start = o.mp4Clip.start
                    let length = o.mp4Clip.upperBound(duration: duration) - start
                    guard start.isFinite, start >= 0, length.isFinite, length > 0 else {
                        throw ConversionError.failed("请检查片段的起点和终点。")
                    }
                    clipArgs += ["-ss", String(start), "-t", String(length), "-abort_on", "empty_output"]
                    outputDuration = length
                }
                if let targetBytes = o.targetSizeBytes {
                    // 目标体积模式优先保证体积精度，始终使用 x264 两遍编码
                    try await makeTargetSizeMP4(
                        ff, input: input, output: out, isGIF: isGIF, filter: filter,
                        clipArgs: clipArgs, duration: outputDuration, targetBytes: targetBytes,
                        notes: request.notes, progress: progress)
                } else {
                    try await makeQualityMP4(
                        ff, input: input, output: out, isGIF: isGIF, filter: filter,
                        clipArgs: clipArgs, duration: outputDuration, options: o,
                        notes: request.notes, progress: progress)
                }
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
            throw ConversionError.fromToolOutput(result.stderr, tool: "FFmpeg")
        }
    }

    /// 检测当前内置 FFmpeg 是否编译并支持 VideoToolbox H.264 硬件编码
    public static func supportsVideoToolbox(_ ff: URL?) -> Bool {
        guard let ff else { return false }
        return VideoToolboxCapability.shared.check(ff)
    }

    func makeQualityMP4(_ ff: URL, input: URL, output: URL, isGIF: Bool, filter: String,
                        clipArgs: [String], duration: Double?, options o: ConversionOptions,
                        notes: ConversionNotes, progress: @escaping ProgressHandler) async throws {
        let baseIn = clipArgs + ["-i", input.path, "-map", "0:v:0"] + (isGIF ? [] : ["-map", "0:a:0?"])
        let wantHardware: Bool
        switch o.videoEncoderMode {
        case .software: wantHardware = false
        case .hardware, .auto: wantHardware = Self.supportsVideoToolbox(ff)
        }

        if wantHardware {
            let vtQuality: Int
            switch o.videoQuality {
            case .high: vtQuality = 72
            case .balanced: vtQuality = 60
            case .small: vtQuality = 45
            }
            let hwArgs = baseIn + ["-vf", filter,
                                   "-c:v", "h264_videotoolbox", "-q:v", String(vtQuality),
                                   "-pix_fmt", "yuv420p",
                                   "-c:a", "aac", "-b:a", "192k",
                                   "-map_metadata", "0", "-movflags", "+faststart", output.path]
            do {
                try await runFFmpeg(ff, hwArgs, total: duration, stage: "硬件加速转 MP4", progress: progress)
                return
            } catch {
                if Task.isCancelled { throw CancellationError() }
                try? FileManager.default.removeItem(at: output)
                notes.add("VideoToolbox 硬件编码不可用，已自动回退到软件编码（x264）。")
            }
        }

        let swArgs = baseIn + ["-vf", filter,
                               "-c:v", "libx264", "-preset", "medium", "-crf", String(o.videoQuality.crf),
                               "-pix_fmt", "yuv420p",
                               "-c:a", "aac", "-b:a", "192k",
                               "-map_metadata", "0", "-movflags", "+faststart", output.path]
        try await runFFmpeg(ff, swArgs, total: duration, stage: "转换为 MP4", progress: progress)
    }

    /// 两遍编码精确控制 MP4 目标体积；保留音轨，超限时最多自动收紧码率重试 2 次。
    func makeTargetSizeMP4(_ ff: URL, input: URL, output: URL, isGIF: Bool, filter: String,
                           clipArgs: [String], duration: Double?, targetBytes: Int64,
                           notes: ConversionNotes, progress: @escaping ProgressHandler) async throws {
        guard let len = duration, len > 0.1 else {
            throw ConversionError.failed("无法读取视频时长，暂不支持按目标体积压缩该文件。")
        }
        let hasAudio: Bool
        if isGIF { hasAudio = false } else { hasAudio = try await probeHasAudio(ff, input) }
        // 预留约 4% + 32KB 给 MP4 容器开销
        let usableBytes = Double(targetBytes) * 0.96 - 32_768
        guard usableBytes > 8192 else {
            throw ConversionError.failed("目标体积过小，无法完成有效视频编码，请适当提高目标大小。")
        }
        let totalBps = usableBytes * 8 / len
        // 保留音轨，不擅自删除音频；总预算紧张时逐步下调音频码率
        var audioKbps = 0
        if hasAudio {
            if totalBps >= 500_000 { audioKbps = 128 }
            else if totalBps >= 260_000 { audioKbps = 96 }
            else { audioKbps = 64 }
        }
        let minVideoKbps = 80.0
        var videoKbps = totalBps / 1000.0 - Double(audioKbps)
        if videoKbps < minVideoKbps {
            let minBytes = Int64(((minVideoKbps + Double(audioKbps)) * 1000.0 * len / 8.0 + 32_768) / 0.96)
            let minStr = ByteCountFormatter.string(fromByteCount: max(minBytes, 65_536), countStyle: .file)
            throw ConversionError.failed("目标体积过小（该视频保留音轨的最低可行体积约 \(minStr)），请增大目标大小或缩短剪辑片段。")
        }

        let tmp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let passLog = tmp.appendingPathComponent("x264pass").path

        var attempt = 0
        while attempt < 3 {
            try Task.checkCancellation()
            let vBitrate = "\(max(Int(minVideoKbps), Int(videoKbps.rounded())))k"
            let maxRate = "\(max(Int(minVideoKbps), Int((videoKbps * 1.25).rounded())))k"
            let bufSize = "\(max(160, Int((videoKbps * 2.0).rounded())))k"

            let baseIn = clipArgs + ["-i", input.path, "-map", "0:v:0"]
            if attempt == 0 {
                let pass1 = baseIn + ["-vf", filter,
                                      "-c:v", "libx264", "-preset", "medium",
                                      "-b:v", vBitrate, "-maxrate", maxRate, "-bufsize", bufSize,
                                      "-pix_fmt", "yuv420p", "-pass", "1", "-passlogfile", passLog,
                                      "-an", "-f", "mp4", "/dev/null"]
                try await runFFmpeg(ff, pass1, total: len, stage: "分析画面（第 1 遍）") { p, s in
                    progress(p * 0.45, s)
                }
            }

            var pass2 = baseIn
            if hasAudio { pass2 += ["-map", "0:a:0?"] }
            pass2 += ["-vf", filter,
                      "-c:v", "libx264", "-preset", "medium",
                      "-b:v", vBitrate, "-maxrate", maxRate, "-bufsize", bufSize,
                      "-pix_fmt", "yuv420p", "-pass", "2", "-passlogfile", passLog]
            if hasAudio {
                pass2 += ["-c:a", "aac", "-b:a", "\(audioKbps)k"]
            } else {
                pass2 += ["-an"]
            }
            pass2 += ["-map_metadata", "0", "-movflags", "+faststart", output.path]
            let stageName = attempt == 0 ? "编码压缩（第 2 遍）" : "微调码率（第 \(attempt + 1) 次）"
            try await runFFmpeg(ff, pass2, total: len, stage: stageName) { p, s in
                progress(0.45 + p * 0.52, s)
            }

            let actual = OutputPublisher.totalBytes(output)
            if actual <= targetBytes {
                if videoKbps < 250 {
                    notes.add("目标体积较小，视频码率已压缩至约 \(Int(videoKbps.rounded())) kbps，画质可能明显下降。")
                }
                return
            }
            // 超出目标，按比例收紧码率再试
            let ratio = Double(targetBytes) / Double(max(actual, 1)) * 0.93
            videoKbps *= ratio
            if videoKbps < minVideoKbps { break }
            attempt += 1
        }
        let actual = OutputPublisher.totalBytes(output)
        let actualStr = ByteCountFormatter.string(fromByteCount: actual, countStyle: .file)
        let targetStr = ByteCountFormatter.string(fromByteCount: targetBytes, countStyle: .file)
        throw ConversionError.failed("无法将该视频压缩至 \(targetStr) 以内（当前最低约 \(actualStr)），请提高目标体积、降低分辨率或缩短片段。")
    }

    public func probeHasAudio(_ ff: URL, _ input: URL) async throws -> Bool {
        let r = try await ProcessRunner.run(ff, ["-hide_banner", "-nostdin", "-i", input.path])
        return r.stderr.contains("Audio:")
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

    /// 获取内置 FFmpeg 版本摘要（用于「关于格转」展示）
    public static func versionSummary(_ ff: URL?) -> String {
        guard let ff else { return "未检测到" }
        let out = VideoToolboxCapability.runSync(ff, ["-version"])
        let first = out.components(separatedBy: .newlines).first ?? ""
        return first.isEmpty ? "FFmpeg（内置）" : first
    }
}

private final class VideoToolboxCapability: @unchecked Sendable {
    static let shared = VideoToolboxCapability()
    private let lock = NSLock()
    private var cache: [String: Bool] = [:]

    func check(_ ff: URL) -> Bool {
        lock.lock()
        if let v = cache[ff.path] { lock.unlock(); return v }
        lock.unlock()

        let out = Self.runSync(ff, ["-hide_banner", "-encoders"])
        let supported = out.contains("h264_videotoolbox")
        lock.lock()
        cache[ff.path] = supported
        lock.unlock()
        return supported
    }

    /// 使用 terminationHandler + DispatchSemaphore 同步读取短输出，绝不调用 waitUntilExit()
    static func runSync(_ ff: URL, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = ff
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        let sema = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in sema.signal() }
        guard (try? p.run()) != nil else { return "" }
        try? pipe.fileHandleForWriting.close()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        try? pipe.fileHandleForReading.close()
        _ = sema.wait(timeout: .now() + 5)
        return String(decoding: data, as: UTF8.self)
    }
}
