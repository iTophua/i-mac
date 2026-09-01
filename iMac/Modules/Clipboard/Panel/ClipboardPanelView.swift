import AppKit
import SwiftUI

/// 剪贴板面板：横向卡片架（Paste 风格）。
/// 顶部搜索 + 类型筛选 chips，中部单行横向滚动卡片带，底部键盘提示条。
struct ClipboardPanelView: View {
    @ObservedObject var viewModel: ClipboardPanelViewModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.5)
            cardRack
            Divider().opacity(0.5)
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            viewModel.reload()
            searchFocused = true
        }
    }

    // MARK: - 键盘处理

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        let hasCommand = press.modifiers.contains(.command)

        switch press.key {
        case .rightArrow:
            viewModel.move(1)
            return .handled
        case .leftArrow:
            viewModel.move(-1)
            return .handled
        case .return where hasCommand:
            viewModel.copyOnly()
            return .handled
        case .return:
            viewModel.enter(plain: press.modifiers.contains(.shift))
            return .handled
        case .space where !hasCommand:
            viewModel.toggleMultiSelect()
            return .handled
        case .delete:
            return viewModel.deleteSelectedIfSearchEmpty() ? .handled : .ignored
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
            // 键盘路由：处理导航/动作键，可打印字符返回 ignored 让其进入搜索框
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
            ForEach([ClipboardItemType.text, .url, .image, .files, .color], id: \.self) { type in
                chip(title: type.displayName, isActive: viewModel.typeFilter == type) {
                    viewModel.typeFilter = viewModel.typeFilter == type ? nil : type
                }
            }
        }
    }

    private func chip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    isActive
                        ? AnyShapeStyle(.primary.opacity(0.15))
                        : AnyShapeStyle(.quaternary.opacity(0.5)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 中部：横向卡片架

    private var cardRack: some View {
        Group {
            if viewModel.items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 32))
                        .foregroundStyle(.tertiary)
                    Text(viewModel.searchText.isEmpty ? "复制点什么吧" : "没有匹配的结果")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: true) {
                        LazyHStack(spacing: 10) {
                            ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                                ClipboardCardView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex,
                                    isMultiSelected: viewModel.multiSelection.contains(item.id),
                                    onPin: { viewModel.togglePin() },
                                    onDelete: { viewModel.delete(item: item) }
                                )
                                .id(item.id)
                                .onTapGesture {
                                    viewModel.selectedIndex = index
                                    viewModel.enter(plain: false)
                                }
                                .contextMenu {
                                    Button("复制") { viewModel.copyOnly() }
                                    Button("粘贴为纯文本") {
                                        if let item = viewModel.selectedItem {
                                            PasteService.paste(item, plainTextOnly: true, blobStore: .shared)
                                            viewModel.onDismiss?()
                                        }
                                    }
                                    if item.type == .image, let ocrText = item.ocrText {
                                        Button("复制识别文字（OCR）") {
                                            ClipboardMonitor.shared.performProgrammaticWrite {
                                                let pasteboard = NSPasteboard.general
                                                pasteboard.clearContents()
                                                pasteboard.setString(ocrText, forType: .string)
                                            }
                                        }
                                    }
                                    Button(item.pinned ? "取消收藏" : "收藏（置顶）") { viewModel.togglePin() }
                                    Divider()
                                    Button("删除", role: .destructive) {
                                        viewModel.delete(item: item)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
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
    }

    // MARK: - 底部：键盘提示

    private var footerBar: some View {
        HStack {
            Text("←→ 选择  ⏎ 回贴  ⇧⏎ 纯文本  ⌘⏎ 仅复制  Space 多选  ⌘1-9 快选  ⌘P 收藏  ⌫ 删除")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Text(viewModel.footerCountText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - 单张卡片

struct ClipboardCardView: View {
    let item: ClipboardItem
    let isSelected: Bool
    let isMultiSelected: Bool
    var onPin: (() -> Void)?
    var onDelete: (() -> Void)?

    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            preview
                .frame(maxHeight: .infinity)
            footer
        }
        .padding(10)
        .frame(width: 220, height: 148)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(.primary.opacity(isSelected ? 0.08 : 0.03))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    isMultiSelected ? Color.accentColor
                        : isSelected ? Color.primary.opacity(0.4) : Color.primary.opacity(0.08),
                    lineWidth: isMultiSelected || isSelected ? 1.5 : 1
                )
        }
        .overlay(alignment: .topTrailing) {
            if hover {
                HStack(spacing: 4) {
                    miniButton(icon: item.pinned ? "pin.fill" : "pin", tint: item.pinned ? .orange : .secondary) {
                        onPin?()
                    }
                    miniButton(icon: "trash", tint: .secondary) {
                        onDelete?()
                    }
                }
                .padding(4)
            }
        }
        .onHover { hover = $0 }
        .scaleEffect(isSelected ? 1.02 : 1.0)
        .animation(.spring(duration: 0.2), value: isSelected)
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
            ClipboardSourceIcon(bundleID: item.sourceApp)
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
            Text(item.text ?? "")
                .font(.caption)
                .lineLimit(5)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .url:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "link")
                    .font(.title3)
                    .foregroundStyle(.tint)
                Text(item.text ?? "")
                    .font(.caption)
                    .lineLimit(2)
                    .foregroundStyle(.blue)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .image:
            ZStack(alignment: .bottomLeading) {
                ClipboardImagePreview(item: item)
                if item.ocrText != nil {
                    // 含可识别文字角标
                    Label("文字", systemImage: "text.viewfinder")
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .padding(4)
                }
            }
        case .files:
            VStack(alignment: .leading, spacing: 4) {
                let paths = (item.text ?? "").split(separator: "\n")
                ForEach(paths.prefix(3), id: \.self) { path in
                    Label(String(path), systemImage: "doc")
                        .font(.caption)
                        .lineLimit(1)
                }
                if paths.count > 3 {
                    Text("…共 \(paths.count) 个文件")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .color:
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: nsColorFromHex(item.text ?? "") ?? .white))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text(item.text ?? "")
                    .font(.caption.monospaced())
            }
        }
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

    private func miniButton(icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint)
                .padding(5)
                .background(Circle().fill(.ultraThinMaterial))
        }
        .buttonStyle(.plain)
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

struct ClipboardImagePreview: View {
    let item: ClipboardItem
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

struct ClipboardSourceIcon: View {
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
