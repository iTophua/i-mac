import AppKit
import Foundation

/// 底部抽屉容器：从屏幕底部滑入、悬于 Dock 上方、居中；
/// 点击外部或按 Esc 关闭（Esc 全局监听依赖辅助功能权限）。
/// 剪贴板面板 / 终端热键窗 / 历史画廊共用此容器形态。
@MainActor
final class BottomDrawerController: NSObject {
    let panel: DrawerPanel
    private var eventMonitors: [Any] = []
    private var closeObserver: NSObjectProtocol?
    private let widthFraction: CGFloat
    private let drawerHeight: CGFloat
    /// Esc 收起。终端热键窗要关掉：Esc 在 vim / less / vi 模式里是高频键，
    /// 不能被抽屉当成「收起」吃掉
    private let closesOnEscape: Bool

    /// 内容视图需自带背景（如 .background(.ultraThinMaterial, in: RoundedRectangle(...))）
    init(content: NSView, widthFraction: CGFloat = 0.7, height: CGFloat = 320, closesOnEscape: Bool = true) {
        self.widthFraction = widthFraction
        self.drawerHeight = height
        self.closesOnEscape = closesOnEscape

        let panel = DrawerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = content
        // 窗口级圆角裁剪：透明矩形窗的系统阴影是直角，内容自带 16pt 圆角
        // 背景时四角会出现「直角阴影 + 圆角内容」的叠加（底部尤其明显）。
        // 裁出圆角内容后系统阴影自然贴合圆角。
        if let contentView = panel.contentView {
            contentView.wantsLayer = true
            contentView.layer?.cornerRadius = 16
            contentView.layer?.masksToBounds = true
        }
        self.panel = panel
        super.init()

        // close()（如终端 ⌘Q 收抽屉）不走 hide() 的动画路径——统一挂
        // willClose 清监听器与收起状态，否则每次 close→show 都会多装
        // 一套全局鼠标/键盘监听（监听器只增不减）
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.removeMonitors()
                self.isHiding = false
                self.hideToken = UUID()
            }
        }
    }

    deinit {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        // 中断进行中的收起动画：会话令牌失效后，hide 的 completion 不再 orderOut
        isHiding = false
        hideToken = UUID()
        guard let screen = ScreenPicker.preferred() else { return }
        let visible = screen.visibleFrame
        let width = min(visible.width * widthFraction, visible.width - 32)
        let target = NSRect(
            x: visible.midX - width / 2,
            y: visible.minY + 16, // Dock 上方 16px
            width: width,
            height: min(drawerHeight, visible.height * 0.8)
        )
        var start = target
        start.origin.y = target.minY - 36

        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        // 非激活面板可成为 key 窗口：接收键盘而不抢当前 app 焦点
        panel.makeKeyAndOrderFront(nil)
        // 上滑 + 淡入之外再叠一层弹性缩放（全 app 共用的出场配方）
        DS.Motion.popIn(layer: panel.contentView?.layer)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: true)
            panel.animator().alphaValue = 1
        }
        installMonitors()
    }

    /// - Parameter completion: 面板完全移出屏幕后调用（收起动画途中被 show 则不回调）
    func hide(completion: (() -> Void)? = nil) {
        guard !isHiding, panel.isVisible else {
            completion?()
            return
        }
        isHiding = true
        let token = UUID()
        hideToken = token
        removeMonitors()
        let panel = self.panel
        let start = panel.frame
        var exit = start
        exit.origin.y = start.minY - 36 // 与 show 对称：下滑 + 淡出
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(exit, display: true)
            panel.animator().alphaValue = 0
        }, completionHandler: {
            guard self.hideToken == token else { return } // 途中被 show：动画已接管
            self.isHiding = false
            panel.orderOut(nil)
            completion?()
        })
    }

    /// 抽屉不再复用时的收场：显式关面板而不是只丢引用（宿主视图里的视图模型、
    /// 终端缓冲都挂在面板上）。contentView 置空才会触发 SwiftUI 的 onDisappear；
    /// 推迟一拍是因为收场常处在抽屉自己的按钮动作 / 回调栈里
    func dispose() {
        let panel = self.panel
        removeMonitors()
        panel.orderOut(nil)
        DispatchQueue.main.async {
            panel.contentView = nil
            panel.close()
        }
    }

    private var isHiding = false
    private var hideToken = UUID()

    // MARK: - 点击外部 / Esc 关闭

    private func installMonitors() {
        let mouseMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        // 全局（点击其他 app 时；非激活面板不会激活我们的 app）
        eventMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] _ in
                DispatchQueue.main.async { self?.hideIfClickedOutside() }
            }
        )
        // 本地（点击我们自己的窗口时）
        eventMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: mouseMask) { [weak self] event in
                self?.hideIfClickedOutside()
                return event
            }
        )
        guard closesOnEscape else { return }
        // Esc（依赖辅助功能权限的全局键盘监听）
        eventMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return } // VK.escape
                DispatchQueue.main.async { self?.hide() }
            }
        )
        eventMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.hide()
                    return nil
                }
                return event
            }
        )
    }

    private func removeMonitors() {
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors.removeAll()
    }

    private func hideIfClickedOutside() {
        guard panel.isVisible else { return }
        let location = NSEvent.mouseLocation
        // 面板坐标即屏幕坐标（borderless），直接比较
        if !panel.frame.insetBy(dx: -8, dy: -8).contains(location) {
            hide()
        }
    }
}

/// 面板本体：非激活但可成为 key（接收键盘事件而不抢当前 app 焦点）
final class DrawerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
