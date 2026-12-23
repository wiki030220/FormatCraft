import SwiftUI
import AppKit
import FormatCraftCore

struct Job: Identifiable, Equatable {
    enum Status: Equatable {
        case ready, queued(URL)
        case running(Double, String)
        case done([URL])
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self { case .queued, .running: return true; default: return false }
        }
        var isFinished: Bool {
            switch self { case .done: return true; default: return false }
        }
    }

    let id = UUID()
    var inputs: [URL]
    var source: MediaFormat
    var targets: [MediaFormat]
    var target: MediaFormat {
        didSet { if oldValue != target && !status.isActive { status = .ready } }
    }
    var options = ConversionOptions() {
        didSet { if oldValue != options && !status.isActive { status = .ready } }
    }
    var status: Status = .ready

    var isMerge: Bool { inputs.count > 1 }
    var title: String {
        isMerge ? "合并 \(inputs.count) 张图片为 PDF" : inputs[0].lastPathComponent
    }
}

enum OutputMode: String, CaseIterable, Identifiable {
    case ask, sameFolder, custom
    var id: String { rawValue }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var jobs: [Job] = []
    @Published var selection: Job.ID?
    @Published var outputMode: OutputMode {
        didSet { UserDefaults.standard.set(outputMode.rawValue, forKey: "saveLocationMode") }
    }
    @Published var customDirectory: URL? {
        didSet { UserDefaults.standard.set(customDirectory?.path, forKey: "customDirectory") }
    }
    @Published var officePreference: OfficeEnginePreference {
        didSet {
            registry.officePreference = officePreference
            UserDefaults.standard.set(officePreference.rawValue, forKey: "officePreference")
            refreshTargets()
        }
    }
    @Published var notice: String?
    @Published var showEngines = false

    private(set) var registry: EngineRegistry
    private var tasks: [Job.ID: (token: UUID, destination: String, task: Task<Void, Never>)] = [:]
    let maxConcurrent = 2

    private init() {
        let d = UserDefaults.standard
        let pref = OfficeEnginePreference(rawValue: d.string(forKey: "officePreference") ?? "") ?? .iWork
        officePreference = pref
        registry = EngineRegistry(officePreference: pref)
        // 旧版默认保存到源目录。保留明确指定的固定目录，其余首次升级默认询问。
        let directory = d.string(forKey: "customDirectory").map { URL(fileURLWithPath: $0) }
        customDirectory = directory
        let previous = OutputMode(rawValue: d.string(forKey: "outputMode") ?? "")
        let saved = OutputMode(rawValue: d.string(forKey: "saveLocationMode") ?? "")
        let mode = saved ?? (previous == .custom ? .custom : .ask)
        outputMode = mode == .custom && directory == nil ? .ask : mode
    }

