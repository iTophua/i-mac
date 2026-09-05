import AppKit
import SwiftUI

/// 贴图浮窗：置顶、拖动、滚轮缩放、双击复制/关闭、单击选中后 Esc 关闭、
/// 右键菜单（透明度/重新编辑/关闭）。多张共存，由 PinWindowManager 统一管理。

/// 贴图面板：borderless NSPanel 默认不能成为 key window，
/// 覆写后单击贴图即可获取键盘焦点（Esc 关闭依赖此）
final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PinWindowController {
    let panel: PinPanel

    init(image: NSImage, screenPoint: NSPoint) {
        // 初始尺寸：图片适配上限 480pt
        var size = image.size
        let maxSide: CGFloat = 480
        if max(size.width, size.height) > maxSide {
            let scale = maxSide / max(size.width, size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }

        panel = PinPanel(
            contentRect: NSRect(
                origin: CGPoint(
                    x: screenPoint.x - size.width / 2,
                    y: screenPoint.y - size.height / 2
                ),
                size: size
            ),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true

        let view = PinContentView(image: image, controller: self)
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        PinWindowManager.shared.remove(self)
    }

    /// 重新编辑：关掉贴图，在贴图当前位置打开标注编辑器
    func reopenInEditor() {
        let image = (panel.contentView as? NSHostingView<PinContentView>)?.rootView.image
        let rect = panel.frame
        close()
        guard let image else { return }
        ScreenshotModule.shared.reopenEditor(image: image, at: rect)
    }

    func setOpacity(_ value: CGFloat) {
        panel.alphaValue = value
    }

    /// 缩放（围绕中心）
    func zoom(_ factor: CGFloat) {
        let frame = panel.frame
        let newWidth = min(2000, max(100, frame.width * factor))
        let newHeight = newWidth * frame.height / frame.width
        let newFrame = CGRect(
            x: frame.midX - newWidth / 2,
            y: frame.midY - newHeight / 2,
            width: newWidth,
            height: newHeight
        )
        panel.setFrame(newFrame, display: true, animate: false)
    }

    func copyImage(_ image: NSImage) {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }
}

/// 贴图内容视图（拖动窗口 + 滚轮缩放 + 单击选中 + 双击关闭 + 右键菜单）
private struct PinContentView: View {
    let image: NSImage
    let controller: PinWindowController
    @State private var opacity: Double = 1.0

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.primary.opacity(0.15))
            }
            .background {
                // 滚轮缩放（SwiftUI 无原生 wheel 事件，NSView 层转发给 controller）
                ScrollWheelRepresentable { deltaY in
                    controller.zoom(deltaY > 0 ? 1.1 : 0.9)
                }
            }
            .contextMenu {
                Slider(value: $opacity, in: 0.2...1) { editing in
                    if !editing {
                        controller.setOpacity(opacity)
                    }
                }
                .frame(width: 140)
                .accessibilityLabel("透明度")
                Divider()
                Button("复制原图") {
                    controller.copyImage(image)
                }
                Button("放大") { controller.zoom(1.25) }
                Button("缩小") { controller.zoom(0.8) }
                Divider()
                Button("重新编辑…") {
                    controller.reopenInEditor()
                }
                Button("关闭贴图（双击 / Esc）", role: .destructive) {
                    controller.close()
                }
            }
            .gesture(
                MagnificationGesture().onEnded { value in
                    controller.zoom(value)
                }
            )
            // 双击声明在前（否则单击抢先消费，双击永不触发）
            .onTapGesture(count: 2) {
                // Snipaste 惯例：双击关闭贴图
                controller.close()
            }
            .onTapGesture {
                // 单击：置为 key window，让 Esc 能关闭这张贴图
                controller.panel.makeKey()
            }
    }
}

/// 滚轮事件转发（NSView + representable 包装）
private final class ScrollWheelView: NSView {
    let onScroll: (CGFloat) -> Void

    init(onScroll: @escaping (CGFloat) -> Void) {
        self.onScroll = onScroll
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func scrollWheel(with event: NSEvent) {
        onScroll(event.scrollingDeltaY)
    }
}

private struct ScrollWheelRepresentable: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelView {
        ScrollWheelView(onScroll: onScroll)
    }

    func updateNSView(_ nsView: ScrollWheelView, context: Context) {}
}

/// 贴图窗口管理器：多张共存 + 统一 Esc 关闭当前选中的贴图
@MainActor
final class PinWindowManager: ObservableObject {
    static let shared = PinWindowManager()

    @Published private(set) var pins: [PinWindowController] = []
    /// Esc 监听：key window 是贴图时关闭它（有贴图才安装）
    private var escMonitor: Any?

    func pin(image: NSImage, at point: NSPoint? = nil) {
        let location = point ?? NSEvent.mouseLocation
        let pin = PinWindowController(image: image, screenPoint: location)
        pins.append(pin)
        installEscMonitor()
        objectWillChange.send()
    }

    func remove(_ pin: PinWindowController) {
        pins.removeAll { $0 === pin }
        if pins.isEmpty {
            uninstallEscMonitor()
        }
        objectWillChange.send()
    }

    var count: Int { pins.count }

    func closeAll() {
        pins.forEach { $0.panel.orderOut(nil) }
        pins.removeAll()
        uninstallEscMonitor()
        objectWillChange.send()
    }

    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, // VK.escape
                  let panel = event.window as? PinPanel,
                  let pin = PinWindowManager.shared.pins.first(where: { $0.panel === panel })
            else { return event }
            pin.close()
            return nil
        }
    }

    private func uninstallEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
        }
        escMonitor = nil
    }
}
