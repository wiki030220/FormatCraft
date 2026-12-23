import SwiftUI
import AppKit
import FormatCraftCore

struct HistoryView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("转换历史").font(.title3.weight(.semibold))
                Text("（最近 \(state.history.count) 条，仅记录元数据）").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("记录历史", isOn: $state.recordHistory).toggleStyle(.switch).controlSize(.small)
                if !state.history.isEmpty {
                    Button("清空历史") { state.clearHistory() }
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()

            if state.history.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text(state.recordHistory ? "暂无转换历史" : "已关闭历史记录").foregroundStyle(.secondary)
                    Text("清空历史不会删除你的任何输出文件。").font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(state.history) { item in
                        HistoryRow(record: item)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 680, height: 480)
    }
}

private struct HistoryRow: View {
    @EnvironmentObject var state: AppState
    let record: HistoryRecord

    private func fmtBytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(record.succeeded ? Color.accentGreen : .red)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(record.sourceName).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    FormatBadge(text: "\(record.sourceFormat.displayName) → \(record.targetFormat.displayName)")
                }
                if record.succeeded {
                    HStack(spacing: 8) {
                        Text("\(fmtBytes(record.inputBytes)) → \(fmtBytes(record.outputBytes))")
                        if let pct = record.changePercent {
                            let smaller = record.deltaBytes < 0
                            Text(smaller ? String(format: "缩小 %.1f%%", abs(pct)) : String(format: "增大 %.1f%%", abs(pct)))
                                .foregroundStyle(smaller ? Color.accentGreen : .orange)
                        }
                        Text(String(format: "耗时 %.1fs", record.elapsedSeconds))
                        Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    }
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text(record.errorMessage ?? "转换失败").font(.caption).foregroundStyle(.red).lineLimit(2)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                if record.succeeded, let first = record.outputPaths.first,
                   FileManager.default.fileExists(atPath: first) {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: first)) } label: { Image(systemName: "eye") }
                        .buttonStyle(.borderless).help("打开结果")
                    Button {
                        state.reveal(record.outputPaths.map { URL(fileURLWithPath: $0) })
                    } label: { Image(systemName: "magnifyingglass.circle") }
                        .buttonStyle(.borderless).help("在 Finder 中显示")
                }
                Button { state.reconvert(record: record) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("重新添加到队列")
                Button { state.deleteHistory(id: record.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).help("删除记录（不删文件）")
            }
        }
        .padding(.vertical, 4)
    }
}
