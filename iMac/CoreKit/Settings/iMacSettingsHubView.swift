import AppKit
import ServiceManagement
import SwiftUI

/// iMac 设置中心：统一设置窗口侧栏「iMac」页的根导航。
/// 结构：
///   根页（品牌卡 + 通用/权限入口 + 模块列表）
///     ├─ 通用（合并共用项：开机自启/托盘显示模式/界面说明）
///     ├─ 权限（授权集中管理：辅助功能/屏幕录制等状态与跳转）
///     └─ 模块详情（总开关置顶 + 快捷键 + 专属设置）
/// 灵动岛细粒度原生设置在左侧栏各原生页（Media & Display 等分组）。
struct iMacSettingsHubView: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @ObservedObject private var router = iMacSettingsRouter.shared

    var body: some View {
        NavigationStack(path: $router.path) {
            rootList
                .navigationTitle("iMac")
                .navigationDestination(for: String.self) { id in
                    destination(for: id)
                }
                .onReceive(NotificationCenter.default.publisher(for: .iMacOpenModuleSettings)) { note in
                    if let id = note.object as? String {
                        router.path = [id]
                    }
                }
        }
    }

    // MARK: - 根页

    private var rootList: some View {
        List {
            Section {
                brandCard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                navRow("通用", icon: "gearshape", tint: .gray, destination: "imac.general")
                navRow("权限与授权", icon: "lock.shield", tint: .blue, destination: "imac.permissions")
                    .badge(permissionIssueCount == 0 ? 0 : permissionIssueCount)
                navRow("关于与更新", icon: "info.circle", tint: .secondary, destination: "imac.about")
            } header: {
                Text("通用设置")
            }

            Section {
                ForEach(registry.modules, id: \.id) { module in
                    moduleRow(module)
                }
            } header: {
                Text("功能模块")
            } footer: {
                Text("每个模块都有总开关与专属设置；关闭模块会注销热键、停止采集并释放资源。")
            }
        }
    }

    private var brandCard: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)

            VStack(alignment: .leading, spacing: 3) {
                Text("iMac")
                    .font(.title2.bold())
                Text("效率工具箱 · \(appVersion) · \(registry.modules.filter { registry.isEnabled($0.id) }.count)/\(registry.modules.count) 模块启用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private func navRow(
        _ title: String,
        icon: String,
        tint: Color,
        destination: String
    ) -> some View {
        NavigationLink(value: destination) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 26)
                Text(title)
                    .font(.body.weight(.medium))
            }
            .padding(.vertical, 3)
        }
    }

    @ViewBuilder
    private func moduleRow(_ module: AppModule) -> some View {
        NavigationLink(value: module.id) {
            HStack(spacing: 12) {
                Image(systemName: module.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Self.tints[module.id] ?? .accentColor)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(module.displayName)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if let summary = Self.summaries[module.id] {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Circle()
                    .fill(registry.isEnabled(module.id) ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 7, height: 7)
            }
            .padding(.vertical, 3)
        }
    }

    // MARK: - 子页路由

    @ViewBuilder
    private func destination(for id: String) -> some View {
        switch id {
        case "imac.general":
            GeneralSettingsPage()
        case "imac.permissions":
            PermissionsSettingsPage()
        case "imac.about":
            AboutPage()
        default:
            ModuleDetailPage(moduleID: id)
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    private var permissionIssueCount: Int {
        let permissions = PermissionManager.shared
        return (permissions.accessibilityGranted ? 0 : 1) + (permissions.screenRecordingGranted ? 0 : 1)
    }

    private static let summaries: [String: String] = [
        "clipboard": "历史剪贴板、搜索回贴、收藏固定",
        "launcher": "全局启动台、拼音搜索、最近使用",
        "terminal": "全局终端、标签分屏、SSH 会话",
        "screenshot": "截图、录屏、滚动截屏、OCR",
        "translate": "划词翻译、多引擎降级",
        "systemcare": "系统监控 + 智能清理 + 应用卸载（三合一）",
        "menubar": "菜单栏三段管理、自动收起（Thaw）",
        "notch": "刘海灵动岛（媒体/日历/计时器/Shelf）",
    ]

    private static let tints: [String: Color] = [
        "clipboard": .blue, "launcher": .orange, "terminal": .gray,
        "screenshot": .purple, "translate": .green, "monitor": .red,
        "systemcare": .red, "menubar": .mint, "notch": .black,
    ]
}

// MARK: - 通用页（合并共用项）

private struct GeneralSettingsPage: View {
    @AppStorage("tray.displayMode") private var trayDisplayMode = "cpu"
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("启动") {
                Toggle("登录时启动 iMac", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        setLaunchAtLogin(newValue)
                    }
                LabeledContent("提示") {
                    Text("开机启动可让菜单栏分隔标记先于其他应用创建，隐藏覆盖率最佳")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Picker("托盘图标显示", selection: $trayDisplayMode) {
                    Text("仅图标").tag("icon")
                    Text("图标 + CPU").tag("cpu")
                    Text("图标 + 网速").tag("net")
                }
                .pickerStyle(.segmented)
            } header: {
                Text("菜单栏")
            } footer: {
                Text("左键点托盘图标打开监控面板，右键打开功能菜单。")
            }

            Section("界面") {
                LabeledContent("窗口外观") {
                    Text("跟随系统（明亮/暗黑自动切换）")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("语言") {
                    Text("跟随系统（中文优先）")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("通用")
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - 权限页（授权集中管理）

private struct PermissionsSettingsPage: View {
    @ObservedObject private var permissions = PermissionManager.shared

    var body: some View {
        Form {
            Section {
                permissionRow(
                    title: "辅助功能",
                    detail: "回贴剪贴板、取词翻译、菜单栏拖拽重排需要",
                    granted: permissions.accessibilityGranted,
                    action: { permissions.requestAccessibility() }
                )
                permissionRow(
                    title: "屏幕录制",
                    detail: "截图、录屏、滚动截屏、菜单栏图标预览需要",
                    granted: permissions.screenRecordingGranted,
                    action: { permissions.requestScreenRecording() }
                )
            } header: {
                Text("核心权限")
            } footer: {
                Text("授权后需要重新打开 iMac 才会完全生效。")
            }

            Section("按需权限（首次使用对应功能时系统会询问）") {
                LabeledContent("摄像头") {
                    Text("灵动岛 Mirror 模式")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("日历") {
                    Text("灵动岛日历标签")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("蓝牙") {
                    Text("监控面板蓝牙设备")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("音频录制") {
                    Text("实时音乐波形")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("打开系统设置 → 隐私与安全性") {
                    NSWorkspace.shared.open(
                        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!
                    )
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("权限与授权")
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label("已授权", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Button("去授权", action: action)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - 模块详情页（总开关置顶 + 专属设置）

private struct ModuleDetailPage: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    let moduleID: String

    var body: some View {
        if let module = registry.module(id: moduleID) {
            ScrollView {
                VStack(spacing: 0) {
                    if let view = module.settingsView {
                        view
                    } else {
                        Text("该模块暂无专属设置。")
                            .foregroundStyle(.secondary)
                            .padding(.top, 60)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: module.symbolName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(module.displayName)
                            .font(.body.weight(.semibold))
                        Text(registry.isEnabled(module.id) ? "已启用" : "已停用")
                            .font(.caption2)
                            .foregroundStyle(registry.isEnabled(module.id) ? .green : .secondary)
                    }
                    Spacer()
                    Toggle(
                        "启用\(module.displayName)",
                        isOn: Binding(
                            get: { registry.isEnabled(module.id) },
                            set: { registry.setEnabled(module.id, $0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
                .overlay(Divider(), alignment: .bottom)
            }
            .navigationTitle(module.displayName)
        } else {
            Text("模块不存在")
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 路由与深链

extension Notification.Name {
    static let iMacOpenModuleSettings = Notification.Name("iMac.openModuleSettings")
}

/// Hub 内部导航路径（深链 imac://settings-open?module=<id> 写入）
@MainActor
final class iMacSettingsRouter: ObservableObject {
    static let shared = iMacSettingsRouter()
    @Published var path: [String] = []
}


// MARK: - 关于与更新页

private struct AboutPage: View {
    var body: some View {
        Form {
            Section("版本") {
                LabeledContent("iMac") {
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button("检查更新") {
                    SettingsWindowController.shared.updater?.updater.checkForUpdates()
                }
            } header: {
                Text("更新")
            } footer: {
                Text("基于 Sparkle。开发期可手动检查；发布渠道配置后自动提醒。")
            }

            Section("开源致谢") {
                LabeledContent("Atoll（DynamicIsland）") {
                    Text("GPL-3.0 · 灵动岛")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Thaw / Ice") {
                    Text("GPL-3.0 · 菜单栏管理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("SwiftTerm / Defaults / Pow / KeyboardShortcuts / Sparkle") {
                    Text("各自许可证")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("关于与更新")
    }
}
