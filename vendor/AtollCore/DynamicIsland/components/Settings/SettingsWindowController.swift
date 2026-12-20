/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import Combine
import SwiftUI
import Sparkle

class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private var updaterController: SPUStandardUpdaterController?
    
    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 940, height: 560),
            // fullSizeContentView：内容延伸到标题栏下方。macOS 27 上
            // NavigationSplitView 侧栏的"浮起圆角卡片"形态要求窗口为
            // 全尺寸内容（侧栏卡片在标题栏区域内浮起）；缺此标记时
            // 侧栏退化为贴边的普通分栏（用户反馈"卡片没有圆角"）
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // 用户可自由缩放；下限保证侧栏+二级菜单+内容可用，上限防拖超屏幕
        window.minSize = NSSize(width: 760, height: 500)
        window.maxSize = NSSize(width: 1800, height: 1200)
        
        super.init(window: window)
        
        setupWindow()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    /// 上游 Atoll 的接口。注意它会重建设置窗口的内容视图——在 iMac 里调用会连带
    /// 再挂一个侧栏收起按钮。在线更新不走这里：看 iMac/App/UpdateCoordinator.swift，
    /// 「关于与更新」页直接观察它
    func setUpdaterController(_ controller: SPUStandardUpdaterController) {
        self.updaterController = controller
        // Recreate the content view with the proper updater controller
        setupWindow()
    }
    
    private func setupWindow() {
        guard let window = window else { return }
        
        window.title = "Atoll Settings"
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        // 标题栏透明融合：去掉窗口标题栏底部分隔线（用户要求；交通灯保留，
        // 模块头部条自己的底线在内容区不受影响）
        window.titlebarAppearsTransparent = true
        // 原生标题（纯文本无背景）；侧栏收起按钮由标题栏附件视图提供
        // （红绿灯后、标题前、位置恒定），SwiftUI 系统侧栏按钮在 Hub 里移除
        window.titleVisibility = .visible
        window.title = "iMac"
        // 禁止背景拖动窗口：布局编辑器图标的拖拽（NSDraggingSession）依赖
        // mouseDown 落在视图上，开启此项时按下即变成拖动整个窗口
        window.isMovableByWindowBackground = false
        window.level = .normal
        
        // Make it behave like a regular app window with proper Spaces support
        window.collectionBehavior = [.managed, .participatesInCycle]
        
        // Ensure proper window behavior
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = false
        
        // Configure window to be a standard document-style window
        window.isRestorable = true
        window.identifier = NSUserInterfaceItemIdentifier("DynamicIslandSettingsWindow")
        
        // iMac 层：窗口根 = iMac 设置中心（模块详情内嵌灵动岛/Thaw 原生设置）。
        // 注入 Atoll viewModel：通用/HUD/笔记等原生页声明了 @EnvironmentObject var vm，
        // 原版窗口同样未注入（这些页在原版从未被渲染过），缺注入即崩。
        let base = iMacSettingsHubView()
        let wrapped: AnyView
        if let delegate = NSApp.delegate as? AppDelegate {
            wrapped = AnyView(base.environmentObject(delegate.vm))
        } else {
            wrapped = AnyView(base)
        }
        let hostingView = NSHostingView(rootView: wrapped)
        // 固定窗口：内容视图跟随窗口填满，禁止 SwiftUI ideal size 反压窗口尺寸
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        window.contentView = hostingView
        
        // Handle window closing
        window.delegate = self

        // 侧栏收起按钮：标题栏左侧附件视图（红绿灯之后、原生标题之前）。
        // 不放 toolbar——工具栏项在 Tahoe 有玻璃底板且侧栏收起时会随
        // splitViewSeparator 移除而重排移位；附件视图位置恒定、无底色。
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .left
        let host = NSHostingView(rootView: SettingsSidebarToggleButton())
        host.frame = NSRect(x: 0, y: 0, width: 34, height: 24)
        accessory.view = host
        window.addTitlebarAccessoryViewController(accessory)

        // 标题跟随侧栏选中项（原生标题无背景）
        titleCancellable = iMacSettingsRouter.shared.$selectedID
            .receive(on: RunLoop.main)
            .sink { [weak self] id in
                self?.window?.title = iMacSettingsRouter.title(for: id)
            }

        ScreenCaptureVisibilityManager.shared.register(window, scope: .panelsOnly)

        // 灵动岛设置的「后退 / 前进」是 ⌘[ / ⌘]，它的内容套在自己的宿主视图里，快捷键不一定递得到；
        // 设置窗口层面兜一道：灵动岛模块页在前时，这两个键直接走它的路由
        // （键码 33 / 30 = [ ]，和上面 ⌘, 用的 43 一样是虚拟键码）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                  event.keyCode == 33 || event.keyCode == 30,
                  ModuleRegistry.shared.module(id: iMacSettingsRouter.shared.selectedID)?.settingsDetailSize != nil
            else { return event }
            if event.keyCode == 33 {
                IslandSettingsRouter.shared.back()
            } else {
                IslandSettingsRouter.shared.forward()
            }
            return nil
        }
        // sheet 成为关键窗口时改成深色（见 darkenIslandSheet）
        sheetObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.darkenIslandSheet(note.object as? NSWindow)
        }
    }

    private var titleCancellable: AnyCancellable?
    private var keyMonitor: Any?

    // MARK: - 给自带布局的页让地方

    /// 每次切到声明了正文尺寸的页算一代；这一代撑过一次窗口后就不再管（用户自己拖小不拦）
    private var selectionGeneration = 0
    private var fittedGeneration = -1
    /// 这一页是哪一刻切过来的：刚切过来的那一小会儿排版还在变（窗口头一回显示时先报上来一个 0），
    /// 等它稳了再按最新量到的尺寸撑
    private var selectionChangedAt: TimeInterval = -100
    /// 页面最近一次量到的地方：哪个模块、多大、哪一刻量的（0 尺寸的不记）
    private var latestAvailable: (moduleID: String, size: CGSize, at: TimeInterval)?
    /// 这一代里按估算先撑过：实测之后多撑的（设置中心侧栏收着时还按展开算的那一截）要收回去
    private var prefittedGeneration = -1
    /// 撑出来之前窗口多大、撑完多大（切走时窗口还是撑完的那个尺寸，就还回去）
    private var detailFitSaved: (fitted: CGSize, previous: CGSize)?
    /// 从灵动岛页弹出去的 sheet 一律深色（见 setupWindow）
    private var sheetObserver: NSObjectProtocol?

    /// 换页时调：切到自带布局的页就先按估算撑一下、等它量出地方再按实测补或收；切到别的页把之前撑出来的尺寸还回去
    func moduleSelectionChanged(_ id: String) {
        latestAvailable = nil
        guard let wanted = ModuleRegistry.shared.module(id: id)?.settingsDetailSize else {
            releaseDetailFit()
            return
        }
        selectionGeneration += 1
        selectionChangedAt = ProcessInfo.processInfo.systemUptime
        // 窗口已经开着的时候先按估算撑到差不多大，不用干等半秒再跳一下
        if window?.isVisible == true { prefit(width: wanted.width, height: wanted.height) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.fitPendingDetail()
        }
    }

    /// 一页声明的正文尺寸和它此刻分到的地方。只记下来；换页过了半秒、排版稳了才真去动窗口（每次换到这一页只动一次）
    func fitDetail(moduleID: String, available: CGSize) {
        guard available.width > 0, available.height > 0 else { return }
        latestAvailable = (moduleID, available, ProcessInfo.processInfo.systemUptime)
        fitPendingDetail()
    }

    private func fitPendingDetail() {
        guard let window, let latest = latestAvailable,
              let wanted = ModuleRegistry.shared.module(id: iMacSettingsRouter.shared.selectedID)?.settingsDetailSize,
              latest.moduleID == iMacSettingsRouter.shared.selectedID,
              fittedGeneration != selectionGeneration,
              // 只认换页半秒之后、而且是在换页之后量到的尺寸
              ProcessInfo.processInfo.systemUptime - selectionChangedAt >= 0.5,
              latest.at >= selectionChangedAt else { return }
        fittedGeneration = selectionGeneration
        var extraWidth = wanted.width - latest.size.width
        var extraHeight = wanted.height - latest.size.height
        if prefittedGeneration == selectionGeneration, let saved = detailFitSaved,
           roughlyEqual(window.frame.size, saved.fitted) {
            // 估算是我们自己刚撑的、之后没人动过窗口：多撑的收回去（顶边不动，往上收）
        } else {
            extraWidth = max(extraWidth, 0)
            extraHeight = max(extraHeight, 0)
        }
        prefittedGeneration = -1
        guard abs(extraWidth) > 0.5 || abs(extraHeight) > 0.5 else { return }
        let previous = window.frame.size
        var frame = window.frame
        frame.size.width += extraWidth
        frame.size.height += extraHeight
        frame.origin.y -= extraHeight
        frame = clampedToScreen(frame)
        if detailFitSaved == nil { detailFitSaved = (fitted: frame.size, previous: previous) }
        animateSetFrame(frame)
        detailFitSaved?.fitted = frame.size
    }

    private func releaseDetailFit() {
        guard let saved = detailFitSaved else { return }
        detailFitSaved = nil
        prefittedGeneration = -1
        guard let window, roughlyEqual(window.frame.size, saved.fitted) else { return }
        // 还的是尺寸：窗口中心留在原地
        var frame = window.frame
        frame.origin.x += (frame.width - saved.previous.width) / 2
        frame.origin.y += (frame.height - saved.previous.height) / 2
        frame.size = saved.previous
        animateSetFrame(clampedToScreen(frame))
    }

    /// 按估算先撑一下：设置中心的模块侧栏连留边约 175，标题栏那一条加模块页头和卡片留边约 110（都是实测量到的）。
    /// 估得不准的等页面量出来再补或再收（fitPendingDetail）
    private func prefitForSelectedModule() {
        guard let wanted = ModuleRegistry.shared.module(id: iMacSettingsRouter.shared.selectedID)?.settingsDetailSize
        else { return }
        prefit(width: wanted.width, height: wanted.height)
    }

    private func prefit(width: CGFloat, height: CGFloat) {
        guard let window else { return }
        let needed = CGSize(width: 175 + width, height: 110 + height)
        guard window.frame.width < needed.width || window.frame.height < needed.height else { return }
        let previous = window.frame.size
        var frame = window.frame
        frame.size.width = max(frame.width, needed.width)
        frame.size.height = max(frame.height, needed.height)
        if detailFitSaved == nil { detailFitSaved = (fitted: frame.size, previous: previous) }
        prefittedGeneration = selectionGeneration
        frame = clampedToScreen(frame)
        window.setFrame(frame, display: false)
        detailFitSaved?.fitted = frame.size
    }

    private func clampedToScreen(_ frame: NSRect) -> NSRect {
        let visible = (window?.screen ?? NSScreen.main)?.visibleFrame ?? frame
        var clamped = frame
        clamped.size.width = min(clamped.width, visible.width)
        clamped.size.height = min(clamped.height, visible.height)
        clamped.origin.x = min(max(clamped.origin.x, visible.minX), visible.maxX - clamped.width)
        clamped.origin.y = min(max(clamped.origin.y, visible.minY), visible.maxY - clamped.height)
        return clamped
    }

    private func animateSetFrame(_ frame: NSRect) {
        guard let window else { return }
        // 窗口还没上屏（或系统要求减少动态效果）就直接摆到位
        let animate = window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(frame, display: true, animate: animate)
    }

    private func roughlyEqual(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) < 1.5 && abs(a.height - b.height) < 1.5
    }

    /// 灵动岛的设置是恒深色的一块；从它里面弹出去的 sheet / 提示框挂在设置窗口上，浅色模式下会是浅底配白字。
    /// 灵动岛模块页在前时，从设置窗口弹出去的 sheet 一律按深色外观画
    private func darkenIslandSheet(_ sheet: NSWindow?) {
        guard let sheet, let window, sheet !== window, sheet.sheetParent === window,
              ModuleRegistry.shared.module(id: iMacSettingsRouter.shared.selectedID)?.settingsDetailSize != nil
        else { return }
        sheet.appearance = NSAppearance(named: .darkAqua)
    }

    /// 打开设置窗口。停在哪个模块页由路由决定（托盘菜单「设置」、深链、⌘, 都是先写路由再开窗）。
    /// 自带布局的页（灵动岛）开窗前先按估算把窗口撑到放得下。
    func showWindow() {
        // Ensure window exists
        _ = window


        // Reassert regular window semantics in case any prior state mutated this window.
        window?.level = .normal
        window?.collectionBehavior = [.managed, .participatesInCycle]
        
        // If window is already visible, bring it to front properly
        if window?.isVisible == true {
            NSApp.activate(ignoringOtherApps: true)
            window?.orderFrontRegardless()
            window?.makeKeyAndOrderFront(nil)
            return
        }
        
        // iMac：设置窗口存在期间切 regular 激活策略（accessory 下失焦再点
        // 窗口会出现点击/键盘"无响应"的半死态），关闭时归还
        DockPolicyManager.shared.push()

        // 直达自带布局的页（灵动岛）：先按估计算把窗口放大再摆到中央，免得一出来又跳一下
        prefitForSelectedModule()

        // Show the window with proper ordering
        window?.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        window?.center()
        
        // Activate the app and ensure window gets focus
        NSApp.activate(ignoringOtherApps: true)
        
        // Force window to front after activation
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeKeyAndOrderFront(nil)
        }
    }
    
    override func close() {
        super.close()
        relinquishFocus()
    }
    
    private func relinquishFocus() {
        window?.orderOut(nil)
        
        // iMac：按 DockPolicyManager 的宿主计数回到应有形态。直接写 .accessory
        // 会在主控制台 / 清理中心 / 终端窗口还开着时把 Dock 图标一并藏掉
        DockPolicyManager.shared.restore()
    }
    
    deinit {
        if let window = window {
            ScreenCaptureVisibilityManager.shared.unregister(window)
        }
    }
}

extension SettingsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        DockPolicyManager.shared.pop()
        // 灵动岛设置的搜索词留着的话，下次开着左栏收起的状态打开，会在图标栏里挤出结果行
        IslandSettingsRouter.shared.searchText = ""
        relinquishFocus()
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        return true
    }
    
    func windowDidBecomeKey(_ notification: Notification) {
        // Ensure app is in regular mode when window becomes key
        NSApp.setActivationPolicy(.regular)
    }
    
    func windowDidResignKey(_ notification: Notification) {
    }
    
}

// iMac 移植补充：供 Thaw 菜单栏管理菜单调用的无参 selector 入口
extension SettingsWindowController {
    @objc func showWindowFromExternalMenu() {
        showWindow()
    }
}
