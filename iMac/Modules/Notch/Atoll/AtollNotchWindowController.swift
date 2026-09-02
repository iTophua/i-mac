import AppKit
import SwiftUI

/// 刘海灵动岛窗口控制器（WP33 Atoll 移植版）：
/// 物理刘海匹配与展开尺寸用 AtollNotchGeometry（matters.swift 同源算法），
/// 窗口特性对齐 Atoll DynamicIslandWindow（statusBar 层级/全屏辅助/不可移动），
/// 开合 = 窗口 frame 在闭合/展开两种尺寸间动画，内容 NotchShape 弹性跟随。
@MainActor
final class AtollNotchWindowController {
    struct NotchGeometry {
        let screen: NSScreen
        var hasNotch: Bool { screen.safeAreaInsets.top > 0 }
    }

    private let panel: NSPanel
    private let container: NotchContainerView
    private(set) var geometry: NotchGeometry?

    var onOpenChanged: ((Bool) -> Void)?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Atoll DynamicIslandWindow 同款窗口特性
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.backgroundColor = .clear
        panel.isMovable = false
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [
            .fullScreenAuxiliary,
            .canJoinAllSpaces,
            .ignoresCycle,
            .stationary,
        ]
        panel.level = .statusBar

        container = NotchContainerView()
        container.onHoverChanged = { [weak self] hovering in
            self?.setHovering(hovering)
        }
        container.onToggle = { [weak self] in
            self?.toggle()
        }
        let hosting = NSHostingView(rootView: NotchRootView(controllerHolder: Holder(controller: self)))
        hosting.autoresizingMask = [NSView.AutoresizingMask.width, NSView.AutoresizingMask.height]
        container.addSubview(hosting)
        hosting.frame = CGRect(origin: .zero, size: container.bounds.size)
        panel.contentView = container
    }

    final class Holder: ObservableObject {
        weak var controller: AtollNotchWindowController?
        init(controller: AtollNotchWindowController?) {
            self.controller = controller
        }
    }

    // MARK: - 启动与定位

    func start() {
        // 扫描选带刘海的内置屏（外接屏可能被解析为 main）
        let screens = NSScreen.screens ?? []
        let screen = screens.first { $0.safeAreaInsets.top > 0 } ?? screens.first
        guard let screen else { return }
        geometry = NotchGeometry(screen: screen)
        layout(.closed, animate: false)
        panel.orderFrontRegardless()

        // 横滑切歌手势（Atoll 同款：刘海区域双指左右滑）
        NotchSwipeGesture.shared.onSwipeLeft = { [weak self] in
            MediaRemoteBridge.shared.send(.next)
            self?.notifySwipeTrack()
        }
        NotchSwipeGesture.shared.onSwipeRight = { [weak self] in
            MediaRemoteBridge.shared.send(.previous)
            self?.notifySwipeTrack()
        }
        NotchSwipeGesture.shared.activeFrame = panel.frame
        NotchSwipeGesture.shared.start()
    }

    /// 滑动切歌后的轻反馈（闭合态闪一下歌名，Atoll sneak peek 简化版）
    private func notifySwipeTrack() {
        Task { @MainActor in
            swipePeekUntil = Date().addingTimeInterval(1.2)
            if !isOpen {
                // 短暂放大闭合岛显示提示（复用展开尺寸的迷你版）
                peekShow = true
                try? await Task.sleep(for: .seconds(1.2))
                peekShow = false
            }
        }
    }

    private var swipePeekUntil: Date?
    private var peekShow = false {
        didSet { peekChanged?() }
    }
    var peekChanged: (() -> Void)?

    func stop() {
        NotchSwipeGesture.shared.stop()
        panel.orderOut(nil)
    }

    // MARK: - 开合状态

    private(set) var isOpen = false
    private var closeWorkItem: DispatchWorkItem?
    private var hovering = false

    private func setHovering(_ value: Bool) {
        hovering = value
        guard NotchSettings.hoverToOpen else {
            // 关闭悬停展开：仅点击切换
            if !value { closeWorkItem?.cancel() }
            return
        }
        if value {
            closeWorkItem?.cancel()
            if !isOpen {
                if NotchSettings.hoverOpenDelay > 0 {
                    let item = DispatchWorkItem { [weak self] in
                        guard let self, self.hovering, !self.isOpen else { return }
                        self.open()
                    }
                    closeWorkItem = item
                    DispatchQueue.main.asyncAfter(deadline: .now() + NotchSettings.hoverOpenDelay, execute: item)
                } else {
                    open()
                }
            }
        } else {
            closeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, !self.hovering else { return }
                self.close()
            }
            closeWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + NotchSettings.closeDelay, execute: item)
        }
    }

    func toggle() {
        isOpen ? close() : open()
    }

    /// 拖放到刘海时自动展开
    func expandForDrop() {
        guard !isOpen else { return }
        open()
    }

    private func open() {
        guard let geometry else { return }
        isOpen = true
        onOpenChanged?(true)
        layout(.open, animate: true)
    }

    private func close() {
        guard let geometry else { return }
        isOpen = false
        onOpenChanged?(false)
        layout(.closed, animate: true)
    }

    /// 窗口 frame：闭合/展开尺寸（Atoll 算法），展开时顶边锚定刘海
    private func layout(_ state: NotchOpenState, animate: Bool) {
        guard let geometry else { return }
        let screen = geometry.screen
        let size = state == .closed
            ? AtollNotchGeometry.closedSize(on: screen)
            : AtollNotchGeometry.openSize(on: screen)
        let frame = screen.frame
        // Atoll：闭合贴刘海，展开以刘海为顶边中心向下
        let x: CGFloat
        if state == .closed, geometry.hasNotch,
           let topLeft = screen.auxiliaryTopLeftArea,
           let topRight = screen.auxiliaryTopRightArea {
            x = topLeft.maxX - (size.width - (topRight.minX - topLeft.maxX)) / 2
        } else {
            x = frame.midX - size.width / 2
        }
        let target = CGRect(
            x: x,
            y: frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        if animate, NotchSettings.animationDuration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NotchSettings.animationDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.15, 0.3, 1) // Atoll 弹性
                context.allowsImplicitAnimation = true
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                NotchSwipeGesture.shared.activeFrame = self?.panel.frame
            }
        } else {
            panel.setFrame(target, display: false)
            NotchSwipeGesture.shared.activeFrame = panel.frame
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
