# 格转（FormatCraft）

一款轻量、简洁、完全本地运行的 **macOS 原生多格式文件转换工具**（SwiftUI + AppKit）。

- **纯本地处理**：无需登录、不上传用户文件、无广告、无订阅。
- **原生体验**：支持拖拽文件/文件夹到窗口或 Dock 图标、多选批量队列、实时体积预估与转换前后对比。
- **开箱即用**：充分利用 macOS 原生框架（ImageIO、PDFKit、Vision OCR、AVFoundation、VideoToolbox）与 FFmpeg，覆盖视频、图片、音频、文档、字幕、OCR 与电子书。

---

## 核心功能

| 分类 | 支持格式与能力 |
| :--- | :--- |
| **视频与动图** | `MKV / MOV / AVI / FLV / WebM / GIF → MP4`（支持 `h264_videotoolbox` 硬件加速与 x264 软件回退）、视频提取 `MP3 / M4A / WAV / FLAC`、片段导出 `GIF / WebP / APNG` 及 `PNG / JPG` 序列帧；支持缩略图时间轴、展开大尺寸剪辑与逐帧步进 |
| **智能体积压缩** | MP4 支持**按目标体积压缩**（x264 两遍编码、保留音轨、自动校验并收紧码率）；`JPG / WebP / HEIC / AVIF` 支持按目标体积二分查找画质与必要缩放 |
| **图片与图标** | `HEIC / HEIF / WebP / AVIF / RAW / DNG / CR2 / PSD / PNG / JPG / TIFF / BMP` 互转；`SVG → PNG / JPG`；`PNG → ICO / ICNS` 多尺寸图标；内置**图片转换前后滑块/分屏对比预览** |
| **音频** | `FLAC / WAV / APE / ALAC / M4A / OGG / Opus → MP3 / M4A / WAV / FLAC`，支持比特率、采样率设置与元数据保留 |
| **PDF 与 Office** | `PDF → PNG / JPG`（逐页导出或纵向拼接长图、150–300 DPI）、多图合并 PDF（原尺寸 / A4）、`DOCX / XLSX / PPTX → PDF`（支持本机 Apple iWork 临时副本安全导出及可选 LibreOffice）、`PDF → DOCX` |
| **OCR 文字识别** | 基于 macOS 内置 Vision 框架中英混排识别，支持图片与扫描 PDF 转 `TXT` 或**可搜索 PDF** |
| **字幕 / Markdown / 电子书** | `SRT / ASS / VTT / LRC` 互转；`Markdown ↔ HTML / PDF / DOCX`；内置 `EPUB ↔ TXT / PDF`，安装 Calibre 后支持 `EPUB ↔ MOBI / AZW3` |
| **效率与安全** | 多选批量操作与兼容参数一键同步、参数记忆、本地转换历史（最近 100 条）、独立暂存目录 + 原子防覆盖落盘、转换中退出确认保护 |

---

## 系统要求

- **操作系统**：macOS 14.0（Sonoma）或更高版本
- **处理器架构**：Apple Silicon（ARM64），包括 M 系列芯片以及搭载 A18 Pro 的 MacBook Neo 等 Apple 芯片机型

---

## 从源码构建与运行

### 1. 准备依赖

- Xcode 15+（含 Swift 5.9+ 工具链）
- `ffmpeg`（二选一）：
  - **推荐**：通过 Homebrew 安装 `brew install ffmpeg`（应用和打包脚本会自动检测 `/opt/homebrew/bin/ffmpeg`）
  - 或将静态编译的 ARM64 `ffmpeg` 放入 `Vendor/bin/ffmpeg`（也可通过环境变量 `FORMATCRAFT_FFMPEG` 指定路径）

### 2. 运行测试

```bash
swift test --filter EngineTests
```

### 3. 打包原生 `.app` 与 `.dmg`

```bash
# 仅打包 build/格转.app（含本地 ad-hoc 签名校验）
./scripts/build-app.sh

# 打包 .app 并生成 ~/Downloads/格转-<version>-AppleSilicon.dmg
./scripts/build-dmg.sh
```

---

## 首次打开与签名说明

本项目的预构建 DMG（如有）使用本地 ad-hoc 签名，**未经过 Apple 官方公证（Notarization）**。首次从网络下载并打开时，若 macOS Gatekeeper 弹窗提示无法验证开发者：

- 请**不要**关闭系统 Gatekeeper；
- 在「访达」中右键点击 `格转.app` 选择「打开」，或在「系统设置 → 隐私与安全性」底部点击「仍要打开」即可。

---

## 许可证与第三方组件

- **FormatCraft 源码**：采用 [MIT License](LICENSE) 开源。
- **FFmpeg（外部依赖 / 打包二进制）**：本仓库源码不包含 `ffmpeg` 二进制文件。若通过 `scripts/build-app.sh` 将 GPL/LGPL 许可的 FFmpeg 及其编码库（如 `libx264`、`libx265`、`libmp3lame`、`libwebp` 等）打包并向公众分发，请自行核对并遵守 FFmpeg 及相关编码库对应的开源许可与源码提供义务（许可证参考 `Vendor/bin/FFMPEG-LICENSE`）。
- **可选外部软件**：Apple iWork（Pages / Numbers / Keynote）、LibreOffice、Calibre 均由用户按需自行安装，不包含在本仓库中。
