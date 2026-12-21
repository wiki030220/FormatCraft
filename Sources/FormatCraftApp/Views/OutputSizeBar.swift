import SwiftUI
import FormatCraftCore

struct OutputSizeBar: View {
    let job: Job
    @EnvironmentObject private var state: AppState
    @State private var source: SizeSource?
    @State private var loading = true

    private var estimate: SizeSource.Estimate? {
        source?.estimate(source: job.source, target: job.target, options: job.options)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        Group {
            if !job.status.isFinished {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 6) {
                        Image(systemName: "externaldrive").foregroundStyle(.secondary)
                        Text("预计大小")
                        Spacer(minLength: 2)
                        if let estimate {
                            let label = estimate.lower == estimate.upper ? "约 " + size(estimate.lower) :
                                size(estimate.lower) + " – " + size(estimate.upper)
                            Text(label).fontWeight(.semibold).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .help(estimate.detail + "。根据素材和输出参数估算，实际大小会随内容变化。")
                        } else {
                            Text(loading ? "正在读取素材…" : "暂无法估算")
                                .foregroundStyle(.secondary).font(.callout)
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                }
                .background(.regularMaterial)
            }
        }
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
    }
}
