import SwiftUI
import AppKit
import FormatCraftCore

@main
struct FormatCraftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var state = AppState.shared

    var body: some Scene {
        Window("格转", id: "main") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 960, minHeight: 620)
                .tint(Color.accentGreen)
                .background(WindowCloseGuard())
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于格转") { state.showAbout = true }
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { state.showEngines = true }.keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .newItem) {
                Button("添加文件…") { state.openPanel() }.keyboardShortcut("o")
            }
            CommandGroup(after: .pasteboard) {
                Button("全选任务") { state.selectAll() }
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(state.jobs.isEmpty)
            }
            CommandMenu("转换") {
                Button("开始全部转换") { state.startAll() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!state.hasPending)
                Button("取消全部") { state.cancelAll() }
                    .keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("清除已完成") { state.clearFinished() }
                    .keyboardShortcut(.delete, modifiers: .command)
                Button("清空列表") { state.removeAll() }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 文件拖到 Dock 图标或通过「打开方式」打开
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppState.shared.add(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating { return .terminateLater }
        let state = AppState.shared
        guard state.isBusy || ProcessRunner.runningCount > 0 else { return .terminateNow }

        let alert = NSAlert()
        alert.alertStyle = .warning
        let count = state.activeCount
        alert.messageText = count > 0 ? "当前有 \(count) 个任务正在转换或排队中" : "仍有后台处理尚未完成"
        alert.informativeText = "现在退出会立即中止未完成的任务并清理临时文件，不会影响已保存的结果和源文件。"
        alert.addButton(withTitle: "继续转换")
        alert.addButton(withTitle: "取消任务并退出")
        if alert.runModal() == .alertFirstButtonReturn {
            return .terminateCancel
        }

        isTerminating = true
        Task { @MainActor in
            await state.cancelAllAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRunner.terminateAll()
    }
}

/// 拦截主窗口关闭按钮：存在活动任务时转为触发应用退出确认流程，避免直接关闭丢任务
struct WindowCloseGuard: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                context.coordinator.attach(to: window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        weak var window: NSWindow?
        weak var previousDelegate: NSWindowDelegate?

        func attach(to window: NSWindow) {
            guard self.window !== window else { return }
            self.window = window
            if window.delegate !== self {
                previousDelegate = window.delegate
                window.delegate = self
            }
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            let busy = MainActor.assumeIsolated { AppState.shared.isBusy }
            if busy {
                NSApp.terminate(nil)
                return false
            }
            return previousDelegate?.windowShouldClose?(sender) ?? true
        }
    }
}

extension Color {
    static let accentGreen = Color(red: 0.30, green: 0.62, blue: 0.24)
}
