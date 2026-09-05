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
    private let monitor = ClipboardMonitor.shared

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
            let hosting = NSHostingView(
                rootView: iMacClipboardPanelView(onClose: { [weak self] in
                    // 面板完全关闭（orderOut、key 窗口已归还前台 app）后再合成 ⌘V，
                    // 粘贴落到原 app 光标处；若只是复制（⌘⏎）则无回贴请求，此调用为空操作
                    self?.drawer?.hide {
                        PasteService.synthesizeCommandVIfPending()
                    }
                })
            )
            hosting.autoresizingMask = [.width, .height]
            // 单行卡片带：面板加长；高度与内容匹配（搜索 40 + 卡片区 192 + 提示条 34）
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.88, height: 272)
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
