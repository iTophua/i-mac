import AppKit
import Quartz
import SwiftUI

/// 截图历史面板：大图网格（悬停操作条）+ 单击全窗预览 + 复制/贴图/保存/删除。
@MainActor
final class ShotHistoryPanelController {
    static let shared = ShotHistoryPanelController()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "截图历史"
        window.minSize = NSSize(width: 640, height: 440)
        window.isReleasedWhenClosed = false
        // 玻璃材质主题：fullSizeContentView 让 NSVisualEffectView 铺满
        // 整窗（含标题栏区域），红绿灯浮于玻璃上，标题栏不再透底分层
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .visible
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        // 玻璃材质由 AppKit 层承载（NSVisualEffectView behindWindow）；
        // SwiftUI Material 在 NSHostingView 清底场景渲染不可靠
        let hosting = NSHostingView(rootView: ShotHistoryView(onClose: { [weak window] in
            ShotHistoryQuickLook.shared.hide()
            window?.orderOut(nil)
        }))
        hosting.autoresizingMask = [.width, .height]
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.addSubview(hosting)
        window.contentView = effect
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        ModuleSettingsShortcut.install(for: window, moduleID: "screenshot")
        self.window = window
    }
}

/// 系统快速预览（QuickLook）：真实尺寸 + 滚轮/捏合缩放 + 全库翻页
@MainActor
final class ShotHistoryQuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = ShotHistoryQuickLook()
    private var items: [URL] = []

    /// 从第 index 张打开全库预览
    func show(items: [URL], at index: Int) {
        self.items = items
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = min(max(0, index), max(0, items.count - 1))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        QLPreviewPanel.shared()?.close()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { MainActor.assumeIsolated { items.count } }

    nonisolated func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { items[index] as NSURL }
    }
}

/// 历史视图：大图网格铺满 + 全窗预览遮罩
struct ShotHistoryView: View {
    var onClose: (() -> Void)?

    @ObservedObject private var store = ShotHistoryStore.shared
    @State private var confirmClear = false

    var body: some View {
        ZStack {
            gridPane
        }
        .alert("清空全部截图历史？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                store.clearAll()
                ShotHistoryQuickLook.shared.hide()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除 \(store.items.count) 张截图记录，已保存到其他位置的文件不受影响。")
        }
    }

    // MARK: - 网格

    private var gridPane: some View {
        VStack(spacing: 0) {
            if store.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    FlowLayout(spacing: DS.Space.s1) {
                        ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                            ThumbnailCell(
                                item: item,
                                onPreview: {
                                    ShotHistoryQuickLook.shared.show(
                                        items: store.items.map(\.fileURL),
                                        at: index
                                    )
                                },
                                onCopy: { copyItem(item) },
                                onPin: { pin(item) },
                                onSave: { save(item) },
                                onDelete: {
                                    store.remove(item)
                                    ShotHistoryQuickLook.shared.hide()
                                }
                            )
                        }
                    }
                    .padding(DS.Space.s1)
                }
            }

            Divider()

            HStack {
                Text("\(store.items.count) 张 · 上限 \(ShotHistoryStore.limit)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空") { confirmClear = true }
                    .disabled(store.items.isEmpty)
                Button("关闭") { onClose?() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
        }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Space.s2) {
            Spacer()
            Image(systemName: "camera.on.rectangle")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text("还没有截图记录")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("截图后复制、保存或贴图时会自动存入历史")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 操作

    private func copyItem(_ item: ShotHistoryStore.Item) {
        guard let image = store.image(for: item) else { return }
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    private func pin(_ item: ShotHistoryStore.Item) {
        guard let image = store.image(for: item) else { return }
        // 历史存的是原始像素（Retina 2x），按屏幕 scale 折算成逻辑尺寸 1:1 贴图
        let scale = max(1, NSScreen.main?.backingScaleFactor ?? 2)
        let pointSize = CGSize(
            width: CGFloat(item.pixelWidth) / scale,
            height: CGFloat(item.pixelHeight) / scale
        )
        PinWindowManager.shared.pin(image: image, preferredSize: pointSize)
    }

    private func save(_ item: ShotHistoryStore.Item) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.fileFormatter.string(from: item.date)).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? FileManager.default.copyItem(at: item.fileURL, to: url)
    }

    static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let fileFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()
}

/// 大图网格单元格：悬停浮出操作条（预览/复制/贴图/保存/删除），
/// 单击 = 预览，双击 = 贴图，右键菜单保留
private struct ThumbnailCell: View {
    let item: ShotHistoryStore.Item
    var onPreview: () -> Void
    var onCopy: () -> Void
    var onPin: () -> Void
    var onSave: () -> Void
    var onDelete: () -> Void

    @State private var hovering = false
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 2) {
            // 时间置顶
            HStack(spacing: 4) {
                Text(ShotHistoryView.dateFormatter.string(from: item.date))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
            ZStack {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle()
                            .fill(Color.primary.opacity(0.05))
                    }
                }
                .frame(height: 150)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: true, vertical: false)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(DS.hairline)
                }

                // 悬停操作条
                if hovering {
                    HStack(spacing: 10) {
                        hoverButton("arrow.up.left.and.arrow.down.right", "预览", onPreview)
                        hoverButton("doc.on.doc", "复制", onCopy)
                        hoverButton("pin", "贴图", onPin)
                        hoverButton("square.and.arrow.down", "保存", onSave)
                        hoverButton("trash", "删除", onDelete)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.6)))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onPin() }
            .onTapGesture { onPreview() }
            .onHover { hovering = $0 }
            .contextMenu {
                Button("预览") { onPreview() }
                Button("复制") { onCopy() }
                Button("贴图") { onPin() }
                Button("保存…") { onSave() }
                Divider()
                Button("删除", role: .destructive) { onDelete() }
            }

        }
        .task {
            image = ShotHistoryStore.shared.thumbnail(for: item)
        }
    }

    private func hoverButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// 简单流式布局：子项按自身尺寸紧凑换行（无拉伸/无填充分布的空隙）
private struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
