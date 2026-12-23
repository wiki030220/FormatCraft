# FormatCraft（格转）— Agent 协作与开发指南

**格转（FormatCraft）** 是一款原生 macOS SwiftUI（Apple Silicon / macOS 14+）本地多格式文件转换工具。本项目会在多个 AI 编程 Agent 之间接力开发，开始任何修改前请先阅读本文件与 [PROGRESS.md](PROGRESS.md)，并用 `git log -n 5` / `git status` 确认最新状态。

## 1. 工程结构

```
FormatCraft/
├── Package.swift                           # SwiftPM 工程（3 个 Target）
├── Sources/
│   ├── FormatCraftCore/                    # 纯核心层（可独立 swift test，不依赖 SwiftUI）
│   │   ├── MediaFormat.swift               # 格式枚举、扩展名识别、分类
│   │   ├── ConversionModels.swift          # ConversionOptions / Request / Engine 协议 / OutputLocator
│   │   ├── ProcessRunner.swift             # 异步子进程执行器（支持取消与实时行回调）
│   │   ├── EngineRegistry.swift            # 引擎注册表、路由优先级与推荐目标格式
│   │   └── Engines/
│   │       ├── FFmpegEngine.swift          # 内置 FFmpeg 7.1：视频↔MP4、视频→GIF/音频、音频互转
│   │       ├── AppleImageEngine.swift      # ImageIO + CoreGraphics（WebP 编码借助 FFmpeg libwebp）
│   │       ├── ApplePDFEngine.swift        # PDFKit：PDF→图片/长图、多图→PDF、基础 PDF→DOCX
│   │       └── OfficeEngines.swift         # IWorkEngine（Pages/Numbers/Keynote）+ LibreOfficeEngine
│   └── FormatCraftApp/                     # macOS SwiftUI 界面层
│       ├── FormatCraftApp.swift            # App 入口、菜单快捷键、Dock/打开方式接入
│       ├── AppState.swift                  # 任务队列、2 路并发调度、偏好持久化
│       └── Views/
│           ├── ContentView.swift           # 拖拽区、队列列表、合并 PDF 提示、底部栏
│           ├── JobRow.swift                # 单任务行、状态与快捷操作
│           ├── InspectorView.swift         # 右侧参数面板（按输入/输出格式动态切换）
│           ├── GIFTrimmerView.swift        # 原生视频预览 + GIF 起止时间裁剪器
│           └── EngineSettingsView.swift    # 引擎就绪状态与 Office 优先引擎切换
├── Tests/FormatCraftCoreTests/
│   └── EngineTests.swift                   # 端到端合成素材自动化测试
├── Resources/Info.plist                    # Bundle 配置、支持拖入的文件类型与自动化权限文案
├── Vendor/bin/                             # 本地预置的静态 ARM64 ffmpeg 7.1（ffmpeg 本身已 gitignore）
└── scripts/
    ├── make-icon.swift                     # 生成 1024px 应用图标
    └── build-app.sh                        # Release 编译 + 组装 build/格转.app + ad-hoc 签名
```

## 2. 常用命令

```bash
# 运行核心引擎测试（全部在临时目录生成素材，耗时 < 2s）
swift test --filter EngineTests

# 调试编译
swift build

# 编译并打包可双击运行的 build/格转.app（含内置 ffmpeg 与签名校验）
./scripts/build-app.sh

# 编译并生成分享用 DMG（输出至 ~/Downloads/格转-<version>-AppleSilicon.dmg）
./scripts/build-dmg.sh
```

> 注意：`Vendor/bin/ffmpeg`（49 MB ARM64 静态二进制）已在 `.gitignore` 中忽略，请勿删除或提交大二进制到 Git。

## 3. 已知坑与架构约束（务必遵守，避免回归）

1. **禁止使用 SwiftUI 的 `AVKit.VideoPlayer`**：在 SwiftPM 打包的应用中，`VideoPlayer` 会链接 `_AVKit_SwiftUI` 并在运行时触发 `getSuperclassMetadata` `SIGABRT` 闪退。视频预览必须继续使用 `GIFTrimmerView.swift` 中的 `NativeVideoPlayerView`（通过 `NSViewRepresentable` 直接封装 `AVKit.AVPlayerView`）。
2. **禁止在 `ProcessRunner` 中调用 `Process.waitUntilExit()`**：macOS `NSConcreteTask.waitUntilExit()` 在后台线程存在 RunLoop 竞态挂起问题。必须保持「`run()` 前注册 `terminationHandler` + 立即关闭父进程持有的 pipe 写端」的现有实现。
3. **`CGContext.beginPDFPage` 的 `MediaBox` 必须传 `CFData`**：不要传 `NSValue(rect:)`，否则页面尺寸会静默回退成默认 Letter（612×792）。
4. **严格分离核心与 UI**：新增转换能力应先在 `FormatCraftCore/Engines/` 实现 `ConversionEngine` 协议、在 `EngineRegistry` 注册，并在 `EngineTests.swift` 补齐自动化测试，再在 `FormatCraftApp` 补充检查器参数 UI。
5. **选中态对比度**：macOS 列表选中行为系统蓝底，行内自定义彩色状态文字需适配 `isSelected` 高对比度（参见 `JobRow.swift`）。

## 4. 第二期规划（增量扩展方向）

第一期 4 大高频场景（PDF ↔ Office/图片、HEIC/WebP ↔ JPG/PNG、视频 → MP4/MP3/GIF、无损音频 → MP3）已完成。后续按需扩展以下模块：
- **字幕互转**：`SRT ↔ ASS / VTT / LRC`（建议纯 Swift 解析/生成器 `SubtitleEngine`）
- **视频扩展**：`视频 → WebP / APNG / PNG-JPG 序列帧`（复用 `FFmpegEngine`）
- **矢量图与图标**：`SVG → PNG/JPG`、`PNG → ICO/ICNS`（可利用 macOS `ImageIO` / `WebKit`）
- **Markdown 互转**：`MD ↔ HTML / PDF / DOCX`
- **扫描件 OCR**：基于 macOS 内置 `Vision` 框架（`VNRecognizeTextRequest`，中英混排）实现 `扫描 PDF / 图片 → TXT / 可搜索 PDF`
- **电子书互转**：`EPUB ↔ MOBI / AZW3 / PDF / TXT`（优先对接本机 Calibre `ebook-convert` 适配器，原生支持基础 `EPUB ↔ TXT`）

## 5. 多 Agent 接力规范

每次完成一个功能或修复后，请：
1. 运行 `swift test` 并（若改动 UI/打包）运行 `./scripts/build-app.sh` 验证；
2. 更新 [PROGRESS.md](PROGRESS.md) 中的「变更记录」与「待验证/下一步」；
3. 做一次清晰的小粒度 `git commit`，不要留下未说明的脏工作区。
