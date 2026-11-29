import AppKit
import SwiftUI
import UserNotifications

/// 系统清理模块：菜单入口（智能扫描/重复文件/清空废纸篓）+ 清理中心窗口管理
/// + 每周检查提醒（设置页开关）。app 不做任何自动清理：到点只扫描、发通知，
/// 清理必须用户进清理中心确认；唯一会自动删的是 iMac 自己的缓存。
/// 窗口打开时临时切换为 regular 应用（Dock 出现图标），关闭后回到 accessory。
@MainActor
final class CleanModule: AppModule {
    static let shared = CleanModule()

    let id = "clean"
    let displayName = "系统清理"
    let symbolName = "sparkles"

    private var scanWindow: NSWindow?
    private var windowDelegate: CleanWindowDelegateBox?
    /// 清理中心窗口的扫描器（窗口首次创建时建，跨页、跨开关存活）
    private var windowScanner: CleanScanner?
    /// 当前页（模块持有，跨视图重建存活）
    private let router = CleanWindowRouter()
    /// 窗口可见期间是否已计入 Dock 引用计数（防重复 push）
    private var dockCounted = false
    /// 打开清理窗口时的前台窗口（如设置窗口）——关闭时带回前台
    private weak var originWindowOnOpen: NSWindow?
    private var trashSizeCache: Int64 = 0
    /// 上次刷新废纸篓大小的时间（菜单每次打开都会重建，节流 30s 防反复全量遍历）
    private var trashSizeRefreshedAt: Date?
    /// 每日复查一次每周提醒是否到期（应用常驻菜单栏）
    private var reminderTimer: Timer?
    /// 一次每周检查进行中（启动检查、每日复查、设置页开关可能撞车）
    private var weeklyCheckTask: Task<Void, Never>?
    /// 前台时也显示通知横幅（无 delegate 时前台通知默认不弹）；点通知进清理中心
    private let notificationDelegate = WeeklyReminderNotificationCenter()

