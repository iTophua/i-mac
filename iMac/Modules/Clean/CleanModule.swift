import AppKit
import SwiftUI

/// 系统清理模块：菜单入口（智能扫描/清空废纸篓）+ 清理中心窗口管理。
/// 窗口打开时临时切换为 regular 应用（Dock 出现图标），关闭后回到 accessory。
@MainActor
final class CleanModule: AppModule {
    static let shared = CleanModule()

    let id = "clean"
    let displayName = "系统清理"
    let symbolName = "sparkles"

    private var scanWindow: NSWindow?
    private var windowDelegate: CleanWindowDelegateBox?
    /// 打开清理窗口时的前台窗口（如设置窗口）——关闭时带回前台
    private weak var originWindowOnOpen: NSWindow?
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

    // MARK: - 清理中心窗口

    /// 公开入口（监控面板等模块调用）：可指定定位的菜单页
    func openScanWindowPublic(page: CleanScanView.Page = .smartScan) {
        openCenterWindow(page: page)
    }

    @objc private func openScanWindow() {
        openCenterWindow(page: .smartScan)
    }

    private func openCenterWindow(page: CleanScanView.Page) {
        if scanWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "系统清理"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            scanWindow = window
        }
        // 每次打开都居中到鼠标所在屏（不残留上次位置/左下角）
        if let window = scanWindow,
           let screen = NSScreen.screenWithMouse ?? NSScreen.main {
            let visible = screen.visibleFrame
            let size = window.frame.size
            window.setFrameOrigin(
                NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            )
        }
        // 定位菜单页（每次打开都切到目标页）
        if let hosting = scanWindow?.contentView as? NSHostingView<CleanScanView>,
           hosting.rootView.initialPage == page {
            // 已是目标页，不重建
        } else {
            scanWindow?.contentView = NSHostingView(
                rootView: CleanScanView(scanner: scannerForWindow, initialPage: page)
            )
        }
        // 记录来源窗口（从设置/其他窗口进入时，关闭后带回前台）
        originWindowOnOpen = (NSApp.keyWindow != scanWindow) ? NSApp.keyWindow : nil
        // 窗口可见期间显示 Dock 图标（app 平时是 accessory 菜单栏应用）
        if windowDelegate == nil {
            let box = CleanWindowDelegateBox { [weak self] in
                NSApp.setActivationPolicy(.accessory)
                if let origin = self?.originWindowOnOpen, origin.isVisible {
                    origin.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                self?.windowDelegate = nil
            }
            windowDelegate = box
            scanWindow?.delegate = box
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        scanWindow?.makeKeyAndOrderFront(nil)
    }

    /// 窗口复用的扫描器（保留跨页/跨开的扫描结果）
    private var scannerForWindow: CleanScanner {
        if let hosting = scanWindow?.contentView as? NSHostingView<CleanScanView> {
            return hosting.rootView.scanner
        }
        return CleanScanner()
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

/// 窗口关闭回调载体（CleanModule 非 NSObject，不能直接做 NSWindowDelegate）
private final class CleanWindowDelegateBox: NSObject, NSWindowDelegate {
    let onClose: () -> Void

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
    }

    func windowWillClose(_ notification: Notification) {
        onClose()
    }
}
