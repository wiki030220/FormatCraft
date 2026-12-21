# FormatCraft（格转）开发进度与交接日志

## 当前阶段
- **第一期（MVP）**：已完成开发、自动化测试与 `.app` 打包签名（`build/格转.app`）。
- **第二期（扩展能力）**：六个模块均已完成代码开发。本机已安装 Calibre，EPUB 与 MOBI、AZW3 四个方向已通过双语样书实测。其余待验收项见末尾。

## 已完成功能清单（Phase 1）
- [x] 插件化引擎架构（`MediaFormat`、`ConversionOptions`、`ConversionEngine`、`EngineRegistry`）
- [x] `FFmpegEngine`：`MKV/MOV/AVI/FLV/WebM/GIF → MP4`、`视频 → GIF`（两阶段调色板 + 0–60s 裁剪）、`视频/无损音频 → MP3/M4A/WAV/FLAC`
- [x] `AppleImageEngine`：`HEIC/HEIF/WebP/AVIF/RAW/PSD/PNG/JPG/TIFF/BMP → JPG/PNG/HEIC/WebP/AVIF/TIFF`
- [x] `ApplePDFEngine`：`PDF → PNG/JPG`（逐页 & 纵向长图）、`多图 → PDF`（原尺寸 & A4）、`PDF → 基础 DOCX`
- [x] `OfficeEngines`：本机 Apple iWork（Pages/Numbers/Keynote）`Office → PDF` + 可选 LibreOffice 自动检测
- [x] 原生 macOS SwiftUI 应用：拖拽/Dock 接收、2 路并发队列、参数检查器、原生 `AVPlayerView` GIF 片段裁剪器、引擎状态设置页
- [x] `scripts/build-app.sh` 一键编译、生成图标、内置 `ffmpeg` 并 ad-hoc 签名

## 第一期验证状态
- **已验证**：`swift test --filter EngineTests`（8/8 通过，连续 3 轮 < 1s/轮）；`./scripts/build-app.sh` 与 `codesign --verify --deep --strict` 通过；GUI 实机验证 HEIC/MOV/FLAC 批量转换及 MP4 切换 GIF 裁剪器渲染无闪退。
- **待用户手工实测**：首次调用 Pages / Numbers / Keynote 将真实 `DOCX/XLSX/PPTX` 导出为 PDF 时的系统自动化授权弹窗与排版效果；真实长视频 GIF 裁剪体验。

## 变更与交接记录
- **2026-12-17（Phase 1 交付 + 3 项关键修复）**：
  - 完成第一期全部代码与 `build/格转.app` 打包；
  - 修复 `ApplePDFEngine` 中 `MediaBox` 需传 `CFData` 的问题；
  - 修复 `ProcessRunner` 改用 `terminationHandler` 消除 `waitUntilExit()` 偶发挂起；
  - 修复 `GIFTrimmerView` 改用 `AVPlayerView` 封装，彻底解决 MP4 选 GIF 时 `_AVKit_SwiftUI` 闪退；
  - 优化 `JobRow` 选中态文字对比度，以及修改目标格式后自动重置为可重新转换状态。
- **2026-12-18（多 Agent 交接准备）**：
  - 新增 `AGENTS.md`、`CLAUDE.md`、`PROGRESS.md`，完成 Git 初始提交，便于跨 Agent 工具双向接力开发。
- **2026-12-18（Phase 2 首批）**：
  - 新增纯 Swift SubtitleEngine，支持 SRT、VTT、ASS、LRC 两两互转。读取 UTF-8 或带 BOM 的 UTF-16，输出 UTF-8。按纯文本处理，舍弃样式与定位。LRC 仅记录起点，多行合并，导入时以下一时间戳为终点，末句默认 3 秒。
  - 视频新增 WebP、APNG 循环动图和 PNG、JPG 序列帧，复用原生裁剪器、分辨率和帧率设置。默认前 5 秒，最长 60 秒。序列帧按编号输出至独立目录。
  - swift test 一轮 11/11 通过，新增字幕往返、歌词时间与错误处理、动图标记与序列帧数量检查。scripts/build-app.sh 打包和签名校验通过。
- **2026-12-18（Phase 2 矢量图与图标）**：
  - 新增 VectorIconEngine，使用 AppKit 渲染静态 SVG，最长边可按原尺寸或指定 128–8192 px。PNG 保留透明背景，JPG 填白并可调画质。
  - PNG 转多尺寸 ICO（16–256 px）及 ICNS（16–1024 px，系统 iconutil），等比缩放、居中补透明边。
  - swift test 一轮 13/13 通过，含 SVG 尺寸与像素检查、ImageIO 回读两种图标的各档尺寸。Release 打包与签名校验通过。
- **2026-12-18（Phase 2 Markdown）**：
  - 新增 MarkdownEngine 和 HTML、PDF、Word 适配器，支持 MD / Markdown / MDown 与 HTML / HTM、PDF、DOCX 双向转换。Markdown 和 HTML 使用 UTF-8，无需 Pandoc 或 Office。保留原有 DOCX 转 PDF 优先级。
  - 支持常见标题、列表、引用、代码和强调。HTML 读取静态正文，DOCX 自动编号导入为项目符号。图片不嵌入，复杂表格和嵌套结构会简化。PDF 导出按 A4 分页，链接仅显示样式。PDF 导入仅提取文字层并用分隔线分页，无文字页跳过，纯扫描件提示 OCR。
  - swift test 一轮 16/16 通过，覆盖六向转换、静态网页内容过滤、中英文长文分页及纯图片 PDF。Release 打包及签名校验通过。
