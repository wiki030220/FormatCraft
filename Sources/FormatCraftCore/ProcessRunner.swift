import Foundation

public enum ProcessRunner {
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: String
        public let stderr: String
    }

    /// 异步运行子进程；任务取消时终止进程。stdout 按行回调（用于解析 ffmpeg -progress）。
    public static func run(
        _ executable: URL,
        _ arguments: [String],
        currentDirectory: URL? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()

            // 在 run() 之前注册 terminationHandler，避免 NSConcreteTask.waitUntilExit() 的 RunLoop 竞态挂起
            let exitBox = ExitBox()
            process.terminationHandler = { p in
                exitBox.complete(p.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                throw error
            }
            ActiveProcesses.shared.insert(process)
            defer { ActiveProcesses.shared.remove(process) }
            if Task.isCancelled { ActiveProcesses.terminate(process) }
            // 关闭父进程持有的写端，确保子进程退出后读端必定收到 EOF
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()

            let errFuture = Task.detached(priority: .utility) { () async -> Data in
                await withCheckedContinuation { cont in
                    DispatchQueue.global(qos: .utility).async {
                        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
                        try? errPipe.fileHandleForReading.close()
                        cont.resume(returning: data)
                    }
                }
            }

            let outText: String = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    let handle = outPipe.fileHandleForReading
                    var acc = ""
                    var buffer = Data()
                    while true {
                        let chunk = handle.availableData
                        if chunk.isEmpty { break }
                        buffer.append(chunk)
                        while let nl = buffer.firstIndex(of: 0x0A) {
                            let lineData = buffer[..<nl]
                            buffer.removeSubrange(...nl)
                            var line = String(decoding: lineData, as: UTF8.self)
                            if line.hasSuffix("\r") { line.removeLast() }
                            if acc.utf8.count < 256_000 { acc += line + "\n" }
                            onStdoutLine?(line)
                        }
                    }
                    if !buffer.isEmpty {
                        let line = String(decoding: buffer, as: UTF8.self)
                        if acc.utf8.count < 256_000 { acc += line + "\n" }
                        onStdoutLine?(line)
                    }
                    try? handle.close()
                    cont.resume(returning: acc)
                }
            }

            let errData = await errFuture.value
            let status = await exitBox.wait()
            try Task.checkCancellation()
            return Output(status: status,
                          stdout: outText,
                          stderr: String(decoding: errData, as: UTF8.self))
        } onCancel: {
            ActiveProcesses.terminate(process)
        }
    }

    /// 终止所有由格转启动且仍在运行的子进程（退出应用时调用，避免遗留 FFmpeg）
    public static func terminateAll() {
        for p in ActiveProcesses.shared.snapshot() { ActiveProcesses.terminate(p) }
    }

    public static var runningCount: Int { ActiveProcesses.shared.snapshot().count }
}

final class ActiveProcesses: @unchecked Sendable {
    static let shared = ActiveProcesses()
    private let lock = NSLock()
    private var items: [ObjectIdentifier: Process] = [:]

    func insert(_ p: Process) { lock.lock(); items[ObjectIdentifier(p)] = p; lock.unlock() }
    func remove(_ p: Process) { lock.lock(); items[ObjectIdentifier(p)] = nil; lock.unlock() }
    func snapshot() -> [Process] { lock.lock(); defer { lock.unlock() }; return Array(items.values) }

    /// 先发送 SIGTERM，3 秒后仍未退出则强制结束
    static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

private final class ExitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var continuation: CheckedContinuation<Int32, Never>?

    func complete(_ code: Int32) {
        lock.lock()
        status = code
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: code)
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { cont in
            lock.lock()
            if let code = status {
                lock.unlock()
                cont.resume(returning: code)
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }
}
