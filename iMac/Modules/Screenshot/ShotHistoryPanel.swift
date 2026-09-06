import AppKit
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
        window.contentView = NSHostingView(rootView: ShotHistoryView(onClose: { [weak window] in
            window?.orderOut(nil)
        }))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        ModuleSettingsShortcut.install(for: window, moduleID: "screenshot")
        self.window = window
    }
}

/// 历史视图：大图网格铺满 + 全窗预览遮罩
struct ShotHistoryView: View {
    var onClose: (() -> Void)?

    @ObservedObject private var store = ShotHistoryStore.shared
    @State private var previewIndex: Int?
    @State private var confirmClear = false

    private let columns = [
        GridItem(.adaptive(minimum: 240), spacing: DS.Space.s3)
    ]

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            gridPane

            if previewIndex != nil {
                previewOverlay
                    .zIndex(10)
                    .transition(.opacity)
            }
        }
        .alert("清空全部截图历史？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                store.clearAll()
                previewIndex = nil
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
                    LazyVGrid(columns: columns, spacing: DS.Space.s3) {
                        ForEach(Array(store.items.enumerated()), id: \.element.id) { index, item in
                            ThumbnailCell(
                                item: item,
                                onPreview: { previewIndex = index },
                                onCopy: { copyItem(item) },
                                onPin: { pin(item) },
                                onSave: { save(item) },
                                onDelete: {
                                    store.remove(item)
                                    previewIndex = nil
                                }
                            )
                        }
                    }
                    .padding(DS.Space.s3)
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

    // MARK: - 全窗预览

    private var previewOverlay: some View {
        let items = store.items
        let index = previewIndex.flatMap { items.indices.contains($0) ? $0 : nil }
        return ZStack {
            Color.black.opacity(0.88)
                .ignoresSafeArea()
                .onTapGesture { previewIndex = nil }

            if let index {
                let item = items[index]
                VStack(spacing: 0) {
                    // 顶栏：尺寸 + 操作
                    HStack(spacing: DS.Space.s2) {
                        Text("\(index + 1) / \(items.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                        Text("\(item.pixelWidth) × \(item.pixelHeight)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                        Text(Self.dateFormatter.string(from: item.date))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                        Spacer()
                        overlayButton("doc.on.doc", "复制") { copyItem(item) }
                        overlayButton("pin", "贴图") { pin(item) }
                        overlayButton("square.and.arrow.down", "保存") { save(item) }
                        overlayButton("trash", "删除") {
                            store.remove(item)
                            if items.isEmpty { previewIndex = nil } else { previewIndex = min(index, items.count - 2) }
                        }
                        overlayButton("xmark", "关闭") { previewIndex = nil }
                    }
                    .padding(.horizontal, DS.Space.s3)
                    .padding(.vertical, DS.Space.s2)

                    // 大图 + 左右切换
                    HStack(spacing: DS.Space.s2) {
                        Button {
                            if let i = previewIndex, i > 0 { previewIndex = i - 1 }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.white.opacity(0.12)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(index == 0)
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .help("上一张（←）")

                        PreviewImage(item: item)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.vertical, DS.Space.s2)

                        Button {
                            if let i = previewIndex, i < items.count - 1 { previewIndex = i + 1 }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.white.opacity(0.12)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(index == items.count - 1)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .help("下一张（→）")
                    }
                    .padding(.horizontal, DS.Space.s3)
                    .padding(.bottom, DS.Space.s3)
                }
            }
        }
    }

    private func overlayButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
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
        VStack(spacing: 6) {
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
                .aspectRatio(4 / 3, contentMode: .fit)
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

            Text(ShotHistoryView.dateFormatter.string(from: item.date))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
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

/// 预览大图（原图按需解码）
private struct PreviewImage: View {
    let item: ShotHistoryStore.Item
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                ProgressView()
            }
        }
        .task(id: item.id) {
            image = ShotHistoryStore.shared.image(for: item)
        }
    }
}
