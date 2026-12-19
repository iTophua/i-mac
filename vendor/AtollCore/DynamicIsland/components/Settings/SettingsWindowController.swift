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
    }

    private var titleCancellable: AnyCancellable?
    
    /// 打开设置窗口。iMac 层注入：每次打开都选中 iMac 应用设置页
    /// （用户从托盘/模块菜单/深链进入的预期目的地），灵动岛原生页从侧栏自选。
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
