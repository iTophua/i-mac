import AppKit
import SwiftUI

/// 系统清理模块：菜单入口（智能扫描/清空废纸篓）+ 扫描窗口管理。
@MainActor
final class CleanModule: AppModule {
    static let shared = CleanModule()

    let id = "clean"
    let displayName = "系统清理"
    let symbolName = "sparkles"

    private var scanWindow: NSWindow?
    private var trashSizeCache: Int64 = 0

    private init() {}

    func activate() {
        // 缓存废纸篓大小供菜单显示（后台）
        Task.detached(priority: .utility) {
            let size = CleanExecutor.trashSize()
            await MainActor.run {
                self.trashSizeCache = size
            }
        }
        // 启动台命令面板注册
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "clean.smartScan",
                title: "智能扫描",
                subtitle: "系统清理模块",
                symbolName: "sparkles",
                keywords: ["clean", "qingli", "清理", "扫描", "垃圾"]
            ) { [weak self] in
                self?.openScanWindowFromCommand()
            }
        )
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "clean.smartScan")
    }

    @objc private func openScanWindowFromCommand() {
        openScanWindow()
    }

    func menuItems() -> [NSMenuItem] {
        let scanItem = NSMenuItem(
            title: "智能扫描…",
            action: #selector(openScanWindow),
            keyEquivalent: ""
        )
        scanItem.target = self

        let trashSizeText = trashSizeCache > 0
            ? "（\(ByteCountFormatter.string(fromByteCount: trashSizeCache, countStyle: .file))）"
            : ""
        let trashItem = NSMenuItem(
            title: "清空废纸篓\(trashSizeText)…",
            action: #selector(emptyTrash),
            keyEquivalent: ""
        )
        trashItem.target = self

        return [scanItem, trashItem]
    }

    // MARK: - 智能扫描窗口

    /// 公开入口（监控面板等模块调用）
    func openScanWindowPublic() {
        openScanWindow()
    }

    @objc private func openScanWindow() {
        if scanWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "智能扫描"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .clear
            window.contentView = NSHostingView(rootView: CleanScanView(scanner: CleanScanner()))
            window.center()
            window.isReleasedWhenClosed = false
            scanWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        scanWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 清空废纸篓

    @objc private func emptyTrash() {
        let size = CleanExecutor.trashSize()
        guard size > 0 else {
            let alert = NSAlert()
            alert.messageText = "废纸篓是空的"
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = "清空废纸篓"
        alert.informativeText = "将永久移除废纸篓中的 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) 内容，此操作不可恢复。"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task {
            _ = await CleanExecutor.emptyTrash()
            await MainActor.run {
                self.trashSizeCache = 0
            }
        }
    }
}
