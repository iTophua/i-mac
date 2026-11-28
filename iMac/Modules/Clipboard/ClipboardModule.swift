import AppKit
import SwiftUI

/// 剪贴板功能模块：注册 ⌘⇧V 面板热键、启动采集器、提供菜单项。
/// 面板 UI 在 WP5 实现真实卡片架，当前为带实时统计的占位视图。
@MainActor
final class ClipboardModule: AppModule {
    static let shared = ClipboardModule()

    let id = "clipboard"
    let displayName = "剪贴板"
    let symbolName = "doc.on.clipboard"
    var requiresAccessibility: Bool { true } // 回贴需合成 ⌘V

    var settingsView: AnyView? {
        AnyView(ClipboardSettingsView())
    }

    private var hotkeyID: UInt32?
    private var drawer: BottomDrawerController?
    /// 面板的 ViewModel。面板视图树常驻（关闭只是 orderOut），ViewModel 只建
    /// 一次——每次打开都要做的「定位到最新一条」得从这里显式通知它
    private var panelViewModel: ClipboardPanelViewModel?
    private let monitor = ClipboardMonitor.shared
    /// 打开面板时的前台 app：回贴时把焦点还原给它，⌘V 才能落到光标处
    private var lastFrontApp: NSRunningApplication?

    private init() {}

    func activate() {
        monitor.start()
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "clipboard.openPanel", default: KeyCombo(keyCode: VK.v, modifiers: [.command, .shift]))
        ) { [weak self] in
            self?.togglePanel()
        }
        // 启动台命令面板注册
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "clipboard.openPanel",
                title: "打开剪贴板",
                subtitle: "剪贴板模块",
                symbolName: "doc.on.clipboard",
                keywords: ["clipboard", "jtb", "剪贴板", "paste", "history"]
            ) { [weak self] in
                self?.togglePanel()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "clipboard.togglePause",
                title: monitor.isPaused ? "恢复剪贴板记录" : "暂停剪贴板记录",
                subtitle: "剪贴板模块 · 隐身模式",
                symbolName: monitor.isPaused ? "eye" : "eye.slash",
                keywords: ["pause", "隐身", "隐私", "jtb"]
            ) { [weak self] in
                self?.togglePause()
            }
        )
    }

    func deactivate() {
        monitor.stop()
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        drawer?.hide()
        CommandRegistry.shared.unregister(id: "clipboard.openPanel")
        CommandRegistry.shared.unregister(id: "clipboard.togglePause")
    }

    func menuItems() -> [NSMenuItem] {
        let panelItem = NSMenuItem(
            title: "打开剪贴板  \(HotkeyCenter.resolveCombo(key: "clipboard.openPanel", default: KeyCombo(keyCode: VK.v, modifiers: [.command, .shift])).displayString)",
            action: #selector(togglePanelFromMenu),
            keyEquivalent: ""
        )
        panelItem.target = self

        let pauseItem = NSMenuItem(
            title: monitor.isPaused ? "恢复剪贴板记录" : "暂停剪贴板记录（隐身）",
            action: #selector(togglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self

        let clearItem = NSMenuItem(
            title: "清空剪贴板历史…",
            action: #selector(clearHistory),
            keyEquivalent: ""
        )
        clearItem.target = self

        return [panelItem, pauseItem, clearItem]
    }

    // MARK: - 动作

    func togglePanel() {
        if drawer == nil {
            let viewModel = ClipboardPanelViewModel()
            panelViewModel = viewModel
            let hosting = NSHostingView(
                rootView: iMacClipboardPanelView(viewModel: viewModel)
            )
            viewModel.onDismiss = { [weak self] in
                // 面板完全关闭（orderOut）后：还原打开前的前台 app 焦点，
                // 再合成 ⌘V 落到光标处；仅复制（⌘⏎）无回贴请求，为空操作
                guard let self else { return }
                let target = self.lastFrontApp
                self.drawer?.hide {
                    PasteService.synthesizeCommandVIfPending(restoringFocusTo: target)
                }
            }
            hosting.autoresizingMask = [.width, .height]
            // 横排大卡带：宽面板（可视约 4 张卡 + 滚动）
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.88, height: 316)
            // ⌘, 直达剪贴板设置
            ModuleSettingsShortcut.install(for: drawer!.panel, moduleID: "clipboard")
        }
        if drawer?.isVisible != true {
            lastFrontApp = NSWorkspace.shared.frontmostApplication
            panelViewModel?.panelWillOpen()
        }
        drawer?.toggle()
    }

    @objc private func togglePanelFromMenu() {
        togglePanel()
    }

    @objc private func togglePause() {
        monitor.setPaused(!monitor.isPaused)
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史"
        alert.informativeText = "将删除全部未收藏的历史条目（图片等数据文件将一并删除），此操作不可恢复。确定继续吗？"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            ClipboardStore.shared.clearAll(keepPinned: true)
        }
    }
}
