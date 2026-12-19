import AppKit
import Combine
import Sparkle

/// 在线更新（Sparkle）。
///
/// 后台只做静默探测：发现新版本不弹窗，只在「关于与更新」页、托盘菜单、启动台入口上
/// 标记；用户点了才交给 Sparkle 的标准更新窗（版本说明 → 下载 → 安装并重新启动）。
/// 不自动下载、不自动安装。
///
/// 只在装进 /Applications（或 ~/Applications）的副本上启用：开发构建跑在 DerivedData 里，
/// 更新器会把那个包原地换掉。
@MainActor
final class UpdateCoordinator: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdateCoordinator()

    /// 一次静默探测的结果
    enum Probe: Equatable {
        case idle
        case checking
        case upToDate
        case failed(String)
    }

    @Published private(set) var probe: Probe = .idle
    /// 探测到的新版本；用户跳过这个版本后清掉
    @Published private(set) var available: SUAppcastItem?
    /// 上次探测的时间（跨重启保留）
    @Published private(set) var lastCheck: Date? {
        didSet { UserDefaults.standard.set(lastCheck, forKey: Self.lastCheckKey) }
    }
    /// 后台自动探测（默认开）。Sparkle 自己的调度是关着的，见 project.yml 的 SUEnableAutomaticChecks
    @Published var automaticallyChecks: Bool {
        didSet {
            UserDefaults.standard.set(automaticallyChecks, forKey: Self.autoCheckKey)
            schedule()
        }
    }

    private(set) var controller: SPUStandardUpdaterController?
    private var timers: [Timer] = []

    private static let autoCheckKey = "update.automaticallyChecks"
    private static let lastCheckKey = "update.lastCheck"
    /// 刚启动的这段时间内不探测：不跟模块初始化抢资源
    private static let launchDelay: TimeInterval = 20
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    private override init() {
        automaticallyChecks = UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
        lastCheck = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
        super.init()
    }

    var isActive: Bool { controller != nil }

    /// 这个副本参不参与在线更新
    static var isEligible: Bool {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        guard !path.contains("/DerivedData/") else { return false }
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").standardizedFileURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(userApplications + "/")
    }

    func start() {
        guard controller == nil, Self.isEligible else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try controller.updater.start()
        } catch {
            NSLog("[iMac] 在线更新启动失败：%@", error.localizedDescription)
            return
        }
        controller.updater.automaticallyChecksForUpdates = false
        controller.updater.automaticallyDownloadsUpdates = false
        self.controller = controller
        // 不往 SettingsWindowController 里塞：它的 setUpdaterController 会把设置窗口的内容视图
        // 整个重建一遍（多出一个侧栏按钮）。关于页直接观察这个协调器
        schedule()
    }

    /// 静默探测：拉一次 feed，结果落在 probe / available，不出任何窗口
    func checkNow() {
        guard let updater = controller?.updater, updater.canCheckForUpdates else { return }
        probe = .checking
        updater.checkForUpdateInformation()
    }

    /// 把新版本交给 Sparkle 的标准更新窗（下载 / 安装 / 重启都在那边）
    func showUpdate() {
        guard let updater = controller?.updater, updater.canCheckForUpdates else { return }
        updater.checkForUpdates()
    }

    /// 入口共用的动作：已经探到新版本就直接开更新窗；否则打开「关于与更新」页并在页内检查
    func checkOrShow() {
        if available != nil {
            showUpdate()
        } else {
            ModuleSettingsShortcut.open(moduleID: "imac.about")
            checkNow()
        }
    }

    // MARK: - 关于页文案

    var buttonTitle: String {
        if case .checking = probe { return "正在检查…" }
        if let item = available { return "查看新版本 \(item.displayVersionString)" }
        return "检查更新"
    }

    /// 品牌头版本号下面那一行；没内容就不占位
    var statusText: String? {
        if case .checking = probe { return nil }
        if let item = available { return "发现新版本 \(item.displayVersionString)" }
        switch probe {
        case .upToDate: return "已是最新版本"
        case .failed(let message): return "检查失败：\(message)"
        case .idle, .checking: return nil
        }
    }

    var lastCheckText: String {
        guard let lastCheck else { return "还没检查过" }
        return "上次检查 " + Self.dateFormatter.string(from: lastCheck)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    // MARK: - 调度

    private func schedule() {
        timers.forEach { $0.invalidate() }
        timers.removeAll()
        guard automaticallyChecks else { return }
        let sinceLast = Date().timeIntervalSince(lastCheck ?? .distantPast)
        if sinceLast >= Self.checkInterval {
            arm(Self.launchDelay, repeats: false) { [weak self] in self?.checkNow() }
        }
        arm(Self.checkInterval, repeats: true) { [weak self] in self?.checkNow() }
    }

    private func arm(_ interval: TimeInterval, repeats: Bool, _ block: @escaping () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: repeats) { _ in block() }
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }

    // MARK: - SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        available = item
        lastCheck = Date()
        if case .checking = probe { probe = .idle }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        // 没有可装的更新都走这里：已是最新、版本被跳过、系统版本不够
        available = nil
        lastCheck = Date()
        guard case .checking = probe else { return }
        let info = (error as NSError).userInfo
        if let item = info[SPULatestAppcastItemFoundKey] as? SUAppcastItem,
           !item.minimumOperatingSystemVersionIsOK, let required = item.minimumSystemVersion {
            probe = .failed("新版本 \(item.displayVersionString) 需要 macOS \(required) 或更高版本")
        } else {
            probe = .upToDate
        }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // 断网、feed 拉不到这类
        lastCheck = Date()
        if case .checking = probe { probe = .failed(error.localizedDescription) }
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem, state: SPUUserUpdateState) {
        if choice == .skip { available = nil }
    }

    /// Sparkle 不弹「允许自动检查更新」的首次询问：这是自用工具，开关在关于页里
    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool { false }

    /// 安装包已就绪、只差重启：终端里还有活着的 shell 就先问一句——重启会结束它们。
    /// 回调里不能同步跑模态框（Sparkle 的状态机还在这个调用栈里），挪到下一拍再问
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let running = TerminalModule.shared.runningPaneCount
        guard running > 0 else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.confirmRelaunch(terminating: running) { installHandler() }
        }
        return true
    }

    private func confirmRelaunch(terminating count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "更新并重新启动？"
        alert.informativeText = "iMac 里还有 \(count) 个终端会话在运行，重新启动会结束它们。可以先去收尾，稍后再从托盘菜单安装。"
        alert.addButton(withTitle: "结束会话并重新启动")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
