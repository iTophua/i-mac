import AppKit
import Quartz
import SwiftUI

/// 截图历史面板：大图网格（悬停操作条）+ 单击全窗预览 + 复制/贴图/保存/删除。
@MainActor
final class ShotHistoryPanelController {
    static let shared = ShotHistoryPanelController()

    private var window: NSWindow?

    /// 截图期间不隐藏历史窗口（用户要求保持可见）。此前多版"截图期
    /// 隐藏/恢复"逻辑（orderOut→orderFront / 按 CGWindowList 顺序
    /// order(.below) 插回）正是"截图后窗口沉到其它窗口下"的来源——
    /// 截图流程本身（非激活设计）不会移动任何普通窗口，不碰它就
    /// 不会沉。代价是窗口若挡在截区内会被截进画面，由用户自行摆放。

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
        // 标准 titled 窗（系统底色、不透明标题栏）+ NSHostingView 直接作
        // contentView。此前用 NSVisualEffectView(behindWindow) 包**零初始
        // frame** 的 hosting + fullSizeContentView 透明窗的自绘玻璃组合——
        // 该宿主栈下 SwiftUI 的安全区与裁剪对内容绘制不可靠：滚动时整片
        // 网格内容飘进标题栏红绿灯区域、图片越界压邻卡，视图级修补
        // （clip / 换 NSImageView）都拦不住容器级越界绘制。现用实色底
        //（windowBackgroundColor），不透明、对比度稳定
        let hosting = NSHostingView(rootView: ShotHistoryView(onClose: { [weak window] in
            ShotHistoryQuickLook.shared.hide()
            window?.orderOut(nil)
        }))
        window.contentView = hosting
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
    /// moduleTint 注入的截图模块调色板
    @Environment(\.appPalette) private var palette

    var body: some View {
        ZStack {
            gridPane
        }
        // 标准 titled 窗：保留系统窗口底色，不叠 Material——玻璃半透明会让
        // 整窗发灰、对比度随壁纸漂移。模块色只落在两处：内容区顶部的品红色晕
        //（不呼吸）与缩略图悬停环 / 按钮的着色（moduleTint）
        .background {
            PanelBackdrop(palette: palette, breathing: false)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .moduleTint(.screenshot)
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
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 220), spacing: DS.Space.s3)], spacing: DS.Space.s3) {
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
        // 历史存的是原始像素（Retina 2x），按 1:1 折算成逻辑尺寸贴图。
        // 折算因子必须取**放置点所在屏**：截图可能在另一块屏完成（1x/2x
        // 不一致），用 NSScreen.main 会按错屏折算，贴图整倍放大或缩小
        //（PinWindowController.init 的窗口适配也是按放置点所在屏，同口径）
        let point = NSEvent.mouseLocation
        let screen = (NSScreen.screens ?? []).first { $0.frame.contains(point) } ?? NSScreen.main
        let scale = max(1, screen?.backingScaleFactor ?? 2)
        let pointSize = CGSize(
            width: CGFloat(item.pixelWidth) / scale,
            height: CGFloat(item.pixelHeight) / scale
        )
        PinWindowManager.shared.pin(image: image, preferredSize: pointSize, at: point)
    }

    private func save(_ item: ShotHistoryStore.Item) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.fileFormatter.string(from: item.date)).png"
        // 默认目录与其它保存入口一致（此前不开到截图目录）
        panel.directoryURL = ScreenshotModule.resolvedSaveDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // 面板确认过「替换」后目标仍在，copyItem 会因「文件已存在」失败——
            // 此前 try? 吞掉，同一张存两次到同一位置什么都没发生、也没有提示
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.copyItem(at: item.fileURL, to: url)
        } catch {
            NSSound.beep()
            let alert = NSAlert(error: error)
            alert.runModal()
        }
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
    /// moduleTint 注入的截图模块调色板（悬停描边）
    @Environment(\.appPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Group {
                    if let image {
                        // 图片渲染走 AppKit NSImageView：本宿主环境
                        // （NSVisualEffectView 包 NSHostingView）下 SwiftUI
                        // 对图片的绘制约束不可靠——滚动时 LazyVGrid 复用
                        // cell、图片异步到达后曾漂出卡片、画到标题栏红绿灯
                        // 区域。NSImageView 由 CALayer masksToBounds 兜底
                        // 裁剪，绘制不可能逸出视图边界
                        ThumbImageView(image: image)
                            .frame(width: 220, height: 155)
                    } else {
                        Rectangle()
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 220, height: 155)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))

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

            // 卡片底部信息条：时间 + 像素尺寸
            HStack(spacing: 6) {
                Image(systemName: "photo")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                Text(ShotHistoryView.dateFormatter.string(from: item.date))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(item.pixelWidth)×\(item.pixelHeight)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.045))
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            // 悬停不用缩放表达（放大渲染会叠到相邻卡），改模块色描边
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    hovering ? Color.accentColor.opacity(0.8) : palette.cardBorder,
                    lineWidth: hovering ? 1.5 : 1
                )
        }
        // 悬停 = 模块色光晕把缩略图托起来；平时是中性投影
        .shadow(
            color: hovering ? Color.accentColor.opacity(0.4) : .black.opacity(0.07),
            radius: hovering ? 9 : 3,
            y: hovering ? 3 : 1
        )
        .dsAnimate(DS.Motion.quick, value: hovering)
        .frame(width: 220)
        .task {
            image = ShotHistoryStore.shared.cellThumbnail(for: item)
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

/// AppKit 图片视图桥：cellThumbnail 已中心裁剪到 220×155 纵横比，
/// NSImageView 等比缩放即铺满；CALayer 裁剪保证绘制恒在视图边界内
private struct ThumbImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.contentsGravity = .resizeAspectFill
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image {
            view.image = image
        }
    }
}
