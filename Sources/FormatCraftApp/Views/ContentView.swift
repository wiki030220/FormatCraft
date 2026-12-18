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
                .frame(minWidth: state.selection == nil ? 0 : 500, maxWidth: .infinity, maxHeight: .infinity)

                if let id = state.selection, let job = state.binding(id) {
                    Divider()
                    InspectorView(job: job)
                        .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
                        .id(id)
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
                Button { state.showEngines = true } label: { Label("转换引擎", systemImage: "gearshape.2") }
                    .help("查看转换引擎状态")
            }
        }
        .navigationTitle("格转")
        .navigationSubtitle(state.jobs.isEmpty ? "本地格式转换" : "\(state.jobs.count) 个任务")
        .sheet(isPresented: $state.showEngines) { EngineSettingsView().environmentObject(state) }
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
                    JobRow(job: $job, isSelected: state.selection == job.id).tag(job.id)
                }
                .onMove { state.move(from: $0, to: $1) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: false))
            .onDeleteCommand { if let s = state.selection { state.remove(s) } }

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
            Picker("保存到", selection: $state.outputMode) {
                Text("原文件所在文件夹").tag(OutputMode.sameFolder)
                Text(state.customDirectory?.lastPathComponent ?? "自定义文件夹…").tag(OutputMode.custom)
            }
            .labelsHidden()
            .frame(maxWidth: 240, alignment: .leading)
            .help(state.outputMode == .custom ? state.customDirectory?.path ?? "选择保存位置" : "每个结果保存到各自的原文件夹")
            .onChange(of: state.outputMode) { _, mode in
                if mode == .custom && state.customDirectory == nil { state.chooseOutputDirectory() }
                if mode == .custom && state.customDirectory == nil { state.outputMode = .sameFolder }
            }
            if state.outputMode == .custom {
                Button("更改…") { state.chooseOutputDirectory() }.controlSize(.small)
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
