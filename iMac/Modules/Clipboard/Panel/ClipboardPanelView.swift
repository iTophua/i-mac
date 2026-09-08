import AppKit
import SwiftUI

/// 剪贴板面板：CopyX 风格垂直紧凑列表。
/// 顶部搜索框 + 独立类型筛选行，中部纵向列表（行 = 左类型缩略图/实色块/
/// 图片 cover + 中单行内容预览 + 来源与时间次行），底部键盘提示条。
/// ↑↓ 逐行移动（选中行自动滚动保持可见），⏎ 回贴，Tab 多选。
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
            filterBar
            Divider().opacity(0.5)
            itemList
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
                            .padding(.bottom, 8)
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
        case .downArrow:
            viewModel.move(1)
            return .handled
        case .upArrow:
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

    // MARK: - 顶部：搜索

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - 类型筛选行

    private var filterBar: some View {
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
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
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

    // MARK: - 中部：垂直紧凑列表

    private var itemList: some View {
        ZStack {
            if viewModel.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text(viewModel.searchText.isEmpty ? "复制点什么吧" : "没有匹配的结果")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                let ocrStatus = viewModel.ocrStatuses[item.id]
                                ClipboardRowView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex,
                                    isMultiSelected: viewModel.multiSelection.contains(item.id),
                                    ocrRunning: ocrStatus == .running,
                                    ocrDone: { if case .done = ocrStatus { return true } else { return false } }(),
                                    onPin: { viewModel.togglePin(item: $0) },
                                    onDelete: { viewModel.delete(item: $0) },
                                    onOCR: { viewModel.runOCR(for: $0) }
                                )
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
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        guard viewModel.items.indices.contains(newIndex) else { return }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            proxy.scrollTo(viewModel.items[newIndex].id, anchor: .center)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底部：键盘提示

    private var footerBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HintRow(pairs: [
                    ("↑↓", "选择"), ("⏎", "回贴"), ("⇧⏎", "纯文本"),
                    ("⌘⏎", "复制"), ("Tab", "多选"), ("⌘P", "收藏"),
                ])
            }
            Spacer(minLength: 4)
            Text(viewModel.footerCountText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
    }
}

// MARK: - 列表行

/// CopyX 风格行：类型缩略（图片 cover / 色块 / 渐变磁贴）＋单行内容预览
/// ＋ 来源与时间次行；悬停浮现操作钮，多选/收藏常驻角标。
private struct ClipboardRowView: View {
    let item: iMacClipboardItem
    let isSelected: Bool
    let isMultiSelected: Bool
    var ocrRunning = false
    var ocrDone = false
    var onPin: ((iMacClipboardItem) -> Void)?
    var onDelete: ((iMacClipboardItem) -> Void)?
    var onOCR: ((iMacClipboardItem) -> Void)?

    @State private var hover = false

    private let thumbSize: CGFloat = 42
    private let rowHeight: CGFloat = 60

    var body: some View {
        HStack(spacing: 10) {
            typeThumbnail
            VStack(alignment: .leading, spacing: 3) {
                primaryLine
                secondaryLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 6)
            trailingBadges
        }
        .padding(.horizontal, 10)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.14)
                        : (hover ? Color.primary.opacity(0.07) : Color.primary.opacity(0.035))
                )
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.7) : (hover ? DS.hairline : .clear),
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .animation(.easeInOut(duration: 0.13), value: isSelected)
        .animation(.easeInOut(duration: 0.1), value: hover)
        .onHover { hover = $0 }
    }

    // MARK: 类型缩略

    @ViewBuilder
    private var typeThumbnail: some View {
        Group {
            switch item.type {
            case .image:
                RowImageThumb(item: item, size: thumbSize)
            case .color:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: nsColorFromHex(item.text ?? "") ?? .white))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            case .text:
                typeTile([.systemIndigo, .systemBlue], symbol: "textformat")
            case .url:
                typeTile([.systemCyan, .systemBlue], symbol: "link")
            case .files:
                typeTile([.systemOrange, .systemYellow], symbol: "doc.on.doc")
            }
        }
        .frame(width: thumbSize, height: thumbSize)
    }

    private func typeTile(_ colors: [NSColor], symbol: String) -> some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(
                LinearGradient(
                    colors: colors.map(Color.init(nsColor:)),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
    }

    // MARK: 主预览

    private var primaryLine: some View {
        Text(primaryText)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isSelected ? Color.accentColor.opacity(0.95) : .primary)
            .lineLimit(1)
            .truncationMode(item.type == .url ? .middle : .tail)
            .help(item.text ?? "")
    }

    private var primaryText: String {
        switch item.type {
        case .text, .url:
            return item.text ?? ""
        case .files:
            let paths = (item.text ?? "").split(separator: "\n")
            if paths.isEmpty { return "文件" }
            return paths.count == 1 ? String(paths[0]) : "\(paths.count) 个文件 · \(paths[0])"
        case .image:
            // 有 OCR 结果优先展示识别出的文字，比「图片」二字有用
            if let ocr = item.ocrText, !ocr.isEmpty {
                return "图片 · \(ocr)"
            }
            return "图片"
        case .color:
            return (item.text ?? "").uppercased()
        }
    }

    // MARK: 次行：来源 + 时间 + 复制次数

    private var secondaryLine: some View {
        HStack(spacing: 5) {
            if item.sourceApp != nil {
                iMacClipboardSourceIcon(bundleID: item.sourceApp)
                    .frame(width: 12, height: 12)
            }
            Text(Self.relativeTime(item.copiedAt))
                .foregroundStyle(.secondary)
            if item.copyCount > 1 {
                Text("×\(item.copyCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            if item.type == .image, let ocr = item.ocrText, !ocr.isEmpty {
                Text("OCR")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(Capsule().fill(Color.purple.opacity(0.22)))
                    .foregroundStyle(.purple)
            }
        }
        .font(.system(size: 11))
    }

    // MARK: 行尾：常驻角标 / 悬停操作

    @ViewBuilder
    private var trailingBadges: some View {
        if isMultiSelected {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
        } else if item.pinned && !hover {
            Image(systemName: "pin.fill")
                .font(.system(size: 12))
                .foregroundStyle(.orange)
        }

        if hover {
            HStack(spacing: 3) {
                if item.type == .image {
                    if ocrRunning {
                        ProgressView()
                            .controlSize(.mini)
                            .frame(width: 26, height: 26)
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
            .padding(.leading, 6)
            .transition(.opacity.combined(with: .scale(scale: 0.85)))
        }
    }

    private func miniButton(icon: String, tip: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay {
                    Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.6)
                }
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

// MARK: - 行内图片缩略（cover 裁切 + 内存缓存）

private struct RowImageThumb: View {
    let item: iMacClipboardItem
    let size: CGFloat
    @State private var image: NSImage?

    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.06))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .frame(width: size, height: size)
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
