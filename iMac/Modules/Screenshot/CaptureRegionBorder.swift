import AppKit

/// 操作区域边框：录屏 / 滚动长截图期间一直描在选区四周，标明正在处理的范围。
/// 不响应鼠标（区内的内容照常操作）、不抢 key、不进画面（sharingType = .none）
@MainActor
final class CaptureRegionBorder {
    private var panel: NSPanel?
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
    }

    func show(for rect: CGRect) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // 窗口比录区各边宽 3pt：边线整条画在录区**外侧**，不压内容
        panel.setFrame(rect.insetBy(dx: -3, dy: -3), display: false)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.animationBehavior = .none
        panel.contentView = CaptureBorderView(color: color)
        return panel
    }
}

/// 边框自绘：外圈半透明深色晕 + 内圈主题色——深浅背景上都看得清
private final class CaptureBorderView: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) 未实现")
    }

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let halo = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3
        )
        halo.lineWidth = 3
        NSColor.black.withAlphaComponent(0.35).setStroke()
        halo.stroke()

        let line = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1.25, dy: 1.25), xRadius: 3, yRadius: 3
        )
        line.lineWidth = 2
        color.setStroke()
        line.stroke()
    }
}
