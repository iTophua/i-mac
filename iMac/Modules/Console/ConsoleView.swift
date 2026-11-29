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

/// 主控制台：侧栏导航（仪表盘/智能扫描/卸载器/磁盘可视化），CleanMyMac 式骨架。
struct ConsoleView: View {
    enum Page: String, Hashable {
        case dashboard = "仪表盘"
        case smartScan = "智能扫描"
        case uninstaller = "卸载器"
        case spaceLens = "磁盘可视化"
    }

    /// 当前页由模块持有的路由决定（命令定位写它），视图重建后仍停在用户最后所在页
    @ObservedObject var router: ConsoleRouter

    init(router: ConsoleRouter) {
        self.router = router
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $router.page) {
                Label("仪表盘", systemImage: "gauge.with.dots.needle.50percent")
                    .tag(Page.dashboard)
                Label("智能扫描", systemImage: "sparkles")
                    .tag(Page.smartScan)
                Label("卸载器", systemImage: "trash.square")
                    .tag(Page.uninstaller)
                Label("磁盘可视化", systemImage: "chart.pie")
                    .tag(Page.spaceLens)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 170)
        } detail: {
            switch router.page {
            case .dashboard:
                DashboardView()
            case .smartScan:
                CleanScanView(scanner: CleanScanner(), router: CleanWindowRouter())
            case .uninstaller:
                // 与清理中心「应用卸载」是同一个面板
                UninstallPaneHost()
            case .spaceLens:
                SpaceLensView(router: router)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
    }
}

// MARK: - 仪表盘

struct DashboardView: View {
    /// 仪表盘卡片最小列宽：网格用 adaptive 列，宽窗口多列、窄窗口自动减列，
    /// 始终保证同一批卡片等宽
    private static let cardMinWidth: CGFloat = 190
    /// 迷你曲线区固定高度：没有历史序列的卡（磁盘）用等高占位补上，
    /// 否则同行卡片高度参差
    private static let sparklineHeight: CGFloat = 34

    @ObservedObject private var collector = MetricsCollector.shared

    var body: some View {
        ScrollView {
            VStack(spacing: DS.Space.s3) {
                // 5 张卡走同一个网格：原来上下两行各是一个 HStack +
                // .frame(maxWidth: .infinity)，两行列宽互不相干（3 张 vs 2 张），
                // 同一张卡在两行里宽度完全不同。网格列宽统一后上下行对齐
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
                        CleanModule.shared.openScanWindowPublic()
                    } label: {
                        Label("智能扫描", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)

                    Button {
                        // 菜单 / 监控面板 / 这里共用同一个入口：先确认再清空
                        CleanModule.shared.confirmAndEmptyTrash()
                    } label: {
                        Label("清空废纸篓", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                }
                .padding(.top, DS.Space.s2)
            }
            .padding(DS.Space.s4)
        }
        .navigationTitle("仪表盘")
        // 采样的启停由 ConsoleModule 按窗口开关配对：这里的 onDisappear 在窗口
        // 关闭时不会触发，原先加上的消费者永远还不掉，2s 高频采样一直跑
    }

    private func dashboardCard(title: String, gradient: [Color], symbol: String, value: String, spark: [Double]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack {
                GradientTile(systemImage: symbol, colors: gradient, size: 30)
                Text(title).font(.caption.bold())
            }
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .contentTransition(.numericText())
                .dsAnimate(.default, value: value)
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
        .cardChrome()
    }
}

// MARK: - 磁盘可视化

struct SpaceLensView: View {
    /// 树图命中检测的具名坐标空间（见 body 内 coordinateSpace 注释）
    private static let treemapSpace = "spaceLens.treemap"

    @ObservedObject var router: ConsoleRouter
    @StateObject private var viewModel = LensViewModel()
    @State private var selectedNode: LensViewModel.Node?
    @State private var treemapLayout: [(node: LensViewModel.Node, rect: CGRect)] = []

    var body: some View {
        VStack(spacing: 0) {
            // 工具栏：目录选择 + 面包屑 + 所选项操作
            HStack(spacing: DS.Space.s2) {
                Button {
                    chooseDirectory()
                } label: {
                    Label("选择目录…", systemImage: "folder")
                }

                if !viewModel.breadcrumbs.isEmpty {
                    Button {
                        viewModel.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回上一级目录")
                    .accessibilityHint("回到 \(viewModel.breadcrumbs.dropLast().last?.name ?? "根目录")")
                    Text(viewModel.current?.name ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let selected = selectedNode {
                    Text("\(selected.name) · \(formatConsoleBytes(selected.sizeBytes))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        viewModel.trash(selected)
                        selectedNode = nil
                    } label: {
                        Label("移到废纸篓", systemImage: "trash")
                    }
                    .controlSize(.small)
                }
            }
            .padding(DS.Space.s2)
            Divider()

            Group {
                switch viewModel.phase {
                case .idle:
                    ContentUnavailableView(
                        "选择一个目录开始",
                        systemImage: "chart.pie",
                        description: Text("可视化目录的磁盘占用，点击方块逐层下钻，右上方清理所选")
                    )
                case .scanning(let name):
                    VStack(spacing: DS.Space.s2) {
                        ProgressView()
                        // 秒数直接引用扫描侧的时间预算常量，避免文案与实际兜底各写一份
                        Text("正在扫描 \(name)…（最多 \(Int(LensViewModel.scanTimeBudget)) 秒）")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .done:
                    if let node = viewModel.current, !node.children.isEmpty {
                        TreemapView(
                            node: node,
                            onLayoutChange: { treemapLayout = $0 }
                        )
                        // 命中检测必须落在树图自身坐标系：layout 的 rect 基于内部
                        // GeometryReader（原点 .zero），而外层 padding 会把 .local
                        // 坐标整体平移 DS.Space.s2(8pt)，点中间会命中左上相邻方块。
                        // coordinateSpace 要加在 padding 之前，才能锁定同一原点
                        .coordinateSpace(.named(Self.treemapSpace))
                        .padding(DS.Space.s2)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .named(Self.treemapSpace)) { location in
                            if let hit = hitTest(location) {
                                selectedNode = hit
                                if hit.isDirectory, !hit.children.isEmpty {
                                    viewModel.drillInto(hit)
                                }
                            }
                        }
                    } else {
                        ContentUnavailableView("空目录", systemImage: "tray")
                    }
                }
            }
        }
        .navigationTitle("磁盘可视化")
        .onAppear {
            // 清理中心跳转携带的定位目录优先，否则默认扫家目录
            if let request = router.lensRequest {
                router.lensRequest = nil
                viewModel.scan(directory: request.url)
            } else if case .idle = viewModel.phase {
                viewModel.scan(directory: FileManager.default.homeDirectoryForCurrentUser)
            }
        }
        // 已经停在这一页时再从清理中心跳过来：视图不会重新出现，靠请求变化接住
        .onChange(of: router.lensRequest) { _, request in
            guard let request else { return }
            router.lensRequest = nil
            viewModel.scan(directory: request.url)
        }
    }

    /// 命中检测（点位 → 节点，基于树图布局矩形）
    private func hitTest(_ point: CGPoint) -> LensViewModel.Node? {
        treemapLayout.first { $0.rect.contains(point) }?.node
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.scan(directory: url)
    }
}
