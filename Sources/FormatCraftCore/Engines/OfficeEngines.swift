import Foundation

/// 通过 AppleScript 调用本机 Pages / Numbers / Keynote 将 Office 文档导出为 PDF
public struct IWorkEngine: ConversionEngine {
    public let id = "iwork"
    public let displayName = "Apple iWork（Pages / Numbers / Keynote）"

    public init() {}

    static func appName(for f: MediaFormat) -> String? {
        switch f {
        case .docx, .doc: return "Pages"
        case .xlsx, .xls: return "Numbers"
        case .pptx, .ppt: return "Keynote"
        default: return nil
        }
    }

    public static func isInstalled(_ app: String) -> Bool {
        FileManager.default.fileExists(atPath: "/Applications/\(app).app")
    }

    public var isAvailable: Bool { ["Pages", "Numbers", "Keynote"].contains(where: Self.isInstalled) }

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard inputs.count == 1, target == .pdf, let app = Self.appName(for: inputs[0]) else { return false }
        return Self.isInstalled(app)
    }

    static let script = """
    on run argv
        set appName to item 1 of argv
        set inFile to POSIX file (item 2 of argv) as alias
        set outHFS to (POSIX file (item 3 of argv)) as text
        with timeout of 900 seconds
            if appName is "Pages" then
                tell application "Pages"
                    set d to open inFile
                    export d to file outHFS as PDF
                    close d saving no
                end tell
            else if appName is "Numbers" then
                tell application "Numbers"
                    set d to open inFile
                    export d to file outHFS as PDF
                    close d saving no
                end tell
            else
                tell application "Keynote"
                    set d to open inFile
                    export d to file outHFS as PDF
                    close d saving no
                end tell
            end if
        end timeout
    end run
    """

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard let input = request.inputs.first, let fmt = MediaFormat.detect(input),
              let app = Self.appName(for: fmt) else { throw ConversionError.unsupported("iWork") }
        guard Self.isInstalled(app) else { throw ConversionError.engineUnavailable("未安装 \(app)") }
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName, ext: "pdf")
        progress(0.2, "使用 \(app) 导出 PDF")
        let r = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/osascript"),
                                            ["-e", Self.script, app, input.path, out.path])
        if r.status != 0 {
            try? FileManager.default.removeItem(at: out)
            if r.stderr.contains("-1743") || r.stderr.contains("Not authorized") || r.stderr.contains("不允许") {
                throw ConversionError.automationDenied(app)
            }
            throw ConversionError.failed("\(app) 导出失败：\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))")
        }
        guard FileManager.default.fileExists(atPath: out.path) else {
            throw ConversionError.failed("\(app) 没有生成 PDF，请确认文档能在 \(app) 中正常打开。")
        }
        progress(1, "完成")
        return [out]
    }
}

/// 可选：检测到 LibreOffice 时使用 soffice --headless 进行高保真转换
public struct LibreOfficeEngine: ConversionEngine {
    public let id = "libreoffice"
    public let displayName = "LibreOffice（可选）"
    public let executable: URL?

    public init(executable: URL? = LibreOfficeEngine.locate()) { self.executable = executable }

    public static func locate() -> URL? {
        let paths = ["/Applications/LibreOffice.app/Contents/MacOS/soffice",
                     "/opt/homebrew/bin/soffice", "/usr/local/bin/soffice"]
        return paths.map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public var isAvailable: Bool { executable != nil }

    public func canConvert(from inputs: [MediaFormat], to target: MediaFormat) -> Bool {
        guard isAvailable, inputs.count == 1 else { return false }
        return (inputs[0].isOffice && target == .pdf) || (inputs[0] == .pdf && target == .docx)
    }

    public func convert(_ request: ConversionRequest, progress: @escaping ProgressHandler) async throws -> [URL] {
        guard let soffice = executable, let input = request.inputs.first else {
            throw ConversionError.engineUnavailable("未安装 LibreOffice")
        }
        let tmp = try OutputLocator.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let profile = tmp.appendingPathComponent("profile", isDirectory: true)
        let outDir = tmp.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var args = ["-env:UserInstallation=\(profile.absoluteString)", "--headless", "--norestore"]
        if request.target == .docx { args += ["--infilter=writer_pdf_import", "--convert-to", "docx:MS Word 2007 XML"] }
        else { args += ["--convert-to", "pdf"] }
        args += ["--outdir", outDir.path, input.path]
        progress(0.2, "LibreOffice 转换中")
        let r = try await ProcessRunner.run(soffice, args)
        let produced = (try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)) ?? []
        guard r.status == 0, let file = produced.first else {
            throw ConversionError.failed("LibreOffice 转换失败：\(r.stderr.suffix(600))")
        }
        let out = OutputLocator.uniqueURL(in: request.outputDirectory, baseName: request.baseName,
                                          ext: request.target.outputExtension)
        try FileManager.default.moveItem(at: file, to: out)
        progress(1, "完成")
        return [out]
    }
}
