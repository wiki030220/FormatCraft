import SwiftUI
import AppKit
@preconcurrency import UserNotifications
import FormatCraftCore

struct RunProgress: Equatable, Sendable {
    var fraction: Double
    var stage: String
    var startedAt: Date

    var elapsedSeconds: Double { max(0, Date().timeIntervalSince(startedAt)) }

    /// 仅在进度 >= 5% 且已耗时 >= 1.5s 时计算剩余时间，避免早期跳动虚假数字
    var etaSeconds: Double? {
        let elapsed = elapsedSeconds
        guard fraction >= 0.05, fraction < 0.995, elapsed >= 1.5 else { return nil }
        let remaining = elapsed * (1.0 - fraction) / fraction
        return remaining.isFinite && remaining >= 1 ? remaining : nil
    }
}

struct Job: Identifiable, Equatable {
    enum Status: Equatable {
        case ready, queued(URL)
        case running(RunProgress)
        case done(ConversionResult)
        case failed(String)
        case cancelled

        var isActive: Bool {
            switch self { case .queued, .running: return true; default: return false }
        }
        var isFinished: Bool {
            switch self { case .done: return true; default: return false }
        }
        var outputs: [URL]? {
            if case .done(let result) = self { return result.outputs }
            return nil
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
    @Published var selection: Set<Job.ID> = []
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
    @Published var rememberParameters: Bool {
        didSet { UserDefaults.standard.set(rememberParameters, forKey: "rememberParameters") }
    }
    @Published var recordHistory: Bool {
        didSet { UserDefaults.standard.set(recordHistory, forKey: "recordHistory") }
    }
    @Published var notifyOnComplete: Bool {
        didSet { UserDefaults.standard.set(notifyOnComplete, forKey: "notifyOnComplete") }
    }
    @Published var defaultVideoEncoder: VideoEncoderMode {
        didSet { UserDefaults.standard.set(defaultVideoEncoder.rawValue, forKey: "defaultVideoEncoder") }
    }
    @Published var history: [HistoryRecord] = []
    @Published var notice: String?
    @Published var showEngines = false
    @Published var showHistory = false
    @Published var showAbout = false

    private(set) var registry: EngineRegistry
    private var parameterMemory = ParameterMemory()
    private let historyStore = HistoryStore()
    private var tasks: [Job.ID: (token: UUID, destination: String, task: Task<Void, Never>)] = [:]
    let maxConcurrent = 2

    private init() {
        let d = UserDefaults.standard
        let pref = OfficeEnginePreference(rawValue: d.string(forKey: "officePreference") ?? "") ?? .iWork
        officePreference = pref
        registry = EngineRegistry(officePreference: pref)
        let directory = d.string(forKey: "customDirectory").map { URL(fileURLWithPath: $0) }
        customDirectory = directory
        let previous = OutputMode(rawValue: d.string(forKey: "outputMode") ?? "")
        let saved = OutputMode(rawValue: d.string(forKey: "saveLocationMode") ?? "")
        let mode = saved ?? (previous == .custom ? .custom : .ask)
        outputMode = mode == .custom && directory == nil ? .ask : mode
        rememberParameters = d.object(forKey: "rememberParameters") as? Bool ?? true
        recordHistory = d.object(forKey: "recordHistory") as? Bool ?? true
        notifyOnComplete = d.object(forKey: "notifyOnComplete") as? Bool ?? true
        defaultVideoEncoder = VideoEncoderMode(rawValue: d.string(forKey: "defaultVideoEncoder") ?? "") ?? .auto
        if let data = d.data(forKey: "parameterMemory"),
           let mem = try? JSONDecoder().decode(ParameterMemory.self, from: data) {
            parameterMemory = mem
        }
        history = historyStore.load()
    }

    var primarySelection: Job.ID? {
        selection.count == 1 ? selection.first : nil
    }

    var selectedJobs: [Job] {
        jobs.filter { selection.contains($0.id) }
    }

    // MARK: 参数记忆

    private func persistMemory() {
        if let data = try? JSONEncoder().encode(parameterMemory) {
            UserDefaults.standard.set(data, forKey: "parameterMemory")
        }
    }

    func resetParameterMemory() {
        parameterMemory = ParameterMemory()
        UserDefaults.standard.removeObject(forKey: "parameterMemory")
        notice = "已恢复默认转换参数记忆。"
    }

    func applyRememberedOptions(for id: Job.ID, target: MediaFormat) {
        guard rememberParameters, let i = index(id), !jobs[i].status.isActive else { return }
        let remembered = parameterMemory.options(for: jobs[i].source, target: target)
        jobs[i].options = jobs[i].options.applyingCompatible(
            from: remembered, sourceCategory: jobs[i].source.category, target: target)
    }

    // MARK: 历史记录

    private func appendHistory(_ record: HistoryRecord) {
        guard recordHistory else { return }
        history.insert(record, at: 0)
        if history.count > historyStore.maxCount { history = Array(history.prefix(historyStore.maxCount)) }
        historyStore.save(history)
    }

    func deleteHistory(id: HistoryRecord.ID) {
        history.removeAll { $0.id == id }
        historyStore.save(history)
    }

    func clearHistory() {
        history.removeAll()
        historyStore.save(history)
    }

    func reconvert(record: HistoryRecord) {
        let urls = record.sourcePaths.map { URL(fileURLWithPath: $0) }
        let existing = urls.filter { FileManager.default.isReadableFile(atPath: $0.path) }
        guard !existing.isEmpty else {
            notice = "找不到原文件「\(record.sourceName)」，可能已被移动或删除。"
            return
        }
        if existing.count > 1 {
            let job = Job(inputs: existing, source: record.sourceFormat,
                          targets: [.pdf, .searchablePDF], target: record.targetFormat)
            jobs.insert(job, at: 0)
            selection = [job.id]
        } else {
            let targets = registry.targets(for: record.sourceFormat)
            guard !targets.isEmpty else { notice = "当前引擎不支持该格式。"; return }
            let target = targets.contains(record.targetFormat) ? record.targetFormat : targets[0]
            var job = Job(inputs: existing, source: record.sourceFormat, targets: targets, target: target)
            if rememberParameters {
                job.options = parameterMemory.options(for: record.sourceFormat, target: target)
            }
            jobs.insert(job, at: 0)
            selection = [job.id]
        }
        showHistory = false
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
            guard let defaultTarget = targets.first else {
                if fmt == .mobi || fmt == .azw3 { needsCalibre = true }
                skipped += 1
                continue
            }
            if jobs.contains(where: { !$0.isMerge && $0.inputs[0] == url && !$0.status.isFinished }) { continue }
            let target = (rememberParameters ? parameterMemory.preferredTarget(for: fmt, available: targets) : nil) ?? defaultTarget
            var job = Job(inputs: [url], source: fmt, targets: targets, target: target)
            if rememberParameters {
                job.options = parameterMemory.options(for: fmt, target: target)
            } else {
                job.options.videoEncoderMode = defaultVideoEncoder
            }
            jobs.append(job)
            added += 1
            if selection.isEmpty { selection = [job.id] }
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
        selection = [job.id]
    }

    // MARK: 多选与批量操作

    func selectAll() { selection = Set(jobs.map(\.id)) }

    func startSelected() {
        let targets = jobs.filter { selection.contains($0.id) && !$0.status.isActive }
        enqueue(targets)
    }

    func cancelSelected() {
        for id in selection { cancel(id) }
    }

    func removeSelected() {
        let ids = selection
        guard !ids.isEmpty else { return }
        for id in ids { cancel(id) }
        jobs.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        if selection.isEmpty, let first = jobs.first { selection = [first.id] }
    }

    /// 批量设置目标格式（仅作用于非活动且支持该目标的任务）
    @discardableResult
    func applyTarget(_ target: MediaFormat, to ids: Set<Job.ID>) -> Int {
        var count = 0
        for i in jobs.indices where ids.contains(jobs[i].id) && !jobs[i].status.isActive {
            guard jobs[i].targets.contains(target) else { continue }
            if jobs[i].target != target { jobs[i].target = target }
            count += 1
        }
        return count
    }

    /// 将模板任务的兼容参数应用到指定任务集合（不复制单文件剪辑范围，不改活动任务）
    @discardableResult
    func applyCompatible(from template: Job, to ids: Set<Job.ID>, includeTarget: Bool = true) -> Int {
        var count = 0
        for i in jobs.indices where ids.contains(jobs[i].id) && !jobs[i].status.isActive && jobs[i].id != template.id {
            if includeTarget && jobs[i].targets.contains(template.target) {
                jobs[i].target = template.target
            }
            let effectiveTarget = jobs[i].target
            let next = jobs[i].options.applyingCompatible(
                from: template.options,
                sourceCategory: jobs[i].source.category,
                target: effectiveTarget
            )
            if jobs[i].options != next { jobs[i].options = next }
            count += 1
        }
        return count
    }

    @discardableResult
    func applyToSameCategory(from template: Job) -> Int {
        let sameIDs = Set(jobs.filter { !$0.isMerge && $0.source.category == template.source.category && !$0.status.isActive }.map(\.id))
        return applyCompatible(from: template, to: sameIDs, includeTarget: true)
    }

    func applyOptions(_ mutate: (inout ConversionOptions) -> Void, to ids: Set<Job.ID>, category: FormatCategory? = nil) {
        for i in jobs.indices where ids.contains(jobs[i].id) && !jobs[i].status.isActive {
            if let category, jobs[i].source.category != category { continue }
            var copy = jobs[i].options
            mutate(&copy)
            jobs[i].options = copy
        }
    }

    // MARK: 队列

    var pendingCount: Int { jobs.lazy.filter { !$0.status.isActive && !$0.status.isFinished }.count }
    var hasPending: Bool { pendingCount > 0 }
    var isBusy: Bool { jobs.contains { $0.status.isActive } }
    var activeCount: Int { jobs.lazy.filter { $0.status.isActive }.count }
    var doneCount: Int { jobs.lazy.filter { $0.status.isFinished }.count }
    var failedCount: Int { jobs.lazy.filter { if case .failed = $0.status { return true }; return false }.count }

    var overallProgress: Double {
        guard !jobs.isEmpty else { return 0 }
        let sum = jobs.reduce(0.0) { acc, job in
            switch job.status {
            case .done: return acc + 1
            case .running(let p): return acc + p.fraction
            default: return acc
            }
        }
        return sum / Double(jobs.count)
    }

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
        let ids = Set(pending.map(\.id))
        for i in jobs.indices where ids.contains(jobs[i].id) && !jobs[i].status.isActive {
            let destination = folder ?? jobs[i].inputs[0].deletingLastPathComponent()
            if rememberParameters && !jobs[i].isMerge {
                parameterMemory.record(source: jobs[i].source, target: jobs[i].target, options: jobs[i].options)
            }
            jobs[i].status = .queued(destination)
        }
        if rememberParameters { persistMemory() }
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

    func remove(_ id: Job.ID) {
        cancel(id)
        jobs.removeAll { $0.id == id }
        selection.remove(id)
        if selection.isEmpty, let first = jobs.first { selection = [first.id] }
    }

    func clearFinished() {
        jobs.removeAll { $0.status.isFinished }
        selection = selection.filter { id in jobs.contains { $0.id == id } }
        if selection.isEmpty, let first = jobs.first { selection = [first.id] }
    }

    func removeAll() {
        cancelAll()
        jobs.removeAll()
        selection.removeAll()
    }

    func move(from: IndexSet, to: Int) { jobs.move(fromOffsets: from, toOffset: to) }

    private func pump() {
        for job in jobs {
            guard tasks.count < maxConcurrent else { break }
            guard case .queued(let folder) = job.status, tasks[job.id] == nil else { continue }
            let request = ConversionRequest(
                inputs: job.inputs, target: job.target, outputDirectory: folder,
                options: job.options,
                outputBaseName: job.isMerge ? job.inputs[0].deletingPathExtension().lastPathComponent + "_合并" : nil)
            let key = folder.resolvingSymlinksInPath().appendingPathComponent(request.baseName).path.lowercased()
            guard !tasks.values.contains(where: { $0.destination == key }) else { continue }
            run(job, request: request, destination: key)
        }
    }

    private func run(_ job: Job, request: ConversionRequest, destination: String) {
        let id = job.id
        guard let i = index(id) else { return }
        let startedAt = Date()
        jobs[i].status = .running(RunProgress(fraction: 0, stage: "准备中", startedAt: startedAt))
        let registry = self.registry
        let token = UUID()
        let inputBytes = job.inputs.reduce(Int64(0)) { $0 + OutputPublisher.totalBytes($1) }
        let sourceName = job.title
        let sourcePaths = job.inputs.map(\.path)
        let sourceFormat = job.source
        let targetFormat = job.target
        let task = Task.detached(priority: .userInitiated) {
            let status: Job.Status
            var record: HistoryRecord?
            do {
                let outputs = try await registry.convert(request) { fraction, stage in
                    Task { @MainActor in AppState.shared.updateProgress(id, token, fraction, stage) }
                }
                let outputBytes = outputs.reduce(Int64(0)) { $0 + OutputPublisher.totalBytes($1) }
                let elapsed = Date().timeIntervalSince(startedAt)
                let notes = request.notes.all
                let result = ConversionResult(
                    outputs: outputs, inputBytes: inputBytes, outputBytes: outputBytes,
                    elapsedSeconds: elapsed, notes: notes)
                status = .done(result)
                record = HistoryRecord(
                    sourceName: sourceName, sourcePaths: sourcePaths,
                    sourceFormat: sourceFormat, targetFormat: targetFormat,
                    inputBytes: inputBytes, outputBytes: outputBytes,
                    outputPaths: outputs.map(\.path), elapsedSeconds: elapsed,
                    succeeded: true, notes: notes)
            } catch is CancellationError {
                status = .cancelled
            } catch {
                if Task.isCancelled {
                    status = .cancelled
                } else {
                    let message = error.localizedDescription
                    status = .failed(message)
                    record = HistoryRecord(
                        sourceName: sourceName, sourcePaths: sourcePaths,
                        sourceFormat: sourceFormat, targetFormat: targetFormat,
                        inputBytes: inputBytes, outputBytes: 0,
                        outputPaths: [], elapsedSeconds: Date().timeIntervalSince(startedAt),
                        succeeded: false, errorMessage: message)
                }
            }
            let finalRecord = record
            await MainActor.run { AppState.shared.finish(id, status, record: finalRecord) }
        }
        tasks[id] = (token, destination, task)
    }

    private func updateProgress(_ id: Job.ID, _ token: UUID, _ f: Double, _ stage: String) {
        guard tasks[id]?.token == token, let i = index(id), case .running(let prev) = jobs[i].status else { return }
        jobs[i].status = .running(RunProgress(fraction: f, stage: stage, startedAt: prev.startedAt))
    }

    private func finish(_ id: Job.ID, _ status: Job.Status, record: HistoryRecord?) {
        tasks[id] = nil
        if let i = index(id), case .running = jobs[i].status { jobs[i].status = status }
        if let record { appendHistory(record) }
        pump()
        if !isBusy, (doneCount > 0 || failedCount > 0) {
            NSApp.requestUserAttention(.informationalRequest)
            sendCompletionNotification()
        }
    }

    private func sendCompletionNotification() {
        guard notifyOnComplete, Bundle.main.bundleIdentifier != nil else { return }
        let done = doneCount, failed = failedCount
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "格转 · 转换完成"
            content.body = failed > 0 ? "已完成 \(done) 个任务，\(failed) 个失败。" : "全部 \(done) 个任务已转换完成。"
            let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(req)
        }
    }

    func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }
}
