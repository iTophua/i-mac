import AppKit
import SwiftUI

/// 剪贴板面板：CopyX 式横向大卡片带。
///
/// 设计基调（v4，跟随系统深浅色）：
/// - 面板 = 主题墨纸底 + 蓝色模块色晕（全 app 单一主题），四角大圆角；
///   卡片比面板亮一档（浅色=白、深色=亮灰），靠阴影与细描边浮起。
/// - 色彩只出现在两处：类型徽标（每类一块高饱和小色标）与选中 accent；
///   文字全走 semantic（primary/secondary），深浅模式自适应。
/// - 顶栏一行：搜索井（限宽 440）＋ 类型筛选 chips ＋ 右侧工具钮，
///   无空洞也无超长输入框。
/// - 无缩放动效（防相邻卡片渲染叠压），选中 = accent 描边 + 淡彩底 + 光晕。
struct iMacClipboardPanelView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @ObservedObject private var monitor = ClipboardMonitor.shared
    @FocusState private var searchFocused: Bool
    /// 清空按钮两步确认：第一次点击进入待确认态（红色"确认清空"胶囊），
    /// 3 秒内再点才执行——清空不可撤销，误触一次不能代价这么大
    @State private var clearArmed = false
    @State private var clearArmToken = 0
    /// 面板根（themedPanel）注入的调色板
    @Environment(\.appPalette) private var palette
    /// 动效「生动」档（系统「减弱动态效果」或设置选了精简时为 false）
    @Environment(\.dsExpressive) private var expressive
    /// 筛选 chips 的滑动高亮：选中的那块胶囊在 chips 之间滑过去
    @Namespace private var chipHighlight

    init(viewModel: ClipboardPanelViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            cardRack
                .overlay(alignment: .bottom) {
                    if let toast = viewModel.toastText {
                        Label(toast, systemImage: "text.viewfinder")
                            .font(.caption)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(.black.opacity(0.82)))
                            .overlay {
                                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                            }
                            .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                            .padding(.bottom, 12)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            Divider()
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 面板外壳走主题：墨纸底 + 蓝色模块色晕 + 发光描边 + 投影一处定义。
        // .drawer = 宿主 NSPanel 自带系统窗口阴影、窗口高度固定（316）不再
        // 为投影留余量 padding（留了会压缩卡带可视区）
        .themedPanel(.clipboard, chrome: .drawer)
        .overlay {
            grabHandle()
        }
        .onAppear {
            viewModel.reload()
            searchFocused = true
        }
    }

    // MARK: - 键盘处理

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        // IME 组字中：回车=确认候选、方向键=翻页、退格=删拼音，全部放行
        if imeComposing { return .ignored }
        let hasCommand = press.modifiers.contains(.command)

        switch press.key {
        case .rightArrow, .downArrow:
            viewModel.move(1)
            return .handled
        case .leftArrow, .upArrow:
            viewModel.move(-1)
            return .handled
        case .return where hasCommand:
            viewModel.copyOnly()
            return .handled
        case .return:
            viewModel.enter(plain: press.modifiers.contains(.shift))
            return .handled
        case .tab where !hasCommand:
            // 多选用 Tab：空格会与中文输入法选字冲突，Tab 无输入语义
            viewModel.toggleMultiSelect()
            return .handled
        case .delete:
            let deleted = viewModel.deleteSelectedIfSearchEmpty()
            return deleted ? .handled : .ignored
        default:
            break
        }

        // ⌘1-9 快速选择；⌘P 收藏
        if hasCommand {
            if let digit = press.characters.first?.wholeNumberValue, (1...9).contains(digit) {
                viewModel.quickSelect(digit - 1)
                return .handled
            }
            if press.characters.lowercased() == "p" {
                viewModel.togglePin()
                return .handled
            }
            return .ignored
        }
        return .ignored // 可打印字符进入搜索框
    }

    // MARK: - 顶栏：一体工具条（CopyX 式整条：搜索 + 类型 + 工具）

    private var topBar: some View {
        HStack(spacing: 10) {
            DSSearchField(
                text: $viewModel.searchText,
                placeholder: "搜索剪贴板…",
                scale: .compact,
                focus: $searchFocused,
                onKeyPress: { press in
                    handleKeyPress(press)
                },
                iconColor: palette.accent
            )
            // 搜索限宽：工具条一行里 chips 与工具钮优先拿到想要的宽度，
            // 搜索在 180~300 之间伸缩（原先不限宽，会把 chips 挤成一坨）
            .frame(minWidth: 180, maxWidth: 300)

            Divider().frame(height: 18)

            typeFilterChips

            Divider().frame(height: 18)

            // 工具：暂停记录 / 清空 / 设置
            toolbarIcon(
                icon: monitor.isPaused ? "record.circle" : "pause.circle",
                tip: monitor.isPaused ? "恢复剪贴板记录" : "暂停记录（隐身）"
            ) {
                monitor.setPaused(!monitor.isPaused)
            }
            clearButton
            toolbarIcon(icon: "gearshape", tip: "剪贴板设置") {
                SettingsWindowController.shared.showWindow()
                NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: "clipboard")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        // 主题卡片：聚焦时描边转模块色并带一圈同色光晕（与翻译输入框同一副焦点态）
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.cardFill)
                .shadow(
                    color: searchFocused ? palette.accent.opacity(0.3) : .black.opacity(palette.isDark ? 0.22 : 0.05),
                    radius: searchFocused ? 8 : 7,
                    y: 2
                )
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    searchFocused ? palette.accent.opacity(0.8) : palette.cardBorder,
                    lineWidth: searchFocused ? 1.5 : 1
                )
        }
        .dsAnimate(DS.Motion.quick, value: searchFocused)
        .animation(.easeInOut(duration: 0.15), value: clearArmed)
        // 待确认态 3 秒后自动退出；token 变化会取消上一次计时
        .task(id: clearArmToken) {
            guard clearArmToken > 0 else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.15)) { clearArmed = false }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// 类型筛选 chips：占剩余宽度，超出后横向滚动（不反向挤压搜索框）。
    /// 单独拆成计算属性而不是内联在 topBar 里——内联时整条工具条是一个
    /// 巨型 ViewBuilder 表达式，编译器会报「unable to type-check this expression
    /// in reasonable time」
    private var typeFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                chip(title: "全部", isActive: viewModel.typeFilter == nil && !viewModel.pinnedOnly) {
                    viewModel.typeFilter = nil
                    viewModel.pinnedOnly = false
                }
                chip(title: "📌", isActive: viewModel.pinnedOnly) {
                    viewModel.pinnedOnly.toggle()
                }
                ForEach([iMacClipboardItemType.text, .url, .image, .files, .color], id: \.self) { type in
                    chip(title: type.displayName, isActive: viewModel.typeFilter == type) {
                        viewModel.typeFilter = viewModel.typeFilter == type ? nil : type
                    }
                }
            }
            // 选中胶囊在 chips 间滑动（matchedGeometry 的插入 / 移除要在同一个
            // 动画事务里），所以动画挂在整条上、以「当前选中项」为驱动值
            .animation(expressive ? DS.Motion.glide : nil, value: chipSelectionKey)
        }
        .frame(maxWidth: .infinity)
    }

    /// 当前选中的筛选项（全部 / 📌 / 某一类型），作为滑动高亮的动画驱动值
    private var chipSelectionKey: String {
        if viewModel.pinnedOnly { return "pinned" }
        return viewModel.typeFilter.map { "\($0)" } ?? "all"
    }

    /// 清空历史按钮（两步确认）：平时是普通工具钮，armed 后换成红色
    /// "确认清空"胶囊，3 秒不点自动退出待确认态
    @ViewBuilder
    private var clearButton: some View {
        if clearArmed {
            Button {
                clearArmed = false
                viewModel.clearAll()
            } label: {
                Label("确认清空", systemImage: "trash.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.red))
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        } else {
            toolbarIcon(icon: "trash", tip: "清空历史（保留收藏）") {
                withAnimation(.easeInOut(duration: 0.15)) { clearArmed = true }
                clearArmToken += 1
            }
        }
    }

    private func toolbarIcon(icon: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                }
        }
        .buttonStyle(DSPressButtonStyle())
        .help(tip)
    }

    private func chip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? .white : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background {
                    ZStack {
                        Capsule().fill(Color.primary.opacity(isActive ? 0 : 0.06))
                        if isActive {
                            // 滑动高亮：模块色渐变胶囊 + 同色光晕
                            Capsule()
                                .fill(LinearGradient(colors: palette.gradient, startPoint: .top, endPoint: .bottom))
                                .shadow(color: palette.halo.opacity(0.45), radius: 6, y: 2)
                                .matchedGeometryEffect(id: "active", in: chipHighlight)
                        }
                    }
                }
                .overlay {
                    if !isActive {
                        Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
                    }
                }
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.92))
    }

    // MARK: - 中部：横向大卡带

    private var cardRack: some View {
        ZStack {
            if viewModel.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(viewModel.searchText.isEmpty ? "复制点什么吧" : "没有匹配的结果")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHGrid(
                            rows: [GridItem(.fixed(ClipCardView.cardHeight))],
                            spacing: 12
                        ) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                let ocrStatus = viewModel.ocrStatuses[item.id]
                                ClipCardView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex,
                                    isMultiSelected: viewModel.multiSelection.contains(item.id),
                                    highlight: viewModel.searchText,
                                    ocrRunning: ocrStatus == .running,
                                    ocrDone: { if case .done = ocrStatus { return true } else { return false } }(),
                                    onPin: { viewModel.togglePin(item: $0) },
                                    onDelete: { viewModel.delete(item: $0) },
                                    onOCR: { viewModel.runOCR(for: $0) }
                                )
                                .id(item.id)
                                .onTapGesture {
                                    // 携带条目本身而非下标：列表异步刷新瞬间
                                    // 下标可能漂移，下标回贴会"点 A 贴 B"
                                    viewModel.syncSelection(to: item)
                                    viewModel.enter(plain: false, item: item)
                                }
                                .contextMenu {
                                    Button("复制") { viewModel.copy(item: item) }
                                    Button("粘贴为纯文本") { viewModel.enter(plain: true, item: item) }
                                    if item.type == .image {
                                        Button("识别文字并复制（OCR）") { viewModel.runOCR(for: item) }
                                    }
                                    Button(item.pinned ? "取消收藏" : "收藏（置顶）") { viewModel.togglePin(item: item) }
                                    Divider()
                                    Button("删除", role: .destructive) {
                                        viewModel.delete(item: item)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        scrollToSelection(proxy, index: newIndex)
                    }
                    .onChange(of: viewModel.scrollToSelectionToken) { _, _ in
                        scrollToSelection(proxy, index: viewModel.selectedIndex)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 把选中项滚到卡片带中间（越界时不动：列表刷新的瞬间下标可能已经不存在）
    private func scrollToSelection(_ proxy: ScrollViewProxy, index: Int) {
        guard viewModel.items.indices.contains(index) else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            proxy.scrollTo(viewModel.items[index].id, anchor: .center)
        }
    }

    // MARK: - 底部：键盘提示

    private var footerBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HintRow(pairs: [
                    ("←→↑↓", "选择"), ("⏎", "回贴"), ("⇧⏎", "纯文本"),
                    ("⌘⏎", "复制"), ("Tab", "多选"), ("⌘P", "收藏"),
                ])
            }
            Spacer(minLength: 4)
            Text(viewModel.footerCountText)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - 大卡片

/// 内容即卡片：图片卡整卡铺图、颜色卡整卡色块、其余类型是浮在面板上的
/// 亮色阅读卡。类型徽标（18pt 高饱和色块）是唯一彩色点缀；选中 = accent
/// 描边 + 淡彩底 + 光晕。不缩放卡片（相邻渲染叠压观感差，以光晕表达选中）。
struct ClipCardView: View {
    @Environment(\.colorScheme) private var scheme
    /// 面板根注入的调色板：选中底 / 选中光晕取模块色
    @Environment(\.appPalette) private var palette

    let item: iMacClipboardItem
    let isSelected: Bool
    let isMultiSelected: Bool
    /// 面板搜索词：用于在卡片正文里标出命中片段（拼音命中时自动不高亮）
    var highlight: String = ""
    var ocrRunning = false
    var ocrDone = false
    var onPin: ((iMacClipboardItem) -> Void)?
    var onDelete: ((iMacClipboardItem) -> Void)?
    var onOCR: ((iMacClipboardItem) -> Void)?

    @State private var hover = false

    static let cardWidth: CGFloat = 276
    static let cardHeight: CGFloat = 196
    private var cornerRadius: CGFloat { 16 }

    /// 卡片底：浅色 = 纯白（亮于面板）、深色 = 亮灰；选中 = 模块色薄染
    private var cardFill: Color {
        if isSelected { return palette.halo.opacity(scheme == .dark ? 0.20 : 0.16) }
        return scheme == .dark ? Color(white: 0.19) : Color.white
    }

    private var hoverSheen: Color {
        guard !isSelected, hover else { return .clear }
        return scheme == .dark ? Color.white.opacity(0.045) : Color.black.opacity(0.03)
    }

    var body: some View {
        Group {
            if item.type == .image {
                imageCard
            } else if item.type == .color {
                colorCard
            } else {
                contentCard
            }
        }
        .frame(width: Self.cardWidth, height: Self.cardHeight)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(hoverSheen)
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor : Color.primary.opacity(hover ? 0.16 : 0.08),
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .shadow(
            // 选中 = 模块色光晕把卡片托起来；平时 / 悬停是中性投影
            color: isSelected ? palette.halo.opacity(scheme == .dark ? 0.5 : 0.4) : .black.opacity(scheme == .dark ? 0.45 : (hover ? 0.16 : 0.09)),
            radius: isSelected ? 14 : (hover ? 9 : 4),
            y: isSelected ? 5 : (hover ? 3 : 1)
        )
        .overlay(alignment: .topLeading) {
            if isMultiSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.accentColor)
                    .padding(9)
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            }
        }
        .overlay(alignment: .topTrailing) {
            if hover {
                actionButtons
                    .padding(8)
                    .transition(.opacity.combined(with: .move(edge: .top).combined(with: .scale(scale: 0.9))))
            }
        }
        .animation(.easeInOut(duration: 0.14), value: isSelected)
        .animation(.easeInOut(duration: 0.1), value: hover)
        .onHover { hover = $0 }
    }

    // MARK: - 类型徽标

    private var typeColor: Color {
        switch item.type {
        case .text: Color(red: 0.42, green: 0.48, blue: 0.95)   // 靛
        case .url: Color(red: 0.18, green: 0.6, blue: 0.96)     // 蓝
        case .files: Color(red: 0.94, green: 0.6, blue: 0.22)   // 琥珀
        case .image: Color(red: 0.16, green: 0.72, blue: 0.58)  // 青绿
        case .color: Color(red: 0.88, green: 0.42, blue: 0.66)  // 粉
        }
    }

    @ViewBuilder
    private var typeBadge: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(typeColor)
            .frame(width: 18, height: 18)
            .overlay {
                Image(systemName: item.type.symbolName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }

    // MARK: - 图片卡：整卡铺图

    private var imageCard: some View {
        ZStack {
            Color.primary.opacity(0.05) // 加载中的浅底（自适应，非黑色块）
            CardImage(item: item)
        }
        .background(cardFill)
        .overlay(alignment: .bottom) {
            LinearGradient(
                colors: [.black.opacity(0.55), .black.opacity(0.15), .clear],
                startPoint: .bottom,
                endPoint: .top
            )
            .frame(height: 70)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomLeading) {
            metaRow
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 12)
                .padding(.bottom, 9)
        }
    }

    // MARK: - 颜色卡：整卡色块

    private var colorCard: some View {
        let hex = item.text ?? ""
        return ZStack {
            Color(nsColor: nsColorFromHex(hex) ?? .white)
            LinearGradient(
                colors: [.black.opacity(0.34), .clear],
                startPoint: .bottom,
                endPoint: .center
            )
            .allowsHitTesting(false)
        }
        .background(cardFill)
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 2) {
                Text(hex.uppercased())
                    .font(.system(size: 16, weight: .semibold, design: .monospaced))
                Text("HEX 颜色")
                    .font(.system(size: 10))
                    .opacity(0.8)
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .padding(.horizontal, 13)
            .padding(.bottom, 10)
        }
    }

    // MARK: - 阅读卡：文本 / 链接 / 文件

    private var contentCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 8)

            HStack(spacing: 6) {
                typeBadge
                Spacer(minLength: 4)
                if item.pinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                if item.copyCount > 1 {
                    Text("×\(item.copyCount)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if item.sourceApp != nil {
                    ClipboardSourceIcon(bundleID: item.sourceApp)
                        .frame(width: 13, height: 13)
                }
                RelativeTimeText(date: item.copiedAt)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 11)
        }
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(cardFill)
        )
    }

    @ViewBuilder
    private var contentBody: some View {
        switch item.type {
        case .text:
            // 预览按 charWrapped 插了零宽空格，搜索词同样过一遍 charWrapped：
            // 两边都带零宽空格，命中范围才能在同一条文本上对齐。
            // 只取开头一段——卡片显示不到那么多，长文本逐字符插值很贵
            // （截断长度见 ClipPreview.maxPreviewCharacters）
            Text(
                highlightedText(
                    Self.charWrapped(ClipPreview.preview(of: item.text ?? "")),
                    query: Self.charWrapped(highlight),
                    base: .system(size: 14)
                )
            )
                .font(.system(size: 14))
                .lineSpacing(2.5)
                .lineLimit(6)
                .truncationMode(.tail)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .help(ClipPreview.tooltip(of: item.text ?? ""))
        case .url:
            let url = item.text ?? ""
            VStack(alignment: .leading, spacing: 5) {
                Text(highlightedText(Self.host(of: url), query: highlight, base: .system(size: 16, weight: .semibold)))
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text(highlightedText(url, query: highlight, base: .system(size: 12)))
                    .font(.system(size: 12))
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .help(url)
        case .files:
            let paths = (item.text ?? "").split(separator: "\n")
            VStack(alignment: .leading, spacing: 5) {
                Text(paths.count > 1 ? "\(paths.count) 个文件" : "单个文件")
                    .font(.system(size: 14, weight: .medium))
                ForEach(paths.prefix(3), id: \.self) { path in
                    Text(highlightedText(String(path), query: highlight, base: .system(size: 12)))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .help(ClipPreview.tooltip(of: item.text ?? ""))
        default:
            EmptyView()
        }
    }

    // MARK: - 悬停操作

    private var actionButtons: some View {
        HStack(spacing: 4) {
            if item.type == .image {
                if ocrRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
                        .help("正在识别文字…")
                } else {
                    miniButton(
                        icon: ocrDone ? "checkmark" : "text.viewfinder",
                        tip: ocrDone ? "已复制识别文字" : "识别文字并复制",
                        tint: ocrDone ? .green : .primary
                    ) {
                        onOCR?(item)
                    }
                }
            }
            miniButton(
                icon: item.pinned ? "pin.fill" : "pin",
                tip: item.pinned ? "取消收藏" : "收藏（置顶）",
                tint: item.pinned ? .orange : .primary
            ) {
                onPin?(item)
            }
            miniButton(
                icon: "trash",
                tip: item.pinned ? "已收藏 · 先取消收藏才能删除" : "删除",
                tint: .primary
            ) {
                onDelete?(item)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.18), radius: 5, y: 1)
    }

    private func miniButton(icon: String, tip: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 25, height: 25)
                .contentShape(Circle())
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.82))
        .help(tip)
    }

    // MARK: - 元信息行（图片卡白字复用）

    private var metaRow: some View {
        HStack(spacing: 6) {
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
            }
            Spacer(minLength: 4)
            if item.copyCount > 1 {
                Text("×\(item.copyCount)")
                    .font(.system(size: 10).monospacedDigit())
            }
            if item.sourceApp != nil {
                ClipboardSourceIcon(bundleID: item.sourceApp)
                    .frame(width: 13, height: 13)
            }
            RelativeTimeText(date: item.copiedAt)
        }
    }

    // MARK: - 工具

    /// 字符间插入零宽空格：让预览按字符断行（不改变原文本内容）
    private static func charWrapped(_ source: String) -> String {
        guard !source.isEmpty else { return source }
        return source.map(String.init).joined(separator: "\u{200B}")
    }

    private static func host(of url: String) -> String {
        URL(string: url)?.host() ?? url
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func relativeTime(_ date: Date, now: Date = Date()) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - 相对时间（面板常驻，需自刷新）

/// 面板视图树不销毁，「3 分钟前」会停在首次渲染那一刻。周期时间线驱动刷新；
/// 等宽数字避免「9 秒前→10 秒前」时整行元信息左右抖动
private struct RelativeTimeText: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(ClipCardView.relativeTime(date, now: context.date))
                .font(.system(size: 10).monospacedDigit())
        }
    }
}

