import AppKit
import SwiftUI

/// 启动台面板：居中上部、uTools 式紧凑网格。
/// 默认态：2 行最近使用（小卡片 7 列）+「展开全部」底栏（悬停自动展开）。
/// 展开态：全部应用（frecency 排序）+ 命令面板，内部滚动。
/// 搜索态：结果网格（小卡片）。
struct LauncherPanelView: View {
    @ObservedObject var viewModel: LauncherViewModel
    @ObservedObject private var appIndex: AppIndex
    @FocusState private var searchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    /// 当前主题（设置页改动经 @AppStorage KVO 传到这里，开着即换装）
    @AppStorage(LauncherTheme.storageKey) private var themeRaw = LauncherTheme.classic.rawValue

    @State private var expanded = false
    @State private var expandHovered = false

    /// 布局状态变化（折叠↔展开↔搜索）：模块在下一个主线程 tick 读
    /// hosting.fittingSize 动画改窗口尺寸（滚动区高度固定，fittingSize 确定）
    var onLayoutStateChanged: (() -> Void)?

    init(viewModel: LauncherViewModel, onLayoutStateChanged: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.appIndex = AppIndex.shared
        self.onLayoutStateChanged = onLayoutStateChanged
    }

    private var isSearching: Bool {
        !viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 当前主题在当前外观下的调色板（面板根算好，环境注入给卡片 / 底栏）
    private var palette: LauncherPalette {
        (LauncherTheme(rawValue: themeRaw) ?? .classic).palette(for: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            themeDivider
            if let plugin = viewModel.activePlugin {
                // 插件态（uTools 式）：输入条保留为 query 源，结果区换插件页
                PluginRunnerView(
                    viewModel: viewModel,
                    plugin: plugin,
                    keyword: viewModel.activeKeyword,
                    onLayoutStateChanged: notifyLayoutChange,
                    onPopOut: { LauncherModule.shared.popOutActivePlugin() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else if isSearching {
                resultsGrid
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            } else if expanded {
                expandedList
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                collapsedGrid
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                themeDivider
                expandFooter
            }
            if viewModel.activePlugin == nil, isSearching || expanded {
                themeDivider
            }
            footerBar
        }
        .frame(width: viewModel.pluginPanelWidth)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: expanded)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: isSearching)
        .animation(.spring(response: 0.3, dampingFraction: 0.9), value: viewModel.activePlugin != nil)
        .animation(.spring(response: 0.32, dampingFraction: 0.88), value: viewModel.pluginPanelWidth)
        // 主题质感层（线性氛围 + 霓虹光晕 + 噪点）：panelChrome 只画
        // panelBase（材质/实色），这些层依次叠在其上、内容之下
        .background {
            LauncherPanelBackground(palette: palette)
        }
        .panelChrome(.compact, background: palette.panelBase)
        .overlay {
            // 上缘受光：top→bottom 1px 内高光——玻璃面板的厚度感；
            // 深色主题里它是主描边（chrome 的深色 hairline 在暗底上不可见）
            RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [palette.edgeTop, palette.edgeBottom],
                        startPoint: .top, endPoint: .bottom
                    ),
                    lineWidth: 1
                )
                .padding(0.5) // 收进 chrome hairline 内侧，成双描边
        }
        .environment(\.launcherPalette, palette)
        // 投影余量：无边框窗口裁掉一切出界绘制，投影需要完整余量，
        // 否则贴窗口边被切成硬边灰角（翻译面板 outerMargin 同款做法）。
        // 紧凑投影余量 20pt（r14 + y6 的大软影）。窗口尺寸来自 fittingSize，padding 自动计入
        .padding(DS.compactShadow.margin)
        .onAppear {
            viewModel.refresh()
            searchFocused = true
            expanded = false
        }
        .onChange(of: viewModel.resetToken) { _, _ in
            // 呼出时的复位不做动画：窗口按默认态尺寸摆好后面板才出现，收拢
            // 动画只会在小一号的窗口里裁掉一截。onChange 里改状态不一定继承
            // 模块侧的事务，这里自己禁一遍
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                expanded = false
            }
            notifyLayoutChange()
        }
        .onChange(of: viewModel.query) { _, _ in
            expanded = false
            viewModel.refresh() // 插件态内部直接返回（query 由 runner 转发）
            notifyLayoutChange()
        }
        // 每次呼出把焦点交还搜索框（恢复插件态时焦点可能还在 WebView）
        .onChange(of: viewModel.focusRequestToken) { _, _ in
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: expanded) { _, newValue in
            viewModel.setExpanded(newValue) // 键盘导航域跟随界面形态
            notifyLayoutChange()
        }
        // 进出插件态 / 插件改尺寸：面板窗口尺寸要跟着重算（宽度先回落到
        // 680，高度按新 fittingSize）——否则关掉插件后窗口停在插件尺寸
        .onChange(of: viewModel.activePlugin != nil) { _, _ in notifyLayoutChange() }
        .onChange(of: viewModel.pluginPanelWidth) { _, _ in notifyLayoutChange() }
        .onChange(of: viewModel.results.isEmpty) { _, _ in
            notifyLayoutChange()
        }
    }

    private func notifyLayoutChange() {
        DispatchQueue.main.async { [onLayoutStateChanged] in
            onLayoutStateChanged?()
        }
    }

    /// 主题分隔线：深空给主题色（系统 Divider 在藏青玻璃上发黑），经典用系统
    @ViewBuilder
    private var themeDivider: some View {
        if let divider = palette.divider {
            Rectangle().fill(divider).frame(height: 1)
        } else {
            Divider()
        }
    }

    // MARK: - 搜索区

    private var searchBar: some View {
        DSSearchField(
            text: $viewModel.query,
            placeholder: searchPlaceholder,
            scale: .hero,
            focus: $searchFocused,
            iconColor: palette.searchIcon
        ) { press in
            handleKeyPress(press)
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s3)
    }

    /// 插件态输入框提示改为"将传给谁"，普通态维持原文案
    private var searchPlaceholder: String {
        if let plugin = viewModel.activePlugin {
            return "输入将传给「\(plugin.name)」…"
        }
        return "搜索应用或命令…"
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        // IME 组字中（拼音候选未上屏）：全部放行给输入法——
        // 回车=确认候选、方向键=翻页选字，拦截会误启动选中应用
        if imeComposing { return .ignored }

        // 插件态：回车 = 发送给插件（imac.onEnter），方向键不再驱动列表
        // 选中（列表已隐藏）；其余按键（含页面内导航）放行
        if viewModel.activePlugin != nil {
            if press.key == .return, !press.modifiers.contains(.command) {
                PluginRuntime.shared.pushEnterToActive()
                return .handled
            }
            return .ignored
        }

        let hasCommand = press.modifiers.contains(.command)

        switch press.key {
        case .rightArrow:
            viewModel.move(1)
            return .handled
        case .leftArrow:
            viewModel.move(-1)
            return .handled
        case .downArrow:
            viewModel.moveVertically(1)
            return .handled
        case .upArrow:
            viewModel.moveVertically(-1)
            return .handled
        case .return:
            viewModel.handleEnter(command: hasCommand)
            return .handled
        default:
            break
        }

        if hasCommand {
            if let digit = press.characters.first?.wholeNumberValue, (1...9).contains(digit) {
                viewModel.selectedIndex = min(digit - 1, viewModel.results.count - 1)
                viewModel.openSelected()
                return .handled
            }
        }
        return .ignored
    }

    // MARK: - 默认态（2 行最近使用）

    private var collapsedGrid: some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                    .font(.system(size: 10, weight: .semibold))
                Text("最近使用")
                    .font(.caption.bold())
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, DS.Space.s4)
            .padding(.top, DS.Space.s3)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: DS.Space.s2),
                    count: LauncherViewModel.columnsPerRow
                ),
                spacing: DS.Space.s3
            ) {
                // 渲染源 = 键盘域 results（默认态 results 即最近使用网格）：
                // 视图与回车取项永为同一数组，从结构上杜绝"高亮 A 启动 B"
                ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, item in
                    LauncherCardView(
                        item: item,
                        isSelected: index == viewModel.selectedIndex,
                        highlight: viewModel.query
                    )
                        .onTapGesture { viewModel.openItemFromTap(item) }
                        .contextMenu { itemContextMenu(item, index: index) }
                }
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.bottom, DS.Space.s2)
        }
    }

    /// 底栏：胶囊按钮（仅悬停按钮本身触发展开，同行空白不响应）
    private var expandFooter: some View {
        HStack {
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expandHovered ? 180 : 0))
                Text("展开全部")
                    .font(.caption.weight(.medium))
                Text("\(appIndex.entries.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(expandHovered ? palette.pillHoverFill : palette.pillFill)
            )
            .contentShape(Capsule())
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.15)) { expandHovered = hovering }
                if hovering {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        // 面板可能在静止光标下方弹出，onHover 会立刻误报一次；
                        // 只有指针自呼出后真实移动过才允许悬停自动展开
                        if expandHovered && !expanded && viewModel.pointerReallyMoved {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) {
                                expanded = true
                            }
                        }
                    }
                }
            }
            .onTapGesture {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { expanded = true }
            }
            .help("悬停或点击展开")
            Spacer()
        }
        .padding(.vertical, 8)
    }

    // MARK: - 展开态（全部应用 + 命令，滚动）

    private var expandedList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s3) {
                    sectionHeader("全部应用", count: viewModel.resultApps.count)
                    itemGrid(viewModel.resultApps)

                    if !viewModel.resultPlugins.isEmpty {
                        sectionHeader("插件", count: viewModel.resultPlugins.count)
                        itemGrid(viewModel.resultPlugins)
                    }

                    if !viewModel.resultCommands.isEmpty {
                        sectionHeader("命令", count: viewModel.resultCommands.count)
                        itemGrid(viewModel.resultCommands)
                    }
                }
                .padding(.horizontal, DS.Space.s3)
                .padding(.vertical, DS.Space.s2)
            }
            .frame(height: 420)
            .overlay(alignment: .bottom) {
                collapseFooter
                    .padding(.bottom, DS.Space.s1)
            }
            .onChange(of: viewModel.selectedIndex) { _, newIndex in
                guard viewModel.results.indices.contains(newIndex) else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    proxy.scrollTo(viewModel.results[newIndex].id, anchor: .center)
                }
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, DS.Space.s2)
    }

    private func itemGrid(_ items: [LauncherViewModel.Item]) -> some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: DS.Space.s2),
                count: LauncherViewModel.columnsPerRow
            ),
            spacing: DS.Space.s3
        ) {
            ForEach(Array(items.enumerated()), id: \.element.id) { _, item in
                // 展开态分区网格：选中按 id 对齐键盘域 results[selectedIndex]
                // （分区本地 index 与全列表 index 无关，不能用 index 比较）
                LauncherCardView(
                    item: item,
                    isSelected: viewModel.selectedItem?.id == item.id,
                    highlight: viewModel.query
                )
                .onTapGesture { viewModel.openItemFromTap(item) }
                .contextMenu { itemContextMenu(item, index: nil) }
            }
        }
    }

    private var collapseFooter: some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.up")
                .font(.system(size: 10, weight: .semibold))
            Text("收起")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        .onTapGesture {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { expanded = false }
        }
        .help("收起为两行最近使用")
    }

    // MARK: - 搜索态

    private var resultsGrid: some View {
        Group {
            if viewModel.results.isEmpty {
                VStack(spacing: DS.Space.s2) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的应用或命令")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 44)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(.flexible(), spacing: DS.Space.s2),
                                count: LauncherViewModel.columnsPerRow
                            ),
                            spacing: DS.Space.s3
                        ) {
                            ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, item in
                                LauncherCardView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex,
                                    highlight: viewModel.query
                                )
                                    .id(item.id)
                                    .onTapGesture { viewModel.openItemFromTap(item) }
                                    .contextMenu { itemContextMenu(item, index: index) }
                            }
                        }
                        .padding(DS.Space.s3)
                    }
                    .frame(height: viewModel.results.isEmpty ? nil : 208)
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        guard viewModel.results.indices.contains(newIndex) else { return }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            proxy.scrollTo(viewModel.results[newIndex].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func itemContextMenu(_ item: LauncherViewModel.Item, index: Int?) -> some View {
        if case .app(let entry) = item {
            // 需求：卡片不带运行角标，退出走右键菜单——只对正在运行的应用显示
            if LauncherViewModel.isAppRunning(bundleID: entry.bundleID) {
                Button("退出「\(entry.name)」") {
                    LauncherViewModel.quitApp(bundleID: entry.bundleID)
                }
            }
            Button("在 Finder 中显示") {
                if let index { viewModel.selectedIndex = index }
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
            Button("显示简介") {
                LauncherViewModel.showInfoInFinder(entry.url)
            }
        }
        if case .file(let hit) = item {
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)])
            }
            Button("显示简介") {
                LauncherViewModel.showInfoInFinder(URL(fileURLWithPath: hit.path))
            }
            Button("拷贝路径") {
                ClipboardMonitor.shared.performProgrammaticWrite {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(hit.path, forType: .string)
                }
            }
        }
    }

    // MARK: - 底部提示

    private var footerBar: some View {
        HStack {
            if viewModel.activePlugin != nil {
                // 插件态：列表快捷键无意义，操作提示在插件头（⏎ 发送 / esc 返回）
                HintRow(pairs: [
                    ("⏎", "发送给插件"),
                    ("esc", "返回启动台"),
                    (LauncherModule.hotkeyDisplayString, "关闭"),
                ])
            } else {
                HintRow(pairs: [
                    ("←→↑↓", "移动"),
                    ("⏎", "打开"),
                    ("⌘⏎", "Finder"),
                    ("⌘1-9", "快开"),
                    ("esc", "关闭"),
                ])
            }
            Spacer()
            if viewModel.activePlugin == nil {
                Text("\(viewModel.results.count) 个结果")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s2)
    }
}

