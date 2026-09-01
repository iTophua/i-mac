import AppKit
import SwiftUI

/// 灵动岛根视图：闭合态 = 刘海同尺寸黑块；展开态 = 深色面板（监控紧凑指标 + 最近剪贴板）。
/// 布局按窗口尺寸自适应（闭合/展开两种 frame）。
struct NotchRootView: View {
    @ObservedObject var controllerHolder: NotchWindowController.Holder
    @ObservedObject private var collector = MetricsCollector.shared
    @ObservedObject private var clipboardMonitor = ClipboardMonitor.shared
    @State private var recentItems: [ClipboardItem] = []
    @State private var selectedTab: NotchTab = .stats

    enum NotchTab: String, CaseIterable {
        case stats = "监控"
        case clipboard = "剪贴板"
    }

    var body: some View {
        GeometryReader { geometry in
            let isExpanded = geometry.size.height > 80
            ZStack {
                if isExpanded {
                    expandedView
                        .transition(.opacity)
                } else {
                    closedPill
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isExpanded)
        }
    }

    // MARK: - 闭合态（纯黑刘海填充）

    private var closedPill: some View {
        Rectangle()
            .fill(Color.black)
    }

    // MARK: - 展开态

    private var expandedView: some View {
        VStack(spacing: 0) {
            // 顶部：刘海形状衔接区（纯黑，视觉与刘海一体）
            NotchShape()
                .fill(Color.black)
                .frame(height: 38)
                .overlay(alignment: .top) {
                    HStack(spacing: 6) {
                        Image(systemName: "circle.grid.2x2")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                        Spacer()
                        ForEach(NotchTab.allCases, id: \.self) { tab in
                            Text(tab.rawValue)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(selectedTab == tab ? .white : .white.opacity(0.45))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.white.opacity(selectedTab == tab ? 0.14 : 0)))
                                .onTapGesture { selectedTab = tab }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                }

            // 内容区
            ScrollView {
                Group {
                    switch selectedTab {
                    case .stats: statsGrid
                    case .clipboard: clipboardList
                    }
                }
                .padding(DS.Space.s3)
            }
        }
        .background(
            NotchShape()
                .fill(Color.black.opacity(0.86))
                .overlay(NotchShape().stroke(.white.opacity(0.06), lineWidth: 0.5))
        )
        .onAppear { reloadClipboard() }
        .onChange(of: clipboardMonitor.capturedCount) { _, _ in reloadClipboard() }
    }

    // MARK: - 监控紧凑指标

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DS.Space.s2) {
            notchMetric(tile: GradientTile.cpu, symbol: "cpu", title: "CPU", value: "\(Int(collector.latest.cpuUsage * 100))%")
            notchMetric(tile: GradientTile.memory, symbol: "brain", title: "内存", value: memoryText)
            notchMetric(tile: GradientTile.network, symbol: "network", title: "网速", value: "↓\(rateText(collector.latest.networkDownBytesPerSec))")
            notchMetric(tile: GradientTile.battery, symbol: "battery.100", title: "电池", value: collector.latest.batteryPercent >= 0 ? "\(Int(collector.latest.batteryPercent))%" : "—")
        }
    }

    private func notchMetric(tile: [Color], symbol: String, title: String, value: String) -> some View {
        HStack(spacing: DS.Space.s2) {
            GradientTile(systemImage: symbol, colors: tile, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.default, value: value)
            }
            Spacer()
        }
        .padding(DS.Space.s2)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
    }

    // MARK: - 最近剪贴板（点按回贴）

    private var clipboardList: some View {
        VStack(spacing: DS.Space.s1) {
            if recentItems.isEmpty {
                Text("复制点什么吧")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.vertical, 20)
            }
            ForEach(recentItems.prefix(5)) { item in
                Button {
                    PasteService.paste(item, plainTextOnly: false, blobStore: .shared)
                } label: {
                    HStack(spacing: DS.Space.s2) {
                        Image(systemName: item.type.symbolName)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.6))
                        Text(item.text ?? "图片")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                        Spacer()
                        Text(ClipboardCardView.relativeTime(item.copiedAt))
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    .padding(.horizontal, DS.Space.s2)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 数据

    private func reloadClipboard() {
        recentItems = ClipboardStore.shared.fetch(
            ClipboardStore.QueryFilter(limit: 6)
        )
    }

    private var memoryText: String {
        ByteCountFormatter.string(fromByteCount: collector.latest.memoryUsed, countStyle: .memory)
    }

    private func rateText(_ bytesPerSec: Double) -> String {
        bytesPerSec > 1_000_000
            ? String(format: "%.1fMB/s", bytesPerSec / 1_000_000)
            : String(format: "%.0fKB/s", bytesPerSec / 1000)
    }
}

/// 刘海形状：顶部方角 + 底部大圆角（与系统刘海衔接）
struct NotchShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let bottomRadius = min(20, rect.width / 4)
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        path.addLine(to: CGPoint(x: rect.width, y: rect.height - bottomRadius))
        path.addQuadCurve(
            to: CGPoint(x: rect.width - bottomRadius, y: rect.height),
            control: CGPoint(x: rect.width, y: rect.height)
        )
        path.addLine(to: CGPoint(x: bottomRadius, y: rect.height))
        path.addQuadCurve(
            to: CGPoint(x: 0, y: rect.height - bottomRadius),
            control: CGPoint(x: 0, y: rect.height)
        )
        path.closeSubpath()
        return path
    }
}
