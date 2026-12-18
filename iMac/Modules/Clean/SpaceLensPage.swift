import AppKit
import SwiftUI

// MARK: - 页面

/// 磁盘可视化页：工具条（面包屑 + 动作）+ 左环形图 + 右清单 + 状态条（读数 / 图例）。
///
/// 图管导航、清单管勾选。点扇区——文件夹进入，文件在清单里定位——点圆心回上一级，
/// 外圈的扇区能直接点到两三层下的目录。勾选在清单里做（点行勾选，表头全选），
/// 勾完在清单底部的动作条上「快速查看 / 在 Finder 中显示 / 移到废纸篓」。
/// 移多个条目、移文件夹、永久删除都要先确认
struct SpaceLensView: View {
    @ObservedObject var router: CleanWindowRouter
    @StateObject private var viewModel = LensViewModel()
    /// 悬停的条目：环形图与清单共用（按路径记）
    @State private var hoveredPath: String?
    /// 悬停在外圈扇区上时，那一个节点不在清单里，读数要从这里取
    @State private var hoveredNode: LensViewModel.Node?
    /// 悬停在圆心上
    @State private var hubHovered = false
    /// 等确认的那两批：移到废纸篓 / 永久删除
    @State private var pendingTrash: [LensViewModel.Node]?
    @State private var pendingDelete: [LensViewModel.Node]?
    /// 慢扫描才转圈：0.25 秒内扫完的不闪一下转圈
    @State private var spinnerVisible = false
    @State private var spinnerTask: Task<Void, Never>?
    @Environment(\.dsExpressive) private var expressive

