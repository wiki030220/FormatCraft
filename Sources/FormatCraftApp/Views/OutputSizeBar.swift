import SwiftUI
import FormatCraftCore

struct OutputSizeBar: View {
    let job: Job
    @EnvironmentObject private var state: AppState
    @State private var source: SizeSource?
    @State private var loading = true
    @State private var sample: (Key, SizeSource.Estimate)?
    @State private var measuring: Key?

    private struct Key: Equatable {
        let id: UUID
        let target: MediaFormat
        let options: ConversionOptions
        let active: Bool
        let loaded: Bool
    }

    private var key: Key {
        Key(id: job.id, target: job.target, options: job.options,
            active: job.status.isActive || job.status.isFinished || state.isBusy, loaded: !loading)
    }

    private var estimate: SizeSource.Estimate? {
        if let sample, sample.0 == key { return sample.1 }
        return source?.estimate(source: job.source, target: job.target, options: job.options)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func percent(_ value: Double) -> String {
        if abs(value) < 0.1 { return "<0.1%" }
        if abs(value) < 100 && abs(value) > 99.9 { return ">99.9%" }
        return String(format: abs(value) >= 100 ? "%.0f%%" : "%.1f%%", abs(value))
    }

    private func comparison(_ estimate: SizeSource.Estimate, original: Double) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Text("预计大小").foregroundStyle(.secondary)
                if measuring == key { ProgressView().controlSize(.mini).help("正在按当前参数抽样估算") }
                Spacer(minLength: 2)
                Text("约 " + size(estimate.bytes)).fontWeight(.semibold)
                if let delta = estimate.change(from: original) {
                    let smaller = delta.bytes < 0
                    let label = delta.bytes == 0 ? "不变" : (smaller ? "缩小 " : "增大 ") + percent(delta.percent)
                    Text(label).font(.caption.weight(.semibold))
                        .foregroundStyle(delta.bytes == 0 ? Color.secondary : (smaller ? .accentGreen : .orange))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
            }
            if let delta = estimate.change(from: original) {
                HStack {
                    Text((job.isMerge ? "原文件合计 " : "原文件 ") + size(Int64(original)))
                    Spacer()
                    if delta.bytes != 0 {
                        Text((delta.bytes < 0 ? "节省约 " : "增加约 ") + size(abs(delta.bytes)))
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .help(estimate.detail + "。按完整原文件比较，实际大小可能随内容变化。")
    }

    @ViewBuilder private func completedBar(_ result: ConversionResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("实际大小").foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(size(result.outputBytes)).fontWeight(.semibold)
                if let pct = result.changePercent {
                    let smaller = result.deltaBytes < 0
                    let label = result.deltaBytes == 0 ? "不变" : (smaller ? "缩小 " : "增大 ") + percent(pct)
                    Text(label).font(.caption.weight(.semibold))
                        .foregroundStyle(result.deltaBytes == 0 ? Color.secondary : (smaller ? .accentGreen : .orange))
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
            }
            HStack {
                Text((job.isMerge ? "原文件合计 " : "原文件 ") + size(result.inputBytes))
                Spacer()
                if result.deltaBytes != 0 {
                    Text((result.deltaBytes < 0 ? "节省 " : "增加 ") + size(abs(result.deltaBytes)))
                }
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(result.notes, id: \.self) { note in
                Text(note).font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if case .done(let result) = job.status {
                completedBar(result)
                    .padding(.horizontal, 18).padding(.vertical, 10)
            } else {
                Group {
                    if let estimate, let source {
                        comparison(estimate, original: source.sourceBytes)
                    } else {
                        HStack {
                            Text("预计大小")
                            Spacer()
                            Text(loading ? "正在读取素材…" : "暂无法估算").foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
        .background(.regularMaterial)
        .task(id: job.inputs) {
            loading = true
            source = nil
            if job.source.category != .document || job.source == .pdf {
                let result = try? await SizeSource.read(job.inputs, source: job.source, ffmpeg: state.registry.ffmpeg.executable)
                guard !Task.isCancelled else { return }
                source = result
            }
            loading = false
        }
        .task(id: key, priority: .utility) {
            let request = key
            guard !request.active, let source, let estimate, estimate.lower != estimate.upper else { return }
            do {
                try await Task.sleep(for: .milliseconds(450))
                measuring = request
                defer { if measuring == request { measuring = nil } }
                let refined = try await source.sampledEstimate(inputs: job.inputs, source: job.source,
                    target: request.target, options: request.options, registry: state.registry)
                try Task.checkCancellation()
                if let refined { sample = (request, refined) }
            } catch {
                // 取消或抽样失败时，保留当前参数的即时估算。
            }
        }
    }
}
