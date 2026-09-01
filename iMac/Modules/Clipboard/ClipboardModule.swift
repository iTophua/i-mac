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

    private var hotkeyID: UInt32?
    private var drawer: BottomDrawerController?
    private let monitor = ClipboardMonitor.shared

    private init() {}

    func activate() {
        monitor.start()
        hotkeyID = HotkeyCenter.shared.register(
            KeyCombo(keyCode: VK.v, modifiers: [.command, .shift])
        ) { [weak self] in
            self?.togglePanel()
        }
    }

    func deactivate() {
        monitor.stop()
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        drawer?.hide()
    }

    func menuItems() -> [NSMenuItem] {
        let panelItem = NSMenuItem(
            title: "打开剪贴板  \(KeyCombo(keyCode: VK.v, modifiers: [.command, .shift]).displayString)",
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
                rootView: ClipboardPanelPlaceholder(monitor: monitor, store: ClipboardStore.shared)
            )
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.7, height: 320)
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
        alert.informativeText = "将删除全部未收藏的历史条目，此操作会把文件移到废纸篓之外（不可恢复）。确定继续吗？"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            ClipboardStore.shared.clearAll(keepPinned: true)
        }
    }
}

// MARK: - 面板占位视图（WP5 替换为横向卡片架）

private struct ClipboardPanelPlaceholder: View {
    @ObservedObject var monitor: ClipboardMonitor
    let store: ClipboardStore

    var body: some View {
        VStack(spacing: 12) {
            Label("剪贴板历史", systemImage: "doc.on.clipboard")
                .font(.headline)
            Text("已采集 \(monitor.capturedCount) 条")
                .font(.title2.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("卡片架界面将在 WP5 实现")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