    /// 清单栏的宽度；余下的给环形图
    private let listWidth: CGFloat = 360

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
    }

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            toolbar
            HStack(alignment: .top, spacing: DS.Space.s3) {
                mapCard
                LensListView(
                    viewModel: viewModel,
                    hoveredPath: $hoveredPath,
                    onEnter: { node in viewModel.drill(into: node) },
                    onQuickLook: { node in FileQuickLook.shared.show(items: [node.url]) },
                    onTrash: { nodes in requestTrash(nodes) },
                    onDelete: { nodes in requestDelete(nodes) }
                )
                .frame(width: listWidth)
            }
            .frame(maxHeight: .infinity)
            statusBar
        }
        .padding(.top, DS.Space.s2)
        .padding(.bottom, DS.Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 进入这一页才开始扫（否则一开窗就扫整个家目录）。这一页和别的页一样常驻在
        // ZStack 里靠透明度切换，onAppear 在开窗时就会触发，所以挂在页切换上
        .onChange(of: router.page, initial: true) { _, page in
            if page == .spaceLens {
                startScanIfNeeded()
            } else {
                viewModel.suspendScan()
            }
            scheduleSpinner()
        }
        // 已经停在这一页时再从大文件行跳过来：页不变，靠请求变化接住
        .onChange(of: router.lensRequest) { _, _ in
            startScanIfNeeded()
            scheduleSpinner()
        }
        .onChange(of: viewModel.phase) { _, _ in scheduleSpinner() }
        .confirmationDialog(
            "移到废纸篓",
            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } }),
            presenting: pendingTrash
        ) { nodes in
            Button("移到废纸篓（\(nodes.count) 项）", role: .destructive) { viewModel.trash(nodes) }
            Button("取消", role: .cancel) {}
        } message: { nodes in
            Text(Self.trashMessage(nodes))
        }
        .confirmationDialog(
            "永久删除",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { nodes in
            Button("永久删除（\(nodes.count) 项）", role: .destructive) { viewModel.deletePermanently(nodes) }
            Button("取消", role: .cancel) {}
        } message: { nodes in
            Text(Self.deleteMessage(nodes))
        }
    }

    private var isScanning: Bool { viewModel.isScanning }

    /// 慢扫描才转圈。开窗就停在这一页时，扫描是在页切换的那一次更新里起来的，
    /// phase 的 onChange 不一定会再来一次——所以开始扫描的地方也调它
    private func scheduleSpinner() {
        spinnerTask?.cancel()
        guard isScanning else {
            spinnerVisible = false
            return
        }
        spinnerTask = Task {
            try? await Task.sleep(for: .seconds(0.25))
            if !Task.isCancelled { spinnerVisible = true }
        }
    }

    /// 页切换与定位请求共用一个入口：切页 + 定位在同一次更新里到达时，
    /// 第一个处理器消费掉请求并开扫，第二个看到正在扫描，什么也不做
    private func startScanIfNeeded() {
        guard router.page == .spaceLens else { return }
        if let request = router.lensRequest {
            router.lensRequest = nil
            viewModel.scan(directory: request.url)
        } else if case .idle = viewModel.phase {
            viewModel.scan(directory: FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    /// 确认框里的「Library、AI、Strata 等 12 项」
    nonisolated static func describe(_ nodes: [LensViewModel.Node]) -> String {
        let names = nodes.map(\.displayName)
        if names.count > 4 { return " \(names.prefix(4).joined(separator: "、")) 等 \(names.count) 项" }
        return " \(names.joined(separator: "、"))"
    }

    nonisolated static func bytes(_ nodes: [LensViewModel.Node]) -> Int64 {
        nodes.reduce(0) { $0 + $1.sizeBytes }
    }

    nonisolated static func trashMessage(_ nodes: [LensViewModel.Node]) -> String {
        "将\(describe(nodes))移到废纸篓，共 \(formatLensBytes(bytes(nodes)))。移过去的内容可以找回，清空废纸篓后才释放空间。"
    }

    nonisolated static func deleteMessage(_ nodes: [LensViewModel.Node]) -> String {
        "将\(describe(nodes))永久删除，共 \(formatLensBytes(bytes(nodes)))。不经过废纸篓，删除后无法恢复。"
    }

    /// 移到废纸篓：单个文件直接移（找得回来），多个条目或文件夹先确认
    private func requestTrash(_ nodes: [LensViewModel.Node]) {
        let targets = nodes.filter(\.isCheckable)
        guard !targets.isEmpty else { return }
        if targets.count == 1, !targets[0].isDirectory {
            viewModel.trash(targets)
        } else {
            pendingTrash = targets
        }
    }

    /// 永久删除：一律先确认
    private func requestDelete(_ nodes: [LensViewModel.Node]) {
        let targets = nodes.filter(\.isCheckable)
        guard !targets.isEmpty else { return }
        pendingDelete = targets
    }

    // MARK: 工具条

    private var toolbar: some View {
        HStack(spacing: DS.Space.s2) {
            backButton
            pathBar
            Spacer(minLength: DS.Space.s2)
            // 窗口窄的时候动作按钮不让位，让路径去截断
            revealCurrentButton
            CareActionButton("选择目录…", systemImage: "folder", tint: .neutral, enabled: !isScanning) {
                chooseDirectory()
            }
            .layoutPriority(1)
            CareActionButton("重新扫描", systemImage: "arrow.clockwise", enabled: !isScanning) {
                viewModel.continueScan()
            }
            .layoutPriority(1)
        }
    }

    /// 当前文件夹在 Finder 里显示
    private var revealCurrentButton: some View {
        Button {
            if let current = viewModel.current {
                NSWorkspace.shared.activateFileViewerSelecting([current.url])
            }
        } label: {
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(CMM.accent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(CMM.pill))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle())
        .help("在 Finder 中显示当前文件夹")
        .accessibilityLabel("在 Finder 中显示当前文件夹")
        .layoutPriority(1)
    }

    private var backButton: some View {
        Button {
            viewModel.goBack()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(viewModel.breadcrumbs.isEmpty ? CMM.textDim : CMM.accent)
                .frame(width: 24, height: 24)
                .background(Circle().fill(CMM.pill))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle())
        .disabled(viewModel.breadcrumbs.isEmpty)
        .help("返回上一级")
        .accessibilityLabel("返回上一级")
    }

    /// 面包屑。路径最多亮出三级（根 + 最近两级），再往中间的收进「⋯」菜单——
    /// 文字先于布局被截断，靠「放不下再换一版」的写法实际永远走不到第二版
    @ViewBuilder
    private var pathBar: some View {
        if let current = viewModel.current {
            let steps = Array(viewModel.breadcrumbs.enumerated())
            // 下标是面包屑里的位置（goBack 用它）
            let shown = steps.count > 3 ? [steps[0]] + Array(steps.suffix(2)) : steps
            let omitted = steps.count > 3 ? Array(steps.dropFirst().dropLast(2)) : []

            HStack(spacing: 2) {
                ForEach(shown, id: \.offset) { index, node in
                    if index == steps.count - 2, !omitted.isEmpty {
                        omittedMenu(omitted)
                        crumbSeparator
                    }
                    PathCrumb(node: node) { viewModel.goBack(to: index) }
                    crumbSeparator
                }
                currentCrumb(current)
            }
        }
    }

    /// 被收起来的中间几级
    private func omittedMenu(_ steps: [(offset: Int, element: LensViewModel.Node)]) -> some View {
        Menu {
            ForEach(steps, id: \.offset) { index, node in
                Button(node.displayName) { viewModel.goBack(to: index) }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(CMM.textSub)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("中间的 \(steps.count) 级")
    }

    private var crumbSeparator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(CMM.textDim)
            .accessibilityHidden(true)
    }

    private func currentCrumb(_ node: LensViewModel.Node) -> some View {
        HStack(spacing: 5) {
            if isHome(node) {
                Image(systemName: "house.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
            }
            levelTitle(node.displayName)
        }
    }

    /// 当前这一级的名字。窗口窄的时候它先让位（动作按钮不让）
    private func levelTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 260, alignment: .leading)
    }

    private func isHome(_ node: LensViewModel.Node) -> Bool {
        node.path == FileManager.default.homeDirectoryForCurrentUser.path
    }

    // MARK: 环形图卡片

    private var mapCard: some View {
        ZStack {
            cardShape.fill(CMM.card)
            mapContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay { cardShape.strokeBorder(CMM.cardBorder, lineWidth: 1) }
        .overlay(alignment: .bottom) {
            if let message = viewModel.feedback {
                DSToast(text: message.text, kind: message.kind)
                    .padding(.bottom, DS.Space.s3)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .clipShape(cardShape)
        .animation(expressive ? DS.Motion.lively : nil, value: viewModel.current?.path)
    }

    @ViewBuilder
    private var mapContent: some View {
        switch viewModel.phase {
        case .idle:
            placeholderView(
                symbol: "chart.pie", title: "选择一个目录开始",
                description: "环形图由内向外是目录的一层层内容，扇区越大占的空间越多"
            )
        case .scanning(let name):
            if let node = viewModel.current, node.isExpanded {
                // 重扫 / 续扫：旧图先留着（压暗、不可点），顶上一条进度
                stage(node)
                    .opacity(0.5)
                    .overlay(alignment: .top) { scanningBanner(name) }
            } else if spinnerVisible {
                scanningView(name)
            }
        case .done:
            if let node = viewModel.current {
                if node.children.isEmpty {
                    if node.isUnreadable {
                        placeholderView(
                            symbol: "lock.fill", title: "无法读取这个目录",
                            description: "iMac 没有访问权限，可在 系统设置 → 隐私与安全性 → 完全磁盘访问 中开启"
                        )
                    } else if !node.isExpanded, node.isPartial {
                        interruptedView
                    } else {
                        placeholderView(symbol: "tray", title: "空目录", description: "这里没有占空间的内容")
                    }
                } else {
                    stage(node)
                }
            }
        }
    }

    /// 舞台：居中的环形图 + 底下一行操作提示
    private func stage(_ node: LensViewModel.Node) -> some View {
        VStack(spacing: DS.Space.s3) {
            SunburstView(
                node: node,
                visible: viewModel.visible,
                levelBytes: node.sizeBytes,
                revision: viewModel.revision,
                hoveredPath: hoveredPath,
                checked: viewModel.checked,
                canGoUp: !viewModel.breadcrumbs.isEmpty,
                interactive: !isScanning,
                onHover: { node in
                    hoveredNode = node
                    hoveredPath = node?.path
                },
                onHubHover: { hubHovered = $0 },
                onTap: { node in
                    if let node {
                        viewModel.activate(node)
                    } else {
                        viewModel.goBack()
                    }
                }
            )
            .aspectRatio(1, contentMode: .fit)
            .id(node.path)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            Text(viewModel.breadcrumbs.isEmpty ? "点扇区进入下一层" : "点扇区进入下一层 · 点圆心返回上一级")
                .font(.system(size: 11))
                .foregroundStyle(CMM.textDim)
        }
        .padding(DS.Space.s3)
    }

    private func scanningView(_ name: String) -> some View {
        VStack(spacing: DS.Space.s3) {
            ProgressView()
                .controlSize(.large)
                .tint(CMM.accent)
            Text("正在扫描「\(name)」…")
                .font(.system(size: 14, weight: .semibold))
            Text(progressText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CMM.textSub)
        }
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scanningBanner(_ name: String) -> some View {
        HStack(spacing: DS.Space.s2) {
            ProgressView()
                .controlSize(.small)
                .tint(CMM.accent)
            Text("正在重新扫描「\(name)」… \(progressText)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(CMM.cardHover))
        .overlay { Capsule().strokeBorder(CMM.cardBorder, lineWidth: 1) }
        .padding(.top, DS.Space.s3)
    }

    private var progressText: String {
        "已查看 \(viewModel.progress.files.formatted()) 个文件 · \(formatLensBytes(viewModel.progress.bytes)) · 最多 \(Int(LensViewModel.effectiveBudget)) 秒"
    }

    private var interruptedView: some View {
        VStack(spacing: DS.Space.s3) {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.system(size: 28))
                .foregroundStyle(CMM.orange)
                .accessibilityHidden(true)
            Text("扫描被中断，还没量到内容")
                .font(.system(size: 14, weight: .semibold))
            CareActionButton("重新扫描", systemImage: "arrow.clockwise", size: .regular) {
                viewModel.continueScan()
            }
        }
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func placeholderView(symbol: String, title: String, description: String) -> some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(CMM.textDim)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(description)
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
        }
        .multilineTextAlignment(.center)
        .padding(DS.Space.s4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 状态条

    private var statusBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Space.s3) {
                statusDetail
                Spacer(minLength: DS.Space.s2)
                legend
            }
            VStack(alignment: .leading, spacing: DS.Space.s1) {
                statusDetail
                legend
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 悬停的优先，其次读这一级的合计
    @ViewBuilder
    private var statusDetail: some View {
        let node = hoveredNode ?? hoveredPath.flatMap { path in viewModel.rows.first { $0.path == path } }
        if let node {
            HStack(spacing: 6) {
                LensSwatch(kind: node.kind, unknown: node.isUnsized || node.isUnreadable)
                Text(node.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 280, alignment: .leading)
                Text(node.detailText(levelBytes: viewModel.current?.sizeBytes ?? 0))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
                Text(hoverHint(node))
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textDim)
            }
            .fixedSize(horizontal: true, vertical: false)
        } else if hubHovered, !viewModel.breadcrumbs.isEmpty {
            Text("点圆心返回上一级")
                .font(.system(size: 11))
                .foregroundStyle(CMM.textDim)
        } else if let node = viewModel.current, case .done = viewModel.phase {
            levelSummary(node)
        }
    }

    private func hoverHint(_ node: LensViewModel.Node) -> String {
        if node.path.isEmpty { return "在清单里查看" }
        if node.isUnreadable { return "没有读取权限" }
        if node.isDirectory { return node.isExpanded ? "点击进入" : "点击展开" }
        return "点击在清单中定位"
    }

    private func levelSummary(_ node: LensViewModel.Node) -> some View {
        HStack(spacing: DS.Space.s2) {
            Text("合计")
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
            Text(node.sizeText)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
            Text("· \(viewModel.stats.count) 项")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CMM.textSub)
            if viewModel.stats.partial > 0 {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CMM.orange)
                    .accessibilityHidden(true)
                Text(incompleteText)
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.orange)
                    .lineLimit(1)
                CareActionButton("继续扫描", systemImage: "arrow.clockwise") {
                    viewModel.continueScan()
                }
                .fixedSize()
                if viewModel.stats.unreadable > 0 {
                    CareActionButton("去开启", tint: .neutral) {
                        if let url = PermissionManager.fullDiskAccessSettingsURL {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private var incompleteText: String {
        let partial = viewModel.stats.partial
        let unreadable = viewModel.stats.unreadable
        if unreadable > 0 {
            return "\(partial) 项没量完，其中 \(unreadable) 项没有读取权限"
        }
        return "\(partial) 项没量完（扫描到 \(Int(LensViewModel.effectiveBudget)) 秒时限）"
    }

    /// 图例：这一级出现过的类型
    private var legend: some View {
        HStack(spacing: DS.Space.s2) {
            ForEach(viewModel.kinds, id: \.self) { kind in
                HStack(spacing: 4) {
                    LensSwatch(kind: kind)
                    Text(kind.title)
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textSub)
                        .fixedSize()
                }
                .help("文件夹都是模块紫；文件按类型着色")
            }
        }
    }

    // MARK: 杂项

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.scan(directory: url)
    }
}

// MARK: - 清单栏

/// 清单栏：搜索 / 类型筛选 + 表头（全选、排序）+ 行 + 底部动作条。
/// 这一级的条目一项不少地列在这里（图上只画大头），长尾靠搜索和筛选翻
private struct LensListView: View {
    @ObservedObject var viewModel: LensViewModel
    /// 悬停的条目（与环形图共用）
    @Binding var hoveredPath: String?
    let onEnter: (LensViewModel.Node) -> Void
    let onQuickLook: (LensViewModel.Node) -> Void
    let onTrash: ([LensViewModel.Node]) -> Void
    let onDelete: ([LensViewModel.Node]) -> Void
    @FocusState private var searchFocused: Bool
    /// 定位时要闪一下的行
    @State private var flashPath: String?
    @State private var flashTask: Task<Void, Never>?

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
    }
    private var hairline: some View { Rectangle().fill(CMM.divider).frame(height: 1) }
    /// 行与表头共用的左右留白
    private let inset: CGFloat = DS.Space.s2 + 2

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            columnHeader
            hairline
            listBody
            hairline
            actionBar
        }
        .background(cardShape.fill(CMM.card))
        .overlay { cardShape.strokeBorder(CMM.cardBorder, lineWidth: 1) }
        .clipShape(cardShape)
    }

    // MARK: 筛选与表头

    private var filterBar: some View {
        HStack(spacing: DS.Space.s2) {
            DSSearchField(
                text: $viewModel.query,
                placeholder: "搜索名称",
                scale: .compact,
                focus: $searchFocused,
                iconColor: searchFocused ? CMM.accent : CMM.textSub
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            // 聚焦：纸片提亮 + 模块色光环 + 同色描边
            .background {
                Capsule()
                    .fill(searchFocused ? CMM.pillHover : CMM.pill)
                    .shadow(color: searchFocused ? CMM.halo.opacity(0.35) : .clear, radius: searchFocused ? 7 : 0)
            }
            .overlay {
                Capsule().strokeBorder(
                    searchFocused ? CMM.accent.opacity(0.75) : CMM.cardBorder, lineWidth: searchFocused ? 1.5 : 1
                )
            }
            kindMenu
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
    }

    private var kindMenu: some View {
        Menu {
            Button("全部类型") { viewModel.kindFilter = nil }
            ForEach(viewModel.kinds, id: \.self) { kind in
                Button {
                    viewModel.kindFilter = viewModel.kindFilter == kind ? nil : kind
                } label: {
                    if viewModel.kindFilter == kind {
                        Label(kind.title, systemImage: "checkmark")
                    } else {
                        Text(kind.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let kind = viewModel.kindFilter { LensSwatch(kind: kind) }
                Text(viewModel.kindFilter?.title ?? "类型")
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 12))
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(CMM.pill))
        }
        // 这台系统上 Menu 会自带一圈玻璃边、borderlessButton 样式又不认自定义标签，
        // 用 app 里到处在用的写法：去掉系统样式，胶囊自己画
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("按类型筛选，当前\(viewModel.kindFilter?.title ?? "全部类型")")
    }

    private var columnHeader: some View {
        HStack(spacing: DS.Space.s2) {
            masterCheckbox
            Color.clear.frame(width: 9, height: 1)
            sortTitle("名称", sort: .name)
            Spacer(minLength: 0)
            sortTitle("大小", sort: .size)
                .frame(width: 72, alignment: .trailing)
            Text("占比")
                .frame(width: 44, alignment: .trailing)
            Color.clear.frame(width: 18, height: 1)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(CMM.textDim)
        .padding(.horizontal, inset)
        .padding(.vertical, 5)
    }

    /// 表头的全选框：筛出来的行全勾上 / 全取消；勾了一部分画成横线
    private var masterCheckbox: some View {
        Button {
            withAnimation(DS.Motion.quick) { viewModel.toggleAllChecked() }
        } label: {
            Image(systemName: viewModel.allRowsChecked
                ? "checkmark.circle.fill"
                : (viewModel.someRowsChecked ? "minus.circle.fill" : "circle"))
                .font(.system(size: 13))
                .foregroundStyle(viewModel.allRowsChecked || viewModel.someRowsChecked ? CMM.accent : CMM.textDim)
                .frame(width: 18, height: 18)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(viewModel.checkableRows.isEmpty)
        .help("勾选 / 取消筛出来的全部条目")
        .accessibilityLabel("全选")
    }

    private func sortTitle(_ title: String, sort: LensViewModel.Sort) -> some View {
        let active = viewModel.sort == sort
        return Button {
            withAnimation(DS.Motion.quick) { viewModel.sort = sort }
        } label: {
            HStack(spacing: 2) {
                Text(title)
                if active {
                    Image(systemName: sort.indicator)
                        .font(.system(size: 7, weight: .bold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(active ? CMM.accent : CMM.textDim)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("按\(title)\(sort == .size ? "从大到小" : "排序")")
        .accessibilityLabel("按\(title)排序")
    }

    // MARK: 行

    @ViewBuilder
    private var listBody: some View {
        if viewModel.rows.isEmpty {
            note
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.rows) { node in row(node) }
                    }
                    .padding(.vertical, DS.Space.s1)
                }
                .onChange(of: viewModel.highlight) { _, _ in seekHighlight(proxy) }
                .onChange(of: viewModel.rows.count) { _, _ in seekHighlight(proxy) }
            }
        }
    }

    /// 环形图上点了文件：滚到它那一行，闪一下
    private func seekHighlight(_ proxy: ScrollViewProxy) {
        guard let path = viewModel.highlight else { return }
        withAnimation(DS.Motion.standard) { proxy.scrollTo(path, anchor: .center) }
        flashTask?.cancel()
        withAnimation(DS.Motion.quick) { flashPath = path }
        flashTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.4)) { flashPath = nil }
        }
    }

    @ViewBuilder
    private var note: some View {
        VStack(spacing: DS.Space.s2) {
            switch viewModel.phase {
            case .idle:
                noteText("还没有扫描", symbol: "tray")
            case .scanning:
                ProgressView()
                    .controlSize(.small)
                    .tint(CMM.accent)
                Text("正在扫描…")
                    .font(.system(size: 13))
                    .foregroundStyle(CMM.textSub)
            case .done:
                if let node = viewModel.current, node.children.isEmpty {
                    if node.isUnreadable {
                        noteText("无法读取这个目录", symbol: "lock.fill")
                    } else if !node.isExpanded, node.isPartial {
                        noteText("扫描被中断，还没量到内容", symbol: "clock.badge.exclamationmark")
                        CareActionButton("重新扫描", systemImage: "arrow.clockwise", size: .regular) {
                            viewModel.continueScan()
                        }
                    } else {
                        noteText("这一级没有占空间的内容", symbol: "tray")
                    }
                } else {
                    // 有条目，只是被搜索 / 类型筛选挡住了
                    noteText("没有匹配的条目", symbol: "magnifyingglass")
                    CareActionButton("清除筛选", size: .regular) {
                        viewModel.query = ""
                        viewModel.kindFilter = nil
                    }
                }
            }
        }
        .padding(DS.Space.s3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func noteText(_ text: String, symbol: String) -> some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(CMM.textDim)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(CMM.textSub)
                .multilineTextAlignment(.center)
        }
    }

    private func row(_ node: LensViewModel.Node) -> some View {
        LensListRow(
            node: node,
            levelBytes: viewModel.current?.sizeBytes ?? 0,
            isChecked: viewModel.checked.contains(node.path),
            isHovered: hoveredPath == node.path,
            isFlashing: flashPath == node.path,
            onToggle: { withAnimation(DS.Motion.quick) { viewModel.toggleChecked(node) } },
            onEnter: node.isDirectory ? { onEnter(node) } : nil,
            onDoubleAction: {
                if node.isDirectory { onEnter(node) } else { onQuickLook(node) }
            }
        )
        .id(node.path)
        .onHover { inside in
            if inside {
                hoveredPath = node.path
            } else if hoveredPath == node.path {
                hoveredPath = nil
            }
        }
        .contextMenu { rowMenu(node) }
    }

    @ViewBuilder
    private func rowMenu(_ node: LensViewModel.Node) -> some View {
        if node.isCheckable {
            Button(viewModel.checked.contains(node.path) ? "取消勾选" : "勾选") { viewModel.toggleChecked(node) }
        }
        if node.isDirectory {
            Button("进入") { onEnter(node) }
        } else {
            Button("快速查看") { onQuickLook(node) }
            Button("打开") { NSWorkspace.shared.open(node.url) }
        }
        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
        Button("拷贝路径") { viewModel.copyPaths([node]) }
        Divider()
        if node.isCheckable {
            Button("移到废纸篓", role: .destructive) { onTrash([node]) }
            Button("永久删除…", role: .destructive) { onDelete([node]) }
        }
    }

    // MARK: 动作条

    private var actionBar: some View {
        let checked = viewModel.checkedNodes
        let singleFile = checked.count == 1 && !checked[0].isDirectory ? checked[0] : nil
        return HStack(spacing: DS.Space.s2) {
            if checked.isEmpty {
                Text("点行勾选 · 双击进入")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textDim)
                    .lineLimit(1)
            } else {
                Text("已勾选 \(checked.count) 项 · \(formatLensBytes(viewModel.checkedBytes))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Space.s2)
            circleButton("eye", label: "快速查看", enabled: singleFile != nil) {
                if let singleFile { onQuickLook(singleFile) }
            }
            circleButton("magnifyingglass.circle", label: "在 Finder 中显示", enabled: !checked.isEmpty) {
                NSWorkspace.shared.activateFileViewerSelecting(checked.map(\.url))
            }
            CareActionButton(
                "移到废纸篓", systemImage: "trash", tint: .danger,
                enabled: !checked.isEmpty && !viewModel.isTrashing,
                menuItems: {
                    AnyView(
                        Button("永久删除…", role: .destructive) { onDelete(checked) }
                    )
                }
            ) {
                onTrash(checked)
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, DS.Space.s2)
    }

    private func circleButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? CMM.accent : CMM.textDim)
                .frame(width: 24, height: 24)
                .background(Circle().fill(CMM.pill))
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle())
        .disabled(!enabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// 清单的一行：点行勾选，双击进入（文件是快速查看），文件夹行尾的「›」也是进入。
/// 底色里那条色带的长短 = 占这一级的比例
private struct LensListRow: View {
    let node: LensViewModel.Node
    let levelBytes: Int64
    let isChecked: Bool
    let isHovered: Bool
    let isFlashing: Bool
    let onToggle: () -> Void
    /// 文件夹行尾的「›」；文件没有
    let onEnter: (() -> Void)?
    /// 双击：文件夹进入，文件快速查看
    let onDoubleAction: () -> Void

    var body: some View {
        Button(action: activate) {
            HStack(spacing: DS.Space.s2) {
                checkmark.frame(width: 16)
                LensSwatch(kind: node.kind, unknown: node.isUnsized || node.isUnreadable)
                Text(node.displayName)
                    .font(.system(size: 12, weight: node.isDirectory ? .medium : .regular))
                    .foregroundStyle(node.isCheckable ? Color.primary : CMM.textSub)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(node.sizeText)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
                    .frame(width: 72, alignment: .trailing)
                // 占比：数字下面一根小量条，长短 = 占这一级的比例
                VStack(spacing: 3) {
                    Text(node.percentText(levelBytes: levelBytes) ?? " ")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(CMM.textDim)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(CMM.track)
                            if share > 0 {
                                Capsule().fill(node.kind.color).frame(width: max(2, geometry.size.width * share))
                            }
                        }
                    }
                    .frame(height: 2.5)
                }
                .frame(width: 44)
                if let onEnter {
                    // 标签先取成变量：带插值的字面量直接挂在这条修饰符链末尾，
                    // Xcode 27.3 的编译器类型检查超时（"unable to type-check … in reasonable time"）
                    let enterLabel = "进入 \(node.displayName)"
                    Button(action: onEnter) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(CMM.textSub)
                            .frame(width: 18, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("进入")
                    .accessibilityLabel(enterLabel)
                } else {
                    Color.clear.frame(width: 18, height: 1)
                }
            }
            .padding(.horizontal, DS.Space.s2 + 2)
            .frame(height: 28)
            .background(rowBackground)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(node.displayName)，\(node.sizeText)\(isChecked ? "，已勾选" : "")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: isChecked ? "取消勾选" : "勾选") { onToggle() }
        .accessibilityAction(named: "进入") { onEnter?() }
        .accessibilityAction(named: "快速查看") { if !node.isDirectory { onDoubleAction() } }
    }

    /// 双击的第二下：把第一下的勾选还原，再做双击的事
    private func activate() {
        if let event = NSApp.currentEvent, event.type == .leftMouseUp, event.clickCount >= 2 {
            onToggle()
            onDoubleAction()
        } else {
            onToggle()
        }
    }

    @ViewBuilder
    private var checkmark: some View {
        if node.isUnreadable {
            Image(systemName: "lock.fill")
                .font(.system(size: 10))
                .foregroundStyle(CMM.textDim)
                .accessibilityHidden(true)
        } else {
            Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 13))
                .foregroundStyle(isChecked ? CMM.accent : CMM.textDim)
                .accessibilityHidden(true)
        }
    }

    /// 占这一级的比例；没量到的是 0
    private var share: CGFloat {
        guard node.sizeBytes > 0, levelBytes > 0 else { return 0 }
        return CGFloat(Double(node.sizeBytes) / Double(levelBytes))
    }

    private var rowBackground: some View {
        ZStack(alignment: .leading) {
            if isChecked {
                Rectangle().fill(CMM.selectedFill)
            } else if isHovered {
                Rectangle().fill(CMM.hoverFill)
            }
            if isFlashing {
                Rectangle().fill(CMM.selectedFill)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(CMM.selectedStroke, lineWidth: 1.5)
                    .padding(2)
            }
        }
    }
}

// MARK: - 面包屑 / 色块

/// 面包屑里可以点的一级
private struct PathCrumb: View {
    let node: LensViewModel.Node
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(node.displayName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? CMM.accent : CMM.textSub)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 150, alignment: .leading)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(hover ? CMM.pillHover : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("回到 \(node.displayName)")
    }
}

/// 图例 / 读数前的色块
private struct LensSwatch: View {
    let kind: LensKind
    /// 没量到的目录是中性色，不是类型色
    var unknown = false

    var body: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(unknown ? CMM.trackStrong : kind.color)
            .frame(width: 9, height: 9)
            .accessibilityHidden(true)
    }
}

// MARK: - 环形图

/// 环形图（旭日图，Canvas 渲染）：圆心是当前目录，第一环是它的子项，再往外是子项的子项
///（最多三环）。扇区角度 = 大小，颜色 = 内容类型，文件夹越往外的一环越浅。
/// 只管导航，不管勾选：勾选在清单里做，这里只给勾上的第一环扇区描一圈白边
struct SunburstView: View {
    let node: LensViewModel.Node
    /// 第一环画的条目：大头 + 「其余」聚合块
    let visible: [LensViewModel.Node]
    /// 当前这一级的合计：标注里的百分比按它算
    let levelBytes: Int64
    /// 当前这一级的内容版本（见 LensViewModel.revision）
    let revision: Int
    var hoveredPath: String?
    var checked: Set<String> = []
    /// 圆心可点 = 返回上一级
    var canGoUp = false
    var interactive = true
    let onHover: (LensViewModel.Node?) -> Void
    let onHubHover: (Bool) -> Void
    /// 点了扇区；nil = 点了圆心
    let onTap: (LensViewModel.Node?) -> Void

    struct Segment {
        let node: LensViewModel.Node
        /// 第几环（1 起）
        let ring: Int
        /// 所属的第一环扇区：悬停时整支一起提亮
        let root: String
        let start: Double
        let end: Double
        let rIn: CGFloat
        let rOut: CGFloat
        var mid: Double { (start + end) / 2 }
        var span: Double { end - start }
    }

    struct Caption {
        struct Line {
            let text: String
            let point: CGPoint
            let font: NSFont
        }

        /// 一到两行：名字（一行放不下又有空白可折时折成两行），第一环的大扇区再加一行读数
        let lines: [Line]
        let ring: Int
        /// 中性的扇区（「其余」）用墨色字
        let ink: Color
    }

    struct Placement {
        var center = CGPoint.zero
        /// 圆心（写合计读数的那一块）的半径
        var hubRadius: CGFloat = 0
        /// 圆心读数的字号：放不下 15 号就往下退
        var hubFontSize: CGFloat = 15
        var segments: [Segment] = []
        var captions: [Caption] = []
    }

    nonisolated static let full = Double.pi * 2
    /// 扇区之间、环之间留的缝
    nonisolated static let gap: CGFloat = 2
    nonisolated static let maxRings = 3


    /// 排布只在这些输入变了时才重做（悬停 / 勾选每帧都会重画，不能每次重排）
    private final class LayoutCache {
        var revision = -1
        var size = CGSize.zero
        var placement = Placement()
    }
    @State private var cache = LayoutCache()
    @State private var hubHovered = false
    /// 上一次报给外面的悬停对象，没变就不重复报
    @State private var hoverKey: String?

    var body: some View {
        GeometryReader { _ in
            Canvas { context, size in
                draw(placed(in: size), in: &context)
            }
            // 排布在画布回调里按需做，不挂 onAppear：那一拍在有些宿主里不来
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard interactive else { return }
                switch phase {
                case .active(let point):
                    if let segment = hit(at: point) {
                        hover(segment.node.path, node: segment.node, hub: false)
                    } else if canGoUp, isHub(point) {
                        hover("", node: nil, hub: true)
                    } else {
                        hover(nil, node: nil, hub: false)
                    }
                case .ended:
                    hover(nil, node: nil, hub: false)
                }
            }
            .onTapGesture(coordinateSpace: .local) { point in
                guard interactive else { return }
                if let segment = hit(at: point) {
                    onTap(segment.node)
                } else if canGoUp, isHub(point) {
                    onTap(nil)
                }
            }
        }
        // 指到扇区 / 圆心上是手型
        .pointerStyle(interactive && (hoverKey != nil) ? .link : .default)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("磁盘占用环形图")
        .accessibilityValue("\(node.displayName)，\(node.sizeText)，\(visible.count) 个扇区")
    }

    private func hover(_ key: String?, node: LensViewModel.Node?, hub: Bool) {
        let key = key ?? (hub ? "hub" : nil)
        guard key != hoverKey else { return }
        hoverKey = key
        hubHovered = hub
        onHover(node)
        onHubHover(hub)
    }

    // MARK: 排布与命中

    private func placed(in size: CGSize) -> Placement {
        guard size.width > 10, size.height > 10 else { return Placement() }
        if cache.revision != revision || cache.size != size {
            cache.revision = revision
            cache.size = size
            cache.placement = Self.layout(node: node, visible: visible, levelBytes: levelBytes, in: size)
        }
        return cache.placement
    }

    private func hit(at point: CGPoint) -> Segment? {
        let placement = placed(in: cache.size)
        let (radius, angle) = Self.polar(point, center: placement.center)
        return placement.segments.last { segment in
            guard radius >= segment.rIn, radius < segment.rOut else { return false }
            return (angle >= segment.start && angle < segment.end)
                || (angle + Self.full >= segment.start && angle + Self.full < segment.end)
        }
    }

    private func isHub(_ point: CGPoint) -> Bool {
        let placement = placed(in: cache.size)
        return Self.polar(point, center: placement.center).radius <= placement.hubRadius
    }

    /// 屏幕坐标 → （到圆心的距离，从 12 点方向顺时针的角度，范围 −π…π）。
    /// 排布的原点不在 12 点（最大的一块居中对着 12 点），所以角度可能跨过 ±π，比较时要按圈数对齐
    nonisolated static func polar(_ point: CGPoint, center: CGPoint) -> (radius: CGFloat, angle: Double) {
        let dx = point.x - center.x, dy = point.y - center.y
        return (sqrt(dx * dx + dy * dy), atan2(dx, -dy))
    }

    /// 把一个角度挪进扇区所在的圈（加減整圈），落在扇区附近
    nonisolated static func aligned(_ angle: Double, to segment: Segment) -> Double {
        var value = angle
        while value < segment.mid - Double.pi { value += full }
        while value > segment.mid + Double.pi { value -= full }
        return value
    }

    nonisolated static func point(_ center: CGPoint, _ angle: Double, _ radius: CGFloat) -> CGPoint {
        CGPoint(x: center.x + radius * CGFloat(sin(angle)), y: center.y - radius * CGFloat(cos(angle)))
    }

    /// 排布：圆心 + 各环扇区 + 放得下的标注。纯函数，离线测试直接调。
    /// 第一环按大小占角度；文件夹已展开时，它的子项在它的角度范围内按同样规则再分一环
    nonisolated static func layout(
        node: LensViewModel.Node, visible: [LensViewModel.Node], levelBytes: Int64, in size: CGSize
    ) -> Placement {
        var placement = Placement()
        let side = min(size.width, size.height)
        let sized = visible.filter { $0.sizeBytes > 0 }
        guard side > 60, !sized.isEmpty else { return placement }
        let total = Double(sized.reduce(0) { $0 + $1.sizeBytes })
        let hub = side * 0.125
        var outer = side / 2 - gap
        let rings = ringCount(of: sized)
        // 只有一环时别摊成一圈肥环
        let thickness = rings == 1 ? min(outer - hub, hub * 1.8) : (outer - hub) / CGFloat(rings)
        outer = hub + thickness * CGFloat(rings)
        placement.center = CGPoint(x: size.width / 2, y: size.height / 2)
        placement.hubRadius = hub
        placement.hubFontSize = hubFontSize(node.sizeText, width: hub * 2 - 18)

        func radii(_ ring: Int) -> (rIn: CGFloat, rOut: CGFloat) {
            (hub + thickness * CGFloat(ring - 1) + gap / 2, hub + thickness * CGFloat(ring) - gap / 2)
        }

        // 最大的一块居中对着 12 点：那儿的环是横着的，最放得下字；顺时针依次排下去
        let origin = -Double(sized[0].sizeBytes) / total * full / 2
        var angle = origin
        for (index, item) in sized.enumerated() {
            // 最后一个直接接回起点，别因为舍数留一道缝
            let end = index == sized.count - 1 ? origin + full : angle + Double(item.sizeBytes) / total * full
            let (rIn, rOut) = radii(1)
            placement.segments.append(
                Segment(node: item, ring: 1, root: item.path, start: angle, end: end, rIn: rIn, rOut: rOut)
            )
            fillChildren(of: item, root: item.path, start: angle, end: end, ring: 2, radii: radii, into: &placement)
            angle = end
        }
        placement.captions = placement.segments.compactMap { caption(for: $0, center: placement.center, levelBytes: levelBytes) }
        return placement
    }

    /// 有几环：第一环总是有；有已展开的目录才有第二环，它们里面还有已展开的才有第三环
    nonisolated static func ringCount(of sized: [LensViewModel.Node]) -> Int {
        var rings = 1
        for item in sized {
            guard item.isDirectory, item.isExpanded else { continue }
            let kids = item.children.filter { $0.sizeBytes > 0 }
            if !kids.isEmpty { rings = max(rings, 2) }
            let deeper = kids.contains { kid in
                kid.isDirectory && kid.isExpanded && kid.children.contains { $0.sizeBytes > 0 }
            }
            if deeper { rings = 3 }
        }
        return rings
    }

    nonisolated private static func fillChildren(
        of parent: LensViewModel.Node, root: String, start: Double, end: Double, ring: Int,
        radii: (Int) -> (rIn: CGFloat, rOut: CGFloat), into placement: inout Placement
    ) {
        guard parent.isDirectory, parent.isExpanded, ring <= maxRings else { return }
        let kids = parent.children.filter { $0.sizeBytes > 0 }
        guard !kids.isEmpty else { return }
        let (rIn, rOut) = radii(ring)
        // 父扇区自己才几十点宽的，里面的子项只会挤成一片白线：保持整块父目录的颜色
        let (parentIn, parentOut) = radii(ring - 1)
        guard (end - start) * Double((parentIn + parentOut) / 2) >= 26 else { return }
        // 占比按父目录的大小算：直接放在父目录里的零散文件没有自己的扇区，
        // 它们的那一角保持父目录的颜色
        let base = max(Double(parent.sizeBytes), Double(kids.reduce(0) { $0 + $1.sizeBytes }))
        // 窄于 5pt 的不单独画，并进父目录的颜色（再窄就是一片白线）
        let minSpan = Double(5 / ((rIn + rOut) / 2))
        let kidsTotal = kids.reduce(0) { $0 + $1.sizeBytes }
        var angle = start
        var served: Int64 = 0
        for (index, kid) in kids.enumerated() {
            // 终点按累计大小算：父目录自己直接放着的内容没有子扇区，它们的那一角留在最后，
            // 保持父目录的颜色（早先让最后一个子扇区接到头，把它撑大过）
            served += kid.sizeBytes
            let next = index == kids.count - 1 && Double(kidsTotal) >= base ? end : start + Double(served) / base * (end - start)
            if next - angle >= minSpan {
                placement.segments.append(
                    Segment(node: kid, ring: ring, root: root, start: angle, end: next, rIn: rIn, rOut: rOut)
                )
                fillChildren(of: kid, root: root, start: angle, end: next, ring: ring + 1, radii: radii, into: &placement)
            }
            angle = next
        }
    }

    nonisolated private static func hubFontSize(_ text: String, width: CGFloat) -> CGFloat {
        for size: CGFloat in [15, 13, 11]
        where text.size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width <= width {
            return size
        }
        return 11
    }

    // MARK: 标注

    /// 放得下的标注。先试扇区正中间，读数放不下就往靠边的位置再找找——环只有在 12 点 / 6 点方向
    /// 才是横着的，斜方向上一圈只有几十点宽，横着放不下两行字。字在扇区允许的范围里居中，
    /// 不必正对半径方向。每一行是（文字，相对半径方向中线的偏移， 字体），按优先级从高到低试
    nonisolated private static func caption(for segment: Segment, center: CGPoint, levelBytes: Int64) -> Caption? {
        let arc = segment.span * Double((segment.rIn + segment.rOut) / 2)
        guard arc >= 22, segment.rOut - segment.rIn >= 15 else { return nil }
        let isAggregate = segment.node.path.isEmpty
        let ink: Color = (isAggregate || segment.node.isUnreadable) ? CMM.textSub : .white
        let nameFont = NSFont.systemFont(ofSize: segment.ring == 1 ? 10 : 9, weight: segment.ring == 1 ? .semibold : .medium)
        let detailFont = NSFont.systemFont(ofSize: 9)
        let name = isAggregate ? segment.node.name : segment.node.displayName
        // 名字一行放不下时折成两行：只在有空白可折时（「Application Support」）
        let words = name.split(separator: " ").map(String.init)
        let wrapped = words.count >= 2 ? [words.dropLast().joined(separator: " "), words[words.count - 1]] : []

        typealias Option = (score: Int, lines: [(text: String, offset: CGFloat, font: NSFont)])
        var options: [Option] = []
        if isAggregate {
            options = [(2, [(name, 0, nameFont)]), (2, [("其余", 0, nameFont)])]
        } else {
            // 第一环的普通扇区带第二行读数
            if segment.ring == 1 {
                options.append((3, [(name, -7, nameFont), (segment.node.detailText(levelBytes: levelBytes), 7, detailFont)]))
            }
            options.append((2, [(name, 0, nameFont)]))
            if wrapped.count == 2 {
                options.append((2, [(wrapped[0], -7, nameFont), (wrapped[1], 7, nameFont)]))
            }
        }
        options.append((1, [(segment.node.sizeText, 0, nameFont)]))

        let radius = (segment.rIn + segment.rOut) / 2

        /// 这个角度上放得下这几行就返回每行的中心，放不下返回 nil
        func attempt(_ angle: Double, _ lines: [(text: String, offset: CGFloat, font: NSFont)]) -> [Caption.Line]? {
            let probe = point(center, angle, radius)
            let rooms = lineRooms(segment, center: center, anchor: probe, offsets: lines.map(\.offset))
            var placed: [Caption.Line] = []
            for (index, line) in lines.enumerated() {
                // 在这一行可用的范围里居中（不必正对着半径方向）
                let half = (line.text.size(withAttributes: [.font: line.font]).width + 8) / 2
                let low = rooms[index].minX + half, high = rooms[index].maxX - half
                guard low <= high else { return nil }
                placed.append(Caption.Line(
                    text: line.text, point: CGPoint(x: min(max(probe.x, low), high), y: probe.y + line.offset), font: line.font
                ))
            }
            return placed
        }

        let best = options[0].score
        var chosen: (score: Int, lines: [Caption.Line])?
        // 正中间先试；不够好再试靠边的位置（那里可能更接近 12 点 / 6 点的方向）
        var angles = [segment.mid]
        if segment.span >= 0.6 {
            angles += [0.18, 0.82, 0.32, 0.68].map { segment.start + segment.span * $0 }
        }
        for angle in angles {
            for option in options {
                // 同样的分数只认先试的：靠中间的角度、不折行的写法
                if let score = chosen?.score, score >= option.score { continue }
                if let lines = attempt(angle, option.lines) {
                    chosen = (option.score, lines)
                    break
                }
            }
            if chosen?.score == best { break }
        }
        guard let chosen else { return nil }
        return Caption(lines: chosen.lines, ring: segment.ring, ink: ink)
    }

    /// 以 anchor 为基准放几行字（每行给出相对 anchor 的上下偏移）：每一行的上沿、下沿各扫一条横带，
    /// 两条带里能伸到的范围取交集——扇区的边是斜的，只看中线会高估。返回每行左右可用的一条
    nonisolated private static func lineRooms(
        _ segment: Segment, center: CGPoint, anchor: CGPoint, offsets: [CGFloat]
    ) -> [(minX: CGFloat, maxX: CGFloat)] {
        let rIn = segment.rIn + 4, rOut = segment.rOut - 4
        var tops = offsets.map { _ in (minX: anchor.x, maxX: anchor.x) }
        var bottoms = offsets.map { _ in (minX: anchor.x, maxX: anchor.x) }
        guard rOut > rIn else { return offsets.map { _ in (minX: anchor.x, maxX: anchor.x) } }
        // 只看 anchor 左右各 90°：更远的地方字也够不着
        let anchorAngle = aligned(polar(anchor, center: center).angle, to: segment)
        let a0 = max(segment.start, anchorAngle - Double.pi / 2), a1 = min(segment.end, anchorAngle + Double.pi / 2)
        guard a1 > a0 else { return offsets.map { _ in (minX: anchor.x, maxX: anchor.x) } }
        let radial = max(2, Int(rOut - rIn)), angular = max(4, Int(Double(rOut) * (a1 - a0)))
        for i in 0...radial {
            let radius = rIn + (rOut - rIn) * CGFloat(i) / CGFloat(radial)
            for j in 0...angular {
                let angle = a0 + (a1 - a0) * Double(j) / Double(angular)
                let x = center.x + radius * CGFloat(sin(angle)), y = center.y - radius * CGFloat(cos(angle))
                for (line, offset) in offsets.enumerated() {
                    if abs(y - (anchor.y + offset - 6)) <= 1.2 {
                        tops[line].minX = min(tops[line].minX, x)
                        tops[line].maxX = max(tops[line].maxX, x)
                    }
                    if abs(y - (anchor.y + offset + 6)) <= 1.2 {
                        bottoms[line].minX = min(bottoms[line].minX, x)
                        bottoms[line].maxX = max(bottoms[line].maxX, x)
                    }
                }
            }
        }
        return zip(tops, bottoms).map { (minX: max($0.minX, $1.minX), maxX: min($0.maxX, $1.maxX)) }
    }

    /// 扇区的轮廓（多边形逼近圆弧）。inset 是往里收的量——扇区之间、环之间的缝是真留出来的
    nonisolated static func sectorPath(_ segment: Segment, center: CGPoint, inset: CGFloat) -> Path {
        let rIn = segment.rIn + inset, rOut = segment.rOut - inset
        guard rOut - rIn > 0.5 else { return Path() }
        let whole = segment.span >= full - 1e-6
        // 让出的角度：窄扇区最多让出两成，免得收到没
        let shave = whole ? 0 : min(inset / ((rIn + rOut) / 2), segment.span * 0.2)
        let a0 = segment.start + shave, a1 = segment.end - shave
        guard a1 > a0 else { return Path() }
        // 每 0.03 弧度一个点：半径 200 时弦高 0.02pt，看不出来是折线
        let steps = max(4, Int((a1 - a0) / 0.03))
        var path = Path()
        path.move(to: point(center, a0, rOut))
        for step in 1...steps {
            path.addLine(to: point(center, a0 + (a1 - a0) * Double(step) / Double(steps), rOut))
        }
        for step in stride(from: steps, through: 0, by: -1) {
            path.addLine(to: point(center, a0 + (a1 - a0) * Double(step) / Double(steps), rIn))
        }
        path.closeSubpath()
        return path
    }

    // MARK: 绘制

    private func draw(_ placement: Placement, in context: inout GraphicsContext) {
        // 悬停的是哪一支（第一环的那个扇区）
        let hoveredRoot = placement.segments.first { $0.node.path == hoveredPath }?.root

        for segment in placement.segments {
            let path = Self.sectorPath(segment, center: placement.center, inset: Self.gap / 2)
            guard !path.isEmpty else { continue }
            let item = segment.node
            if item.path.isEmpty {
                context.fill(path, with: .color(CMM.neutral))
            } else if item.isUnreadable {
                context.fill(path, with: .color(CMM.trackStrong))
            } else {
                context.fill(path, with: .color(item.kind.ringColor(depth: segment.ring)))
                // 整支（这个目录和它里面各层）一起提亮，指着的那个更亮
                if hoveredRoot == segment.root {
                    context.fill(path, with: .color(.white.opacity(0.07)))
                }
            }
            if hoveredPath == item.path {
                context.fill(path, with: .color(.white.opacity(0.14)))
                context.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            }
        }

        // 勾上的第一环扇区：内侧一圈白边 + 对勾徽标
        for segment in placement.segments where segment.ring == 1 && checked.contains(segment.node.path) {
            let path = Self.sectorPath(segment, center: placement.center, inset: Self.gap / 2 + 1.5)
            context.fill(path, with: .color(.white.opacity(0.16)))
            context.stroke(path, with: .color(.white), lineWidth: 2)
            let spot = Self.point(placement.center, segment.mid, segment.rIn + 12)
            context.fill(
                Path(ellipseIn: CGRect(x: spot.x - 7, y: spot.y - 7, width: 14, height: 14)),
                with: .color(.white)
            )
            context.draw(
                Text(Image(systemName: "checkmark")).font(.system(size: 8, weight: .bold)).foregroundColor(CMM.accent),
                at: spot, anchor: .center
            )
        }

        // 圆心：这一级的合计
        let hubRadius = placement.hubRadius - Self.gap / 2
        context.fill(
            Path(ellipseIn: CGRect(
                x: placement.center.x - hubRadius, y: placement.center.y - hubRadius,
                width: hubRadius * 2, height: hubRadius * 2
            )),
            with: .color(hubHovered && canGoUp ? CMM.selectedFill : CMM.pill)
        )
        context.draw(
            Text(node.sizeText)
                .font(.system(size: placement.hubFontSize, weight: .semibold).monospacedDigit())
                .foregroundColor(.primary),
            at: CGPoint(x: placement.center.x, y: placement.center.y - 7), anchor: .center
        )
        context.draw(
            Text("共 \(node.children.count) 项").font(.system(size: 10)).foregroundColor(CMM.textSub),
            at: CGPoint(x: placement.center.x, y: placement.center.y + 9), anchor: .center
        )

        for caption in placement.captions {
            for line in caption.lines {
                context.draw(Text(line.text).font(Font(line.font)).foregroundColor(caption.ink), at: line.point, anchor: .center)
            }
        }
    }
}
