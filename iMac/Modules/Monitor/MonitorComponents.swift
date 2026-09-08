import AppKit
import SwiftUI

/// 监控卡片：标题 → 主数值+迷你曲线 → 次级信息 → 底部动作按钮（CleanMyMac Menu 式四段结构）。
/// 点卡片主体进子面板，动作按钮就地执行。
struct MonitorCard<ActionButton: View>: View {
    let title: String
    let symbol: String
    let gradient: [Color]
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
            HStack(spacing: DS.Space.s2) {
                GradientTile(systemImage: symbol, colors: gradient, size: 34)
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
                .contentTransition(.numericText())
                .animation(.default, value: value)
            if !sparkline.isEmpty {
                Sparkline(values: Array(sparkline))
                    .frame(height: 24)
            }
            Text(secondary)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
    }
}

/// 迷你曲线（渐变面积填充 + 1.5pt 描边）
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let stepX = size.width / CGFloat(values.count - 1)
            func point(_ index: Int) -> CGPoint {
                CGPoint(
                    x: CGFloat(index) * stepX,
                    y: size.height * (1 - max(0.02, min(1, values[index])))
                )
            }

            // 面积
            var area = Path()
            area.move(to: CGPoint(x: 0, y: size.height))
            for index in 0..<values.count {
                area.addLine(to: point(index))
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.closeSubpath()

            // 曲线
            var line = Path()
            line.move(to: point(0))
            for index in 1..<values.count {
                line.addLine(to: point(index))
            }

            context.stroke(
                line,
                with: .linearGradient(
                    Gradient(colors: [Color.accentColor, Color.accentColor.opacity(0.55)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: 0)
                ),
                lineWidth: 1.5
            )
            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
        }
    }
}

/// 释放内存 sheet：列出高内存占用后台 app（排除前台），勾选一键退出。
/// 诚实实现——不做"魔法清内存"，实质是退出后台应用。
struct MemoryReleaseSheet: View {
    @ObservedObject var collector: MetricsCollector
    @Environment(\.dismiss) private var dismiss
    /// 勾选键 = appKey（同程序进程已合并，选的是整个应用）
    @State private var selectedApps: Set<String> = []

    /// 高内存后台 app（排除当前前台 App；系统守护进程不参与优雅退出，
    /// 只列 .app 应用组）
    private var candidates: [ProcessEntry] {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return collector.topProcesses
            .filter { $0.isApp && $0.mainPID != frontPID }
            .sorted { $0.memoryBytes > $1.memoryBytes }
            .prefix(10)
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
                            get: { selectedApps.contains(process.appKey) },
                            set: { isSelected in
                                if isSelected {
                                    selectedApps.insert(process.appKey)
                                } else {
                                    selectedApps.remove(process.appKey)
                                }
                            }
                        ))
                        .labelsHidden()
                        Image(nsImage: process.bundlePath.map { NSWorkspace.shared.icon(forFile: $0) }
                              ?? NSRunningApplication(processIdentifier: process.mainPID)?.icon
                              ?? NSWorkspace.shared.icon(forFile: process.executablePath))
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                        Text(process.name)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: process.memoryBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Button("取消") { dismiss() }
                Button("退出所选 (\(selectedApps.count))") {
                    quitSelected()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedApps.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380, height: 380)
    }

    private func quitSelected() {
        let chosen = collector.topProcesses.filter { selectedApps.contains($0.appKey) }
        for app in chosen {
            // 主进程匹配可能落偏（Electron 主进程 comm 是裸名）：组内逐个
            // 找第一个可解析的 GUI app 进程优雅退出
            if let running = app.pids.lazy
                .compactMap({ NSRunningApplication(processIdentifier: $0) })
                .first {
                running.terminate() // 优雅退出（quit AppleEvent）
            } else {
                // 非 app 进程走 kill（组内一并结束）
                for pid in app.pids {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/kill")
                    process.arguments = ["-TERM", "\(pid)"]
                    try? process.run()
                }
            }
        }
    }
}
