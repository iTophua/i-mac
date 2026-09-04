import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 启动台模块：⌥Space 全局呼出居中面板；应用索引 + 命令面板统一入口。
@MainActor
final class LauncherModule: AppModule {
    static let shared = LauncherModule()

    let id = "launcher"
    let displayName = "启动台"
    let symbolName = "square.grid.2x2"

    private var hotkeyID: UInt32?
    private var panel: NSPanel?
    private var viewModel: LauncherViewModel?
    private let appIndex = AppIndex.shared

    private init() {}

    func activate() {
        appIndex.start()
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "launcher.toggle", default: KeyCombo(keyCode: VK.space, modifiers: [.option]))
        ) { [weak self] in
            self?.toggle()
        }
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        hide()
        appIndex.stop()
    }

    var settingsView: AnyView? {
        AnyView(
            Form {
                ModuleHotkeySection(moduleID: "launcher", entries: ModuleHotkeys.entries(for: "launcher"))
                Section("使用说明") {
                    Text("⌥空格呼出；默认显示 2 行最近使用，悬停底栏展开全部（可滚动），输入即搜索（支持拼音/首字母/文件/命令/网页）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("启动台")
        )
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开启动台  ⌥Space",
            action: #selector(toggleFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    // MARK: - 面板

    func toggle() {
        if panel?.isVisible == true {
            hide()
        } else {
            show()
        }
    }

    func show() {
        if panel == nil {
            let viewModel = LauncherViewModel(appIndex: appIndex)
            viewModel.onDismiss = { [weak self] in
                self?.hide()
            }
            self.viewModel = viewModel

            let panel = LauncherPanel(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true // panelChrome 内含阴影，窗口阴影关闭避免叠加
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            let hosting = NSHostingView(
                rootView: LauncherPanelView(viewModel: viewModel) { [weak self] in
                    self?.syncPanelSizeToContent()
                }
            )
            hosting.wantsLayer = true
            panel.contentView = hosting
            panel.hasShadow = false
            self.panel = panel
        }

        // 屏幕上部 1/3 居中
        if let screen = ScreenPicker.preferred() {
            let frame = screen.visibleFrame
            let size = panel?.contentView?.fittingSize ?? CGSize(width: 680, height: 420)
            let x = frame.midX - size.width / 2
            let y = frame.maxY - frame.height / 3 - size.height / 2
            panel?.setFrame(NSRect(origin: CGPoint(x: x, y: max(y, frame.minY + 40)), size: size), display: false)
        }

        viewModel?.query = ""
        viewModel?.resetToken += 1 // 每次打开重置为默认收起态
        viewModel?.pointerMovedSinceShow = false
        // 出现动效：fade + scale 弹出（0.97→1 spring）
        panel?.alphaValue = 0
        panel?.makeKeyAndOrderFront(nil)
        if let layer = panel?.contentView?.layer {
            layer.transform = CATransform3DMakeScale(0.97, 0.97, 1)
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 0.97
            pop.toValue = 1.0
            pop.damping = 20
            pop.stiffness = 220
            pop.mass = 1.0
            pop.duration = 0.3
            layer.add(pop, forKey: "launcherPop")
            layer.transform = CATransform3DIdentity
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel?.animator().alphaValue = 1
        }
        installOutsideClickMonitor()
    }

    /// 布局状态变化（折叠↔展开↔搜索）→ 窗口尺寸动画跟随（顶部中心锚定）。
    /// 滚动区高度固定，fittingSize 不依赖窗口尺寸，无反馈环。
    private func syncPanelSizeToContent() {
        guard let panel, let hosting = panel.contentView as? NSHostingView<LauncherPanelView>,
              panel.isVisible else { return }
        let fitting = hosting.fittingSize
        guard abs(fitting.height - panel.frame.height) > 1,
              fitting.height > 100, fitting.height < 900 else { return }
        let newFrame = NSRect(
            x: panel.frame.midX - fitting.width / 2,
            y: panel.frame.maxY - fitting.height,
            width: fitting.width,
            height: fitting.height
        )
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(newFrame, display: true)
        }
    }

    func hide() {
        removeOutsideClickMonitor()
        let panel = self.panel
        // 消失动效：fade + 轻微缩小下沉
        if let layer = panel?.contentView?.layer {
            let shrink = CABasicAnimation(keyPath: "transform.scale")
            shrink.fromValue = 1.0
            shrink.toValue = 0.97
            shrink.duration = 0.16
            shrink.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(shrink, forKey: "launcherDismiss")
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel?.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) {
            panel?.orderOut(nil)
            panel?.alphaValue = 1
        }
    }

    // MARK: - 点击外部关闭

    private var outsideMonitors: [Any] = []

    private func installOutsideClickMonitor() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
                DispatchQueue.main.async { self?.hideIfClickedOutside() }
            }
        )
        outsideMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                self?.hideIfClickedOutside()
                return event
            }
        )
        // 指针移动监视：面板可能弹在静止光标下方，onHover 会误报进入；
        // 记录“确实移动过”供底栏悬停自动展开做门闸（global 覆盖 app 后台，
        // local 覆盖 app 前台，随面板隐藏一并移除）
        outsideMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                DispatchQueue.main.async { self?.viewModel?.pointerMovedSinceShow = true }
            }
        )
        outsideMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
                self?.viewModel?.pointerMovedSinceShow = true
                return event
            }
        )
        outsideMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                DispatchQueue.main.async { self?.hide() }
            }
        )
        outsideMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.hide()
                    return nil
                }
                return event
            }
        )
    }

    private func removeOutsideClickMonitor() {
        outsideMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideMonitors.removeAll()
    }

    private func hideIfClickedOutside() {
        guard let panel, panel.isVisible else { return }
        if !panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
            hide()
        }
    }

    @objc private func toggleFromMenu() {
        toggle()
    }

    /// 深链/外部触发入口
    func togglePublic() {
        toggle()
    }
}

/// 启动台面板：非激活但可成为 key
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
