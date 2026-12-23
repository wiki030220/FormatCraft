import SwiftUI
import AppKit
import FormatCraftCore

struct JobRow: View {
    @EnvironmentObject var state: AppState
    @Binding var job: Job
    var isSelected: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: job.inputs[0].path))
                .resizable().frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).lineLimit(1).truncationMode(.middle).font(.body.weight(.medium))
                statusLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            FormatBadge(text: job.isMerge ? "\(job.inputs.count) 张图" : job.source.displayName)
            Image(systemName: "arrow.right").foregroundStyle(.secondary).font(.caption)
            Picker("目标格式", selection: Binding(
                get: { job.target },
                set: { target in
                    guard !job.status.isActive else { return }
                    job.target = target
                    state.applyRememberedOptions(for: job.id, target: target)
                    state.selection = [job.id]
                }
            )) {
                ForEach(job.targets) { format in
                    let frames = job.source.category == .video && (format == .png || format == .jpg)
                    Text(format.displayName + (frames ? " 序列" : "")).tag(format)
                }
            }
            .labelsHidden()
            .frame(width: 112)
            .disabled(job.status.isActive || job.targets.count < 2)

            actions.frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 6)
        .contextMenu {
            if case .done(let result) = job.status { Button("在 Finder 中显示") { state.reveal(result.outputs) } }
            Button("在 Finder 中显示原文件") { state.reveal(job.inputs) }
            Divider()
            Button("移除", role: .destructive) { state.remove(job.id) }
        }
    }

    @ViewBuilder var statusLine: some View {
        switch job.status {
        case .ready:
            Text(detailText).font(.caption).foregroundStyle(.secondary)
        case .queued:
            Text("排队中…").font(.caption).foregroundStyle(.secondary)
        case .running(let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress.fraction).frame(maxWidth: 160)
                Text(progressLabel(progress))
                    .font(.caption).foregroundStyle(isSelected ? Color.white.opacity(0.9) : .secondary)
                    .monospacedDigit().lineLimit(1)
            }
        case .done(let result):
            HStack(spacing: 6) {
                Label(doneText(result), systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(isSelected ? Color.white : Color.accentGreen).lineLimit(1)
                if let pct = result.changePercent, result.deltaBytes != 0 {
                    let smaller = result.deltaBytes < 0
                    let text = String(format: smaller ? "缩小 %.1f%%" : "增大 %.1f%%", abs(pct))
                    Text(text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isSelected ? Color.white : (smaller ? Color.accentGreen : Color.orange))
                }
            }
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(isSelected ? Color.white : Color.red).lineLimit(2).help(msg)
        case .cancelled:
            Text("已取消").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var actions: some View {
        switch job.status {
        case .queued, .running:
            Button { state.cancel(job.id) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).help("取消")
        case .done(let result):
            HStack(spacing: 10) {
                if let first = result.outputs.first {
                    Button { NSWorkspace.shared.open(first) } label: { Image(systemName: "eye") }
                        .buttonStyle(.borderless).help("打开结果")
                }
                Button { state.reveal(result.outputs) } label: { Image(systemName: "magnifyingglass.circle") }
                    .buttonStyle(.borderless).help("在 Finder 中显示")
            }
        default:
            HStack(spacing: 10) {
                Button { state.start(job.id) } label: { Image(systemName: "play.circle") }
                    .buttonStyle(.borderless).help("开始转换")
                Button { state.remove(job.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("移除")
            }
        }
    }

    var detailText: String {
        let bytes = job.inputs.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let folder = job.inputs[0].deletingLastPathComponent().lastPathComponent
        return "\(size) · \(folder)"
    }

    func progressLabel(_ p: RunProgress) -> String {
        var parts = ["\(p.stage) \(Int(p.fraction * 100))%"]
        if p.elapsedSeconds >= 1 {
            parts.append("已用 \(formatDuration(p.elapsedSeconds))")
        }
        if let eta = p.etaSeconds {
            parts.append("剩余约 \(formatDuration(eta))")
        }
        return parts.joined(separator: " · ")
    }

    private func formatDuration(_ s: Double) -> String {
        let total = Int(s.rounded())
        if total < 60 { return "\(total)秒" }
        return "\(total / 60)分\(total % 60)秒"
    }

    func doneText(_ result: ConversionResult) -> String {
        guard let first = result.outputs.first else { return "完成" }
        let sizeStr = ByteCountFormatter.string(fromByteCount: result.outputBytes, countStyle: .file)
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir)
        if isDir.boolValue {
            let n = (try? FileManager.default.contentsOfDirectory(atPath: first.path).count) ?? 0
            return "完成 · \(n) 个文件（\(sizeStr)）"
        }
        return "完成 · \(sizeStr) → \(first.lastPathComponent)"
    }
}

struct FormatBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold).monospaced())
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }
}
