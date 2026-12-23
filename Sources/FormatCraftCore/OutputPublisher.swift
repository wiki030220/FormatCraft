import Foundation
import Darwin

/// 安全落盘：引擎先写入与目标同卷的独立暂存目录，成功后再以「不覆盖」方式发布到保存位置。
/// - 失败或取消时只删除暂存目录，不会触碰保存位置中的任何已有文件，更不会修改源文件。
/// - 发布使用 `renamex_np(RENAME_EXCL)` 原子占位，多个任务并发输出同名文件也不会互相覆盖。
public enum OutputPublisher {
    /// 为输出目录创建暂存目录。优先放在同一卷（便于原子移动），否则退回系统临时目录。
    public static func makeStaging(near directory: URL) throws -> URL {
        let fm = FileManager.default
        if let base = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: directory, create: true) {
            let dir = base.appendingPathComponent("FormatCraft-\(UUID().uuidString)", isDirectory: true)
            if (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil { return dir }
        }
        return try OutputLocator.makeTempDirectory()
    }

    /// 生成候选名：`name.ext`、`name (1).ext`…；目录不带扩展名。
    public static func candidate(in dir: URL, stem: String, ext: String, index: Int) -> URL {
        let name = index == 0 ? stem : "\(stem) (\(index))"
        let url = dir.appendingPathComponent(name, isDirectory: ext.isEmpty)
        return ext.isEmpty ? url : url.appendingPathExtension(ext)
    }

    /// 将暂存的文件或目录发布到 `directory`，遇到同名自动编号，绝不覆盖。返回最终路径。
    public static func publish(_ staged: URL, to directory: URL) throws -> URL {
        let fm = FileManager.default
        let isDir = (try? staged.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let ext = isDir ? "" : staged.pathExtension
        let stem = isDir ? staged.lastPathComponent : staged.deletingPathExtension().lastPathComponent
        for index in 0..<10_000 {
            let target = candidate(in: directory, stem: stem, ext: ext, index: index)
            if fm.fileExists(atPath: target.path) { continue }
            let rc = staged.withUnsafeFileSystemRepresentation { src in
                target.withUnsafeFileSystemRepresentation { dst in
                    renamex_np(src!, dst!, UInt32(RENAME_EXCL))
                }
            }
            if rc == 0 { return target }
            let code = errno
            if code == EEXIST { continue }
            if code == EXDEV || code == ENOTSUP {
                // 跨卷：copyItem 在目标存在时失败，等同于独占创建。
                do {
                    try fm.copyItem(at: staged, to: target)
                    try? fm.removeItem(at: staged)
                    return target
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                } catch {
                    try? fm.removeItem(at: target)
                    throw friendly(error, writingTo: directory)
                }
            }
            throw friendly(POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO), writingTo: directory)
        }
        throw ConversionError.failed("保存位置中同名文件过多，请更换保存位置后重试。")
    }

    /// 检查保存位置是否可用。仅在父目录存在时才创建目标文件夹，避免外置硬盘断开时在系统盘误建同名路径。
    public static func prepareOutputDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: directory.path, isDirectory: &isDir) {
            guard isDir.boolValue else { throw ConversionError.failed("保存位置不是文件夹：\(directory.path)") }
        } else {
            let parent = directory.deletingLastPathComponent()
            guard fm.fileExists(atPath: parent.path) else {
                throw ConversionError.failed("保存位置不可用（可能是外置硬盘已断开）：\(directory.path)")
            }
            do { try fm.createDirectory(at: directory, withIntermediateDirectories: false) }
            catch { throw friendly(error, writingTo: directory) }
        }
        guard fm.isWritableFile(atPath: directory.path) else {
            throw ConversionError.failed("没有写入权限：\(directory.path)。请更换保存位置。")
        }
        if let free = availableBytes(at: directory), free < 64 * 1024 * 1024 {
            throw ConversionError.failed("保存位置所在磁盘空间不足（剩余 \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))），请清理后重试。")
        }
    }

    public static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let v = values?.volumeAvailableCapacityForImportantUsage, v > 0 { return v }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /// 文件或目录的实际总字节数
    public static func totalBytes(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]) else { return 0 }
        guard values.isDirectory == true else { return Int64(values.fileSize ?? 0) }
        var total: Int64 = 0
        let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let f = e?.nextObject() as? URL {
            total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func friendly(_ error: Error, writingTo directory: URL) -> Error {
        let ns = error as NSError
        let posix = (ns.domain == NSPOSIXErrorDomain ? ns.code : (ns.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap { $0.domain == NSPOSIXErrorDomain ? $0.code : nil })
        if posix == Int(ENOSPC) || ns.code == NSFileWriteOutOfSpaceError {
            return ConversionError.failed("磁盘空间不足，无法保存到 \(directory.lastPathComponent)。请清理空间后重试。")
        }
        if posix == Int(EACCES) || posix == Int(EPERM) || posix == Int(EROFS) || ns.code == NSFileWriteNoPermissionError || ns.code == NSFileWriteVolumeReadOnlyError {
            return ConversionError.failed("没有写入权限：\(directory.path)。请更换保存位置。")
        }
        if posix == Int(ENOENT) || posix == Int(ENXIO) || posix == Int(EIO) {
            return ConversionError.failed("保存位置不可用（可能是外置硬盘已断开）：\(directory.path)")
        }
        return error
    }
}

/// 引擎在转换成功时附带给用户的说明（例如为达到目标体积降低了分辨率）
public final class ConversionNotes: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    public init() {}
    public func add(_ note: String) { lock.lock(); items.append(note); lock.unlock() }
    public var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

extension ConversionError {
    /// 把子进程错误输出中的常见底层错误翻译为中文提示
    static func fromToolOutput(_ text: String, tool: String) -> ConversionError {
        let lower = text.lowercased()
        if lower.contains("no space left") { return .failed("磁盘空间不足，转换已停止。请清理空间后重试。") }
        if lower.contains("permission denied") { return .failed("没有读取或写入权限，请检查源文件和保存位置。") }
        if lower.contains("invalid data found") || lower.contains("moov atom not found") || lower.contains("could not find codec") {
            return .failed("文件已损坏或格式无法识别，请确认源文件能正常打开。")
        }
        if lower.contains("no such file") { return .failed("找不到源文件，可能已被移动、删除或外置硬盘已断开。") }
        let msg = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed("转换失败：" + (msg.isEmpty ? "\(tool) 异常退出" : String(msg.suffix(600))))
    }
}
