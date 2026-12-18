import SwiftUI
import AVKit
import FormatCraftCore

/// 原生视频预览 + GIF 片段起止选择
@MainActor
final class TrimPlayer: ObservableObject {
    let player: AVPlayer
    @Published var duration: Double = 0
    @Published var current: Double = 0
    @Published var playable = true
    @Published var previewing = false
    private var timeObserver: Any?

    init(url: URL) {
        player = AVPlayer(url: url)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        Task { await load(url) }
    }

    private func load(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        do {
            let d = try await asset.load(.duration).seconds
            let playable = try await asset.load(.isPlayable)
            self.duration = d.isFinite ? d : 0
            self.playable = playable && d.isFinite && d > 0
        } catch {
            self.playable = false
        }
    }

    var previewEnd: Double = .infinity
    var previewStart: Double = 0

    private func tick(_ s: Double) {
        guard s.isFinite else { return }
        current = s
        if previewing && s >= previewEnd {
            player.seek(to: CMTime(seconds: previewStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func seek(_ s: Double) {
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func togglePreview(start: Double, end: Double) {
        if previewing { stop(); return }
        previewStart = start; previewEnd = end; previewing = true
        seek(start); player.play()
    }

    func stop() { previewing = false; player.pause() }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player.pause()
    }
}

struct GIFTrimmerView: View {
    let url: URL
    @Binding var options: ConversionOptions
    @StateObject private var tp: TrimPlayer

    init(url: URL, options: Binding<ConversionOptions>) {
        self.url = url
        self._options = options
        self._tp = StateObject(wrappedValue: TrimPlayer(url: url))
    }

    private var end: Double { options.clipEnd ?? min(tp.duration > 0 ? tp.duration : 5, options.clipStart + 5) }
    private var length: Double { max(0, end - options.clipStart) }

    var body: some View {
        Section2("选择 GIF 片段") {
            if tp.playable {
                NativeVideoPlayerView(player: tp.player)
                    .frame(height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                if tp.duration > 0 { trimControls }
            } else {
                Note("这个格式（如 MKV / AVI）无法在预览器中播放，可以直接输入秒数后转换。")
                manualFields
            }
        }
        .onDisappear { tp.stop() }
    }

    var rail: some View {
        GeometryReader { g in
            let w = g.size.width, d = max(tp.duration, 0.01)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Color.accentGreen)
                    .frame(width: max(3, w * length / d))
                    .offset(x: w * options.clipStart / d)
                Rectangle().fill(.primary).frame(width: 2)
                    .offset(x: min(w - 2, w * tp.current / d))
            }
        }
        .frame(height: 10)
    }

    var trimControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            rail
            HStack {
                Text(String(format: "%.2fs — %.2fs", options.clipStart, end)).monospacedDigit()
                Spacer()
                Text(String(format: "已选 %.2f 秒", length)).monospacedDigit()
                    .foregroundStyle(length > ConversionOptions.maxGIFLength ? .red : .secondary)
            }
            .font(.caption)
            LabeledSlider(title: "起点", value: Binding(
                get: { options.clipStart },
                set: { v in
                    options.clipStart = min(v, end - 0.05)
                    tp.stop(); tp.seek(options.clipStart)
                }), range: 0...tp.duration)
            LabeledSlider(title: "终点", value: Binding(
                get: { end },
                set: { v in
                    options.clipEnd = max(v, options.clipStart + 0.05)
                    tp.stop(); tp.seek(options.clipEnd!)
                }), range: 0...tp.duration)
            HStack {
                Button("当前帧设为起点") { options.clipStart = min(tp.current, end - 0.05) }
                Button("当前帧设为终点") { options.clipEnd = max(tp.current, options.clipStart + 0.05) }
            }
            .controlSize(.small)
            Button(tp.previewing ? "停止预览" : "循环预览所选片段") { tp.togglePreview(start: options.clipStart, end: end) }
                .controlSize(.small)
            if length > ConversionOptions.maxGIFLength {
                Text("片段超过 60 秒，请缩短后再转换。").font(.caption).foregroundStyle(.red)
            }
        }
    }

    var manualFields: some View {
        HStack {
            TextField("开始（秒）", value: $options.clipStart, format: .number)
            TextField("结束（秒）", value: Binding(get: { options.clipEnd ?? options.clipStart + 5 },
                                               set: { options.clipEnd = $0 }), format: .number)
        }
        .textFieldStyle(.roundedBorder)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        HStack {
            Text(title).font(.caption).frame(width: 30, alignment: .leading)
            Slider(value: $value, in: range)
        }
    }
}

/// 直接封装 AVKit 的 AVPlayerView，绕开 SwiftPM 下 _AVKit_SwiftUI 的元数据崩溃
struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
