import AppKit
import SwiftUI

/// 监控卡片：标题 → 主数值+迷你曲线 → 次级信息 → 底部动作按钮（CleanMyMac Menu 式四段结构）。
/// 点卡片主体进子面板，动作按钮就地执行。
struct MonitorCard<ActionButton: View>: View {
    let title: String
    let symbol: String
    let value: String
    let sparkline: [Double]
    let secondary: String
    let onTap: () -> Void
    let action: () -> Void
    @ViewBuilder let actionButton: ActionButton

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onTap) {
                cardBody
            }
            .buttonStyle(.plain)

            Divider().opacity(0.4)

            Button(action: action) {
                actionButton
                    .font(.caption)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.quaternary.opacity(0.5)))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08)))
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(.tint)
                Text(title)
                    .font(.caption.bold())
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
            }
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if !sparkline.isEmpty {
                Sparkline(values: Array(sparkline))
                    .frame(height: 22)
            }
            Text(secondary)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
    }
}

/// 迷你曲线（sparkline）
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            guard !values.isEmpty else { return }
            let barWidth = size.width / CGFloat(values.count)
            for (index, value) in values.enumerated() {
                let clamped = max(0.02, min(1, value))
                let barHeight = size.height * clamped
                let rect = CGRect(
                    x: CGFloat(index) * barWidth + barWidth * 0.15,
                    y: size.height - barHeight,
                    width: barWidth * 0.7,
                    height: barHeight
                )
                let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.25)
                context.fill(path, with: .color(Color.accentColor.opacity(0.65)))
            }
        }
    }
}

/// 释放内存 sheet：列出高内存占用后台 app（排除前台），勾选一键退出。
/// 诚实实现——不做"魔法清内存"，实质是退出后台应用。
struct MemoryReleaseSheet: View {
    @ObservedObject var collector: MetricsCollector
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPIDs: Set<Int32> = []

    /// 高内存后台 app（排除当前前台 app）
    private var candidates: [ProcessEntry] {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return collector.topProcesses
            .filter { $0.pid != frontPID }
            .sorted { $0.memoryMB > $1.memoryMB }
            .prefix(8)
            .map { $0 }
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("释放内存")
                .font(.headline)
            Text("退出选中的后台应用以释放内存（前台应用与系统进程不会出现在列表）")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            List {
                ForEach(candidates) { process in
                    HStack {
                        Toggle("", isOn: Binding(
                            get: { selectedPIDs.contains(process.pid) },
                            set: { isSelected in
                                if isSelected {
                                    selectedPIDs.insert(process.pid)
                                } else {
                                    selectedPIDs.remove(process.pid)
                                }
                            }
                        ))
                        .labelsHidden()
                        Text(process.name)
                        Spacer()
                        Text(String(format: "%.0f MB", process.memoryMB))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Button("取消") { dismiss() }
                Button("退出所选 (\(selectedPIDs.count))") {
                    quitSelected()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedPIDs.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380, height: 380)
    }

    private func quitSelected() {
        for pid in selectedPIDs {
            if let app = NSRunningApplication(processIdentifier: pid) {
                app.terminate() // 优雅退出（quit AppleEvent）
            } else {
                // 非 app 进程走 kill
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/kill")
                process.arguments = ["-TERM", "\(pid)"]
                try? process.run()
            }
        }
    }
}
