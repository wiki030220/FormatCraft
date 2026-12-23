import SwiftUI
import AppKit
import FormatCraftCore

struct EngineSettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "通用设置"
        case save = "文件保存"
        case preferences = "转换偏好"
        case video = "视频与性能"
        case engines = "转换引擎"
        case privacy = "历史与隐私"
        case about = "关于格转"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .save: return "folder"
            case .preferences: return "wand.and.stars"
            case .video: return "cpu"
            case .engines: return "gearshape.2"
            case .privacy: return "clock.arrow.circlepath"
            case .about: return "info.circle"
            }
        }
    }

    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .general

    var body: some View {
        HStack(spacing: 0) {
            List(Tab.allCases, selection: $tab) { item in
                Label(item.rawValue, systemImage: item.icon).tag(item)
            }
            .listStyle(.sidebar)
            .frame(width: 170)

            Divider()

            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch tab {
                        case .general: generalTab
                        case .save: saveTab
                        case .preferences: preferencesTab
                        case .video: videoTab
                        case .engines: enginesTab
                        case .privacy: privacyTab
                        case .about: AboutContentView()
                        }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
            }
        }
        .frame(width: 700, height: 500)
    }

    // MARK: 通用

    var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("通用设置").font(.title3.weight(.semibold))
            Toggle("全部任务完成后发送系统通知", isOn: $state.notifyOnComplete)
            Note("存在正在转换或排队中的任务时，关闭窗口或按 ⌘Q 会弹出确认提示，避免误退出中断转换。")
        }
    }

    // MARK: 文件保存

    var saveTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("文件保存").font(.title3.weight(.semibold))
            SaveLocationPicker()
            Note("所有转换均先在独立暂存目录完成，成功后再以不覆盖的方式发布到保存位置；同名文件会自动按 (1)、(2) 编号，永远不会修改或覆盖原文件。")
        }
    }

    // MARK: 转换偏好

    var preferencesTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转换偏好").font(.title3.weight(.semibold))
            Toggle("记住各类文件的常用目标格式与转换参数", isOn: $state.rememberParameters)
            Note("按文件类别和目标格式记忆画质、分辨率、码率、DPI 等常用参数，不记忆单文件视频剪辑起止时间或特定页面 OCR 开关。")
            Button("恢复默认参数记忆") { state.resetParameterMemory() }
            Divider()
            Text("Office 转 PDF 优先引擎").font(.headline)
            Picker("Office 转 PDF", selection: $state.officePreference) {
                ForEach(OfficeEnginePreference.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            Note("使用 Apple iWork 时，格转只打开源文件的独立临时副本并在导出后关闭该副本，不会影响你已打开的其他文档。")
        }
    }

    // MARK: 视频与性能

    var videoTab: some View {
        let vtSupported = FFmpegEngine.supportsVideoToolbox(state.registry.ffmpeg.executable)
        return VStack(alignment: .leading, spacing: 14) {
            Text("视频与性能").font(.title3.weight(.semibold))
            Picker("默认 MP4 编码器", selection: $state.defaultVideoEncoder) {
                ForEach(VideoEncoderMode.allCases) { Text($0.displayName).tag($0) }
            }
            HStack(spacing: 8) {
                Image(systemName: vtSupported ? "checkmark.circle.fill" : "minus.circle")
                    .foregroundStyle(vtSupported ? Color.accentGreen : .secondary)
                Text(vtSupported ? "本机内置 FFmpeg 已检测到 h264_videotoolbox 硬件编码支持" : "当前环境未检测到 VideoToolbox 硬件编码，将使用软件编码（x264）")
                    .font(.callout)
            }
            Note("开启「自动选择」或「硬件加速」时，如遇特殊分辨率或编码失败会自动回退到软件编码（x264）。按目标体积压缩模式为保证文件大小准确性，始终使用 x264 两遍编码。")
            Divider()
            Text("并发策略：最多同时运行 \(state.maxConcurrent) 个转换任务，兼顾速度与系统响应流畅度。").font(.callout).foregroundStyle(.secondary)
        }
    }

    // MARK: 转换引擎

    var enginesTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("转换引擎").font(.title3.weight(.semibold))
            VStack(spacing: 0) {
                row("FFmpeg 7.1（内置）", "视频、动图、序列帧与音频转换", state.registry.ffmpeg.isAvailable)
                Divider()
                row("格转字幕", "SRT、ASS、VTT、LRC 互转", state.registry.subtitle.isAvailable)
                Divider()
                row("macOS ImageIO（系统）", "HEIC / WebP / AVIF / RAW / PSD 图片互转", true)
                Divider()
                row("矢量图与图标", "SVG 转 PNG / JPG、PNG 转 ICO / ICNS", state.registry.vectorIcon.isAvailable)
                Divider()
                row("macOS PDFKit（系统）", "PDF 转图片 / 长图、图片合并 PDF、基础 PDF 转 Word", true)
                Divider()
                row("Vision OCR", "图片、扫描 PDF 转 TXT / 可搜索 PDF", state.registry.ocr.isAvailable)
                Divider()
                row("格转 Markdown", "MD 与 HTML、PDF、DOCX 互转", state.registry.markdown.isAvailable)
                Divider()
                row("格转电子书", "EPUB 与 TXT、PDF 互转（纯文字）", state.registry.ebook.isAvailable)
                Divider()
                row("Calibre（可选）", "EPUB 与 MOBI、AZW3、PDF、TXT 互转", state.registry.calibre.isAvailable, missing: "未安装")
                Divider()
                row("Pages / Numbers / Keynote", "本机 Apple iWork 导出 PDF", state.registry.iwork.isAvailable)
                Divider()
                row("LibreOffice（可选）", "后台高保真 Office ↔ PDF、PDF 转 Word", state.registry.libreOffice.isAvailable, missing: "未安装")
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Button("打开「自动化」权限设置") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                }
                if !state.registry.calibre.isAvailable {
                    Link("下载 Calibre", destination: URL(string: "https://calibre-ebook.com/download_osx")!)
                }
                if !state.registry.libreOffice.isAvailable {
                    Button("下载 LibreOffice") { NSWorkspace.shared.open(URL(string: "https://www.libreoffice.org/download/download/")!) }
                }
            }
            .controlSize(.small)
        }
    }

    // MARK: 历史与隐私

    var privacyTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("历史记录与隐私").font(.title3.weight(.semibold))
            Toggle("记录转换历史（最多保留最近 100 条）", isOn: $state.recordHistory)
            Note("历史记录仅保存文件名、格式、体积与输出路径等必要元数据，不复制用户文件。清空历史不会删除任何已保存的输出文件。")
            HStack(spacing: 10) {
                Button("查看历史记录（\(state.history.count)）") {
                    dismiss()
                    state.showHistory = true
                }
                Button("清空历史记录", role: .destructive) { state.clearHistory() }
                    .disabled(state.history.isEmpty)
            }
            Divider()
            Text("本地运行与隐私").font(.headline)
            Note("格转完全在你的 Mac 本机完成所有格式转换，无需登录、不上传用户文件、不含广告或追踪。")
        }
    }

    func row(_ name: String, _ detail: String, _ ok: Bool, missing: String = "不可用") -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(ok ? Color.accentGreen : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(ok ? "就绪" : missing).font(.caption).foregroundStyle(ok ? Color.accentGreen : .secondary)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// 原生「关于格转」内容视图（同时用于设置中心与独立关于弹窗）
struct AboutContentView: View {
    @EnvironmentObject var state: AppState
    @State private var ffmpegVersion = "读取中…"

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "2"
        return "\(short)（Build \(build)）"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("格转（FormatCraft）").font(.title2.weight(.semibold))
                    Text("版本 \(appVersion)").font(.callout).foregroundStyle(.secondary)
                    Text("macOS 14+ · Apple Silicon（ARM64，含 M 系列及 A18 Pro 等芯片）")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("内置媒体引擎").font(.headline)
                Text(ffmpegVersion).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("第三方组件与许可说明").font(.headline)
                Note("• FFmpeg（内置静态二进制，含 libx264、libx265、libmp3lame、libwebp、libopus、libass 等）：遵循 GPL / LGPL 许可，许可证文件位于应用包 Contents/Resources/bin/FFMPEG-LICENSE。若面向公众正式分发，请核对 GPL/LGPL 对应源码提供义务。")
                Note("• macOS 系统框架：SwiftUI、AppKit、ImageIO、CoreGraphics、PDFKit、Vision、AVFoundation、AVKit。")
                Note("• 可选外部组件（由用户自行安装）：Apple iWork（Pages / Numbers / Keynote）、LibreOffice、Calibre。")
            }
        }
        .task {
            let ff = state.registry.ffmpeg.executable
            ffmpegVersion = await Task.detached(priority: .utility) {
                FFmpegEngine.versionSummary(ff)
            }.value
        }
    }
}

struct AboutSheetView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            AboutContentView().padding(24)
            Divider()
            HStack {
                Spacer()
                Button("好") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .frame(width: 520)
    }
}
