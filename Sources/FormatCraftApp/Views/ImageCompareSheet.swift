import SwiftUI
import AppKit
import FormatCraftCore

/// 图片转换前后效果对比窗口：支持滑块分屏、左右分屏、局部缩放与 100% 原始比例查看
struct ImageCompareSheet: View {
    let job: Job
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    enum CompareMode: String, CaseIterable, Identifiable {
        case slider = "滑块对比"
        case sideBySide = "左右分屏"
        var id: String { rawValue }
    }

    @State private var mode: CompareMode = .slider
    @State private var split: Double = 0.5
    @State private var zoom: Double = 1.0
    @State private var loading = true
    @State private var error: String?
    @State private var originalImage: NSImage?
    @State private var convertedImage: NSImage?
    @State private var origSize: CGSize = .zero
    @State private var convSize: CGSize = .zero
    @State private var origBytes: Int64 = 0
    @State private var convBytes: Int64 = 0
    @State private var notes: [String] = []

    private func fmt(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("图片效果对比").font(.title3.weight(.semibold))
                Picker("模式", selection: $mode) {
                    ForEach(CompareMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 170)

                Divider().frame(height: 16)
                Button("适应") { zoom = 1.0 }.controlSize(.small)
                Button("100%") { zoom = 2.0 }.controlSize(.small)
                Slider(value: $zoom, in: 0.5...4.0).frame(width: 110)
                Text("\(Int(zoom * 100))%").font(.caption).monospacedDigit().frame(width: 40)

                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()

            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if loading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在生成预览…").font(.callout).foregroundStyle(.secondary)
                    }
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).padding()
                } else if let orig = originalImage, let conv = convertedImage {
                    ScrollView([.horizontal, .vertical]) {
                        Group {
                            if mode == .slider {
                                SliderCompareCanvas(original: orig, converted: conv, split: $split)
                            } else {
                                HStack(spacing: 12) {
                                    VStack(spacing: 6) {
                                        Text("原图（\(job.source.displayName)）").font(.caption).foregroundStyle(.secondary)
                                        Image(nsImage: orig).resizable().scaledToFit()
                                    }
                                    VStack(spacing: 6) {
                                        Text("转换后（\(job.target.displayName)）").font(.caption).foregroundStyle(.secondary)
                                        Image(nsImage: conv).resizable().scaledToFit()
                                    }
                                }
                            }
                        }
                        .frame(width: 820 * zoom, height: 470 * zoom)
                        .padding(12)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack(spacing: 16) {
                if origSize.width > 0 {
                    Text("原图：\(Int(origSize.width))×\(Int(origSize.height)) · \(fmt(origBytes))")
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    Text("转换后：\(Int(convSize.width))×\(Int(convSize.height)) · \(fmt(convBytes))")
                    if origBytes > 0 && convBytes > 0 {
                        let delta = convBytes - origBytes
                        let pct = abs(Double(delta) / Double(origBytes) * 100)
                        let smaller = delta < 0
                        Text(delta == 0 ? "大小不变" : String(format: smaller ? "缩小 %.1f%%" : "增大 %.1f%%", pct))
                            .fontWeight(.semibold)
                            .foregroundStyle(smaller ? Color.accentGreen : .orange)
                    }
                }
                Spacer()
                if let firstNote = notes.first {
                    Text(firstNote).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
            }
            .font(.caption).monospacedDigit()
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        }
        .frame(width: 880, height: 620)
        .task { await renderPreview() }
    }

    private func renderPreview() async {
        loading = true
        error = nil
        let input = job.inputs[0]
        let registry = state.registry
        let target = job.target
        let options = job.options

        do {
            let tmp = try OutputLocator.makeTempDirectory()
            defer { try? FileManager.default.removeItem(at: tmp) }
            let req = ConversionRequest(inputs: [input], target: target, outputDirectory: tmp,
                                        options: options, outputBaseName: "compare")
            let outputs = try await registry.convert(req) { _, _ in }
            guard let outURL = outputs.first else { throw ConversionError.failed("无法生成预览图") }

            let oBytes = OutputPublisher.totalBytes(input)
            let cBytes = OutputPublisher.totalBytes(outURL)
            let oCG = try ImageLoader.loadOriented(input, maxDimension: nil)
            let cCG = try ImageLoader.loadOriented(outURL, maxDimension: nil)
            let oPreview = try ImageLoader.loadOriented(input, maxDimension: 2200)
            let cPreview = try ImageLoader.loadOriented(outURL, maxDimension: 2200)

            origBytes = oBytes
            convBytes = cBytes
            origSize = CGSize(width: oCG.width, height: oCG.height)
            convSize = CGSize(width: cCG.width, height: cCG.height)
            originalImage = NSImage(cgImage: oPreview, size: NSSize(width: oPreview.width, height: oPreview.height))
            convertedImage = NSImage(cgImage: cPreview, size: NSSize(width: cPreview.width, height: cPreview.height))
            notes = req.notes.all
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

private struct SliderCompareCanvas: View {
    let original: NSImage
    let converted: NSImage
    @Binding var split: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let x = max(0, min(w, w * split))
            ZStack {
                Image(nsImage: converted)
                    .resizable().scaledToFit()
                    .frame(width: w, height: h)
                Image(nsImage: original)
                    .resizable().scaledToFit()
                    .frame(width: w, height: h)
                    .mask(
                        HStack(spacing: 0) {
                            Rectangle().frame(width: x)
                            Spacer(minLength: 0)
                        }
                    )
                // 分隔线与抓手
                ZStack {
                    Rectangle().fill(Color.white).frame(width: 2).shadow(radius: 2)
                    Circle().fill(Color.white).frame(width: 26, height: 26).shadow(radius: 3)
                    Image(systemName: "arrow.left.and.right").font(.caption2.bold()).foregroundStyle(.black)
                }
                .position(x: x, y: h / 2)

                VStack {
                    HStack {
                        Text("原图").font(.caption2.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
                        Spacer()
                        Text("转换后").font(.caption2.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white)
                    }
                    .padding(10)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    split = max(0.02, min(0.98, value.location.x / max(w, 1)))
                }
            )
        }
    }
}
