import AppKit
import SwiftUI

/// 贴图浮窗：置顶、拖动、滚轮缩放、双击复制、右键菜单（透明度/关闭）。
/// 多张共存，由 PinWindowManager 统一管理。
@MainActor
final class PinWindowController {
    let panel: NSPanel
    private var opacity: CGFloat = 1.0

    init(image: NSImage, screenPoint: NSPoint) {
        // 初始尺寸：图片适配上限 480pt
        var size = image.size
        let maxSide: CGFloat = 480
        if max(size.width, size.height) > maxSide {
            let scale = maxSide / max(size.width, size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }

        panel = NSPanel(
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

    func setOpacity(_ value: CGFloat) {
        opacity = value
        panel.alphaValue = value
    }

    func zoom(_ factor: CGFloat) {
        let frame = panel.frame
        let newWidth = min(1600, max(120, frame.width * factor))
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

/// 贴图内容视图（图片 + 滚轮缩放 + 右键菜单）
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
                Button("关闭贴图（双击也可关闭）", role: .destructive) {
                    controller.close()
                }
            }
            .gesture(
                MagnificationGesture().onEnded { value in
                    controller.zoom(value)
                }
            )
            .onTapGesture(count: 2) {
                // Snipaste 惯例：双击关闭贴图
                controller.close()
            }
    }
}

/// 贴图窗口管理器：多张共存
@MainActor
final class PinWindowManager {
    static let shared = PinWindowManager()

    private(set) var pins: [PinWindowController] = []

    func pin(image: NSImage, at point: NSPoint? = nil) {
        let location = point ?? NSEvent.mouseLocation
        let pin = PinWindowController(image: image, screenPoint: location)
        pins.append(pin)
    }

    func remove(_ pin: PinWindowController) {
        pins.removeAll { $0 === pin }
    }

    var count: Int { pins.count }

    func closeAll() {
        pins.forEach { $0.close() }
    }
}
