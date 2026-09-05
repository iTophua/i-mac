import AppKit
import SwiftUI

/// 剪贴板面板：Paste 风格两行卡片架。
/// 顶部搜索 + 类型筛选 chips，中部两行横向滚动卡片带（staggered 浮入动效），
/// 底部键盘提示条。↑↓ 跨行移动，←→ 沿行移动。
struct iMacClipboardPanelView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @FocusState private var searchFocused: Bool

    /// 便捷入口：模块传入关闭回调，内部自建 ViewModel
    init(onClose: (() -> Void)? = nil) {
        let vm = ClipboardPanelViewModel()
        vm.onDismiss = onClose
        self.viewModel = vm
    }

    init(viewModel: ClipboardPanelViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.5)
            cardRack
                .overlay(alignment: .bottom) {
                    if let toast = viewModel.toastText {
                        Label(toast, systemImage: "text.viewfinder")
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.ultraThinMaterial))
                            .overlay {
                                Capsule().strokeBorder(DS.hairline, lineWidth: 0.8)
                            }
                            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                            .padding(.bottom, 6)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            Divider().opacity(0.5)
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelChrome()
        .overlay {
            grabHandle()
        }
        .onAppear {
            viewModel.reload()
            searchFocused = true
        }
    }

    // MARK: - 键盘处理

    /// 输入法组字中（拼音候选未上屏）：按键属于输入法（空格选字/退格删字母），
    /// 不做任何快捷键拦截。组字期间文本框看似为空，仅判断 searchText 会误拦。
    private var imeComposing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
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
            if imeComposing { return .ignored }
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

    // MARK: - 顶部：搜索 + 筛选

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索剪贴板…（直接输入即搜索）", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onKeyPress { press in
                    handleKeyPress(press)
                }
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Divider().frame(height: 16)
            filterChips
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var filterChips: some View {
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
    }

    private func chip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? Color.white : Color.primary)
                .padding(.horizontal, DS.Space.s2)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.06)))
                )
                .overlay {
                    if !isActive {
                        Capsule().strokeBorder(DS.hairline, lineWidth: 0.8)
                    }
                }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.12), value: isActive)
    }

    // MARK: - 中部：单行卡片带（横向长面板，内容一行更清晰）

    /// 卡片带区域固定高度（176 卡 + 上下 8）：空态/任何筛选下面板结构恒定，
    /// 不会出现「全部」是卡片带、其他 tab 变成撑满面板的居中空态的布局跳变
    private var cardRack: some View {
        ZStack {
            if viewModel.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(viewModel.searchText.isEmpty ? "复制点什么吧" : "没有匹配的结果")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHGrid(
                            rows: [GridItem(.fixed(176))],
                            spacing: 8
                        ) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                let ocrStatus = viewModel.ocrStatuses[item.id]
                                iMacClipboardCardView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex,
                                    isMultiSelected: viewModel.multiSelection.contains(item.id),
                                    ocrRunning: ocrStatus == .running,
                                    ocrDone: { if case .done = ocrStatus { return true } else { return false } }(),
                                    onPin: { viewModel.togglePin(item: $0) },
                                    onDelete: { viewModel.delete(item: $0) },
                                    onOCR: { viewModel.runOCR(for: $0) }
                                )
                                .zIndex(index == viewModel.selectedIndex ? 1 : 0)
                                .id(item.id)
                                .onTapGesture {
                                    viewModel.selectedIndex = index
                                    viewModel.enter(plain: false)
                                }
                                .contextMenu {
                                    Button("复制") { viewModel.copy(item: item) }
                                    Button("粘贴为纯文本") {
                                        PasteService.paste(item, plainTextOnly: true, blobStore: .shared)
                                        viewModel.onDismiss?()
                                    }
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
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        guard viewModel.items.indices.contains(newIndex) else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(viewModel.items[newIndex].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(height: 192)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - 底部：键盘提示

    private var footerBar: some View {
        HStack {
            HintRow(pairs: [
                ("←→↑↓", "选择"), ("⏎", "回贴"), ("⇧⏎", "纯文本"),
                ("⌘⏎", "复制"), ("Tab", "多选"), ("⌘P", "收藏"),
            ])
            Spacer()
            Text(viewModel.footerCountText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
    }
}

// MARK: - 单张卡片

struct iMacClipboardCardView: View {
    let item: iMacClipboardItem
    let isSelected: Bool
    let isMultiSelected: Bool
    /// OCR 状态反馈：识别中转圈 / 完成短暂绿勾
    var ocrRunning = false
    var ocrDone = false
    /// 悬浮按钮回调——按卡片自身条目操作（无参版会错操作当前选中卡）
    var onPin: ((iMacClipboardItem) -> Void)?
    var onDelete: ((iMacClipboardItem) -> Void)?
    /// 图片卡：识别文字并复制到剪贴板
    var onOCR: ((iMacClipboardItem) -> Void)?

    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            preview
                .frame(maxHeight: .infinity)
            footer
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(width: 284, height: 176)
        .cardChrome(selected: isSelected || isMultiSelected)
        .overlay(alignment: .bottomTrailing) {
            if hover {
                HStack(spacing: 4) {
                    if item.type == .image {
                        if ocrRunning {
                            // 识别中：按钮变转圈
                            ProgressView()
                                .controlSize(.mini)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(.ultraThinMaterial))
                                .help("正在识别文字…")
                        } else {
                            miniButton(
                                icon: ocrDone ? "checkmark" : "text.viewfinder",
                                tip: ocrDone ? "已复制识别文字" : "识别文字并复制",
                                tint: ocrDone ? .green : .secondary
                            ) {
                                onOCR?(item)
                            }
                        }
                    }
                    miniButton(
                        icon: item.pinned ? "pin.fill" : "pin",
                        tip: item.pinned ? "取消收藏" : "收藏（置顶）",
                        tint: item.pinned ? .orange : .secondary
                    ) {
                        onPin?(item)
                    }
                    miniButton(icon: "trash", tip: "删除", tint: .secondary) {
                        onDelete?(item)
                    }
                }
                .padding(4)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .onHover { hover = $0 }
        .scaleEffect(isSelected ? 1.02 : hover ? 1.01 : 1.0)
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: isSelected)
        .animation(.easeInOut(duration: 0.12), value: hover)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: item.type.symbolName)
                .font(.caption)
                .foregroundStyle(.secondary)
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if let count = copyCountBadge {
                Text(count)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            iMacClipboardSourceIcon(bundleID: item.sourceApp)
                .frame(width: 14, height: 14)
            Text(Self.relativeTime(item.copiedAt))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var copyCountBadge: String? {
        item.copyCount > 1 ? "×\(item.copyCount)" : nil
    }

    @ViewBuilder
    private var preview: some View {
        switch item.type {
        case .text:
            // 零宽空格实现字符级断行：中文/URL/长单词也能贴满行宽，
            // 行尾不再留出与卡片左边距不一致的大片空白
            Text(Self.charWrapped(item.text ?? ""))
                .font(.body)
                .lineLimit(6)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .help(item.text ?? "")
        case .url:
            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: "link")
                    .foregroundStyle(.tint)
                Text(item.text ?? "")
                    .foregroundStyle(.blue)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .font(.body)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .help(item.text ?? "")
        case .image:
            iMacClipboardImagePreview(item: item)
        case .files:
            let paths = (item.text ?? "").split(separator: "\n")
            VStack(alignment: .leading, spacing: 3) {
                ForEach(paths.prefix(4), id: \.self) { path in
                    Label(String(path), systemImage: "doc")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if paths.count > 4 {
                    Text("…共 \(paths.count) 个文件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .color:
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: nsColorFromHex(item.text ?? "") ?? .white))
                    .frame(width: 40, height: 40)
                Text(item.text ?? "")
                    .font(.callout.monospaced())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// 字符间插入零宽空格：让预览按字符断行（不改变原文本内容）
    private static func charWrapped(_ source: String) -> String {
        guard !source.isEmpty else { return source }
        return source.map(String.init).joined(separator: "\u{200B}")
    }

    private var footer: some View {
        HStack {
            if isMultiSelected {
                Label("已选", systemImage: "checkmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }
            Spacer()
        }
        .frame(height: 12)
    }

    private func miniButton(icon: String, tip: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(5)
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(.plain)
        .help(tip)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func relativeTime(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - 图片预览（blob 加载 + 内存缓存）

struct iMacClipboardImagePreview: View {
    let item: iMacClipboardItem
    @State private var image: NSImage?

    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: item.contentHash) {
            if let cached = Self.cache.object(forKey: item.contentHash as NSString) {
                image = cached
                return
            }
            let hash = item.contentHash
            let path = item.imagePath
            let loaded: NSImage? = await Task.detached(priority: .utility) {
                guard let path, let data = ClipboardBlobStore.shared.load(path) else { return nil }
                return NSImage(data: data)
            }.value
            if let loaded {
                Self.cache.setObject(loaded, forKey: hash as NSString)
                image = loaded
            }
        }
    }
}

// MARK: - 来源 app 图标

struct iMacClipboardSourceIcon: View {
    let bundleID: String?
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app")
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: bundleID) {
            guard let bundleID, !bundleID.isEmpty else { return }
            let loaded = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let url = NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: bundleID
                ) else { return nil }
                return NSWorkspace.shared.icon(forFile: url.path)
            }.value
            icon = loaded
        }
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
