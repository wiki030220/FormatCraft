import SwiftUI
import AVKit
import FormatCraftCore

/// 展开后的大尺寸视频剪辑窗口：复用 NativeVideoPlayerView 与 Filmstrip，支持逐帧步进与快捷键
struct ExpandedTrimmerSheet: View {
    let url: URL
    let initialClip: ClipSelection
    let limit: Double
    let onConfirm: (ClipSelection) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var tp: TrimPlayer
    @State private var draft: ClipSelection
    @State private var zoom: ClosedRange<Double>?

    init(url: URL, clip: ClipSelection, limit: Double, onConfirm: @escaping (ClipSelection) -> Void) {
        self.url = url
        self.initialClip = clip
        self.limit = limit
        self.onConfirm = onConfirm
        _tp = StateObject(wrappedValue: TrimPlayer(url: url))
        _draft = State(initialValue: clip)
    }

    private var end: Double { draft.upperBound(duration: tp.duration) }
    private var length: Double { end - draft.start }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("展开剪辑 · \(url.lastPathComponent)").font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(String(format: "已选 %.2f 秒", length)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                if limit.isFinite { Text("（最长 60 秒）").font(.caption).foregroundStyle(.secondary) }
            }

            NativeVideoPlayerView(player: tp.player)
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .background(.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay { if tp.duration == nil { ProgressView() } }

            if let duration = tp.duration {
                let span = zoom ?? 0...duration
                HStack(spacing: 0) {
                    Button { tp.toggle(start: draft.start, end: end) } label: {
                        Image(systemName: tp.previewing ? "pause.fill" : "play.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 68).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("播放 / 暂停（空格）")
                    Color.white.opacity(0.35).frame(width: 1, height: 50)
                    Filmstrip(asset: tp.asset, span: span, clip: draft, limit: limit, current: tp.current) { selection, time in
                        tp.stop()
                        if let selection { draft = selection }
                        tp.seek(time)
                    }
                }
                .frame(height: 68)
                .background(Color(white: 0.22), in: RoundedRectangle(cornerRadius: 9))

                HStack(spacing: 12) {
                    Text(clock(tp.current) + " / " + clock(duration)).monospacedDigit().font(.callout)
                    Button { stepFrame(-1) } label: { Label("上一帧", systemImage: "backward.frame") }
                        .help("逐帧后退（←）")
                    Button { stepFrame(1) } label: { Label("下一帧", systemImage: "forward.frame") }
                        .help("逐帧前进（→）")
                    Divider().frame(height: 16)
                    Button("设为起点 (I)") { set(.start, tp.current) }
                        .disabled(tp.current >= duration)
                    Button("设为终点 (O)") { set(.end, tp.current) }
                        .disabled(tp.current <= draft.start || tp.current - draft.start > limit)
                    Spacer()
                    if zoom != nil || duration > max(length * 2, 10) {
                        Button(zoom == nil ? "放大选区" : "显示全片") {
                            if zoom != nil { zoom = nil }
                            else {
                                let width = min(duration, max(5, length * 2))
                                let left = min(duration - width, max(0, draft.start + (length - width) / 2))
                                zoom = left...(left + width)
                            }
                        }
                    }
                    Toggle("循环", isOn: $tp.loop).toggleStyle(.switch).controlSize(.mini)
                }
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text("起点")
                    TextField("起点", value: Binding(
                        get: { draft.start },
                        set: { set(.start, $0) }
                    ), format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.roundedBorder).frame(width: 76).monospacedDigit()
                    Text("秒").foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Text("终点")
                    TextField("终点", value: Binding(
                        get: { end },
                        set: { set(.end, $0) }
                    ), format: .number.precision(.fractionLength(2)))
                        .textFieldStyle(.roundedBorder).frame(width: 76).monospacedDigit()
                    Text("秒").foregroundStyle(.secondary)
                }
                Button("重置") { zoom = nil; draft = ClipSelection(); tp.stop(); tp.seek(0) }
                Spacer()
                Text("空格 播放 · ←/→ 逐帧 · I/O 起止点 · Esc 取消").font(.caption).foregroundStyle(.tertiary)
                Button("取消") { tp.stop(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认") {
                    tp.stop()
                    onConfirm(draft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 880, height: 600)
        .focusable()
        .onKeyPress(.space) {
            tp.toggle(start: draft.start, end: end)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            stepFrame(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepFrame(1)
            return .handled
        }
        .onKeyPress("i") {
            set(.start, tp.current)
            return .handled
        }
        .onKeyPress("o") {
            set(.end, tp.current)
            return .handled
        }
        .task { await tp.load(start: draft.start) }
        .onDisappear { tp.stop() }
    }

    private func stepFrame(_ delta: Int) {
        tp.stop()
        if let item = tp.player.currentItem, (delta > 0 ? item.canStepForward : item.canStepBackward) {
            item.step(byCount: delta)
        } else {
            let next = max(0, min((tp.duration ?? 0), tp.current + Double(delta) / 30.0))
            tp.seek(next)
        }
    }

    private func set(_ edit: ClipSelection.Edit, _ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        var next = draft
        if edit == .start && (value >= end || end - value > limit) {
            let upper = min(value + length, tp.duration ?? (value + length))
            let lower = max(0, min(value, upper - 0.05))
            next = ClipSelection(start: lower, end: upper)
        } else {
            next = draft.editing(edit, value: value, duration: tp.duration, limit: limit)
        }
        zoom = nil
        draft = next
        tp.stop()
        tp.seek(edit == .end ? next.upperBound(duration: tp.duration) : next.start)
    }

    private func clock(_ seconds: Double) -> String {
        let ticks = Int((max(0, seconds) * 100).rounded())
        return String(format: "%02ld:%02ld.%02ld", ticks / 6000, ticks / 100 % 60, ticks % 100)
    }
}
