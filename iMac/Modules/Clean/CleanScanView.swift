import AppKit
import SwiftUI

/// 清理中心窗口（CleanMyMac 主界面式）：
/// 深紫渐变全屏背景 + 左栏主菜单（仪表盘/监控中心/智能扫描/垃圾清理/应用卸载/重复文件/快照空间/磁盘可视化）
/// + 主区内容 + 底部中央发光扫描圆钮。
/// 原独立「主控制台」已并入（2026-12-03）：仪表盘与磁盘可视化两页搬进来，
/// 不再有第二个窗口，所有入口（菜单/启动台/监控面板/设置）都到这一个窗口。
struct CleanScanView: View {
    /// 窗口主菜单
    enum Page: String, CaseIterable, Identifiable {
        case dashboard = "仪表盘"
        case monitorCenter = "监控中心"
        case smartScan = "智能扫描"
        case junkClean = "垃圾清理"
        case appUninstall = "应用卸载"
        case duplicates = "重复文件"
        case snapshots = "快照空间"
        case spaceLens = "磁盘可视化"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .dashboard: return "gauge.with.dots.needle.50percent"
            case .monitorCenter: return "waveform.path.ecg"
            case .smartScan: return "sparkles"
            case .junkClean: return "trash.circle.fill"
            case .appUninstall: return "arrow.down.app.fill"
            case .duplicates: return "doc.on.doc.fill"
            case .snapshots: return "externaldrive.badge.timemachine"
            case .spaceLens: return "chart.pie"
            }
        }
    }

    /// 当前页由模块持有的路由决定（命令 / 设置按钮的定位写它），
    /// 视图重建后仍停在用户最后所在的页
    @ObservedObject var router: CleanWindowRouter
    @ObservedObject var scanner: CleanScanner
    @State private var selectedIDs: Set<UUID> = []
    @State private var expandedCategory: CleanCategory?
    @State private var showConfirm = false
    @State private var cleanResult: CleanResult?
    @State private var isCleaning = false
    @ObservedObject private var history = CleanHistoryStore.shared
    /// 全盘访问状态（无权限时废纸篓等扫不全，页面顶部横幅引导）
    @State private var fullDiskAccess = true

    init(scanner: CleanScanner, router: CleanWindowRouter) {
        self.scanner = scanner
        self.router = router
    }

    // MARK: 主题（CleanMyMac 紫系）

    fileprivate enum CM {
        static let bgTop = Color(red: 0.55, green: 0.18, blue: 0.82)
        static let bgMid = Color(red: 0.34, green: 0.10, blue: 0.62)
        static let bgBottom = Color(red: 0.12, green: 0.03, blue: 0.24)
        static let textSub = Color.white.opacity(0.6)
        static let buttonTop = Color(red: 0.76, green: 0.23, blue: 1.0)
        static let buttonBottom = Color(red: 0.48, green: 0.18, blue: 0.97)
    }

    /// 当前页生效的扫描类别（智能扫描=全部；垃圾清理=固定四类）
    private var effectiveCategories: [CleanCategory] {
        switch router.page {
        case .smartScan:
            return CleanCategory.allCases
        case .junkClean:
            return [.systemJunk, .sandboxCaches, .devJunk, .trash]
        case .dashboard, .monitorCenter, .appUninstall, .duplicates, .snapshots, .spaceLens:
            return []
        }
    }

    private var phase: CleanScanner.Phase { scanner.phase }

    // MARK: - findings 派生（一次遍历）

    /// findings 的一次遍历派生：按类别分组 + 每类字节 + 总字节 + 已选字节。
    /// 这些值在 body 里被多处需要（汇总行、每个类别卡片、扫描进度每行），
    /// 原来各算一遍 filter/reduce，扫描期间 body 每秒重建就退化成 4~6 次
    /// 全表遍历，这里合并成一次
    private struct FindingsSummary {
        /// 按类别分组（组内保持 findings 原顺序）
        var grouped: [CleanCategory: [CleanFinding]] = [:]
        var bytesByCategory: [CleanCategory: Int64] = [:]
        var totalBytes: Int64 = 0
        var selectedBytes: Int64 = 0
    }

    private var findingsSummary: FindingsSummary {
        var grouped: [CleanCategory: [CleanFinding]] = [:]
        var bytesByCategory: [CleanCategory: Int64] = [:]
        var total: Int64 = 0
        var selectedTotal: Int64 = 0
        for finding in scanner.findings {
            grouped[finding.category, default: []].append(finding)
            bytesByCategory[finding.category, default: 0] += finding.sizeBytes
            total += finding.sizeBytes
            if selectedIDs.contains(finding.id) {
                selectedTotal += finding.sizeBytes
            }
        }
        return FindingsSummary(
            grouped: grouped,
            bytesByCategory: bytesByCategory,
            totalBytes: total,
            selectedBytes: selectedTotal
        )
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [CM.bgTop, CM.bgMid, CM.bgBottom], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 0) {
                sidebar
                mainArea
            }
            .padding(.top, 28) // 红绿灯/标题栏区留白
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // 渐变铺满整窗（含标题栏区域）——否则 safe area 上方露出透明底
        .ignoresSafeArea()
        .confirmationDialog(
            "确认清理",
            isPresented: $showConfirm,
            titleVisibility: .visible,
            presenting: selectedTargets
        ) { targets in
            // 废纸篓条目没有"再移一次废纸篓"可言——它们是直接删除的，按钮和文案都得说清
            let trash = targets.filter(\.isTrashItem)
            Button(trash.isEmpty
                ? "移入废纸篓（\(targets.count) 项）"
                : "清理 \(targets.count) 项（永久删除废纸篓 \(trash.count) 项）", role: .destructive) {
                Task { await runClean(targets) }
            }
            Button("取消", role: .cancel) {}
        } message: { targets in
            let trash = targets.filter(\.isTrashItem)
            let total = ByteCountFormatter.string(fromByteCount: targets.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file)
            Text(trash.isEmpty
                ? "共 \(total)，均先移入废纸篓，可随时找回"
                : "共 \(total)。其中废纸篓里的 \(trash.count) 项（\(ByteCountFormatter.string(fromByteCount: trash.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file))）将被永久删除，无法恢复；其余先移入废纸篓，可随时找回")
        }
        // 扫描完成：默认勾选全部「安全」级（运行中应用的缓存跳过），展开第一个有结果的类别
        .onChange(of: phase) { _, new in
            guard case .done = new else { return }
            fullDiskAccess = PermissionManager.checkFullDiskAccess()
            selectedIDs = Set(
                scanner.findings
                    .filter { $0.risk == .safe && !$0.isRunningApp }
                    .map(\.id)
            )
            expandedCategory = CleanCategory.allCases.first { category in
                scanner.findings.contains { $0.category == category }
            }
        }
    }

    // MARK: - 清理执行

    /// 勾选中的条目（保持 findings 顺序，执行器按此顺序删除）
    private var selectedTargets: [CleanFinding] {
        scanner.findings.filter { selectedIDs.contains($0.id) }
    }

    /// 清理所选 → 结果页。
    /// 执行完必须 `scanner.reset()`：phase 停在 .done 的话 mainArea 走的是
    /// findingsPage，cleanedPage 永远不会被渲染（修这条之前按「清理」就是静默无反应）
    private func runClean(_ targets: [CleanFinding]) async {
        isCleaning = true
        defer { isCleaning = false }
        let result = await CleanExecutor.clean(targets)
        cleanResult = result
        selectedIDs.removeAll()
        scanner.reset()
        // 缓存里的结果已经不代表磁盘实况：不清掉，切个页回来就把刚清掉的条目再列一遍
        CleanScanner.invalidateScanCaches()
        // 清理后废纸篓变大，菜单栏的废纸篓大小缓存要刷新
        CleanModule.shared.refreshTrashSize()
    }

    // MARK: - 左栏（主菜单 + 智能扫描的范围选择）

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Page.allCases) { page in
                pageRow(page)
            }
            Spacer()
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .frame(width: 216)
    }

    private func pageRow(_ page: Page) -> some View {
        let isSelected = router.page == page
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                router.page = page
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: page.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(pageTint(page).opacity(isSelected ? 0.85 : 0.3))
                    )
                Text(page.rawValue)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(isSelected ? 0.16 : 0.0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 行内图标是纯装饰：整行统一成一个可访问元素，选中态走 trait 而不是背景色
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : AccessibilityTraits())
    }

    private func pageTint(_ page: Page) -> Color {
        switch page {
        case .dashboard: return Color(red: 0.25, green: 0.72, blue: 0.92)
        case .monitorCenter: return Color(red: 0.98, green: 0.36, blue: 0.42)
        case .smartScan: return Color(red: 0.76, green: 0.23, blue: 1.0)
        case .junkClean: return Color(red: 0.30, green: 0.78, blue: 0.45)
        case .appUninstall: return Color(red: 0.30, green: 0.62, blue: 0.95)
        case .duplicates: return Color(red: 0.95, green: 0.55, blue: 0.15)
        case .snapshots: return Color(red: 0.35, green: 0.65, blue: 0.85)
        case .spaceLens: return Color(red: 0.64, green: 0.52, blue: 0.95)
        }
    }

    private var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    private var currentCategory: String {
        if case .scanning(let name) = phase { return name }
        return ""
    }

    private func categoryColor(_ category: CleanCategory) -> Color {
        switch category {
        case .systemJunk: return Color(red: 0.30, green: 0.72, blue: 0.95)
        case .sandboxCaches: return Color(red: 0.35, green: 0.75, blue: 0.70)
        case .devJunk: return Color(red: 0.62, green: 0.40, blue: 0.95)
        case .trash: return Color(red: 0.98, green: 0.60, blue: 0.25)
        case .largeFiles: return Color(red: 0.95, green: 0.38, blue: 0.60)
        case .leftovers: return Color(red: 0.80, green: 0.60, blue: 0.30)
        case .unusedApps: return Color(red: 0.55, green: 0.60, blue: 0.70)
        }
    }

    // MARK: - 主区

    /// 当前页生效的扫描类别（智能扫描=全部；垃圾清理=固定四类）
    private var categoriesForCurrentPage: [CleanCategory] {
        router.page == .junkClean
            ? [.systemJunk, .sandboxCaches, .devJunk, .trash]
            : CleanCategory.allCases
    }

    /// 主区常驻（ZStack + 透明度切换）：页面切换不销毁面板，
    /// 重复文件/卸载/快照的结果与滚动位置得以保留。
    @ViewBuilder
    private var mainArea: some View {
        ZStack {
            let cleanActive = router.page == .smartScan || router.page == .junkClean
            cleanFlowPane
                .opacity(cleanActive ? 1 : 0)
                .allowsHitTesting(cleanActive)
                .accessibilityHidden(!cleanActive)
            // 仪表盘 / 磁盘可视化：原主控制台的两页并入，与其它页同一套常驻切换。
            // 监控中心：全量进程表，采样由 MonitorCenterStore 按「页可见」自己启停
            DashboardView(router: router, accentTop: CM.buttonTop, accentBottom: CM.buttonBottom)
                .padding(.leading, 16)
                .padding(.trailing, 36)
                .opacity(router.page == .dashboard ? 1 : 0)
                .allowsHitTesting(router.page == .dashboard)
                .accessibilityHidden(router.page != .dashboard)
            MonitorCenterView(store: MonitorCenterStore.shared)
                .padding(.leading, 8)
                .padding(.trailing, 16)
                .opacity(router.page == .monitorCenter ? 1 : 0)
                .allowsHitTesting(router.page == .monitorCenter)
                .accessibilityHidden(router.page != .monitorCenter)
            UninstallPane(accentTop: CM.buttonTop, accentBottom: CM.buttonBottom)
                .padding(.leading, 8)
                .opacity(router.page == .appUninstall ? 1 : 0)
                .allowsHitTesting(router.page == .appUninstall)
                .accessibilityHidden(router.page != .appUninstall)
            DuplicatesPane(accentTop: CM.buttonTop, accentBottom: CM.buttonBottom)
                .padding(.leading, 8)
                .opacity(router.page == .duplicates ? 1 : 0)
                .allowsHitTesting(router.page == .duplicates)
                .accessibilityHidden(router.page != .duplicates)
            SnapshotPane(accentTop: CM.buttonTop, accentBottom: CM.buttonBottom)
                .padding(.leading, 8)
                .opacity(router.page == .snapshots ? 1 : 0)
                .allowsHitTesting(router.page == .snapshots)
                .accessibilityHidden(router.page != .snapshots)
            SpaceLensView(router: router)
                .padding(.leading, 8)
                .padding(.trailing, 16)
                .opacity(router.page == .spaceLens ? 1 : 0)
                .allowsHitTesting(router.page == .spaceLens)
                .accessibilityHidden(router.page != .spaceLens)
        }
    }

    /// 智能扫描/垃圾清理流程（起始 → 扫描中 → 结果）
    private var cleanFlowPane: some View {
        VStack(spacing: 0) {
            if !fullDiskAccess {
                fullDiskAccessBanner
            }
            switch phase {
            case .idle:
                if let cleanResult {
                    cleanedPage(cleanResult)
                } else {
                    introPage
                }
            case .scanning:
                scanningPage
            case .done:
                findingsPage
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.leading, 16)
        .padding(.trailing, 36)
        .task {
            fullDiskAccess = PermissionManager.checkFullDiskAccess()
            // 打开窗口：有效缓存直接显示上次结果（不自动重扫）
            scanner.restoreIfAvailable(categories: categoriesForCurrentPage)
            consumeScanRequest()
        }
        .onChange(of: router.page) { _, _ in
            // smart ↔ junk 两页缓存 key 不同：空闲时尝试恢复对应缓存
            if case .idle = phase {
                scanner.restoreIfAvailable(categories: categoriesForCurrentPage)
            }
        }
        .onChange(of: router.scanRequest) { _, _ in
            consumeScanRequest()
        }
    }

    /// 未开全盘访问时废纸篓等位置扫不到（静默为空会误导），顶部引导横幅
    private var fullDiskAccessBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("未开启全盘访问")
                    .font(.system(size: 12, weight: .semibold))
                Text("废纸篓等位置无法扫描，结果可能偏小")
                    .font(.system(size: 11))
                    .foregroundStyle(CM.textSub)
            }
            Spacer()
            Button("去开启") {
                if let url = PermissionManager.fullDiskAccessSettingsURL {
                    NSWorkspace.shared.open(url)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .buttonStyle(.plain)
            .foregroundStyle(CM.buttonTop)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.15))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
                )
        )
        .padding(.bottom, 14)
    }

    // MARK: - 起始页

    private var pageTitle: String {
        router.page == .smartScan ? "智能扫描" : "垃圾清理"
    }

    private var pageSubtitle: String {
        router.page == .smartScan
            ? "扫描系统垃圾、沙盒缓存、开发垃圾、废纸篓、大文件、\n应用残留与长期未用的应用，安全项自动勾选。"
            : "清理系统冗余文件以释放更多可用空间：\n应用缓存日志、沙盒缓存、开发缓存与废纸篓。"
    }

    private var introPage: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    Text(pageTitle)
                        .font(.system(size: 34, weight: .bold))
                    Text(pageSubtitle)
                        .font(.system(size: 15))
                        .foregroundStyle(CM.textSub)
                        .lineSpacing(4)
                    if let last = history.lastRecord {
                        Text("上次清理：\(Self.shortDate(last.date)) · 释放 \(ByteCountFormatter.string(fromByteCount: last.freedBytes, countStyle: .file)) · 累计 \(history.totalCount) 次共 \(ByteCountFormatter.string(fromByteCount: history.totalFreedBytes, countStyle: .file))")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.white.opacity(0.45))
                    }
                    if let stale = scanner.lastScanTime(categories: categoriesForCurrentPage) {
                        Text("上次扫描 \(ScanAgeText.since(stale)) · 结果已超过 12 小时失效")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.orange.opacity(0.75))
                    }
                }
                .padding(.bottom, 30)
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(effectiveCategories) { category in
                        HStack(spacing: 12) {
                            Image(systemName: category.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(categoryColor(category).opacity(0.9))
                                )
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.rawValue).font(.system(size: 14, weight: .semibold))
                                Text(category.summary).font(.system(size: 12)).foregroundStyle(CM.textSub)
                            }
                        }
                        .opacity(1)
                    }
                }
                Spacer()
                Spacer()
            }
            scanButton
        }
    }

    /// 底部中央发光圆钮（扫描 / 清理所选 / 完成反馈）
    private var scanButton: some View {
        Button {
            handleScanButton()
        } label: {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [CM.buttonTop, CM.buttonBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle()
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 2)
                buttonContent
            }
            .frame(width: 92, height: 92)
            .shadow(color: CM.buttonTop.opacity(0.65), radius: 22, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!scanButtonEnabled)
        .opacity(scanButtonEnabled ? 1 : 0.5)
        // 圆钮内容随阶段变化（扫描 / 已发现 X / 清理 / 完成），图标本身不表意：
        // 统一给一句可朗读的语义，避免只读到数字或 SF 符号名
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scanButtonSpokenLabel)
        .accessibilityAddTraits(.isButton)
        .padding(.bottom, 26)
    }

    @ViewBuilder
    private var buttonContent: some View {
        if isCleaning {
            VStack(spacing: 3) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("清理中").font(.system(size: 10)).opacity(0.8)
            }
        } else if isScanning {
            VStack(spacing: 3) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                Text("取消").font(.system(size: 12, weight: .bold))
            }
        } else if let result = cleanResult {
            VStack(spacing: 2) {
                Text("完成").font(.system(size: 15, weight: .bold))
                Text(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
            }
        } else if phase == .done {
            VStack(spacing: 2) {
                Image(systemName: "trash.fill").font(.system(size: 16, weight: .semibold))
                Text("清理").font(.system(size: 14, weight: .bold))
            }
        } else {
            Text("扫描").font(.system(size: 18, weight: .bold))
        }
    }

    private var scanButtonEnabled: Bool {
        if isCleaning { return false }
        if isScanning { return true } // 扫描中作为取消按钮
        if case .done = phase { return !selectedIDs.isEmpty }
        // 清理完成：圆钮只显示释放量，下一步动作是「继续扫描」按钮
        return cleanResult == nil
    }

    /// 圆钮的朗读文案：阶段不同动作不同，说清"按下去会发生什么"
    private var scanButtonSpokenLabel: String {
        if isCleaning { return "正在清理，请稍候" }
        if isScanning { return "取消扫描" }
        if let result = cleanResult {
            return "清理完成，已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))"
        }
        if case .done = phase {
            return "清理所选 \(selectedIDs.count) 项"
        }
        return "开始\(pageTitle)"
    }

    private func handleScanButton() {
        switch phase {
        case .idle:
            startNewScan()
        case .scanning:
            scanner.reset() // 取消
        case .done:
            showConfirm = true
        }
    }

    /// 提醒通知带来的进入：请求只消费一次——结果缓存还在有效期里就直接看；
    /// 过期了替用户点一下「扫描」。他是专程来看有什么可清的，
    /// 不该落在"结果已失效"的起始页上再自己找按钮
    private func consumeScanRequest() {
        guard router.scanRequest != nil else { return }
        router.scanRequest = nil
        guard case .idle = phase else { return }
        if scanner.restoreIfAvailable(categories: categoriesForCurrentPage) { return }
        startNewScan()
    }

    /// 发起新扫描（起始页圆钮 = 首扫；结果页"重新扫描"按钮同源）
    private func startNewScan() {
        cleanResult = nil
        selectedIDs = []
        scanner.startScan(categories: categoriesForCurrentPage)
    }

    // MARK: - 扫描中

    private var scanningPage: some View {
        // 每行进度都要类别字节，这里一次遍历算好，避免每个类别各 filter 一遍
        let summary = findingsSummary
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    Text("正在扫描")
                        .font(.system(size: 34, weight: .bold))
                    HStack(spacing: 8) {
                        Text("当前类别：\(currentCategory)")
                            .font(.system(size: 15))
                            .foregroundStyle(CM.textSub)
                        if scanner.foundBytes > 0 {
                            Text("· 已发现 \(ByteCountFormatter.string(fromByteCount: scanner.foundBytes, countStyle: .file))")
                                .font(.system(size: 15).monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                }
                .padding(.bottom, 26)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(CleanCategory.allCases.enumerated()), id: \.element) { _, category in
                        scanningRow(category, bytes: summary.bytesByCategory[category] ?? 0)
                    }
                }
                Spacer()
                Spacer()
            }
            if !effectiveCategories.isEmpty {
                scanButton
            }
        }
    }

    private func scanningRow(_ category: CleanCategory, bytes: Int64) -> some View {
        let state = rowState(category)
        return HStack(spacing: 12) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                case .running: ProgressView().controlSize(.small).tint(.white)
                case .pending: Image(systemName: "circle.dashed").foregroundStyle(.white.opacity(0.35))
                case .skipped: Image(systemName: "minus.circle").foregroundStyle(.white.opacity(0.25))
                }
            }
            .frame(width: 22)
            // 图标形状/颜色单独不表意，补一句状态文案给 VoiceOver
            .accessibilityLabel(stateSpokenText(state))
            Text(category.rawValue)
                .font(.system(size: 14, weight: state == .running ? .semibold : .regular))
                .foregroundStyle(state == .skipped ? CM.textSub.opacity(0.5) : .white)
            Spacer()
            if bytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CM.textSub)
            }
        }
    }

    private enum RowState { case done, running, pending, skipped }

    /// 扫描行状态图标的朗读文案
    private func stateSpokenText(_ state: RowState) -> String {
        switch state {
        case .done: return "已完成"
        case .running: return "正在扫描"
        case .pending: return "等待扫描"
        case .skipped: return "本次跳过"
        }
    }

    private func rowState(_ category: CleanCategory) -> RowState {
        let active = effectiveCategories
        if !active.contains(category) { return .skipped }
        if case .scanning(let name) = phase {
            guard let current = active.first(where: { $0.rawValue == name }) else { return .pending }
            let currentIdx = active.firstIndex(of: current) ?? 0
            let thisIdx = active.firstIndex(of: category) ?? 0
            if thisIdx < currentIdx { return .done }
            if thisIdx == currentIdx { return .running }
            return .pending
        }
        return .done
    }

    // MARK: - 结果汇总

    private var findingsPage: some View {
        // 汇总行、每个类别卡片、已选字节都从这一份派生结果取值（一次遍历）
        let summary = findingsSummary
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if scanner.findings.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Color.green.opacity(0.9))
                        Text("很干净")
                            .font(.system(size: 26, weight: .bold))
                        Text("没有发现可清理的内容")
                            .font(.system(size: 14))
                            .foregroundStyle(CM.textSub)
                    }
                    .frame(maxWidth: .infinity)
                    Spacer()
                    Spacer()
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("扫描完成")
                                .font(.system(size: 30, weight: .bold))
                            if let scannedAt = scanner.scannedAt {
                                Text("上次扫描 \(ScanAgeText.since(scannedAt))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.white.opacity(0.45))
                            }
                            Spacer()
                            Button {
                                startNewScan()
                            } label: {
                                Label("重新扫描", systemImage: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.white.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("重新执行本次扫描")
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                            Text("可回收 · \(scanner.findings.count) 项，已勾选 \(ByteCountFormatter.string(fromByteCount: summary.selectedBytes, countStyle: .file))")
                                .font(.system(size: 13))
                                .foregroundStyle(CM.textSub)
                        }
                    }
                    .padding(.bottom, 18)

                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 10) {
                            ForEach(CleanCategory.allCases, id: \.self) { category in
                                let items = summary.grouped[category] ?? []
                                if !items.isEmpty {
                                    resultCategoryCard(category, items: items)
                                }
                            }
                        }
                        .padding(.bottom, 110)
                    }
                }
            }
            if !scanner.findings.isEmpty {
                VStack(spacing: 8) {
                    HStack(spacing: 14) {
                        Button("只选安全项") {
                            selectedIDs = Set(
                                scanner.findings
                                    .filter { $0.risk == .safe && !$0.isRunningApp }
                                    .map(\.id)
                            )
                        }
                        Button(selectedAllCleanable ? "全不选" : "全选") {
                            selectedIDs = selectedAllCleanable
                                ? []
                                : Set(scanner.findings.filter(\.category.isCleanable).map(\.id))
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CM.textSub)
                    scanButton
                }
            }
        }
    }

    /// 可清理条目是否已全部勾选（未用应用不可清理，不参与）
    private var selectedAllCleanable: Bool {
        let cleanable = scanner.findings.filter(\.category.isCleanable)
        return !cleanable.isEmpty && cleanable.allSatisfy { selectedIDs.contains($0.id) }
    }

    private func resultCategoryCard(_ category: CleanCategory, items: [CleanFinding]) -> some View {
        let bytes = items.reduce(0) { $0 + $1.sizeBytes }
        let expanded = expandedCategory == category
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedCategory = expanded ? nil : category
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: category.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(categoryColor(category).gradient))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(category.rawValue).font(.system(size: 14, weight: .semibold))
                        Text("\(items.count) 项").font(.system(size: 12)).foregroundStyle(CM.textSub)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CM.textSub)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 展开箭头是装饰；折叠状态不能只靠箭头方向，走 accessibilityValue
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(category.rawValue)，\(items.count) 项，\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(spacing: 0) {
                    ForEach(items) { finding in
                        findingRow(finding)
                    }
                    if scanner.truncatedCategories.contains(category) {
                        Label("目录较大，此类别未在时限内扫完——以上为部分结果", systemImage: "clock.badge.exclamationmark")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange.opacity(0.85))
                            .padding(.horizontal, 6)
                            .padding(.bottom, 6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func findingRow(_ finding: CleanFinding) -> some View {
        if finding.category == .unusedApps {
            unusedAppRow(finding)
        } else {
            cleanableFindingRow(finding)
        }
    }

    /// 未用应用：不可清理（卸载须在应用卸载页确认关联文件），整行点击跳转并预填搜索
    private func unusedAppRow(_ finding: CleanFinding) -> some View {
        Button {
            CleanModule.shared.openUninstallSearching(finding.title)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(finding.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Text(finding.path)
                        .font(.system(size: 11))
                        .foregroundStyle(CM.textSub)
                        .lineLimit(1)
                }
                Spacer()
                if let lastUsed = finding.modifiedAt {
                    Text("上次使用 \(Self.shortDate(lastUsed))")
                        .font(.system(size: 12))
                        .foregroundStyle(CM.textSub)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(CM.textSub)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("未用应用 \(finding.title)")
        .accessibilityHint("跳转到应用卸载页处理")
    }

    private func cleanableFindingRow(_ finding: CleanFinding) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selectedIDs.contains(finding.id) },
                set: { isEnabled in
                    if isEnabled {
                        selectedIDs.insert(finding.id)
                    } else {
                        selectedIDs.remove(finding.id)
                    }
                }
            ))
            .labelsHidden()
            .tint(CM.buttonTop)
            // labelsHidden 去掉了可见标题，VoiceOver 会读到一个无名开关，这里补回语义
            .accessibilityLabel("勾选 \(finding.title)")
            .accessibilityHint("所在路径：\(finding.path)")
            VStack(alignment: .leading, spacing: 1) {
                Text(finding.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(finding.path)
                    .font(.system(size: 11))
                    .foregroundStyle(CM.textSub)
                    .lineLimit(1)
            }
            // 运行中应用标记：默认不勾选（退出后清理更稳）
            if finding.isRunningApp {
                Text("运行中")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.orange.opacity(0.3)))
                    .foregroundStyle(.orange.opacity(0.9))
                    .help("该应用正在运行，清理其缓存建议先退出应用")
                    .accessibilityLabel("所属应用正在运行")
            }
            Spacer()
            if finding.category == .largeFiles, let modified = finding.modifiedAt {
                Text(Self.shortDate(modified))
                    .font(.system(size: 11))
                    .foregroundStyle(CM.textSub)
                    .help("修改时间")
            }
            Text(ByteCountFormatter.string(fromByteCount: finding.sizeBytes, countStyle: .file))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CM.textSub)
            if finding.category == .largeFiles {
                Button {
                    revealInFinder(finding)
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(CM.textSub)
                }
                .buttonStyle(.plain)
                .help("在 Finder 中显示")
                .accessibilityLabel("在 Finder 中显示 \(finding.title)")
                Button {
                    openInSpaceLens(finding)
                } label: {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(CM.textSub)
                }
                .buttonStyle(.plain)
                .help("用磁盘可视化查看所在目录")
                .accessibilityLabel("用磁盘可视化查看 \(finding.title) 所在目录")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    private func revealInFinder(_ finding: CleanFinding) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = finding.path.hasPrefix("~")
            ? home.path + String(finding.path.dropFirst())
            : finding.path
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// 大文件 → 磁盘可视化：就在本窗口内切页并定位到文件所在目录
    ///（原主控制台并入后不再另开窗口）
    private func openInSpaceLens(_ finding: CleanFinding) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let filePath = finding.path.hasPrefix("~")
            ? home.path + String(finding.path.dropFirst())
            : finding.path
        let directory = URL(fileURLWithPath: filePath).deletingLastPathComponent()
        CleanModule.shared.showSpaceLens(directory: directory)
    }

    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    // MARK: - 清理完成

    private func cleanedPage(_ result: CleanResult) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.18))
                Circle()
                    .strokeBorder(Color.green.opacity(0.5), lineWidth: 2)
                Image(systemName: "checkmark")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(Color.green)
                    .accessibilityHidden(true)
            }
            .frame(width: 100, height: 100)
            .shadow(color: .green.opacity(0.4), radius: 20)
            VStack(spacing: 6) {
                Text("已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))")
                    .font(.system(size: 26, weight: .bold))
                Text("成功 \(result.deletedCount) 项" + (result.failedCount > 0 ? "，失败 \(result.failedCount) 项（可能被占用）" : ""))
                    .font(.system(size: 14))
                    .foregroundStyle(CM.textSub)
                if history.totalCount > 1 {
                    Text("累计清理 \(history.totalCount) 次 · 共释放 \(ByteCountFormatter.string(fromByteCount: history.totalFreedBytes, countStyle: .file))")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.45))
                        .padding(.top, 4)
                }
            }
            Spacer()
            Button {
                cleanResult = nil
                selectedIDs.removeAll()
                scanner.reset()
            } label: {
                Text("继续扫描")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
