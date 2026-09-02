import AppKit
import ServiceManagement
import SwiftUI

/// iMac 设置 Hub：统一设置窗口侧栏「iMac」页。
/// 结构：品牌卡（版本/开机启动）→ 托盘显示模式 → 模块列表（摘要 + 设置入口 + 总开关）。
/// 灵动岛内部的原生细粒度设置在侧栏其他 Atoll 原生页面，不在此重复。
struct iMacSettingsHubView: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @ObservedObject private var router = iMacSettingsRouter.shared
    @AppStorage("tray.displayMode") private var trayDisplayMode = "cpu"

    var body: some View {
        NavigationStack(path: $router.path) {
            List {
                Section {
                    brandCard
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    Picker("托盘图标显示", selection: $trayDisplayMode) {
                        Text("仅图标").tag("icon")
                        Text("图标 + CPU").tag("cpu")
                        Text("图标 + 网速").tag("net")
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 2)
                } header: {
                    Text("菜单栏")
                } footer: {
                    Text("左键点托盘图标打开监控面板，右键打开功能菜单。")
                }

                Section {
                    ForEach(registry.modules, id: \.id) { module in
                        moduleRow(module)
                    }
                } header: {
                    Text("功能模块")
                } footer: {
                    Text("关闭模块会注销其全局热键、停止后台采集并释放资源；设置保留，随时可重新打开。")
                }
            }
            .navigationTitle("iMac")
            .navigationDestination(for: String.self) { id in
                moduleDetail(id: id)
            }
            .onReceive(NotificationCenter.default.publisher(for: .iMacOpenModuleSettings)) { note in
                if let id = note.object as? String {
                    router.path = [id]
                }
            }
        }
    }

    // MARK: - 品牌卡

    private var brandCard: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)

            VStack(alignment: .leading, spacing: 3) {
                Text("iMac")
                    .font(.title2.bold())
                Text("效率工具箱 · \(appVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(registry.modules.count) 个模块 · \(registry.modules.filter { registry.isEnabled($0.id) }.count) 个启用")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            LaunchAtLoginToggle()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.primary.opacity(0.03))
        )
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    // MARK: - 模块行

    @ViewBuilder
    private func moduleRow(_ module: AppModule) -> some View {
        HStack(spacing: 12) {
            Image(systemName: module.symbolName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Self.tints[module.id] ?? .accentColor)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(module.displayName)
                    .font(.body.weight(.medium))
                if let summary = Self.summaries[module.id] {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if registry.module(id: module.id)?.settingsView != nil {
                NavigationLink(value: module.id) {
                    Image(systemName: "slider.horizontal.2.square")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(
                            Circle().fill(Color.primary.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
                .help("打开\(module.displayName)设置")
            }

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
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func moduleDetail(id: String) -> some View {
        if let module = registry.module(id: id) {
            Group {
                if let view = module.settingsView {
                    view
                } else {
                    Text("该模块暂无专属设置。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(module.displayName)
        }
    }

    private static let summaries: [String: String] = [
        "clipboard": "历史剪贴板面板、搜索回贴、收藏固定",
        "launcher": "全局启动台（⌥空格）、拼音搜索、最近使用",
        "terminal": "全局终端、标签与分屏、SSH 会话",
        "screenshot": "区域截图、录屏、滚动截屏、OCR 取词",
        "translate": "划词翻译、多引擎自动降级",
        "monitor": "卡片式监控面板、传感器、网速测速、告警",
        "clean": "智能清理、垃圾扫描、大文件定位",
        "console": "应用彻底卸载、Space Lens 磁盘透视",
        "menubar": "菜单栏图标三段管理、自动收起（Thaw）",
        "notch": "刘海灵动岛（Atoll 原生：媒体/日历/计时器/Shelf）",
    ]

    private static let tints: [String: Color] = [
        "clipboard": .blue, "launcher": .orange, "terminal": .gray,
        "screenshot": .purple, "translate": .green, "monitor": .red,
        "clean": .cyan, "console": .indigo, "menubar": .mint, "notch": .black,
    ]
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

// MARK: - 子组件

private struct LaunchAtLoginToggle: View {
    @State private var launchAtLogin = false

    var body: some View {
        Toggle("开机启动", isOn: $launchAtLogin)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .onChange(of: launchAtLogin) { _, newValue in
                do {
                    if newValue {
                        try SMAppService.mainApp.register()
                    } else {
                        try SMAppService.mainApp.unregister()
                    }
                } catch {
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            }
            .onAppear {
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
    }
}