// MARK: - 应用项（图标 + 名称；无卡片，Launchpad 式圆角高亮选择）

struct LauncherCardView: View {
    let item: LauncherViewModel.Item
    let isSelected: Bool
    /// 面板搜索词：标出标题里的命中片段（拼音命中时自动不高亮）
    var highlight: String = ""

    @State private var hover = false
    /// 面板根注入的当前主题调色板
    @Environment(\.launcherPalette) private var palette

    var body: some View {
        VStack(spacing: 6) {
            iconView
                .frame(width: 44, height: 44)
            Text(highlightedText(item.title, query: highlight, base: .system(size: 11)))
                .font(.system(size: 11))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, DS.Space.s2)
        .padding(.horizontal, 2)
        // 去卡片形态（需求）：静止态纯图标+名称，无底/描边/投影。
        // 选择效果走 Launchpad 同款：hover 浅灰圆角底、选中 accent 半透明圆角底，
        // 选中优先于 hover。高亮块水平内缩 4pt——不贴满 cell 全宽，贴合内容才不像板子。
        // 不缩放（同 ClipCardView 的理由：光栅化发虚、压邻居）。
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selectionFill)
                .padding(.horizontal, 4)
        }
        .overlay {
            // 选中块的内高光描边（0.5px，贴合高亮块）：玻璃按压的立体感
            if isSelected, let stroke = palette.selectedStroke {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 0.5)
                    .padding(.horizontal, 4)
            }
        }
        .overlay {
            if case .command(let command) = item {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(command.subtitle.components(separatedBy: " ·").first ?? "")
                            .font(.system(size: 7))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 3)
                    }
                }
                .padding(3)
            }
        }
        .animation(.easeInOut(duration: 0.12), value: isSelected)
        .animation(.easeInOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }

    /// 高亮底：选中 > hover > 透明（颜色来自当前主题调色板；
    /// 经典 = accent 实色，深空 = 青→粉渐变）
    private var selectionFill: AnyShapeStyle {
        if isSelected { return palette.selectedFill }
        if hover { return AnyShapeStyle(palette.hoverFill) }
        return AnyShapeStyle(.clear)
    }

    @ViewBuilder
    private var iconView: some View {
        switch item {
        case .app(let entry):
            if let icon = AppIndex.icon(for: entry) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
            } else {
                Image(systemName: "app.dashed")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        case .command(let command):
            GradientTile(
                systemImage: command.symbolName,
                colors: GradientTile.gradient(.indigo, .purple),
                size: 34
            )
        case .file(let hit):
            Image(nsImage: NSWorkspace.shared.icon(forFile: hit.path))
                .resizable()
                .scaledToFit()
                .frame(width: 32, height: 32)
        case .webSearch:
            GradientTile(
                systemImage: "safari",
                colors: GradientTile.gradient(.teal, .blue),
                size: 34
            )
        case .plugin(let plugin, _, _):
            if let icon = plugin.manifest.iconImage(in: plugin.directory) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
            } else {
                GradientTile(
                    systemImage: plugin.manifest.resolvedSymbol,
                    colors: GradientTile.gradient(.orange, .pink),
                    size: 34
                )
            }
        }
    }
}
