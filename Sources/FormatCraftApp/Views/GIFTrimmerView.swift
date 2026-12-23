import SwiftUI
import AVKit
import FormatCraftCore

@MainActor
final class TrimPlayer: ObservableObject {
    let player: AVPlayer
    let asset: AVURLAsset
    @Published var duration: Double?
    @Published var current: Double = 0
    @Published var playable = true
    @Published var previewing = false
    @Published var loop = true
    private var observer: Any?
    private var finished: NSObjectProtocol?
    private var restart: Double = 0

    init(url: URL) {
        asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                if time.seconds.isFinite { self?.current = time.seconds }
            }
        }
        finished = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.previewing else { return }
                if self.loop {
                    self.seek(self.restart)
                    self.player.play()
                } else { self.stop() }
            }
        }
    }

    func load(start: Double) async {
        do {
            let seconds = try await asset.load(.duration).seconds
            let supported = try await asset.load(.isPlayable)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard !Task.isCancelled else { return }
            playable = supported && !tracks.isEmpty && seconds.isFinite && seconds > 0
            if playable {
                duration = seconds
                seek(start)
            }
        } catch {
            if !Task.isCancelled { playable = false }
        }
    }

    func seek(_ seconds: Double) {
        let value = min(seconds, max(0, (duration ?? seconds) - 0.001))
        current = value
        player.seek(to: CMTime(seconds: value, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func toggle(start: Double, end: Double) {
        if previewing { stop(); return }
        restart = start
        player.currentItem?.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 60000)
        if current < start || current >= end - 0.01 { seek(start) }
        previewing = true
        player.play()
    }

    func stop() {
        previewing = false
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    deinit {
        if let observer { player.removeTimeObserver(observer) }
        if let finished { NotificationCenter.default.removeObserver(finished) }
        player.pause()
    }
}

struct GIFTrimmerView: View {
    let url: URL
    @Binding var clip: ClipSelection
    let limit: Double
    @StateObject private var tp: TrimPlayer
    @State private var zoom: ClosedRange<Double>?
    @State private var showExpanded = false
    @Environment(\.isEnabled) private var enabled

    init(url: URL, clip: Binding<ClipSelection>, limit: Double = ConversionOptions.maxGIFLength) {
        self.url = url
        _clip = clip
        self.limit = limit
        _tp = StateObject(wrappedValue: TrimPlayer(url: url))
    }

    private var end: Double { clip.upperBound(duration: tp.duration) }
    private var length: Double { end - clip.start }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("选择视频片段").font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: "已选 %.2f 秒", length)).monospacedDigit().foregroundStyle(.secondary)
                if tp.playable {
                    Button {
                        tp.stop()
                        showExpanded = true
                    } label: {
                        Label("展开剪辑", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("打开大尺寸剪辑窗口")
                }
                Button { zoom = nil; clip = ClipSelection(); tp.stop(); tp.seek(0) } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless).help("重置为开头 5 秒").accessibilityLabel("重置片段")
            }
            if tp.playable {
                NativeVideoPlayerView(player: tp.player)
                    .frame(maxWidth: .infinity)
                    .frame(height: 190)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay { if tp.duration == nil { ProgressView().controlSize(.small) } }
                if let duration = tp.duration {
                    let span = zoom ?? 0...duration
                    HStack(spacing: 0) {
                        Button { tp.toggle(start: clip.start, end: end) } label: {
                            Image(systemName: tp.previewing ? "pause.fill" : "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 50).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tp.previewing ? "暂停预览" : "播放所选片段")
                        .accessibilityLabel(tp.previewing ? "暂停预览" : "播放所选片段")
                        Color.white.opacity(0.35).frame(width: 1, height: 38)
                        Filmstrip(asset: tp.asset, span: span, clip: clip, limit: limit, current: tp.current) { selection, time in
                            tp.stop()
                            if let selection { clip = selection }
                            tp.seek(time)
                        }
                    }
                    .frame(height: 50)
                    .background(Color(white: 0.24), in: RoundedRectangle(cornerRadius: 8))
                    HStack(spacing: 8) {
                        Text(clock(tp.current) + " / " + clock(duration)).monospacedDigit()
                        Spacer()
                        if zoom != nil || duration > max(length * 2, 10) {
                            Button(zoom == nil ? "放大选区" : "显示全片") {
                                if zoom != nil { zoom = nil }
                                else {
                                    let width = min(duration, max(5, length * 2))
                                    let left = min(duration - width, max(0, clip.start + (length - width) / 2))
                                    zoom = left...(left + width)
                                }
                            }
                        }
                        Button { tp.loop.toggle() } label: {
                            Image(systemName: "repeat")
                                .foregroundStyle(tp.loop ? Color.accentGreen : .secondary)
                        }
                        .help(tp.loop ? "关闭循环播放" : "开启循环播放")
                        .accessibilityLabel(tp.loop ? "关闭循环播放" : "开启循环播放")
                    }
                    .font(.caption).buttonStyle(.borderless)
                }
            } else {
                Note("系统无法预览这个视频，可直接输入起止秒数。")
            }
            HStack(spacing: 8) {
                timeField("起点", .start, clip.start)
                timeField("终点", .end, end)
            }
            if tp.playable {
                HStack {
                    Button("当前帧设为起点") { set(.start, tp.current) }
                        .disabled(tp.current >= (tp.duration ?? 0))
                    Button("当前帧设为终点") { set(.end, tp.current) }
                        .disabled(tp.current <= clip.start || tp.current - clip.start > limit)
                    Spacer()
                    if limit.isFinite { Text("最长 60 秒").font(.caption).foregroundStyle(.secondary) }
                }.controlSize(.small)
            }
        }
        .task { await tp.load(start: clip.start) }
        .onChange(of: enabled) { _, active in if !active { tp.stop() } }
        .onDisappear { tp.stop() }
        .sheet(isPresented: $showExpanded) {
            ExpandedTrimmerSheet(url: url, clip: clip, limit: limit) { updated in
                clip = updated
                zoom = nil
                if tp.playable { tp.seek(updated.start) }
            }
        }
    }

    private func clock(_ seconds: Double) -> String {
        let ticks = Int((max(0, seconds) * 100).rounded())
        return String(format: "%02ld:%02ld.%02ld", ticks / 6000, ticks / 100 % 60, ticks % 100)
    }

    private func set(_ edit: ClipSelection.Edit, _ value: Double) {
        guard value.isFinite, value >= 0, value < 1_000_000_000 else { return }
        var next = clip
        if edit == .start && (value >= end || end - value > limit) {
            // 长视频可通过输入起点直接跳到远处，保留原来的片段长度。
            let upper = min(value + length, tp.duration ?? (value + length))
            let lower = max(0, min(value, upper - 0.05))
            next = ClipSelection(start: lower, end: upper)
        } else {
            next = clip.editing(edit, value: value, duration: tp.duration, limit: limit)
        }
        zoom = nil
        clip = next
        tp.stop()
        if tp.playable { tp.seek(edit == .end ? end : next.start) }
    }

    private func timeField(_ title: String, _ edit: ClipSelection.Edit, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text(title).fixedSize()
            SecondsField(title: title, seconds: value) { set(edit, $0) }
            Text("秒").foregroundStyle(.secondary)
        }.font(.callout)
    }
}

/// 输入时保留草稿，回车或离开输入框后一次性更新范围。
private struct SecondsField: View {
    let title: String
    let seconds: Double
    let apply: (Double) -> Void
    @FocusState private var focused: Bool
    @State private var draft = ""

    private var formatted: String { String(format: "%.2f", seconds) }

    private func commit() {
        let input = draft
        draft = formatted
        if input != formatted, let number = Double(input.replacingOccurrences(of: ",", with: ".")) {
            apply(number)
        }
    }

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .textFieldStyle(.roundedBorder).monospacedDigit().multilineTextAlignment(.trailing)
            .accessibilityLabel(title + "秒数")
            .onChange(of: seconds, initial: true) { _, _ in draft = formatted }
            .onChange(of: focused) { _, active in if !active { commit() } }
            .onSubmit { commit(); focused = false }
            .onExitCommand { draft = formatted; focused = false }
    }
}

/// 直接封装 AVKit 的 AVPlayerView，绕开 SwiftPM 下 _AVKit_SwiftUI 的元数据崩溃
struct NativeVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