// MARK: - 卡内图片（cover 铺满 + 内存缓存）
// 尺寸钉死为卡片常量（276×196），不用 GeometryReader——懒加载网格内
// 的 GeometryReader 会拿到错误的布局提案，导致图片卡尺寸漂移、
// 边缘叠到相邻卡片上（截图历史重叠 bug 的根因）。

private struct CardImage: View {
    let item: iMacClipboardItem
    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?

    /// 卡内图片缓存：原先无 countLimit，且缓存的是**原始分辨率**位图
    /// ——卡片只有 276×196pt，5K 截图（5120×2880）全解一张约 60MB，
    /// 来回滚动几屏就能吃掉几个 G。这里先降采样到 2× 卡面（552px），
    /// 再按条目数 + 总成本封顶（约 128MB）
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 160
        cache.totalCostLimit = 128 * 1024 * 1024
        return cache
    }()

    /// 卡面尺寸（pt）。缩略图该出多大，按它和所在屏幕的倍率算——
    /// 铺满卡片的两个边都要够，见 ClipPreview.thumbnailMaxPixelSize
    private static let cardSize = CGSize(width: ClipCardView.cardWidth, height: ClipCardView.cardHeight)

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: ClipCardView.cardWidth, height: ClipCardView.cardHeight)
                    .clipped()
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: ClipCardView.cardWidth, height: ClipCardView.cardHeight)
        .clipped()
        .task(id: item.contentHash) {
            if let cached = Self.cache.object(forKey: item.contentHash as NSString) {
                image = cached
                return
            }
            let hash = item.contentHash
            let path = item.imagePath
            let card = Self.cardSize
            let scale = displayScale
            let loaded: NSImage? = await Task.detached(priority: .utility) {
                guard let path, let data = ClipboardBlobStore.shared.load(path) else { return nil }
                // ImageIO 缩略图：只读需要的像素，不把整张大图解码进内存
                //（NSImage(data:) 会完整解码原图）
                return Self.downsampledImage(from: data, card: card, scale: scale)
                    ?? NSImage(data: data)
            }.value
            if let loaded {
                let cost = Int(loaded.size.width * loaded.size.height) * 4
                Self.cache.setObject(loaded, forKey: hash as NSString, cost: max(cost, 1))
                image = loaded
            }
        }
    }

    /// 用 CGImageSource 直接生成缩略图：目标边长按「铺满卡片不放大」算
    /// （ClipPreview.thumbnailMaxPixelSize），保留朝向 Transform；失败返回 nil
    /// 由调用方退化到整图解码。
    /// nonisolated：在 detached 任务里调用，且只碰 ImageIO，无关主线程状态
    nonisolated private static func downsampledImage(from data: Data, card: CGSize, scale: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // 只读文件头拿原始宽高，不解码位图
        var pixelWidth: CGFloat = 0
        var pixelHeight: CGFloat = 0
        var orientation: UInt32 = 1
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
            pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
            orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
        }
        // 朝向 5~8 = 旋转 90°/270°（手机照片），下面的 WithTransform 会转正，
        // 宽高比对调过来再算
        if (5...8).contains(orientation) {
            swap(&pixelWidth, &pixelHeight)
        }
        let maxPixelSize = ClipPreview.thumbnailMaxPixelSize(
            imageWidth: pixelWidth, imageHeight: pixelHeight, card: card, scale: scale
        )
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            // 不让 ImageIO 在 source 里保留整图解码缓存——缩略图之外的
            // 解码位图（5K 截图 ≈56-236MB）随 source 释放，靠我们自己的
            // 小图缓存即可，否则反复滚动历史会把大块解码页囤在堆里
            kCGImageSourceShouldCache: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// hex → NSColor（卡片颜色预览用）
func nsColorFromHex(_ hex: String) -> NSColor? {
    var value: UInt64 = 0
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 else { return nil }
    return NSColor(
        red: CGFloat((value >> 16) & 0xFF) / 255,
        green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255,
        alpha: 1
    )
}
