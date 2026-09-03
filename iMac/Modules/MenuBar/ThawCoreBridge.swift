import AppKit
import SwiftUI

/// Thaw 核心桥：持有 Thaw 原生 AppState（菜单栏管理完整系统：
/// ControlItem 三段/IceBar/LayoutBar 重排/自动隐藏策略/搜索面板）。
/// activate 幂等启动；deactivate 释放 AppState 让 ControlItems 随之移除。
@MainActor
final class ThawCoreBridge: @unchecked Sendable {
    static let shared = ThawCoreBridge()

    private(set) var appState: AppState?
    private var started = false
    private var restartObserver: NSObjectProtocol?

    private init() {}

    /// 启动 Thaw 完整菜单栏管理系统（幂等）
    func start() {
        guard !started else { return }
        started = true

        // 辅助功能授权在运行中完成时自动重启 Thaw（其启动链按授权状态分支，
        // 授权即时生效无需重启 app）
        if restartObserver == nil {
            restartObserver = NotificationCenter.default.addObserver(
                forName: PermissionManager.accessibilityDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.started else { return }
                    self.stop()
                    self.start()
                }
            }
        }

        let state = AppState()
        appState = state

        // 权限门槛：辅助功能未授权时 Thaw 侧走权限引导分支；
        // iMac 已有自己的权限提醒（托盘菜单顶部），这里按实际授权状态传入
        let hasAX = PermissionManager.shared.accessibilityGranted
        state.performSetup(hasPermissions: hasAX)

    }

    /// 停止（模块总开关关闭）：释放 AppState，ControlItem 随 deinit 移除
    func stop() {
        appState = nil
        started = false
    }

    /// 模块设置页（Thaw 原生设置面板合集）
    func settingsView() -> AnyView {
        AnyView(
            Group {
                if let appState {
                    MenuBarModuleSettingsRoot()
                        .environment(appState)
                } else {
                    Text("模块未启用，打开上方总开关后可配置。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        )
    }
}

/// Thaw 原生设置页合集（TabView 呈现，与原版 Settings 窗口同源页面）
private struct MenuBarModuleSettingsRoot: View {
    @Environment(AppState.self) private var appState: AppState

    var body: some View {
        TabView {
            GeneralSettingsPane(
                    settings: appState.settings.general,
                    advancedSettings: appState.settings.advanced
                )
                .tabItem { Label("通用", systemImage: "gearshape") }
                MenuBarLayoutSettingsPane(
                    itemManager: appState.itemManager,
                    advancedSettings: appState.settings.advanced
                )
                    .tabItem { Label("菜单栏布局", systemImage: "sidebar.leading") }
                MenuBarAppearanceSettingsPane(
                    appearanceManager: appState.appearanceManager
                )
                    .tabItem { Label("外观", systemImage: "paintpalette") }
                HotkeysSettingsPane(settings: appState.settings.hotkeys)
                    .tabItem { Label("快捷键", systemImage: "keyboard") }
                DisplaySettingsPane(displaySettings: appState.settings.displaySettings)
                    .tabItem { Label("显示器", systemImage: "display") }
                AdvancedSettingsPane(settings: appState.settings.advanced)
                    .tabItem { Label("高级", systemImage: "wrench.and.screwdriver") }
        }
        .padding(-8)
    }
}
