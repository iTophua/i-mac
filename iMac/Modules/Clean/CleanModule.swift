import AppKit
import SwiftUI
import UserNotifications

/// 系统清理模块：菜单入口（智能扫描/重复文件/清空废纸篓）+ 清理中心窗口管理
/// + 每周自动清理（仅安全级缓存，设置页开关）。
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
    /// 上次刷新废纸篓大小的时间（菜单每次打开都会重建，节流 30s 防反复全量遍历）
    private var trashSizeRefreshedAt: Date?
    /// 每日检查一次自动清理是否到期（应用常驻菜单栏）
    private var autoCleanTimer: Timer?
    /// 前台时也显示通知横幅（无 delegate 时前台通知默认不弹）
    private let notificationDelegate = AutoCleanNotificationCenter()

    private static let autoCleanEnabledKey = "clean.autoClean.enabled"
    private static let autoCleanLastKey = "clean.autoClean.last"

    /// "未用应用"跳转应用卸载页的搜索预填通知（object = 应用名）
    static let prefillUninstallSearch = Notification.Name("clean.uninstall.prefillSearch")

    private init() {}

    func activate() {
        refreshTrashSize(force: true)
        UNUserNotificationCenter.current().delegate = notificationDelegate
        // 启动台命令面板注册
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "clean.smartScan",
                title: "智能扫描",
                subtitle: "系统清理模块",
                symbolName: "sparkles",
                keywords: ["clean", "qingli", "清理", "扫描", "垃圾"]
            ) { [weak self] in
                self?.openScanWindow()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "clean.duplicates",
                title: "重复文件查找",
                subtitle: "系统清理模块",
                symbolName: "doc.on.doc",
                keywords: ["duplicate", "chongfu", "重复", "查重", "文件"]
            ) { [weak self] in
                self?.openDuplicates()
            }
        )
        // 每周自动清理（默认关闭，设置页开启）：启动检查 + 每日复查
        runAutoCleanIfDue()
        autoCleanTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runAutoCleanIfDue() }
        }
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "clean.smartScan")
        CommandRegistry.shared.unregister(id: "clean.duplicates")
        autoCleanTimer?.invalidate()
        autoCleanTimer = nil
    }

    @objc private func openScanWindow() {
        openCenterWindow(page: .smartScan)
    }

    func menuItems() -> [NSMenuItem] {
        // 菜单每次打开都会重建（menuNeedsUpdate）——这里顺手节流刷新废纸篓大小
        refreshTrashSize()

        let scanItem = NSMenuItem(
            title: "智能扫描…",
            action: #selector(openScanWindow),
            keyEquivalent: ""
        )
        scanItem.target = self

        let duplicatesItem = NSMenuItem(
            title: "重复文件查找…",
            action: #selector(openDuplicates),
            keyEquivalent: ""
        )
        duplicatesItem.target = self

        let trashSizeText = trashSizeCache > 0
            ? "（\(ByteCountFormatter.string(fromByteCount: trashSizeCache, countStyle: .file))）"
            : ""
        let trashItem = NSMenuItem(
            title: "清空废纸篓\(trashSizeText)…",
            action: #selector(emptyTrash),
            keyEquivalent: ""
        )
        trashItem.target = self

        return [scanItem, duplicatesItem, trashItem]
    }

    // MARK: - 废纸篓大小缓存

    /// 后台刷新废纸篓大小（节流；清理/清空后可 force 立即刷新）
    func refreshTrashSize(force: Bool = false) {
        let now = Date()
        if !force, let last = trashSizeRefreshedAt, now.timeIntervalSince(last) < 30 { return }
        trashSizeRefreshedAt = now
        Task.detached(priority: .utility) { [weak self] in
            let size = CleanExecutor.trashSize()
            await MainActor.run {
                self?.trashSizeCache = size
            }
        }
    }

    // MARK: - 每周自动清理

    /// 到期检查：开关开启且距上次超过 7 天才执行。
    /// 设置页打开开关时也会调用，立即生效一次。
    func checkAutoCleanNow() {
        runAutoCleanIfDue()
    }

    private func runAutoCleanIfDue() {
        guard UserDefaults.standard.bool(forKey: Self.autoCleanEnabledKey) else { return }
        let last = UserDefaults.standard.object(forKey: Self.autoCleanLastKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 7 * 86_400 else { return }
        Task { await runAutoClean() }
    }

    /// 自动清理只碰「安全」级且所属应用未运行的缓存/日志/废纸篓，全部进废纸篓
    private func runAutoClean() async {
        UserDefaults.standard.set(Date(), forKey: Self.autoCleanLastKey)
        let categories: [CleanCategory] = [.systemJunk, .sandboxCaches, .devJunk, .trash]
        let findings = await CleanScanner.scanOnce(categories: categories)
        let targets = findings.filter { $0.risk == .safe && !$0.isRunningApp && $0.category.isCleanable }
        guard !targets.isEmpty else {
            refreshTrashSize(force: true)
            return
        }
        let result = await CleanExecutor.clean(targets, source: .auto)
        refreshTrashSize(force: true)
        postAutoCleanNotification(result)
    }

    // MARK: - 自动清理通知

    /// 授权（设置页打开开关时请求一次）
    func requestAutoCleanNotificationAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// 自动清理完成后发系统通知——静默删东西必须有可感知的记录
    private func postAutoCleanNotification(_ result: CleanResult) {
        let content = UNMutableNotificationContent()
        content.title = "自动清理完成"
        content.body = "已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))"
            + "（\(result.deletedCount) 项已移入废纸篓，可在清理中心查看明细）"
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "clean.autoClean",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: - 清理中心窗口

    /// 打开应用卸载页并预填搜索词（智能扫描"未用应用"行跳转）
    func openUninstallSearching(_ appName: String) {
        openCenterWindow(page: .appUninstall)
        // 窗口重建时 UninstallPane 会重新订阅，稍晚发送确保收到
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            NotificationCenter.default.post(name: Self.prefillUninstallSearch, object: appName)
        }
    }

    /// 公开入口（监控面板等模块调用）：可指定定位的菜单页
    func openScanWindowPublic(page: CleanScanView.Page = .smartScan) {
        openCenterWindow(page: page)
    }

    @objc private func openDuplicates() {
        openCenterWindow(page: .duplicates)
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

/// 自动清理通知的前台展示（app 在前台时也要弹横幅）
private final class AutoCleanNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
