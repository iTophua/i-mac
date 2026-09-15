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

    /// 停止（模块总开关关闭）：先显式收场（三段控制图标/周期任务/
    /// 探针/浮层——"释放即清场"依赖整图无强引用，设置页 environment
    /// 等任何一处钉住 AppState 就会残留），再释放引用
    func stop() {
        appState?.performTeardown()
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

/// Thaw 原生设置页：内容区二级菜单（子页列表 → 推入对应原生页）
private struct MenuBarModuleSettingsRoot: View {
    @Environment(AppState.self) private var appState: AppState
    // 子页选择持久化：深链 &page= 与视图重建（AnyView 包装导致 @State 不保）都写这里
    @AppStorage("menubar.settings.subpage") private var selectedRaw: String = SubPage.general.rawValue

    private var selected: SubPage {
        SubPage(rawValue: selectedRaw) ?? .general
    }

    /// 子页路由（枚举天然 Hashable）
    private enum SubPage: String, CaseIterable, Identifiable {
        case general, layout, appearance, hotkeys, display, advanced, triggers, developer

        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: "通用"
            case .layout: "菜单栏布局"
            case .appearance: "外观"
            case .hotkeys: "快捷键"
            case .display: "显示器"
            case .advanced: "高级"
            case .triggers: "触发器"
            case .developer: "开发者"
            }
        }

        var icon: String {
            switch self {
            case .general: "gearshape"
            case .layout: "sidebar.leading"
            case .appearance: "paintpalette"
            case .hotkeys: "keyboard"
            case .display: "display"
            case .advanced: "wrench.and.screwdriver"
            case .triggers: "bolt.badge.automatic"
            case .developer: "hammer"
            }
        }

        var tint: Color {
            switch self {
            case .general: .gray
            case .layout: .mint
            case .appearance: .purple
            case .hotkeys: .blue
            case .display: .cyan
            case .advanced: .orange
            case .triggers: .yellow
            case .developer: .pink
            }
        }

        @ViewBuilder
        func content(appState: AppState) -> some View {
            switch self {
            case .general:
                GeneralSettingsPane(settings: appState.settings.general, advancedSettings: appState.settings.advanced)
            case .layout:
                MenuBarLayoutSettingsPane(itemManager: appState.itemManager, advancedSettings: appState.settings.advanced)
            case .appearance:
                MenuBarAppearanceSettingsPane(appearanceManager: appState.appearanceManager)
            case .hotkeys:
                HotkeysSettingsPane(settings: appState.settings.hotkeys)
            case .display:
                DisplaySettingsPane(displaySettings: appState.settings.displaySettings)
            case .advanced:
                AdvancedSettingsPane(settings: appState.settings.advanced)
            case .triggers:
                TriggersSettingsPane(manager: appState.settings.triggers, itemManager: appState.itemManager)
            case .developer:
                DeveloperSettingsPane(manager: appState.settings.triggers)
            }
        }
    }

    // 首帧空渲染一拍再挂真实内容：IceForm 在 NavigationStack 内首帧
    // 尺寸塌陷导致首开整页空白（切换子页触发重建才恢复）
    @State private var contentReady = false

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(SubPage.allCases.enumerated()), id: \.element) { index, page in
                        subpageRow(page, isSelected: selected == page) {
                            selectedRaw = page.rawValue
                        }
                        // 二级菜单行分隔线（末行不加）
                        if index != SubPage.allCases.count - 1 {
                            Divider()
                                .padding(.leading, 38)
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 6)
            }
            .frame(width: 150)

            // HStack 子级的 Divider 才渲染为竖线；放在 overlay 里会变成
            // 横贯双栏、垂直居中的水平线（即内容中部那条杂线）
            Divider()

            NavigationStack {
                Group {
                    if contentReady {
                        selected.content(appState: appState)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .toolbarBackground(.hidden, for: .automatic)
        }
        .background(Color(NSColor.windowBackgroundColor))
        .formStyle(.grouped)
        .onAppear {
            // 下一拍再挂内容，确保 NavigationStack 首帧布局完成
            DispatchQueue.main.async {
                contentReady = true
            }
        }
    }

    private func subpageRow(_ page: SubPage, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: page.icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 5.5)
                            .fill(
                                LinearGradient(
                                    colors: [page.tint.opacity(0.9), page.tint.opacity(0.65)],
                                    startPoint: .top, endPoint: .bottom
                            )
                        )
                )
                Text(page.title)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}