    private static let reminderEnabledKey = "clean.weeklyReminder.enabled"
    private static let reminderLastKey = "clean.weeklyReminder.last"
    /// 提醒通知的标识（点开时据此识别）
    static let reminderNotificationID = "clean.weeklyReminder"
    static let reminderInterval: TimeInterval = 7 * 86_400
    /// 攒够这么多才值得打扰一次
    static let reminderThreshold: Int64 = 500 * 1024 * 1024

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
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://clean-debugclose（关清理窗口）/
        // clean-debugstate（当前页与窗口状态落日志）/ clean-debugreminder
        // （走一遍「点提醒通知进来」的同一条路径，不发通知）
        for (id, title, action) in [
            ("clean.debugclose", "清理窗口自检·关窗", { [weak self] in self?.scanWindow?.close() }),
            ("clean.debugstate", "清理窗口自检·状态", { [weak self] in self?.debugLogState() }),
            ("clean.debugreminder", "清理窗口自检·提醒入口", { [weak self] in self?.openReminderResults() }),
        ] {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: id,
                    title: title,
                    subtitle: "系统清理模块 · 开发自测",
                    symbolName: "sparkles",
                    keywords: ["debug", "清理自检"]
                ) { action() }
            )
        }
        #endif
        // 每周检查提醒（默认关闭，设置页开启）：启动后延迟检查 + 每日复查
        scheduleReminderCheck()
        reminderTimer?.invalidate()
        reminderTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runWeeklyCheckIfDue() }
        }
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "clean.smartScan")
        CommandRegistry.shared.unregister(id: "clean.duplicates")
        #if DEBUG
        CommandRegistry.shared.unregister(id: "clean.debugclose")
        CommandRegistry.shared.unregister(id: "clean.debugstate")
        CommandRegistry.shared.unregister(id: "clean.debugreminder")
        #endif
        reminderTimer?.invalidate()
        reminderTimer = nil
        weeklyCheckTask?.cancel()
        weeklyCheckTask = nil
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

    // MARK: - 每周检查提醒（只提醒，不清理）

    /// 启动后延迟一会儿再检查：别和启动期的磁盘 IO 抢
    private func scheduleReminderCheck() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.runWeeklyCheckIfDue()
        }
    }

    /// 设置页打开开关时调用：立即做一次到期检查（不满 7 天不执行）
    func checkReminderNow() {
        runWeeklyCheckIfDue()
    }

    private func runWeeklyCheckIfDue() {
        // 模块停用期间不做（启动后那 30 秒延迟里用户可能刚好关掉它）
        guard ModuleRegistry.shared.isEnabled("systemcare") else { return }
        let defaults = UserDefaults.standard
        guard Self.isReminderDue(
            enabled: defaults.bool(forKey: Self.reminderEnabledKey),
            last: defaults.object(forKey: Self.reminderLastKey) as? Date,
            now: Date()
        ) else { return }
        guard weeklyCheckTask == nil else { return }
        weeklyCheckTask = Task {
            await runWeeklyCheck()
            weeklyCheckTask = nil
        }
    }

    /// 到期判定：开关开着，且距上次超过 7 天
    static func isReminderDue(enabled: Bool, last: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        return now.timeIntervalSince(last ?? .distantPast) > reminderInterval
    }

    /// 每周检查做两件事：
    /// ① 清 iMac 自己的缓存（过期的扫描结果、临时目录里隔夜的中间文件）——
    ///    这是全 app 唯一会自动删的东西；
    /// ② 扫一遍「垃圾清理」页那几类，结果写进同一份缓存，够一定量就发通知。
    /// 用户和系统上的任何文件都不动：清理必须用户进清理中心、看过明细、确认之后才发生
    private func runWeeklyCheck() async {
        let own = await OwnDataHousekeeping.run()
        if own.files > 0 {
            NSLog("[iMac] 每周检查：清理自身缓存 %d 项，%@", own.files,
                  ByteCountFormatter.string(fromByteCount: own.bytes, countStyle: .file))
        }
        let findings = await CleanScanner.scanForReminder()
        UserDefaults.standard.set(Date(), forKey: Self.reminderLastKey)
        let bytes = Self.reminderBytes(in: findings)
        guard bytes >= Self.reminderThreshold else { return }
        postReminder(bytes: bytes)
    }

    /// 提醒里报的量：「安全」级、所属应用没在跑的缓存 / 日志。
    /// 废纸篓不算（那是用户自己删的，不是"发现"的），「谨慎」级不算（要逐项看）
    static func reminderBytes(in findings: [CleanFinding]) -> Int64 {
        findings
            .filter { $0.risk == .safe && !$0.isRunningApp && $0.category != .trash && $0.category.isCleanable }
            .reduce(0) { $0 + $1.sizeBytes }
    }

    static func reminderBody(bytes: Int64) -> String {
        "应用缓存与日志攒了约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))。打开清理中心查看明细，确认后再清理。"
    }

    // MARK: - 提醒通知

    /// 授权（设置页打开开关时请求一次）
    func requestReminderNotificationAuth() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func postReminder(bytes: Int64) {
        let content = UNMutableNotificationContent()
        content.title = "发现约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) 可清理"
        content.body = Self.reminderBody(bytes: bytes)
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.reminderNotificationID, content: content, trigger: nil)
        )
    }

    /// 点提醒通知进来：清理中心的「垃圾清理」页，明细已经备好
    func openReminderResults() {
        openScanWindowPublic(page: .junkClean, scanIfStale: true)
    }

    #if DEBUG
    /// -clean.debugStateLog <路径> 指定文件时同时追加到文件
    private func debugLogState() {
        let frame = scanWindow.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "-"
        let phase: String
        switch windowScanner?.phase {
        case .idle: phase = "idle"
        case .scanning(let name): phase = "scanning(\(name))"
        case .done: phase = "done"
        case nil: phase = "-"
        }
        let line = "[clean-debug] page=\(router.page.rawValue) visible=\((scanWindow?.isVisible ?? false) ? 1 : 0) frame=\(frame) phase=\(phase) findings=\(windowScanner?.findings.count ?? -1) pendingRequest=\(router.scanRequest != nil ? 1 : 0) dockCounted=\(dockCounted ? 1 : 0) policy=\(NSApp.activationPolicy().rawValue) keyWindowIsClean=\(scanWindow != nil && NSApp.keyWindow === scanWindow ? 1 : 0) appActive=\(NSApp.isActive ? 1 : 0) windows=\(NSApp.windows.count)"
        NSLog("[iMac]%@", line)
        if let path = UserDefaults.standard.string(forKey: "clean.debugStateLog"),
           let data = (Date().formatted(date: .omitted, time: .standard) + " " + line + "\n").data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
    }
    #endif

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

    /// 公开入口（监控面板等模块调用）：可指定定位的菜单页。
    /// scanIfStale：提醒通知带来的进入——结果缓存过期了就替用户点一下「扫描」
    func openScanWindowPublic(page: CleanScanView.Page = .smartScan, scanIfStale: Bool = false) {
        openCenterWindow(page: page, scanIfStale: scanIfStale)
    }

    @objc private func openDuplicates() {
        openCenterWindow(page: .duplicates)
    }

    private func openCenterWindow(page: CleanScanView.Page, scanIfStale: Bool = false) {
        router.page = page
        if scanIfStale {
            router.scanRequest = CleanWindowRouter.ScanRequest()
        }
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
            let scanner = CleanScanner()
            windowScanner = scanner
            window.contentView = NSHostingView(
                rootView: CleanScanView(scanner: scanner, router: router)
            )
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
        // 记录来源窗口（从设置/其他窗口进入时，关闭后带回前台）
        originWindowOnOpen = (NSApp.keyWindow != scanWindow) ? NSApp.keyWindow : nil
        // 窗口可见期间显示 Dock 图标（app 平时是 accessory 菜单栏应用）。
        // 走 DockPolicyManager 的引用计数：直接写 .accessory 会在终端 / 主控制台
        // 窗口还开着时把它们的 Dock 图标一并藏掉
        if windowDelegate == nil {
            let box = CleanWindowDelegateBox { [weak self] in
                guard let self else { return }
                if self.dockCounted {
                    DockPolicyManager.shared.pop()
                    self.dockCounted = false
                }
                if let origin = self.originWindowOnOpen, origin.isVisible {
                    origin.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                self.windowDelegate = nil
            }
            windowDelegate = box
            scanWindow?.delegate = box
        }
        if !dockCounted {
            DockPolicyManager.shared.push()
            dockCounted = true
        }
        NSApp.activate(ignoringOtherApps: true)
        scanWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - 清空废纸篓

    @objc private func emptyTrash() {
        confirmAndEmptyTrash()
    }

    /// 清空废纸篓的唯一入口（菜单 / 监控面板 / 主控制台都走这里）：
    /// 大小在后台量，确认之后才删；读不了废纸篓要说清是权限问题，不能报成「是空的」。
    /// completion 在主线程回调成功删除的项数（取消或失败为 0）
    func confirmAndEmptyTrash(completion: (@MainActor (Int) -> Void)? = nil) {
        Task { @MainActor in
            let size = await Task.detached(priority: .userInitiated) { CleanExecutor.trashSizeIfReadable() }.value
            guard let size, size > 0 else {
                let alert = NSAlert()
                alert.messageText = size == nil ? "无法读取废纸篓" : "废纸篓是空的"
                alert.informativeText = size == nil
                    ? "iMac 没有全盘访问权限，读不到废纸篓里的内容。可到 系统设置 → 隐私与安全性 → 完全磁盘访问 中开启。"
                    : ""
                alert.addButton(withTitle: "好")
                alert.runModal()
                completion?(0)
                return
            }
            let alert = NSAlert()
            alert.messageText = "清空废纸篓"
            alert.informativeText = "将永久移除废纸篓中的 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) 内容，此操作不可恢复。"
            alert.addButton(withTitle: "清空")
            alert.addButton(withTitle: "取消")
            alert.buttons[0].hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else {
                completion?(0)
                return
            }

            let result = await CleanExecutor.emptyTrash()
            trashSizeCache = 0
            refreshTrashSize(force: true)
            if let result, result.failedCount > 0 {
                let failed = NSAlert()
                failed.messageText = "有 \(result.failedCount) 项未能删除"
                failed.informativeText = "这些项目可能正在使用中，或没有权限删除。其余 \(result.deletedCount) 项已删除。"
                failed.addButton(withTitle: "好")
                failed.runModal()
            }
            completion?(result?.deletedCount ?? 0)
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

/// 通知的前台展示（app 在前台时也要弹横幅）+ 点开提醒通知进清理中心
private final class WeeklyReminderNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isReminder = response.notification.request.identifier == CleanModule.reminderNotificationID
        Task { @MainActor in
            if isReminder {
                CleanModule.shared.openReminderResults()
            }
            completionHandler()
        }
    }
}

/// 清理中心窗口的当前页。模块持有、跨视图重建存活——命令 / 设置按钮的定位
/// 写这里，视图跟着走。以前靠比较 rootView 的「初始页」决定要不要重建视图，
/// 用户在窗口里切过页之后那个值就不再代表当前页，命令定位随之失灵
@MainActor
final class CleanWindowRouter: ObservableObject {
    /// 外部带来的扫描请求（提醒通知点进来）。窗口还没建时请求先落在这里，
    /// 视图出现后消费——所以它不能是视图的 @State
    struct ScanRequest: Equatable {
        let id = UUID()
    }

    @Published var page: CleanScanView.Page = .smartScan
    @Published var scanRequest: ScanRequest?
}

/// iMac 自己的数据清理——全 app 唯一允许自动删的东西。
/// 只碰两类纯缓存：过期的扫描结果缓存、临时目录里隔夜的中间文件
/// （截图 / 录屏 / 插件安装的半成品，都带 imac- 前缀）。
/// 剪贴板历史、截图历史、翻译历史是用户数据，各有各的容量规则，不在这里动
enum OwnDataHousekeeping {
    struct Result: Equatable {
        var files = 0
        var bytes: Int64 = 0

        static let none = Result()

        static func + (lhs: Result, rhs: Result) -> Result {
            Result(files: lhs.files + rhs.files, bytes: lhs.bytes + rhs.bytes)
        }
    }

    /// 扫描结果缓存超过这个天数没更新就删（显示用的有效期只有 12 小时，之后纯粹占地方）
    static let scanCacheMaxAge: TimeInterval = 7 * 86_400
    /// 临时文件这么久没被改动就删：进行中的截图 / 录屏 / 下载不会隔夜不动
    static let tempFileMaxAge: TimeInterval = 24 * 3600
    /// iMac 在临时目录里的文件都用这个前缀
    static let tempPrefix = "imac-"

    static func run() async -> Result {
        await Task.detached(priority: .utility) {
            let cache = ScanResultCache.shared.purge(olderThan: scanCacheMaxAge)
            let temp = purgeTempFiles(in: FileManager.default.temporaryDirectory)
            return Result(files: cache.files, bytes: cache.bytes) + temp
        }.value
    }

    /// 删掉临时目录里 iMac 自己的、隔夜没动过的文件 / 目录。
    /// 别的文件（哪怕再老、再大）一律不碰
    static func purgeTempFiles(in directory: URL, now: Date = Date()) -> Result {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .fileSizeKey]
        guard let children = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else {
            return .none
        }
        var result = Result()
        for url in children {
            guard url.lastPathComponent.hasPrefix(tempPrefix),
                  let values = try? url.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate,
                  now.timeIntervalSince(modified) > tempFileMaxAge
            else { continue }
            let bytes = (values.isDirectory == true) ? Self.size(ofDirectory: url) : Int64(values.fileSize ?? 0)
            if (try? fm.removeItem(at: url)) != nil {
                result.files += 1
                result.bytes += bytes
            }
        }
        return result
    }

    private static func size(ofDirectory url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }
}
