import SwiftUI
import AppKit
import FormatCraftCore

struct EngineSettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置").font(.title2.weight(.semibold))
            SaveLocationPicker()
            Text("转换引擎").font(.headline)
            ScrollView {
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
                    row("Pages", "Word（DOCX）转 PDF", IWorkEngine.isInstalled("Pages"))
                    Divider()
                    row("Numbers", "Excel（XLSX）转 PDF", IWorkEngine.isInstalled("Numbers"))
                    Divider()
                    row("Keynote", "PPT（PPTX）转 PDF", IWorkEngine.isInstalled("Keynote"))
                    Divider()
                    row("LibreOffice（可选）", "后台高保真 Office ↔ PDF、PDF 转 Word", state.registry.libreOffice.isAvailable,
                        missing: "未安装")
                }
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
            }
            .frame(height: 345)

            Picker("Office 转 PDF", selection: $state.officePreference) {
                ForEach(OfficeEnginePreference.allCases) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)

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
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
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
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}
