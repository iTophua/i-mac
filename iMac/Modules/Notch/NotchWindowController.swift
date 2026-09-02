import AppKit
import SwiftUI

/// 刘海灵动岛窗口控制器：
/// 物理刘海尺寸匹配（safeAreaInsets + auxiliaryTopLeft/RightArea，Atoll 同源算法）、
/// 悬停展开/移出收起、点击切换。窗口置 statusBar 层级，贴顶部居中。
@MainActor
final class NotchWindowController {
    struct NotchGeometry {
        let screen: NSScreen
        /// 物理刘海区域（屏幕全局坐标）
        let notchRect: CGRect
        var hasNotch: Bool { notchRect.width > 0 }
    }

    private let panel: NSPanel
    private let container: NotchContainerView
    private(set) var geometry: NotchGeometry?

    /// 展开尺寸
    private let expandedSize = CGSize(width: 460, height: 320)

    var onOpenChanged: ((Bool) -> Void)?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false

        container = NotchContainerView()
        container.onHoverChanged = { [weak self] hovering in
            self?.setHovering(hovering)
        }
        container.onToggle = { [weak self] in
            self?.toggle()
        }
        let hosting = NSHostingView(rootView: NotchRootView(controllerHolder: Holder(controller: self)))
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        hosting.frame = CGRect(origin: .zero, size: container.bounds.size)
        panel.contentView = container
    }

    /// 弱引用包装（SwiftUI 持有 controller 用）
    final class Holder: ObservableObject {
        weak var controller: NotchWindowController?
        init(controller: NotchWindowController?) {
            self.controller = controller
        }
    }

    // MARK: - 启动与定位

    func start() {
        // NSScreen.main 可能是外接屏（无刘海）——扫描选带安全区（刘海）的屏
        let screens = NSScreen.screens ?? []
        let screen = screens.first { $0.safeAreaInsets.top > 0 } ?? screens.first
        guard let screen else { return }
        geometry = Self.resolveNotchGeometry(on: screen)
        guard let geometry, geometry.hasNotch else {
            return
        }
        layoutClosed()
        panel.orderFrontRegardless()
    }

    func stop() {
        panel.orderOut(nil)
    }

    /// 物理刘海几何（Atoll sizing 算法：辅助区之间即刘海）
    static func resolveNotchGeometry(on screen: NSScreen) -> NotchGeometry? {
        let safeTop = screen.safeAreaInsets.top
        guard safeTop > 0 else { return nil }
        let frame = screen.frame
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea

        var notchRect: CGRect
        if let left, let right {
            notchRect = CGRect(
                x: left.maxX,
                y: frame.maxY - safeTop,
                width: right.minX - left.maxX,
                height: safeTop
            )
        } else {
            // 有安全区但无辅助区信息：用估算（菜单栏居中 10%）
            notchRect = CGRect(
                x: frame.midX - frame.width * 0.05,
                y: frame.maxY - safeTop,
                width: frame.width * 0.1,
                height: safeTop
            )
        }
        return NotchGeometry(screen: screen, notchRect: notchRect)
    }

    // MARK: - 开合状态

    private(set) var isOpen = false
    private var closeWorkItem: DispatchWorkItem?
    private var hovering = false

    private func setHovering(_ value: Bool) {
        hovering = value
        if value {
            closeWorkItem?.cancel()
            if !isOpen {
                open()
            }
        } else {
            // 移出 0.6s 后收起（避免边缘抖动）
            closeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.hovering else { return }
                self.close()
            }
            closeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
        }
    }

    func toggle() {
        isOpen ? close() : open()
    }

    private func open() {
        guard let geometry, geometry.hasNotch else { return }
        isOpen = true
        onOpenChanged?(true)
        let notch = geometry.notchRect
        let target = CGRect(
            x: notch.midX - expandedSize.width / 2,
            y: notch.maxY - expandedSize.height,
            width: expandedSize.width,
            height: expandedSize.height
        )
        animateFrame(to: target)
    }

    private func close() {
        isOpen = false
        onOpenChanged?(false)
        layoutClosed(animate: true)
    }

    private func layoutClosed(animate: Bool = false) {
        guard let geometry else { return }
        let notch = geometry.notchRect
        let target = notch
        if animate {
            animateFrame(to: target)
        } else {
            panel.setFrame(target, display: false)
        }
    }

    private func animateFrame(to target: CGRect) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.2, 0.3, 1) // 轻微过冲
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(target, display: true)
        }
    }
}

/// 内容容器：hover 追踪 + 点击
final class NotchContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onToggle: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        // 追踪区域下探 12pt，便于悬停触发
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: -6, dy: -12),
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }
}
