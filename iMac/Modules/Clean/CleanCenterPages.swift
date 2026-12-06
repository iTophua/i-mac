import AppKit
import SwiftUI

// MARK: - 格式化（Formatter 复用）

/// DateFormatter / ByteCountFormatter 构造成本不低，且都不是 Sendable：
/// 原实现在 body / computed property 里每次求值时重建，这里改成文件内的
/// static 常量 + 两个 helper 复用。只在主线程（SwiftUI 渲染）使用
private enum ConsoleFormat {
    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static let memoryBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        return formatter
    }()
}

private func formatConsoleBytes(_ bytes: Int64) -> String {
    ConsoleFormat.fileBytes.string(fromByteCount: bytes)
}

private func formatMemoryBytes(_ bytes: Int64) -> String {
    ConsoleFormat.memoryBytes.string(fromByteCount: bytes)
}

private func formatConsoleRate(_ bytesPerSec: Double) -> String {
    bytesPerSec > 1_000_000
        ? String(format: "%.1fMB/s", bytesPerSec / 1_000_000)
        : String(format: "%.0fKB/s", bytesPerSec / 1000)
}

// MARK: - 仪表盘（原主控制台的页并入清理中心）

/// 清理中心的「仪表盘」页——原独立主控制台并入（2026-12-03 定的方向：
/// 智能扫描打开的窗口就是控制台，不再有第二个窗口）。卡片是主题纸片，
/// 曲线走主题注入的模块色，浅色 / 深色自动适配。磁盘可视化页在 SpaceLens.swift

struct DashboardView: View {
    /// 仪表盘卡片最小列宽：网格用 adaptive 列，宽窗口多列、窄窗口自动减列，
    /// 始终保证同一批卡片等宽
    private static let cardMinWidth: CGFloat = 190
    /// 迷你曲线区固定高度：没有历史序列的卡（磁盘）用等高占位补上，
    /// 否则同行卡片高度参差
    private static let sparklineHeight: CGFloat = 34

    @ObservedObject var router: CleanWindowRouter
    @ObservedObject private var collector = MetricsCollector.shared

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.s3) {
                // 5 张卡走同一个网格：宽窗口多列、窄窗口自动减列，同一批卡片等宽
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: Self.cardMinWidth), spacing: DS.Space.s3)],
                    spacing: DS.Space.s3
                ) {
                    dashboardCard(
                        title: "CPU", gradient: GradientTile.cpu, symbol: "cpu",
                        value: "\(Int(collector.latest.cpuUsage * 100))%",
                        spark: collector.history.suffix(40).map(\.cpuUsage)
                    )
                    dashboardCard(
                        title: "内存", gradient: GradientTile.memory, symbol: "brain",
                        value: formatMemoryBytes(collector.latest.memoryUsed),
                        spark: collector.history.suffix(40).map { Double($0.memoryUsed) / Double(max(1, $0.memoryTotal)) }
                    )
                    dashboardCard(
                        title: "磁盘", gradient: GradientTile.storage, symbol: "internaldrive",
                        value: "\(formatConsoleBytes(collector.latest.diskFree)) 可用",
                        spark: []
                    )
                    dashboardCard(
                        title: "网络", gradient: GradientTile.network, symbol: "network",
                        value: "↓\(formatConsoleRate(collector.latest.networkDownBytesPerSec))",
                        spark: collector.history.suffix(40).map { min(1, $0.networkDownBytesPerSec / 10_000_000) }
                    )
                    dashboardCard(
                        title: "电池", gradient: GradientTile.battery, symbol: "battery.100",
                        value: collector.latest.batteryPercent >= 0 ? "\(Int(collector.latest.batteryPercent))%" : "无电池",
                        spark: collector.history.suffix(40).map { max(0, min(1, $0.batteryPercent / 100)) }
                    )
                }

                HStack(spacing: DS.Space.s3) {
                    Button {
                        // 就在本窗口内切页（与左栏菜单同一套路由）
                        withAnimation(.easeInOut(duration: 0.18)) { router.page = .smartScan }
                    } label: {
                        Label("智能扫描", systemImage: "sparkles")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background {
                                // 模块色渐变主按钮 + 同色光晕
                                Capsule()
                                    .fill(LinearGradient(colors: CMM.gradient, startPoint: .top, endPoint: .bottom))
                                    .shadow(color: CMM.halo.opacity(0.4), radius: 8, y: 3)
                            }
                    }
                    .buttonStyle(DSPressButtonStyle(scale: 0.97))

                    Button {
                        // 菜单 / 监控面板 / 这里共用同一个入口：先确认再清空
                        CleanModule.shared.confirmAndEmptyTrash()
                    } label: {
                        Label("清空废纸篓", systemImage: "trash")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(CMM.pillHover))
                    }
                    .buttonStyle(DSPressButtonStyle(scale: 0.97))
                }
                .padding(.top, DS.Space.s2)
            }
            .padding(DS.Space.s4)
        }
        // 采样的启停由 CleanModule 配对：窗口可见且停在仪表盘页才持有 2s 高频
        // 采样（页是常驻的透明度切换，onAppear/onDisappear 在这里不可靠）
    }

    private func dashboardCard(title: String, gradient: [Color], symbol: String, value: String, spark: [Double]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack {
                GradientTile(systemImage: symbol, colors: gradient, size: 30)
                Text(title).font(.caption.bold())
            }
            // 这里原先挂着数字逐位滚动（contentTransition(.numericText()) + 动画），
            // 别加回来：五张卡的数值每 2 秒跳一次，每跳 SwiftUI 都要连着几十帧
            // 重排、重画，仪表盘页开着什么都不干也要约 20% CPU；而且这页在别的
            // 页后面是常驻的，停在监控中心页时它照样在看不见的地方滚
            //（2026-12-06 探针实测）。数字直接换
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.semibold))
            // 没有序列的卡（磁盘）用等高空白占位，同行高度才不会被拉齐失败
            Group {
                if spark.isEmpty {
                    Color.clear
                } else {
                    Sparkline(values: Array(spark))
                }
            }
            .frame(height: Self.sparklineHeight)
        }
        .padding(DS.Space.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedCard(radius: DS.Radius.card)
    }
}
