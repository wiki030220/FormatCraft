import SwiftUI
import FormatCraftCore

/// 多选任务时的右侧检查器：展示共同可用格式、批量操作与兼容参数批量应用
struct MultiSelectionInspectorView: View {
    @EnvironmentObject var state: AppState

    private var selected: [Job] { state.selectedJobs }
    private var editable: [Job] { selected.filter { !$0.status.isActive } }
    private var ids: Set<Job.ID> { Set(editable.map(\.id)) }

    private var commonTargets: [MediaFormat] {
        guard let first = editable.first else { return [] }
        let sets = editable.dropFirst().map { Set($0.targets) }
        return first.targets.filter { target in sets.allSatisfy { $0.contains(target) } }
    }

    private var commonTarget: MediaFormat? {
        guard let first = editable.first?.target else { return nil }
        return editable.allSatisfy { $0.target == first } ? first : nil
    }

    private var allVideoToMP4: Bool {
        !editable.isEmpty && editable.allSatisfy { $0.source.category == .video && $0.target == .mp4 }
    }

    private var allVideoToAnim: Bool {
        !editable.isEmpty && editable.allSatisfy { $0.source.category == .video && $0.target.category == .image }
    }

    private var allAudioOutput: Bool {
        !editable.isEmpty && editable.allSatisfy { [.mp3, .m4a, .wav, .flac].contains($0.target) }
    }

    private var allImageOutput: Bool {
        !editable.isEmpty && editable.allSatisfy { $0.source.category == .image && $0.target.category == .image }
    }

    private var allPDFToImage: Bool {
        !editable.isEmpty && editable.allSatisfy { $0.source == .pdf && ($0.target == .png || $0.target == .jpg) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("已选中 \(selected.count) 个任务").font(.headline)
                    if editable.count < selected.count {
                        Note("其中 \(selected.count - editable.count) 个正在转换中，批量修改会自动跳过。")
                    }
                    HStack(spacing: 8) {
                        Button("开始选中") { state.startSelected() }
                            .buttonStyle(.borderedProminent)
                            .disabled(editable.isEmpty)
                        if selected.contains(where: { $0.status.isActive }) {
                            Button("取消选中") { state.cancelSelected() }
                        }
                        Button("移除", role: .destructive) { state.removeSelected() }
                    }
                    .controlSize(.small)
                }

                Divider()

                if !commonTargets.isEmpty {
                    Section2("统一目标格式") {
                        Picker("目标格式", selection: Binding(
                            get: { commonTarget },
                            set: { next in
                                if let next { state.applyTarget(next, to: ids) }
                            }
                        )) {
                            if commonTarget == nil { Text("多个格式（保持不变）").tag(MediaFormat?.none) }
                            ForEach(commonTargets) { fmt in
                                Text("全部转为 \(fmt.displayName)").tag(MediaFormat?.some(fmt))
                            }
                        }
                        .disabled(editable.isEmpty)
                    }
                } else {
                    Note("所选任务类型不同，没有共同的目标格式；你可以分别选择同类任务批量修改参数。")
                }

                if allVideoToMP4 {
                    Section2("批量 MP4 参数") {
                        Picker("画质", selection: Binding(
                            get: { editable.first?.options.videoQuality ?? .balanced },
                            set: { v in state.applyOptions({ $0.videoQuality = v }, to: ids) }
                        )) {
                            ForEach(VideoQuality.allCases) { Text($0.displayName).tag($0) }
                        }
                        Picker("分辨率", selection: Binding(
                            get: { editable.first?.options.maxVideoShortSide ?? nil },
                            set: { v in state.applyOptions({ $0.maxVideoShortSide = v }, to: ids) }
                        )) {
                            Text("保持原始").tag(Int?.none)
                            Text("最高 1080p").tag(Int?.some(1080))
                            Text("最高 720p").tag(Int?.some(720))
                            Text("最高 480p").tag(Int?.some(480))
                        }
                        Note("批量修改不会覆盖各个视频独立的剪辑起止时间。")
                    }
                } else if allVideoToAnim {
                    Section2("批量动图 / 序列参数") {
                        Picker("分辨率", selection: Binding(
                            get: { editable.first?.options.gifResolution ?? 720 },
                            set: { v in state.applyOptions({ $0.gifResolution = v }, to: ids) }
                        )) {
                            Text("360p").tag(360); Text("480p").tag(480); Text("720p").tag(720)
                        }
                        Picker("帧率", selection: Binding(
                            get: { editable.first?.options.gifFPS ?? 15 },
                            set: { v in state.applyOptions({ $0.gifFPS = v }, to: ids) }
                        )) {
                            ForEach([10, 15, 20, 25], id: \.self) { Text("\($0) fps").tag($0) }
                        }
                        Note("批量修改不会覆盖各个视频独立的剪辑片段。")
                    }
                } else if allAudioOutput {
                    Section2("批量音频参数") {
                        Picker("比特率", selection: Binding(
                            get: { editable.first?.options.audioBitrate ?? 192 },
                            set: { v in state.applyOptions({ $0.audioBitrate = v }, to: ids) }
                        )) {
                            Text("128 kbps").tag(128); Text("192 kbps").tag(192)
                            Text("256 kbps").tag(256); Text("320 kbps").tag(320)
                        }
                        Picker("采样率", selection: Binding(
                            get: { editable.first?.options.sampleRate ?? nil },
                            set: { v in state.applyOptions({ $0.sampleRate = v }, to: ids) }
                        )) {
                            Text("保持原样").tag(Int?.none)
                            Text("44.1 kHz").tag(Int?.some(44100))
                            Text("48 kHz").tag(Int?.some(48000))
                        }
                    }
                } else if allImageOutput {
                    Section2("批量图片参数") {
                        VStack(alignment: .leading) {
                            let q = editable.first?.options.imageQuality ?? 0.88
                            Text("画质 \(Int(q * 100))%")
                            Slider(value: Binding(
                                get: { editable.first?.options.imageQuality ?? 0.88 },
                                set: { v in state.applyOptions({ $0.imageQuality = v }, to: ids) }
                            ), in: 0.4...1, step: 0.02)
                        }
                        Picker("尺寸", selection: Binding(
                            get: { editable.first?.options.maxDimension ?? nil },
                            set: { v in state.applyOptions({ $0.maxDimension = v }, to: ids) }
                        )) {
                            Text("原始尺寸").tag(Int?.none)
                            Text("最长边 3840").tag(Int?.some(3840))
                            Text("最长边 1920").tag(Int?.some(1920))
                            Text("最长边 1280").tag(Int?.some(1280))
                        }
                    }
                } else if allPDFToImage {
                    Section2("批量 PDF 转图参数") {
                        Picker("清晰度", selection: Binding(
                            get: { editable.first?.options.pdfDPI ?? 200 },
                            set: { v in state.applyOptions({ $0.pdfDPI = v }, to: ids) }
                        )) {
                            Text("150 DPI").tag(150); Text("200 DPI").tag(200); Text("300 DPI").tag(300)
                        }
                        Toggle("拼接成长图", isOn: Binding(
                            get: { editable.first?.options.pdfLongImage ?? false },
                            set: { v in state.applyOptions({ $0.pdfLongImage = v }, to: ids) }
                        ))
                    }
                }
            }
            .padding(18)
        }
        .background(.background.secondary)
    }
}
