import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit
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
    /// 默认态（两行最近使用、无搜索词）的面板尺寸。呼出时按它算居中位置，
    /// 见 show()
    private var defaultPanelSize: CGSize?
    /// 收起动画的会话令牌：hide 里 0.17s 后的 orderOut 只在令牌未变时执行。
    /// 这期间面板若被重新呼出，show 已换掉令牌——迟到的 orderOut 会把刚
    /// 呼出的面板又收掉
    private var hideToken = UUID()
    /// 模态流程的嵌套计数（见 withModalFlow）：大于 0 时「点外部收起」和 Esc 路由都暂停
    private var modalFlowDepth = 0

    private init() {}

    /// 当前生效的呼出快捷键（可改键），如 "⌥Space"。菜单、面板提示都用它，
    /// 别把默认键位写死
    static var hotkeyDisplayString: String {
        Self.defaultToggleCombo.displayString
    }

    private static var defaultToggleCombo: KeyCombo {
        KeyCombo(keyCode: VK.space, modifiers: [.option])
    }

    func activate() {
        appIndex.start()
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "launcher.toggle", default: Self.defaultToggleCombo)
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
        // 模块被停用：插件会话必须真正释放（hide 只暂停，不销毁）
        PluginRuntime.shared.closeActiveSession()
        appIndex.stop()
    }

    #if DEBUG
    /// 自检用：启动台面板窗口，给要压在它上面的对话框当定位锚点
    var debugPanelWindow: NSWindow? { panel }
    #endif

    var settingsView: AnyView? {
        AnyView(LauncherSettingsView())
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开启动台  \(Self.hotkeyDisplayString)",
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
        // 作废进行中的收起（见 hideToken）
        hideToken = UUID()
        // 启动监听时还不存在的扫描目录（~/Applications 常是第一个装到用户级的
        // app 才建出来的）现在有了就补挂监听并重扫——FSEvents 不补挂后建的目录
        appIndex.ensureWatching()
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
            // ⌘, 直达启动台设置
            ModuleSettingsShortcut.install(for: panel, moduleID: "launcher")
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            let hosting = NSHostingView(
                rootView: LauncherPanelView(viewModel: viewModel) { [weak self] in
                    self?.syncPanelSizeToContent()
                }
            )
            hosting.wantsLayer = true
            panel.contentView = hosting
            // 投影交给 panelChrome(.compact) 自绘，窗口阴影关闭避免叠加
            panel.hasShadow = false
            self.panel = panel
        }

        // 恢复插件态判定提前：位置策略依赖它
        let restoringPlugin = viewModel?.activePlugin != nil

        if restoringPlugin, let panel {
            // 恢复插件态：**保留隐藏前的窗口位置**（只 clamp 回当前屏幕可视
            // 区）。此前按"上部 1/3 居中"公式重算——插件面板比普通启动台高，
            // 公式把顶边抬高，每次"隐藏→重进"位置都向顶部漂移
            let visible = (ScreenPicker.preferred() ?? NSScreen.main)?.visibleFrame ?? panel.frame
            var origin = panel.frame.origin
            origin.x = min(max(origin.x, visible.minX + 8),
                           max(visible.maxX - panel.frame.width - 8, visible.minX + 8))
            origin.y = min(max(origin.y, visible.minY + 20),
                           max(visible.maxY - panel.frame.height - 8, visible.minY + 20))
            panel.setFrameOrigin(origin)
        } else if let screen = ScreenPicker.preferred() {
            // 普通呼出：屏幕上部 1/3 居中。位置按「默认态」的尺寸算——此刻
            // 面板内容还是上次关闭时的样子（展开 / 搜索 / 插件态），照它量
            // 尺寸就会按那个高度居中，随后内容收回两行，面板却比默认位置
            // 高出一截：上次怎么关的，这次就弹在哪
            let frame = screen.visibleFrame
            let size = defaultPanelSize ?? panel?.contentView?.fittingSize
                ?? CGSize(width: 680, height: 420)
            let x = frame.midX - size.width / 2
            let y = frame.maxY - frame.height / 3 - size.height / 2
            panel?.setFrame(NSRect(origin: CGPoint(x: x, y: max(y, frame.minY + 40)), size: size), display: false)
        }

        // 呼出重置：清上次会话残留（展开态/搜索词/键盘域），保证
        // "所见列表 = 键盘选中域"（VM/视图常驻，onAppear 不会再触发）。
        // **唯一例外**：恢复插件态——会话仍在，原样恢复（插件、当前
        // 工具、输入都保持），符合"隐藏不是退出"
        if !restoringPlugin {
            // 复位不带动画：面板此刻还是透明的，窗口已按默认态尺寸摆好——
            // 内容带动画从展开态收拢的话，会在小一号的窗口里先被裁掉一截
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                viewModel?.resetForAppearance()
                viewModel?.resetToken += 1 // 每次打开重置为默认收起态
            }
        }
        viewModel?.initialMouseLocation = NSEvent.mouseLocation
        // 每次呼出都把焦点交还搜索框（恢复插件态时焦点可能还在 WebView）
        viewModel?.focusRequestToken += 1
        // 隐藏期间暂停的开发态文件监听随即恢复
        PluginRuntime.shared.setPanelVisible(true)
        // 出现动效：fade + 弹性缩放（全 app 共用的一条配方，见 DS.Motion.popIn）
        panel?.alphaValue = 0
        panel?.makeKeyAndOrderFront(nil)
        DS.Motion.popIn(layer: panel?.contentView?.layer)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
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
        // 面板处在默认态时顺手记下它的尺寸，下次呼出按这个尺寸算居中位置
        if let viewModel, viewModel.activePlugin == nil, !viewModel.expandedMode,
           viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty {
            defaultPanelSize = fitting
        }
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
        let token = UUID()
        hideToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.17) { [weak self] in
            // 这 0.17s 内面板已被重新呼出：show 已换掉令牌，收起作废
            guard let self, self.hideToken == token else { return }
            panel?.orderOut(nil)
            panel?.alphaValue = 1
            // 隐藏 ≠ 退出插件：会话与页面状态保留（下次呼出原样恢复），
            // 仅暂停开发态文件监听，避免隐藏期间每 1.5s 空转。
            if panel?.isVisible != true {
                PluginRuntime.shared.setPanelVisible(false)
            }
        }
    }

    /// 模态流程期间（插件写 hosts 的原生确认框 + 系统授权框）暂停「点外部收起」和
    /// Esc 路由：那两个框都落在面板范围之外，点它们的按钮、按 Esc 取消确认，是给
    /// 确认框的，不该顺带把背后的面板收掉或退出插件。
    /// 进出成对，body 中途抛错也不会把面板卡在「点外部关不掉」的状态
    func withModalFlow<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
        modalFlowDepth += 1
        defer { modalFlowDepth -= 1 }
        return try await body()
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
        // Esc（global 覆盖 app 后台，local 覆盖 app 前台，随面板隐藏一并移除）。
        // 注：不做 mouseMoved 监听——nonactivating 面板默认不接收移动事件，
        // 指针移动检测改由 pointerReallyMoved 的位置距离判定承担。
        outsideMonitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                DispatchQueue.main.async {
                    // IME 组字中：Esc 先交给输入法取消组字，不关启动台
                    guard !imeComposing else { return }
                    self?.handleEscapeKey()
                }
            }
        )
        outsideMonitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return event }
                if imeComposing { return event }
                self?.handleEscapeKey()
                return nil
            }
        )
    }

    /// Esc 路由：插件态先退插件（回启动台列表），再按才是收起面板
    private func handleEscapeKey() {
        guard modalFlowDepth == 0 else { return }
        if viewModel?.activePlugin != nil {
            PluginRuntime.shared.closeActiveSession()
        } else {
            hide()
        }
    }

    // MARK: - 插件态（PluginStore/PluginRuntime 的宿主协作）

    /// 打开插件（命令面板/插件条目共用）：确保面板可见后进插件态
    func openPlugin(_ plugin: InstalledPlugin, keyword: String, query: String) {
        if panel?.isVisible != true {
            show()
        }
        viewModel?.enterPlugin(plugin, keyword: keyword, query: query)
    }

    /// 退出插件态回启动台（PluginRuntime 关闭会话时回调）
    func exitPluginMode() {
        viewModel?.exitPluginMode()
    }

    /// 当前插件会话上下文（页面加载完成补推用）
    func currentPluginContext() -> (query: String, keyword: String)? {
        guard viewModel?.activePlugin != nil else { return nil }
        return (viewModel?.query ?? "", viewModel?.activeKeyword ?? "")
    }

    /// 面板复焦（选区遮罩等夺走过 key 后还回来；不重算布局、不动状态）
    func refocusPanel() {
        guard panel?.isVisible == true else { return }
        panel?.makeKeyAndOrderFront(nil)
    }

    /// 截图取景期间隐藏/恢复面板：自家庄窗口会进 CG 冻结帧（旧接口不排除
    /// 本 app），不藏的话截出的图可能包含启动台自己
    func setPanelVisibleForCapture(_ visible: Bool) {
        guard let panel else { return }
        if visible {
            if !panel.isVisible {
                panel.makeKeyAndOrderFront(nil)
            }
        } else if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    /// 把激活插件弹成独立窗口：携带当前关键字/参数开新会话；
    /// 面板内会话收掉（回启动台列表）并隐藏面板——"从启动台拎出去"
    func popOutActivePlugin() {
        guard let plugin = viewModel?.activePlugin else { return }
        let keyword = viewModel?.activeKeyword ?? ""
        let payload = viewModel?.query ?? ""
        PluginPopoutController.shared.popOut(
            plugin: plugin,
            keyword: keyword,
            payload: payload,
            from: panel?.frame
        )
        PluginRuntime.shared.closeActiveSession()
        hide()
    }

    private func removeOutsideClickMonitor() {
        outsideMonitors.forEach { NSEvent.removeMonitor($0) }
        outsideMonitors.removeAll()
    }

    private func hideIfClickedOutside() {
        guard modalFlowDepth == 0 else { return }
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

#if DEBUG
    /// 自检通道：imac://launcher-debugcards?set=modules|pages —— 面板呼出后把一组指定的
    /// 条目钉进列表（见 LauncherViewModel.debugCards），配合 launcher-debugshot 看真实像素。
    /// 默认态的启动台只有最近使用的应用，入口的配色 / 图标平时要展开或搜索才看得到
    func debugShowCards(set name: String) {
        if panel?.isVisible != true { show() }
        viewModel?.debugPin(Self.debugCardSet(named: name))
    }

    /// 两组各 14 张（默认态正好两行，面板尺寸不变）：modules = 各模块的正式入口，
    /// pages = 维护中心其余几页、自检命令、网页搜索和启用中的插件
    private static func debugCardSet(named name: String) -> [LauncherViewModel.Item] {
        let registered = CommandRegistry.shared.commands
        func commands(_ ids: [String]) -> [LauncherViewModel.Item] {
            ids.compactMap { id in registered.first { $0.id == id }.map(LauncherViewModel.Item.command) }
        }
        let items: [LauncherViewModel.Item]
        if name == "pages" {
            items = commands([
                "clean.smartScan", "clean.duplicates", "monitor.panel.card", "clean.debugpage",
                "settings.debugclose", "screenshot.record", "screenshot.scroll",
            ]) + [.webSearch("iMac")]
            + PluginStore.shared.plugins
                .filter { PluginStore.shared.isPluginEnabled($0) }
                .map { .plugin($0, keyword: "", payload: "") }
        } else {
            items = commands([
                "screenshot.start", "screenshot.history", "clipboard.openPanel", "clipboard.togglePause",
                "terminal.toggle", "terminal.newWindow", "translate.input", "notch.toggle",
                "settings.open", "plugins.manage", "clean.center", "clean.monitorCenter",
                "clean.loginItems", "monitor.panel",
            ])
        }
        return Array(items.prefix(14))
    }

    /// 自检通道：imac://launcher-debugsearch?q=<词>&path=/tmp/… 用临时视图模型搜一次，
    /// 把前几条结果的标题追加写进 path（一行一个查询）——验证入口搜得到，不开面板
    func debugSearchSelf(query: String, path: String) {
        let hits = LauncherViewModel.debugSearchProbe(query)
        let line = "[launcher-debug] q=\(query) hits=\(hits.joined(separator: " | "))"
        let url = URL(fileURLWithPath: path)
        let previous = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (previous + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// 自检通道：imac://launcher-debugshot?path=/tmp/… 截当前面板存 PNG。
    /// 必须走 desktopIndependentWindow——CaptureEngine 的屏幕区域抓取会排除
    /// 本进程窗口，截到的只是面板后面的桌面
    func debugShotSelf(path: String) {
        guard let panel, panel.isVisible else { return }
        let windowNumber = panel.windowNumber
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000) // 渲染落定
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let scWindow = content?.windows.first(where: { $0.windowID == CGWindowID(windowNumber) }),
                  let image = try? await SCScreenshotManager.captureImage(
                      contentFilter: SCContentFilter(desktopIndependentWindow: scWindow),
                      configuration: {
                          let c = SCStreamConfiguration()
                          c.width = Int(scWindow.frame.width) * 2 // Retina
                          c.height = Int(scWindow.frame.height) * 2
                          c.showsCursor = false
                          return c
                      }()),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return }
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
#endif
}

/// 启动台面板：非激活但可成为 key
final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