- **2026-12-18（Phase 2 扫描件 OCR）**：
  - macOS Vision 本地识别中英文，支持常见位图、扫描 PDF 转 UTF-8 TXT 或可搜索 PDF。多图合并可选可搜索 PDF，原普通 PDF 路径不变。动图和多页图片仅读第一帧或第一页。
  - 默认逐页复用原文字，缺少文字层的页使用 OCR。正文图片与页码文字混合时可选「重新识别全部页面」，会栅格化原页。OCR 处理的图像最长边限制为 4096 px。可搜索 PDF 重建页面，交互元素可能丢失。
  - 全量 swift test 中原有 16 项通过，2 项 OCR 测试暴露英文误识别。启用 Vision 自动语言检测后，仅复查这 2 项，均通过。覆盖中英文搜索、合成样例渲染前后像素比对、原文字层复用、强制识别、多图合并及空白输入。Release 打包与签名校验通过。
- **2026-12-18（Phase 2 电子书）**：
  - 新增 EbookEngine、EPUBReader 和 CalibreEngine。优先使用本机 ebook-convert，未安装时内置 EPUB ↔ TXT / PDF 纯文字转换。TXT 支持 UTF-8、带 BOM 的 UTF-16，生成 EPUB 3；读取时按 OPF spine 顺序提取 XHTML 正文。扫描 PDF 需先生成可搜索 PDF。
  - 设置页显示引擎状态并提供 Calibre 下载入口，安装后重启格转可启用 EPUB ↔ MOBI / AZW3。不支持 DRM 保护文件。
  - 一轮 swift test 21/21 通过，包含 EPUB 与 TXT/PDF 往返、长文本和章节顺序、Calibre 路由和替身进程参数检查。Release 打包和签名校验通过。
- **2026-12-18（Calibre 安装与实测）**：
  - 安装 Calibre 9.21.0 至 /Applications/calibre.app，安装包 SHA-256、开发者签名及 macOS 公证检查通过。
  - 使用格转 Release 核心的 EngineRegistry 自动定位 ebook-convert，双语样书 EPUB → MOBI → EPUB、EPUB → AZW3 → EPUB 各执行一次。文件头版本分别为 6、8，回转后用内置 EPUBReader 核对四段中英文内容与顺序均通过。MOBI 回转多出目录，AZW3 段间空行变化。未改应用代码，未重跑全套测试。
- **2026-12-18（视频时间轴与队列交互）**：
  - GIF、WebP、APNG、PNG/JPG 序列共用缩略图时间轴，点击定位、拖动两端或移动整段，支持放大、循环、输入秒数和重置。MP4 默认转全片，可单独开启片段导出，保留音轨，选区与动图独立且不受 60 秒限制。
  - 改目标时选中对应任务，切换格式回到设置顶部。改参数后恢复可转换状态，批量按钮显示待转换数量。取消全部不再启动排队任务，重试等待取消清理完成。
  - swift test 23/23 通过，新增选区边界与 MP4 音视频时长检查。独立预览实例使用 18 秒合成视频验证左右拖动、整段移动、播放、放大及切换 GIF。修复秒数逐字输入导致选区缩短的问题，针对性验证 12.50–17.50 秒跳转，最终 Release 打包与签名通过。
- **2026-12-21（预计大小与保存位置）**：
  - 右侧底栏按当前任务的源文件信息和输出参数即时估算体积。覆盖常用音视频、动图、序列帧、图片、图片转 PDF、PDF 转图片等，压缩格式显示经验区间，无法可靠计算时提示暂无法估算。估算不试编码。
  - 默认每次开始前选择保存目录，升级保留已有固定目录。底栏和设置同步，可改为原目录或固定目录。单任务、批量和快捷键共用保存逻辑，批量只问一次，取消不入队。每项任务入队时记录路径，同目录同名任务串行。
  - swift test 25/25 通过，Release 打包及签名通过。独立实例实测 720p 降至 480p 后区间更新，快捷键弹窗取消后仍为待转换，批量选择一个目录后同名样片分别保存为「样片.mp4」「样片 (1).mp4」。

- **2026-12-21（体积抽样与对比）**：
  - 右侧改为单个预计值、缩小或增大的百分比、原大小和容量差。裁剪任务比较完整原文件，多图合并比较输入总量。
  - 调参即时粗估，停止 450 毫秒后按目标参数在临时目录试编码。视频在当前范围抽取最多三段，常规图片按实际设置试编码，PDF 转图最多取三页。开始转换、换任务或改参数会取消旧估算。超限或抽样失败保留粗估，未支持的类型继续提示无法估算。
  - swift test 27/27 通过，打包签名通过。合成样片 MP4、GIF、JPG 序列的估算误差分别约 4%、10%、3%。独立窗口实测 3.2 MB 样片改为 480p 后抽样显示约 417 KB、缩小 87.1%、节省约 2.8 MB。

## 待验证与下一步
- 抽样结果仅供参考，尚未按大批真实素材校准。原目录和固定目录模式的跨重启体验待手工验证。
- 待实测超长视频定位、非系统支持格式手动输入、队列批量取消与快速重试。二期其余界面、真实双语字幕与播放器兼容性、序列帧导出体验仍待验证。第一期待验证事项仍保留。
- 复杂 SVG 的滤镜、字体和外部资源渲染，以及 Windows 对 ICO 的显示效果尚未实测。
- Markdown 模块待实测真实网页、Word/Pages 打开与复杂文档排版。
- OCR 尚未手工验证真实扫描件、多栏文字、倾斜页面或超长文档，首次 Vision 识别在测试环境约耗时 27 秒。
- 电子书仍待验证复杂图文书籍排版、格转界面及实体阅读器显示。内置转换不保留图片与原版式，需用真实 EPUB 和阅读器验证兼容性。
