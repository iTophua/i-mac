import AppKit
import SwiftUI

/// 贴图浮窗：置顶、拖动、滚轮/捏合缩放、双击复制、角标点击关闭、
/// 鼠标悬停时按 Esc 关闭、右键菜单（透明度/重新编辑/关闭）。
/// 多张共存，由 PinWindowManager 统一管理。

/// 贴图面板：borderless NSPanel 默认不能成为 key window，覆写以支持单击聚焦
final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PinWindowController {
    let panel: PinPanel

    /// - Parameters:
    ///   - preferredSize: 期望显示尺寸（编辑器贴图传选区 point 尺寸，1:1 原大；
    ///     nil 时用图片自身尺寸）。超出可视区 90% 时等比收缩。
    init(image: NSImage, preferredSize: CGSize? = nil, screenPoint: NSPoint) {
        var size = preferredSize ?? image.size
        if let visible = NSScreen.main?.visibleFrame {
            let fit = min(
                1,
                (visible.width * 0.9) / size.width,
                (visible.height * 0.9) / size.height
            )
            size = CGSize(width: size.width * fit, height: size.height * fit)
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
        // 滚轮/捏合缩放：contentView 层接管（background NSView 收不到 scrollWheel）
        let hosting = EditorHostingView(rootView: view)
        hosting.onScrollDelta = { [weak self] delta in
            self?.zoom(delta > 0 ? 1.1 : 0.9)
        }
        hosting.onMagnify = { [weak self] magnification in
            self?.zoom(1 + magnification)
        }
        panel.contentView = hosting
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        PinWindowManager.shared.remove(self)
    }

    /// 重新编辑：关掉贴图，在贴图当前位置打开标注编辑器
    func reopenInEditor() {
        let image = (panel.contentView as? EditorHostingView<PinContentView>)?.rootView.image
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

/// 贴图内容视图（拖动窗口 + 双击复制 + 角标关闭 + 右键菜单）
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
            .overlay(alignment: .topLeading) {
                // 贴图角标：点击关闭这张贴图（Esc 悬停也可关闭）
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 1.5)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                    .help("点击关闭贴图（或鼠标移到贴图上按 Esc）")
                    .onTapGesture {
                        controller.close()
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
                Button("关闭贴图（点角标 / Esc）", role: .destructive) {
                    controller.close()
                }
            }
            .onTapGesture(count: 2) {
                // 双击复制（不关闭贴图）；关闭走角标/Esc
                controller.copyImage(image)
            }
    }
}

/// 贴图窗口管理器：多张共存 + 鼠标悬停贴图时按 Esc 关闭
@MainActor
final class PinWindowManager: ObservableObject {
    static let shared = PinWindowManager()

    @Published private(set) var pins: [PinWindowController] = []
    /// Esc 监听（有贴图才安装）：不依赖窗口焦点——鼠标悬停在贴图上按 Esc 即关
    private var escMonitors: [Any] = []

    func pin(image: NSImage, preferredSize: CGSize? = nil, at point: NSPoint? = nil) {
        let location = point ?? NSEvent.mouseLocation
        let pin = PinWindowController(image: image, preferredSize: preferredSize, screenPoint: location)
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

    /// 悬停命中的贴图（鼠标位置在某张贴图 frame 内）
    private func hoveredPin() -> PinWindowController? {
        let mouse = NSEvent.mouseLocation
        return pins.first { $0.panel.frame.contains(mouse) }
    }

    private func installEscMonitor() {
        guard escMonitors.isEmpty else { return }
        // app 激活时：仅当事件来自贴图窗口自身（编辑器打开时 Esc 归编辑器）
        escMonitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, // VK.escape
               let panel = event.window as? PinPanel,
               let pin = PinWindowManager.shared.pins.first(where: { $0.panel === panel }) {
                DispatchQueue.main.async { pin.close() }
            }
            return event
        })
        // app 后台时（贴图常态：不抢焦点）：鼠标悬停贴图上按 Esc 即关
        escMonitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return } // VK.escape
            DispatchQueue.main.async {
                if let pin = PinWindowManager.shared.hoveredPin() {
                    pin.close()
                }
            }
        })
    }

    private func uninstallEscMonitor() {
        escMonitors.forEach { NSEvent.removeMonitor($0) }
        escMonitors.removeAll()
    }
}
