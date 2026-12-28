import AppKit
import Combine
import Defaults
import SwiftUI

/// 灵动岛模块（总开关）：关闭时停引擎 + 真拆 Atoll 原生刘海窗口（抑制开关
/// 堵死 Atoll 侧全部复活路径），开启时引擎与窗口一并恢复；锁屏面板家族
///（锁屏观察者的总闸）、蓝牙/内存轮询、DND/录屏/隐私检测、XPC/RPC 服务
/// 全部随本开关启停。
/// 刘海内部的功能（媒体/日历/计时器/Shelf/手势/大小变化行为等）全部由 Atoll
/// 原生系统驱动，其细粒度设置在设置中心的「灵动岛」模块页里，不在此重复。
@MainActor
final class NotchModule: AppModule {
    static let shared = NotchModule()

    let id = "notch"
    let displayName = "灵动岛"
    let symbolName = "rectangle.topthird.inset.filled"

    private init() {}

    func activate() {
        // 恢复：引擎、窗口、入口按序回来——先解除抑制并重启引擎（锁屏观察
        // 家族/XPC/各检测器与轮询器），再让 Atoll 的摆位/重建入口把窗口补齐
        //（deactivate 已把窗口真拆掉），最后显式上屏兜底——抑制期被建出的
        // 隐藏窗口只被摆位不会自己显形
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.notchSuppressed = false
            delegate.startIslandEngine()
            // 岛体主题（展开态背景）：先起，翅膀 / 内容起来时主题已经就位
            IslandThemeManager.shared.start()
            // AI Agent 本机桥接（127.0.0.1）：跟着引擎启停
            IslandAgentBridge.shared.start()
            // 收起态的翅膀（常驻图标 / 当前歌词）：先起，窗口才知道要不要给翅膀留宽度
            IslandWings.shared.start()
            // 番茄钟的会话跟着引擎：引擎起来之前开不了，停了就放弃
            PomodoroManager.shared.start()
            // 日程倒计时 / 会中免打扰 / 提醒事项到期跟着引擎启停
            IslandScheduleMonitor.shared.start()
            // 天气提醒（降雨 / 恶劣天气通知、日落倒计时）也跟着引擎启停
            IslandWeatherMonitor.shared.start()
            // 设备状态通知（低电量 / 充满前 / 存储不足 / 断网恢复 / 发热）跟着引擎启停
            IslandDeviceStatusMonitor.shared.start()
            delegate.adjustWindowPosition(changeAlpha: true)
            unhideNotchWindows(on: delegate)
        }
        // 统一通知的免打扰、关怀提醒的计时跟着引擎一起起停
        IslandDoNotDisturb.shared.start()
        CareReminderScheduler.shared.start()
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "notch.toggle",
                title: "切换灵动岛",
                subtitle: "灵动岛模块 · 展开/收起面板",
                symbolName: "rectangle.topthird.inset.filled",
                keywords: ["notch", "lhdd", "刘海", "island"]
            ) { [weak self] in
                self?.toggleExpansion()
            }
        )
    }

    func deactivate() {
        CommandRegistry.shared.unregister(id: "notch.toggle")
        // 真停：①先置抑制开关堵死 Atoll 侧全部窗口复活路径（切桌面空间/
        // 锁屏解锁/屏幕插拔都会 orderFrontRegardless 把岛拉回屏上——用户
        // 2026-12-04 锁屏解锁复现过）；②停引擎（蓝牙/内存轮询、DND/录屏/
        // 隐私指示、XPC-RPC、锁屏观察者全家——模块关闭期间一个都不跑）；
        // ③关窗销毁整棵视图树，内存一并释放
        if let delegate = NSApp.delegate as? AppDelegate {
            delegate.notchSuppressed = true
            delegate.stopIslandEngine()
            teardownNotchWindows(on: delegate)
        }
        // 防休眠随灵动岛整体关闭：其全部开关 UI（岛头快捷键/设置页）都在
        // 本模块内，模块关闭后断言继续持有将既无绿灯指示也无入口可关；
        // 这里开关一并落"关"并释放断言，重新开启模块后按需手动再开。
        // register() 对"启动即禁用"也走此路径，启动恢复不会复活断言
        Defaults[.keepAwakeEnabled] = false
        CaffeineManager.shared.refresh()
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "切换灵动岛展开",
            action: #selector(toggleFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    var settingsView: AnyView? {
        // 灵动岛的设置整块放在模块页里（左栏 + 右侧内容面板，对标 NookX），总开关在页头。
        // 登录自启 / 关于更新由 iMac 的通用页承担
        AnyView(IslandSettingsCard())
    }

    /// 这一块自带一整套布局：模块页分到的地方不够时，设置窗口会长到放得下
    var settingsDetailSize: CGSize? {
        CGSize(width: IslandTheme.Metric.preferredWidth, height: IslandTheme.Metric.preferredHeight)
    }

    // MARK: - Atoll 窗口拆装

    /// 关闭并销毁 Atoll 的全部刘海窗口（多屏 windows + 单屏 window）。
    /// 收尾复刻 Atoll AppDelegate.cleanupWindows：先拆每屏视图树再 close
    /// （onDisappear 对无边框面板不可靠）；DynamicIslandWindow 的
    /// isReleasedWhenClosed=false，close 不会过度释放。
    private func teardownNotchWindows(on delegate: AppDelegate) {
        // 小组件板的编辑 / 放大是看着主页时的临时状态，窗口拆掉时板子收不到消失回调，
        // 在这里兜底清掉，免得下次启用时一打开就是编辑模式
        IslandBoardState.shared.endTransientModes()
        // 通知面板是挂在刘海下面的另一个窗口：连同没显示完的通知一起清掉
        IslandNotificationCenter.shared.clearAll()
        IslandDoNotDisturb.shared.stop()
        CareReminderScheduler.shared.stop()
        IslandScheduleMonitor.shared.stop()
        IslandWeatherMonitor.shared.stop()
        IslandDeviceStatusMonitor.shared.stop()
        IslandThemeManager.shared.stop()
        IslandAgentBridge.shared.stop()
        IslandWings.shared.stop()
        PomodoroManager.shared.stop()
        // 开放接口塞进来的实时活动只在内存里：灵动岛一关就清掉，重新打开不会冒出来旧条目
        IslandLiveActivityCenter.shared.endAll()
        for (screen, window) in delegate.windows {
            delegate.viewModels[screen]?.onViewTeardown?()
            delegate.viewModels[screen]?.onViewTeardown = nil
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
            window.close()
        }
        delegate.windows.removeAll()
        delegate.viewModels.removeAll()
        // 常驻的主视图模型不随窗口释放：先走一次 close()，把 open 时起的本地
        // 方向键监护停掉（否则模块关闭后它还留着，iMac 自己窗口里的方向键会被吞）
        delegate.vm.close()
        if let window = delegate.window {
            delegate.vm.onViewTeardown?()
            delegate.vm.onViewTeardown = nil
            NotchSpaceManager.shared.notchSpace.windows.remove(window)
            window.close()
            delegate.window = nil
        }
    }

    /// 把现存刘海窗口显式上屏（activate 的兜底：抑制期建出的隐藏窗口
    /// 只被 adjustWindowPosition 摆位，不会自己显形）
    private func unhideNotchWindows(on delegate: AppDelegate) {
        var targets: [NSWindow] = Array(delegate.windows.values)
        if let w = delegate.window { targets.append(w) }
        for w in targets {
            w.alphaValue = 1
            w.orderFrontRegardless()
        }
    }

    private func toggleExpansion() {
        // 不能直接 togglePopover：它只是 orderOut / orderFront 窗口，不是开合状态；多屏时
        // delegate.window 还是 nil。取指针所在那块屏的视图模型真正开 / 合
        guard let viewModel = IslandNotchAccess.pointerViewModel() else { return }
        if viewModel.notchState == .open {
            viewModel.close()
        } else {
            viewModel.open()
        }
    }

    @objc private func toggleFromMenu() {
        toggleExpansion()
    }

    #if DEBUG
    /// 自测：展开灵动岛并切到指定页签（home / shelf / timer / notes / llmUsage / sound，按用户
    /// 当前可用的页签来——功能没开的页签切过去是一片空白）。每块屏各有一套视图模型，
    /// 一起切；配合按窗口 ID 截图核对各页渲染。收起用 debugClose()。入口见 DebugCommandBridge
    func debugOpenTab(named raw: String) {
        guard let destination = NotchOpenDestination(rawValue: raw) else { return }
        let available = DynamicIslandViewCoordinator.shared.availableStandardTabs
        let tab: NotchViews
        switch destination.resolved(available: available) {
        case .home: tab = .home
        case .shelf: tab = .shelf
        case .timer: tab = .timer
        case .llmUsage: tab = .llmUsage
        case .notes: tab = .notes
        case .sound: tab = .sound
        case .automatic, .lastUsed, nil: return
        }
        for viewModel in IslandNotchAccess.allViewModels() {
            viewModel.open(target: tab)
        }
    }

    /// 自测：收起所有屏上的灵动岛
    func debugClose() {
        for viewModel in IslandNotchAccess.allViewModels() {
            viewModel.close()
        }
    }
    #endif
}
