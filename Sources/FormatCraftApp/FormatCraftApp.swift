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
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("添加文件…") { state.openPanel() }.keyboardShortcut("o")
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 文件拖到 Dock 图标或通过「打开方式」打开
    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppState.shared.add(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension Color {
    static let accentGreen = Color(red: 0.30, green: 0.62, blue: 0.24)
}
