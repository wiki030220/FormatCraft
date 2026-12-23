import SwiftUI
import FormatCraftCore

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Group {
                    if state.jobs.isEmpty { EmptyDropView() } else { QueueView() }
                }
                .frame(minWidth: state.selection.isEmpty ? 0 : 500, maxWidth: .infinity, maxHeight: .infinity)

                if let id = state.primarySelection, let job = state.binding(id) {
                    Divider()
                    InspectorView(job: job)
                        .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
                        .id(id)
                } else if state.selection.count > 1 {
                    Divider()
                    MultiSelectionInspectorView()
                        .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
                }
            }
            Divider()
            BottomBar()
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentGreen, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentGreen.opacity(0.06))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            state.add(urls: urls)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .toolbar {
            ToolbarItemGroup {
                Button { state.openPanel() } label: { Label("添加文件", systemImage: "plus") }
                    .help("添加文件或文件夹（⌘O）")
                Button { state.showHistory = true } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }
                    .help("查看转换历史")
                Button { state.showEngines = true } label: { Label("设置", systemImage: "gearshape.2") }
                    .help("设置保存位置、参数记忆和转换引擎")
            }
        }
        .navigationTitle("格转")
        .navigationSubtitle(state.jobs.isEmpty ? "本地格式转换" : "\(state.jobs.count) 个任务")
        .sheet(isPresented: $state.showEngines) { EngineSettingsView().environmentObject(state) }
        .sheet(isPresented: $state.showHistory) { HistoryView().environmentObject(state) }
        .sheet(isPresented: $state.showAbout) { AboutSheetView().environmentObject(state) }
        .alert("提示", isPresented: Binding(get: { state.notice != nil }, set: { if !$0 { state.notice = nil } })) {
            Button("好") { state.notice = nil }
        } message: { Text(state.notice ?? "") }
    }
}

// MARK: - 空状态

struct EmptyDropView: View {
    @EnvironmentObject var state: AppState

    private let cards: [(String, String, String)] = [
        ("doc.richtext", "文档与 OCR", "PDF ↔ Office / 图片\nMD ↔ HTML / PDF / DOCX\n扫描件转文字 · EPUB"),
        ("photo.on.rectangle", "图片转换", "HEIC、WebP、SVG 转 JPG / PNG\nPNG 转 ICO / ICNS"),
        ("film", "视频转换", "MKV/MOV/AVI/WebM 转 MP4\n提取音频 · 动图 · 序列帧"),
        ("waveform", "音频与字幕", "音频转 MP3 / AAC\nSRT、ASS、VTT、LRC 互转")
    ]

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 12) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(Color.accentGreen)
                Text("拖入文件或文件夹").font(.title2.weight(.semibold))
                Text("所有转换都在本机完成，不上传云端").foregroundStyle(.secondary)
                Button("选择文件…") { state.openPanel() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [8, 5]))
            )
            .contentShape(Rectangle())
            .onTapGesture { state.openPanel() }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
                ForEach(cards, id: \.1) { icon, title, detail in
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: icon).font(.title2).foregroundStyle(Color.accentGreen)
                        Text(title).font(.headline)
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                    .padding(14)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(32)
        .frame(maxWidth: 900)
    }
}

// MARK: - 队列

struct QueueView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $state.selection) {
                ForEach($state.jobs) { $job in
                    JobRow(job: $job, isSelected: state.selection.contains(job.id)).tag(job.id)
                }
                .onMove { state.move(from: $0, to: $1) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .onDeleteCommand { state.removeSelected() }

            if state.mergeableImages.count >= 2 {
                Divider()
                HStack {
                    Image(systemName: "doc.on.doc").foregroundStyle(Color.accentGreen)
                    Text("列表中有 \(state.mergeableImages.count) 张图片，可按当前顺序合并为一个 PDF（拖动行可调整顺序）")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("合并为 PDF") { state.mergeImagesToPDF() }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
    }
}

// MARK: - 底部栏

struct BottomBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder").foregroundStyle(.secondary)
            SaveLocationPicker().labelsHidden()
            if state.isBusy {
                HStack(spacing: 8) {
                    ProgressView(value: state.overallProgress).frame(width: 90)
                    Text("已完成 \(state.doneCount)/\(state.jobs.count)" + (state.failedCount > 0 ? " · 失败 \(state.failedCount)" : ""))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            } else if state.doneCount > 0 || state.failedCount > 0 {
                Text("已完成 \(state.doneCount)" + (state.failedCount > 0 ? " · 失败 \(state.failedCount)" : ""))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            if state.jobs.contains(where: { $0.status.isFinished }) {
                Button("清除已完成") { state.clearFinished() }
            }
            if state.isBusy {
                Button("取消全部", role: .cancel) { state.cancelAll() }
            }
            Button {
                state.startAll()
            } label: {
                Label(state.pendingCount > 1 ? "转换全部（\(state.pendingCount)）" : "开始转换", systemImage: "play.fill").padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!state.hasPending)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}

struct SaveLocationPicker: View {
    @EnvironmentObject var state: AppState

    private var hint: String {
        switch state.outputMode {
        case .ask: return "开始转换前选择保存位置，批量任务只询问一次"
        case .sameFolder: return "保存到各自的原文件夹，合并结果以第一张图片为准"
        case .custom: return state.customDirectory?.path ?? "选择固定文件夹"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Picker("保存位置", selection: Binding(
                get: { state.outputMode },
                set: { mode in
                    if mode == .custom && state.customDirectory == nil {
                        state.chooseOutputDirectory()
                    } else {
                        state.outputMode = mode
                    }
                }
            )) {
                Text("每次转换前询问").tag(OutputMode.ask)
                Text("原文件所在文件夹").tag(OutputMode.sameFolder)
                Text(state.customDirectory.map { "固定文件夹：\($0.lastPathComponent)" } ?? "指定固定文件夹…")
                    .tag(OutputMode.custom)
            }
            .frame(maxWidth: 260, alignment: .leading)
            .help(hint)
            if state.outputMode == .custom {
                Button("更改…") { state.chooseOutputDirectory() }.controlSize(.small)
            }
        }
    }
}