    // MARK: 添加文件

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { add(urls: panel.urls) }
    }

    private func selectFolder(initial: URL?, count: Int? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initial
        if let count {
            panel.message = count == 1 ? "选择转换结果的保存位置" : "为本次 \(count) 个任务选择保存位置"
            panel.prompt = "开始转换"
        } else {
            panel.message = "选择固定保存文件夹"
            panel.prompt = "选择"
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseOutputDirectory() {
        guard let url = selectFolder(initial: customDirectory) else { return }
        customDirectory = url
        outputMode = .custom
    }

    func add(urls: [URL]) {
        var skipped = 0, added = 0
        var needsCalibre = false
        for url in expand(urls) {
            guard let fmt = MediaFormat.detect(url) else { skipped += 1; continue }
            let targets = registry.targets(for: fmt)
            guard let first = targets.first else {
                if fmt == .mobi || fmt == .azw3 { needsCalibre = true }
                skipped += 1
                continue
            }
            if jobs.contains(where: { !$0.isMerge && $0.inputs[0] == url && !$0.status.isFinished }) { continue }
            let job = Job(inputs: [url], source: fmt, targets: targets, target: first)
            jobs.append(job)
            added += 1
            if selection == nil { selection = job.id }
        }
        if skipped > 0 {
            notice = "已跳过 \(skipped) 个暂不支持的文件" + (added > 0 ? "，添加了 \(added) 个" : "")
            if needsCalibre { notice = (notice ?? "") + "。MOBI / AZW3 需要安装 Calibre 后重新打开格转。" }
        }
    }

    private func expand(_ urls: [URL]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL {
                    if (try? f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { result.append(f) }
                }
            } else {
                result.append(url)
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func refreshTargets() {
        for i in jobs.indices where !jobs[i].isMerge {
            let t = registry.targets(for: jobs[i].source)
            jobs[i].targets = t
            if !t.contains(jobs[i].target), let f = t.first { jobs[i].target = f }
        }
    }

    // MARK: 合并为 PDF

    var mergeableImages: [Job] {
        jobs.filter { !$0.isMerge && AppleImageEngine.sources.contains($0.source) }
    }

    func mergeImagesToPDF() {
        let images = mergeableImages
        guard images.count >= 2 else { return }
        let job = Job(inputs: images.map { $0.inputs[0] }, source: images[0].source, targets: [.pdf, .searchablePDF], target: .pdf)
        jobs.insert(job, at: 0)
        selection = job.id
    }

    // MARK: 队列

    var pendingCount: Int { jobs.lazy.filter { !$0.status.isActive && !$0.status.isFinished }.count }
    var hasPending: Bool { pendingCount > 0 }
    var isBusy: Bool { jobs.contains { $0.status.isActive } }

    func index(_ id: Job.ID) -> Int? { jobs.firstIndex { $0.id == id } }

    func binding(_ id: Job.ID) -> Binding<Job>? {
        guard index(id) != nil else { return nil }
        return Binding(
            get: { [weak self] in self?.jobs.first { $0.id == id } ?? Job(inputs: [URL(fileURLWithPath: "/")], source: .pdf, targets: [], target: .pdf) },
            set: { [weak self] new in
                guard let self, let i = self.index(id) else { return }
                self.jobs[i] = new
            })
    }

    func start(_ id: Job.ID) {
        enqueue(jobs.filter { $0.id == id && !$0.status.isActive })
    }

    func startAll() {
        enqueue(jobs.filter { !$0.status.isActive && !$0.status.isFinished })
    }

    private func enqueue(_ pending: [Job]) {
        guard let first = pending.first else { return }
        let folder: URL?
        switch outputMode {
        case .ask:
            let initial = first.inputs[0].deletingLastPathComponent()
            guard let selected = selectFolder(initial: initial, count: pending.count) else { return }
            folder = selected
        case .sameFolder:
            folder = nil
        case .custom:
            guard let customDirectory else { return }
            folder = customDirectory
        }
        // 弹窗取消不入队。确认后保存当次选择，之后切换偏好不会影响队列。
        let ids = Set(pending.map(\.id))
        for i in jobs.indices where ids.contains(jobs[i].id) && !jobs[i].status.isActive {
            let destination = folder ?? jobs[i].inputs[0].deletingLastPathComponent()
            jobs[i].status = .queued(destination)
        }
        pump()
    }

    func cancel(_ id: Job.ID) {
        tasks[id]?.task.cancel()
        if let i = index(id), jobs[i].status.isActive { jobs[i].status = .cancelled }
        pump()
    }

    func cancelAll() {
        for i in jobs.indices where jobs[i].status.isActive {
            tasks[jobs[i].id]?.task.cancel()
            jobs[i].status = .cancelled
        }
    }

    /// 退出前取消所有任务并等待子进程与暂存目录清理完毕（最多等待 timeout 秒）
    func cancelAllAndWait(timeout: Duration = .seconds(4)) async {
        let runningTasks = tasks.values.map(\.task)
        cancelAll()
        ProcessRunner.terminateAll()
        guard !runningTasks.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for task in runningTasks { await task.value }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
            }
            _ = await group.next()
            group.cancelAll()
        }
        ProcessRunner.terminateAll()
    }

    var activeCount: Int { jobs.lazy.filter { $0.status.isActive }.count }

    func remove(_ id: Job.ID) {
        cancel(id)
        jobs.removeAll { $0.id == id }
        if selection == id { selection = jobs.first?.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.status.isFinished }
        if let s = selection, index(s) == nil { selection = jobs.first?.id }
    }

    func removeAll() {
        cancelAll()
        jobs.removeAll()
        selection = nil
    }

    func move(from: IndexSet, to: Int) { jobs.move(fromOffsets: from, toOffset: to) }

    private func pump() {
        // 取消后等待引擎清理输出，避免立即重试时与旧任务争用同一路径。
        for job in jobs {
            guard tasks.count < maxConcurrent else { break }
            guard case .queued(let folder) = job.status, tasks[job.id] == nil else { continue }
            let request = ConversionRequest(
                inputs: job.inputs, target: job.target, outputDirectory: folder,
                options: job.options,
                outputBaseName: job.isMerge ? job.inputs[0].deletingPathExtension().lastPathComponent + "_合并" : nil)
            // 同目录同名任务串行，让后一项在前一项落盘后再分配唯一文件名。
            let key = folder.resolvingSymlinksInPath().appendingPathComponent(request.baseName).path.lowercased()
            guard !tasks.values.contains(where: { $0.destination == key }) else { continue }
            run(job.id, request: request, destination: key)
        }
    }

    private func run(_ id: Job.ID, request: ConversionRequest, destination: String) {
        guard let i = index(id) else { return }
        jobs[i].status = .running(0, "准备中")
        let registry = self.registry
        let token = UUID()
        let task = Task.detached(priority: .userInitiated) {
            let status: Job.Status
            do {
                let outputs = try await registry.convert(request) { fraction, stage in
                    Task { @MainActor in AppState.shared.updateProgress(id, token, fraction, stage) }
                }
                status = .done(outputs)
            } catch is CancellationError {
                status = .cancelled
            } catch {
                status = Task.isCancelled ? .cancelled : .failed(error.localizedDescription)
            }
            await MainActor.run { AppState.shared.finish(id, status) }
        }
        tasks[id] = (token, destination, task)
    }

    private func updateProgress(_ id: Job.ID, _ token: UUID, _ f: Double, _ stage: String) {
        guard tasks[id]?.token == token, let i = index(id), case .running = jobs[i].status else { return }
        jobs[i].status = .running(f, stage)
    }

    private func finish(_ id: Job.ID, _ status: Job.Status) {
        tasks[id] = nil
        if let i = index(id), case .running = jobs[i].status { jobs[i].status = status }
        pump()
        if !isBusy, jobs.contains(where: { $0.status.isFinished }) { NSApp.requestUserAttention(.informationalRequest) }
    }

    func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
}
