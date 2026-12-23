import SwiftUI
import FormatCraftCore

struct InspectorView: View {
    @EnvironmentObject var state: AppState
    @Binding var job: Job
    @State private var showImageCompare = false

    private var o: Binding<ConversionOptions> { $job.options }
    private var t: MediaFormat { job.target }
    private var locked: Bool { job.status.isActive }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                Divider()
                Group {
                    if job.source == .epub || t == .epub {
                        ebookInfo
                    } else if t == .txt || t == .searchablePDF {
                        ocrSettings
                    } else if job.source == .md || t == .md {
                        markdownInfo
                    } else if t.category == .subtitle {
                        Section2("字幕输出") {
                            Note("导出 UTF-8 纯文本字幕，原有字体、位置和特效会丢失。")
                            if t == .lrc {
                                Note("每条只保留开始时间，多行文本合并为一行。")
                            } else if job.source == .lrc {
                                Note("歌词显示至下一条时间戳，最后一句默认显示 3 秒。")
                            }
                        }
                    } else if job.source.category == .video && t.category == .image {
                        GIFTrimmerView(url: job.inputs[0], clip: o.imageClip)
                        clipSettings
                    } else if job.source == .svg {
                        Section2("SVG 转位图") {
                            Picker("最长边", selection: o.svgLongestSide) {
                                Text("原始尺寸").tag(Int?.none)
                                ForEach([128, 256, 512, 1024, 2048, 4096, 8192], id: \.self) { side in
                                    Text("\(side) px").tag(Int?.some(side))
                                }
                            }
                            if t == .jpg { qualitySlider }
                            Note(t == .png ? "按比例渲染，保留透明背景。" : "按比例渲染，透明区域填充为白色。")
                        }
                    } else if t == .ico || t == .icns {
                        Section2("多尺寸图标") {
                            Text(t == .ico ? "Windows · ICO" : "macOS · ICNS")
                            Note(t == .ico ? "包含 16、24、32、48、64、128、256 像素图标。" : "包含标准与 Retina 图标，建议使用 1024 × 1024 或更大的 PNG。")
                            Note("图片等比缩放并居中，空白区域保持透明。小图放大后可能模糊。")
                        }
                    } else if t == .mp4 {
                        if job.source.category == .video {
                            Toggle("只导出所选片段", isOn: o.trimMP4)
                                .toggleStyle(.switch).controlSize(.small)
                            if job.options.trimMP4 {
                                GIFTrimmerView(url: job.inputs[0], clip: o.mp4Clip, limit: .infinity)
                            }
                        }
                        videoSettings
                    } else if [.mp3, .m4a, .wav, .flac].contains(t) {
                        audioSettings
                    } else if job.source == .pdf && [.png, .jpg].contains(t) {
                        pdfImageSettings
                    } else if t == .pdf && !job.source.isOffice {
                        imagesToPDFSettings
                    } else if job.source.isOffice {
                        officeInfo
                    } else if t == .docx {
                        pdfToDocxInfo
                    } else {
                        imageSettings
                    }
                }
                .disabled(locked)
            }
            .padding(18)
        }
        .id(t)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            OutputSizeBar(job: job)
        }
        .background(.background.secondary)
        .sheet(isPresented: $showImageCompare) {
            ImageCompareSheet(job: job).environmentObject(state)
        }
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("转换设置").font(.headline)
            HStack {
                FormatBadge(text: job.isMerge ? "图片" : job.source.displayName)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                FormatBadge(text: t.displayName)
            }
            Text(job.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if let engine = state.registry.engine(for: job.isMerge ? [.png] : [job.source], target: t) {
                Text("引擎：\(engine.displayName)").font(.caption2).foregroundStyle(.tertiary)
            }
            let peers = state.jobs.filter { !$0.isMerge && $0.id != job.id && !$0.status.isActive && $0.source.category == job.source.category }
            if !job.isMerge && !peers.isEmpty {
                Button("应用到全部 \(job.source.category.displayName)（+\(peers.count)）") {
                    let n = state.applyToSameCategory(from: job)
                    if n > 0 { state.notice = "已将兼容的目标格式和参数应用到其余 \(n) 个\(job.source.category.displayName)任务（不影响各自剪辑片段）。" }
                }
                .controlSize(.small)
                .disabled(locked)
            }
        }
    }

    // MARK: 各类设置

    var ebookInfo: some View {
        Section2("电子书转换") {
            if state.registry.calibre.isAvailable {
                Note("使用本机 Calibre 转换。固定版式 PDF 的阅读顺序和分页可能改变。")
            } else {
                if job.source == .txt {
                    Note("支持 UTF-8 或带 BOM 的 UTF-16 文本，使用文件名作为书名。")
                } else if job.source == .pdf {
                    Note("按页提取文字生成电子书，跳过无文字的页面。扫描件请先转为可搜索 PDF。")
                } else {
                    Note("按 EPUB 阅读顺序提取正文，不包含图片、原有样式和复杂排版。")
                    if t == .pdf { Note("按 A4 纸张重新分页。") }
                }
                Note("安装 Calibre 后重新打开格转，可使用 MOBI、AZW3 与 EPUB 互转。")
            }
            Note("仅支持未受 DRM 保护的电子书。")
        }
    }

    var ocrSettings: some View {
        Section2("文字识别 · OCR") {
            Text("中文与英文 · 本机识别")
            if job.source == .pdf {
                Toggle("重新识别全部页面", isOn: o.ocrForceAllPages)
                if job.options.ocrForceAllPages {
                    Note(t == .txt ? "逐页识别画面中的文字，忽略原有文字层。" : "每页转为图片后重建文字层，适用于文字不完整或错位的 PDF。")
                } else {
                    Note("有文字的页面直接保留文字。若只能选中页码，建议开启重新识别。")
                }
            } else if job.source == .gif || job.source == .tiff {
                Note("动图或多页图片只识别第一帧或第一页。")
            }
            if t == .txt {
                Note("输出 UTF-8 纯文本，页间留空行。分栏、表格和手写内容可能需要校对。")
            } else {
                Note("在页面上添加不可见的文字层，便于搜索和复制。表单、书签和链接可能丢失。")
                if job.isMerge { Note("按列表顺序合并，每张图片占一页。") }
            }
        }
    }

    var markdownInfo: some View {
        Section2("Markdown 文档") {
            if job.source == .pdf {
                Note("按页提取文字，以分隔线标记分页。无文字层的页面会跳过，纯扫描件需先做 OCR。")
            } else if job.source == .docx {
                Note("提取正文和常见标题、强调、链接。自动编号转为项目符号，表格只保留文字，不提取图片。")
            } else if job.source == .html {
                Note("读取 UTF-8 网页的静态正文，保留常见标题、列表和链接。不执行脚本或下载图片。")
            } else {
                Note("读取 UTF-8 文本，支持标题、列表、引用和代码。图片只保留替代文字，复杂表格和嵌套排版会简化。")
                if t == .pdf { Note("按 A4 纸张自动分页，链接仅保留显示样式。") }
                if t == .docx { Note("直接生成 Word 文档，无需打开 Pages。") }
                if t == .html { Note("生成带内置样式的独立 HTML 文件。") }
            }
        }
    }

    var clipSettings: some View {
        Section2("\(t.displayName) 输出") {
            Picker("分辨率", selection: o.gifResolution) {
                Text("360p · 更小体积").tag(360)
                Text("480p · 日常分享").tag(480)
                Text("720p · 清晰优先").tag(720)
            }
            Picker("帧率", selection: o.gifFPS) {
                ForEach([10, 15, 20, 25], id: \.self) { Text("\($0) fps").tag($0) }
            }
            if t == .gif {
                Picker("色彩", selection: o.gifHighQuality) {
                    Text("细腻优先").tag(true)
                    Text("体积优先").tag(false)
                }
            } else if t == .jpg || t == .webp {
                qualitySlider
            }
            if t == .png || t == .jpg {
                Note("每帧保存为一张图片，按序号放入新文件夹。高帧率会占用更多磁盘空间。")
            } else {
                Note("导出无声循环动图，保持比例，不放大原画面。")
            }
        }
    }

    var videoSettings: some View {
        Section2("MP4（H.264 + AAC）") {
            Picker("压缩模式", selection: o.compressionMode) {
                ForEach(CompressionMode.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            if job.options.compressionMode == .targetSize {
                targetSizePicker(presets: [5, 10, 20, 50, 100])
                Note("使用两遍编码尽量将文件控制在目标体积以内，同时保留音轨。")
            } else {
                Picker("画质", selection: o.videoQuality) {
                    ForEach(VideoQuality.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("编码器", selection: o.videoEncoderMode) {
                    ForEach(VideoEncoderMode.allCases) { Text($0.displayName).tag($0) }
                }
            }
            Picker("分辨率", selection: o.maxVideoShortSide) {
                Text("保持原始").tag(Int?.none)
                Text("最高 1080p").tag(Int?.some(1080))
                Text("最高 720p").tag(Int?.some(720))
                Text("最高 480p").tag(Int?.some(480))
            }
            Note("输出兼容 QuickTime、微信、网页和剪辑软件，已开启快速启动（faststart）。")
        }
    }

    @ViewBuilder func targetSizePicker(presets: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("目标大小")
                TextField("MB", value: o.targetFileSizeMB, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                Text("MB").foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                ForEach(presets, id: \.self) { mb in
                    Button(mb < 1 ? "\(Int(mb * 1000))K" : "\(Int(mb))M") {
                        job.options.targetFileSizeMB = mb
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    var audioSettings: some View {
        Section2("音频输出") {
            if [.mp3, .m4a].contains(t) {
                Picker("比特率", selection: o.audioBitrate) {
                    Text("128 kbps · 语音").tag(128)
                    Text("192 kbps · 推荐").tag(192)
                    Text("256 kbps").tag(256)
                    Text("320 kbps · 最高").tag(320)
                }
            }
            Picker("采样率", selection: o.sampleRate) {
                Text("保持原样").tag(Int?.none)
                Text("44.1 kHz").tag(Int?.some(44100))
                Text("48 kHz").tag(Int?.some(48000))
            }
            Note(job.source.category == .video ? "从视频中提取第一条音轨，保留标题等标签。" : "保留标题、歌手、专辑等标签信息。")
        }
    }

    var qualitySlider: some View {
        VStack(alignment: .leading) {
            Text("画质 \(Int(job.options.imageQuality * 100))%")
            Slider(value: o.imageQuality, in: 0.4...1, step: 0.02)
        }
    }

    var imageSettings: some View {
        Section2("图片输出") {
            if [.jpg, .heic, .webp, .avif].contains(t) {
                Picker("压缩模式", selection: o.compressionMode) {
                    ForEach(CompressionMode.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                if job.options.compressionMode == .targetSize {
                    targetSizePicker(presets: [0.5, 1, 2, 5, 10])
                    Note("优先保持原分辨率并二分查找画质；必要时自动缩放分辨率并在结果中提示。")
                } else {
                    qualitySlider
                }
            }
            Picker("尺寸", selection: o.maxDimension) {
                Text("原始尺寸").tag(Int?.none)
                Text("最长边 3840").tag(Int?.some(3840))
                Text("最长边 1920").tag(Int?.some(1920))
                Text("最长边 1280").tag(Int?.some(1280))
            }
            Toggle("保留拍摄信息（EXIF / GPS）", isOn: o.preserveMetadata)
            if !job.isMerge {
                Button {
                    showImageCompare = true
                } label: {
                    Label("对比转换效果", systemImage: "rectangle.split.2x1")
                }
                .controlSize(.small)
            }
            Note(t == .jpg ? "透明区域会填充为白色。照片方向会自动校正。" : "照片方向会自动校正，颜色统一转换为 sRGB。")
        }
    }

    var pdfImageSettings: some View {
        Section2("PDF 转图片") {
            Picker("导出方式", selection: o.pdfLongImage) {
                Text("每页一张图片").tag(false)
                Text("拼接成一张长图").tag(true)
            }
            .pickerStyle(.radioGroup)
            Picker("清晰度", selection: o.pdfDPI) {
                Text("150 DPI · 手机浏览").tag(150)
                Text("200 DPI · 推荐").tag(200)
                Text("300 DPI · 打印级").tag(300)
            }
            if t == .jpg {
                VStack(alignment: .leading) {
                    Text("画质 \(Int(job.options.imageQuality * 100))%")
                    Slider(value: o.imageQuality, in: 0.4...1, step: 0.02)
                }
            }
            Note(job.options.pdfLongImage ? "超长文档会自动降低清晰度，避免图片过大无法打开。" : "多页 PDF 会输出到一个「文件名_页面」文件夹中。")
        }
    }

    var imagesToPDFSettings: some View {
        Section2(job.isMerge ? "合并为 PDF" : "图片转 PDF") {
            Picker("页面", selection: o.pdfFitA4) {
                Text("按图片原尺寸").tag(false)
                Text("A4 纸张（自动横竖）").tag(true)
            }
            .pickerStyle(.radioGroup)
            if job.isMerge {
                Note("共 \(job.inputs.count) 张，按添加到列表时的顺序排列：")
                ForEach(Array(job.inputs.enumerated()), id: \.offset) { i, url in
                    Text("\(i + 1). \(url.lastPathComponent)").font(.caption).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }

    var officeInfo: some View {
        Section2("Office 转 PDF") {
            Picker("优先引擎", selection: $state.officePreference) {
                ForEach(OfficeEnginePreference.allCases) { Text($0.displayName).tag($0) }
            }
            Note("使用 Apple iWork 时，首次转换 macOS 会询问是否允许格转控制 Pages / Numbers / Keynote，请点「好」。转换期间对应应用会短暂打开。")
            if !state.registry.libreOffice.isAvailable {
                Note("未检测到 LibreOffice。安装后（libreoffice.org）可在后台静默转换，复杂排版还原度更高。")
            }
        }
    }

    var pdfToDocxInfo: some View {
        Section2("PDF 转 Word") {
            if state.registry.libreOffice.isAvailable {
                Note("使用 LibreOffice 转换，会尽量保留原始排版。")
            } else {
                Note("当前为基础提取模式：提取每页文字并按页分隔，适合文字型 PDF 的二次编辑；表格、图片和多栏排版不会保留。安装 LibreOffice 可获得更好的版式还原。扫描件可先导出可搜索 PDF，再转为 Word。")
            }
        }
    }
}

struct Section2<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.subheadline.weight(.semibold))
            content
        }
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
