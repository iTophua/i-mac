import AppKit
import ServiceManagement
import SwiftUI

/// iMac 设置中心：设置窗口根视图（系统设置式双栏）。
/// 侧栏 = 品牌头 + 通用设置（通用/权限/关于）+ 功能模块（8 个，状态点）。
/// 详情 = 选中项内容；灵动岛的设置整块嵌在它的模块页里（含自己的左栏和子页导航）。
struct iMacSettingsHubView: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @ObservedObject private var router = iMacSettingsRouter.shared
    /// 动效档位：精简时换页直接切换
    @AppStorage(MotionSettings.storageKey) private var motionLevel = MotionSettings.full
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            sidebar
        } detail: {
            detail
                // 换页：淡入 + 一点侧滑（精简档 / 系统「减弱动态效果」下直接切换）
                .transition(.opacity.combined(with: .offset(x: 10)))
                .animation(
                    reduceMotion || motionLevel == MotionSettings.reduced ? nil : DS.Motion.quick,
                    value: router.selectedID
                )
        }
        // 右上角退出按钮（全局可用，不限模块页）
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .foregroundStyle(.secondary)
                }
                .help("退出 iMac")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .iMacOpenModuleSettings)) { note in
            if let id = note.object as? String {
                router.selectedID = id
            }
        }
        // 自带布局的页（灵动岛）要在设置窗口里占多大：切过去时撑窗口，切走时还回去
        .onChange(of: router.selectedID, initial: true) { _, id in
            SettingsWindowController.shared.moduleSelectionChanged(id)
        }
        // 侧栏收起 / 展开会改模块页分到的宽度：重新量一次
        .onChange(of: router.sidebarCollapsed) { _, _ in
            SettingsWindowController.shared.moduleSelectionChanged(router.selectedID)
        }
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { router.sidebarCollapsed ? .detailOnly : .all },
            set: { router.sidebarCollapsed = ($0 == .detailOnly) }
        )
    }

    // MARK: - 侧栏

    private var sidebar: some View {
        List(selection: Binding(
            get: { router.selectedID },
            set: { router.selectedID = $0 }
        )) {
            Section {
                brandHeader
                    .listRowInsets(EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10))
                    .listRowBackground(Color.clear)
            }

            Section("通用设置") {
                row("imac.general", title: "通用", icon: "gearshape", tile: .neutral)
                row("imac.permissions", title: "权限与授权", icon: "lock.shield", tile: .tinted(.blue)) {
                    if permissionIssueCount > 0 {
                        Circle().fill(Color.red).frame(width: 8, height: 8)
                    }
                }
                row("imac.about", title: "关于与更新", icon: "info.circle", tile: .neutral)
            }

            Section("功能模块") {
                ForEach(registry.modules, id: \.id) { module in
                    // 有身份色的模块走模块色（与面板色晕同源）；灵动岛不参与，保持黑磁贴
                    let tile: TileStyle = ModuleIdentity.forModule(module.id).map { .identity($0) } ?? .tinted(.black)
                    row(module.id, title: module.displayName, icon: module.symbolName, tile: tile) {
                        Circle()
                            .fill(registry.isEnabled(module.id) ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 7, height: 7)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        // 浮起圆角卡片（macOS 27 系统不再为分栏侧栏绘制卡片形态：系统设置
        // 自身的侧栏也是贴边的）。自绘：内容裁进圆角 + 卡片底 + 细描边 +
        // 微投影，四周留边浮在窗口底上
        .scrollContentBackground(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DS.hairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.07), radius: 5, y: 2)
        .padding(EdgeInsets(top: 6, leading: 8, bottom: 8, trailing: 8))
        // 卡片四周的"窗口底"（留边可见的区域）
        .background(Color(nsColor: .windowBackgroundColor))
        // 顺序实验：removing 在前、columnWidth 在后（此前 removing 在后
        // 会吞掉 columnWidth 导致 sidebar 钉死 148pt）
        .toolbar(removing: .sidebarToggle)
        .navigationSplitViewColumnWidth(min: 160, ideal: 175, max: 260)
    }

    private func row(
        _ id: String,
        title: String,
        icon: String,
        tile: TileStyle,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(spacing: 9) {
            // 图标磁贴（模块身份色 / 单色 / 中性灰），与详情页头部同一组件
            DSTile(symbol: icon, style: tile)
            Text(title)
                .lineLimit(1)
                // 防压缩/截断：文字按理想宽度渲染，不随可用宽度缩水
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            trailing()
        }
        .tag(id)
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            Image(nsImage: AppBrandIcon.image)
                .resizable()
                .frame(width: 40, height: 40)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("iMac")
                    .font(.headline)
                Text("\(registry.modules.filter { registry.isEnabled($0.id) }.count)/\(registry.modules.count) 模块")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - 详情

    @ViewBuilder
    private var detail: some View {
        switch router.selectedID {
        case "imac.general":
            GeneralSettingsPage()
        case "imac.permissions":
            PermissionsSettingsPage()
        case "imac.about":
            AboutPage()
        default:
            if let module = registry.module(id: router.selectedID) {
                ModuleDetailPage(moduleID: module.id)
            } else {
                welcomePlaceholder
            }
        }
    }

    private var welcomePlaceholder: some View {
        VStack(spacing: 12) {
            Image(nsImage: AppBrandIcon.image)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.2), radius: 6, y: 3)
            Text("iMac 设置")
                .font(.title2.bold())
            Text("从左侧选择要配置的模块")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var permissionIssueCount: Int {
        let permissions = PermissionManager.shared
        return (permissions.accessibilityGranted ? 0 : 1) + (permissions.screenRecordingGranted ? 0 : 1)
    }
}

// MARK: - 通用页（合并共用项）

/// 设置页品牌图标：不走 NSApp.applicationIconImage——macOS 26 对非新规范图标
/// 会垫黑色底板（设置侧栏里呈方角黑块；Dock 走 NSWorkspace 路径无此问题）。
/// 直接读 bundle 的 AppIcon.icns 拿原始 alpha 分层，兜底退回 applicationIconImage。
@MainActor
enum AppBrandIcon {
    static let image: NSImage = {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }()
}

private struct GeneralSettingsPage: View {
    @AppStorage("tray.displayMode") private var trayDisplayMode = "cpu"
    @State private var launchAtLogin = false
    /// 动效档位的选中镜像：macOS 26 下在 Form 里写 @AppStorage 不重渲染，
    /// 选中视觉由 @State 驱动，落盘另写 UserDefaults（同主题选择页的教训）
    @State private var lively = true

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
                    Text("CPU").tag("cpu")
                    Text("内存").tag("mem")
                    Text("网速").tag("net")
                    Text("温度").tag("temp")
                    Text("电池").tag("battery")
                }
                .pickerStyle(.segmented)
            } header: {
                Text("菜单栏")
            } footer: {
                Text("左键点托盘图标打开监控面板，右键打开功能菜单。温度取自 SMC 传感器、电池仅笔记本有，读不到时这两项都会自动回退为 CPU 占用。")
            }

            Section {
                LabeledContent("外观") {
                    Text("墨纸底 + 模块色晕，跟随系统浅色 / 深色")
                        .foregroundStyle(.secondary)
                }
                Picker("动态效果", selection: $lively) {
                    Text("精简").tag(false)
                    Text("生动").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                .onChange(of: lively) { _, isLively in
                    UserDefaults.standard.set(
                        isLively ? MotionSettings.full : MotionSettings.reduced,
                        forKey: MotionSettings.storageKey
                    )
                }
            } header: {
                Text("界面")
            } footer: {
                Text("「生动」带出场回弹、按压缩放和面板色晕呼吸；系统开启「减弱动态效果」时自动按精简处理。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("通用")
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            lively = UserDefaults.standard.string(forKey: MotionSettings.storageKey) != MotionSettings.reduced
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
            if permissions.needsRelaunchForScreenRecording {
                Section {
                    HStack {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("屏幕录制授权已检测到")
                                .font(.body.weight(.medium))
                            Text("macOS 限制：需要重启 iMac 后截图/录屏才会生效")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("立即重启") {
                            permissions.relaunchToApplyPermissions()
                        }
                        .controlSize(.small)
                    }
                }
            }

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

// MARK: - 模块详情页（总开关吸顶 + 专属设置 + 摘要头）

private struct ModuleDetailPage: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @Environment(\.colorScheme) private var colorScheme
    let moduleID: String

    private var module: AppModule? {
        registry.module(id: moduleID)
    }

    /// 这个模块的身份色（灵动岛等没有身份色的模块为 nil）
    private var identity: ModuleIdentity? {
        ModuleIdentity.forModule(moduleID)
    }

    var body: some View {
        if let module {
            VStack(spacing: 0) {
                // 模块头（大磁贴 + 名称 + 摘要 + 总开关，吸顶）。
                // 有身份色的模块：头部吃一层模块色晕，底部一条模块色渐变线——
                // 切到哪个模块，页面换一种温度；表单本体保持中性
                moduleHeader(module)
                // 专属设置（灵动岛 = 它那套设置整体嵌入）。
                // 不包 ScrollView：内嵌页自带滚动/表格布局，外包会塌陷高度并被吸顶条遮挡。
                // 有身份色的模块：页内开关 / 滑杆 / 选择器的着色点都走模块色，
                // 与头部磁贴、总开关一致
                if let view = module.settingsView {
                    if module.settingsDetailSize != nil {
                        // 自带一整套布局的页：量它分到多大的地方，不够就把设置窗口撑到放得下
                        view.background {
                            GeometryReader { proxy in
                                Color.clear
                                    .onChange(of: proxy.size, initial: true) { _, size in
                                        SettingsWindowController.shared.fitDetail(moduleID: module.id, available: size)
                                    }
                            }
                        }
                    } else if let identity {
                        view.moduleTint(identity)
                    } else {
                        view
                    }
                } else {
                    Text("该模块暂无专属设置。")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(module.displayName)
        } else {
            Text("模块不存在")
                .foregroundStyle(.secondary)
        }
    }

    private func moduleHeader(_ module: AppModule) -> some View {
        let isDark = colorScheme == .dark
        let face = identity?.face(isDark: isDark)
        return HStack(spacing: 12) {
            if let identity {
                DSTile(symbol: module.symbolName, style: .identity(identity), size: 40)
            } else {
                Image(systemName: module.symbolName)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(module.displayName)
                    .font(.title3.weight(.semibold))
                Text(iMacSettingsRouter.summary(for: module.id) ?? module.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
            .tint(face?.accent ?? .accentColor)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background {
            if let face {
                // 模块色晕：从左上的磁贴处散开
                RadialGradient(
                    colors: [face.halo.opacity(isDark ? 0.26 : 0.2), .clear],
                    center: UnitPoint(x: 0.08, y: 0.0),
                    startRadius: 0,
                    endRadius: 330
                )
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            if let face {
                LinearGradient(
                    colors: [face.halo.opacity(0.75), .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(height: 1.5)
            } else {
                Divider()
            }
        }
    }
}

// MARK: - 关于与更新页

private struct AboutPage: View {
    @ObservedObject private var update = UpdateCoordinator.shared

    private var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short)（构建 \(build)）"
    }

    var body: some View {
        VStack(spacing: 0) {
            // 品牌头：深空底 + 青、粉两颗品牌光（图标伞点同源）。
            // 全 app 只有这里让两个品牌色同框
            VStack(spacing: 8) {
                Image(nsImage: AppBrandIcon.image)
                    .resizable()
                    .frame(width: 88, height: 88)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                Text("iMac")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                Text("版本 \(version)")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
                if let status = update.statusText {
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(update.available == nil ? Color.white.opacity(0.55) : dsHex(0x22D3EE))
                }
                Button(update.buttonTitle) {
                    if update.available != nil {
                        update.showUpdate()
                    } else {
                        update.checkNow()
                    }
                }
                .buttonStyle(BrandGlassButtonStyle())
                .disabled(!update.isActive || update.probe == .checking)
                .padding(.top, 4)
                .help(update.isActive
                    ? "静默检查 GitHub Release 有没有新版本；有就交给 Sparkle 下载安装。"
                    : "开发构建不参与在线更新：装进 /Applications 的副本才会检查。")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 22)
            .background {
                ZStack {
                    LinearGradient(
                        colors: [dsHex(0x0E1424), dsHex(0x1B2A4A)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    RadialGradient(
                        colors: [dsHex(0x22D3EE).opacity(0.5), .clear],
                        center: UnitPoint(x: 0.1, y: 0.0), startRadius: 0, endRadius: 420
                    )
                    RadialGradient(
                        colors: [dsHex(0xEC4899).opacity(0.45), .clear],
                        center: UnitPoint(x: 0.95, y: 1.05), startRadius: 0, endRadius: 420
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [dsHex(0x22D3EE).opacity(0.6), .white.opacity(0.1), dsHex(0xEC4899).opacity(0.6)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            }
            .padding(20)

            Form {
                Section {
                    Toggle("自动检查更新", isOn: $update.automaticallyChecks)
                        .disabled(!update.isActive)
                    LabeledContent("上次检查") {
                        Text(update.lastCheckText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("更新")
                } footer: {
                    Text(update.isActive
                        ? "后台每天静默检查一次，有新版本只在这里和托盘菜单标记，不弹窗；下载和安装都由你点了才开始。基于 Sparkle。"
                        : "开发构建不参与在线更新。")
                }
                Section("开源致谢") {
                    LabeledContent("Atoll（DynamicIsland）") {
                        Text("GPL-3.0 · 灵动岛")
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
        }
        .navigationTitle("关于与更新")
    }
}

/// 品牌头上的按钮：白字 + 半透明白胶囊 + 白色发丝描边（品牌底上的玻璃感）
private struct BrandGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.28 : 0.16)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .contentShape(Capsule())
    }
}

/// 标题栏附件按钮：侧栏显示/隐藏（无底色，位置恒定在红绿灯后、标题前）
struct SettingsSidebarToggleButton: View {
    @ObservedObject private var router = iMacSettingsRouter.shared

    var body: some View {
        Button {
            // 收起/展开带过渡动画（列宽插值）
            withAnimation(.easeInOut(duration: 0.25)) {
                router.sidebarCollapsed.toggle()
            }
        } label: {
            Image(systemName: "sidebar.leading")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(router.sidebarCollapsed ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .frame(width: 30, height: 22)
        .contentShape(Rectangle())
        .help("显示或隐藏边栏")
    }
}

// MARK: - 路由与深链

extension Notification.Name {
    static let iMacOpenModuleSettings = Notification.Name("iMac.openModuleSettings")
}

/// 设置中心选中项（深链 imac://settings-open?module=<id> 写入）
@MainActor
final class iMacSettingsRouter: ObservableObject {
    static let shared = iMacSettingsRouter()
    @Published var selectedID: String = "imac.general"
    /// 侧栏收起状态（标题栏附件按钮 ↔ NavigationSplitView 双向）
    @Published var sidebarCollapsed = false

    /// 窗口标题（原生标题栏纯文本渲染）
    static func title(for id: String) -> String {
        switch id {
        case "imac.general": "通用"
        case "imac.permissions": "权限与授权"
        case "imac.about": "关于与更新"
        default:
            ModuleRegistry.shared.module(id: id)?.displayName ?? "iMac"
        }
    }

    static func summary(for moduleID: String) -> String? {
        summaries[moduleID]
    }

    private static let summaries: [String: String] = [
        "clipboard": "历史剪贴板、搜索回贴、收藏固定",
        "launcher": "全局启动台、拼音搜索、最近使用",
        "terminal": "全局终端、标签分屏、SSH 会话",
        "screenshot": "截图、录屏、滚动截屏、OCR",
        "translate": "划词翻译、多引擎降级",
        "systemcare": "系统监控 + 智能清理 + 应用卸载",
        "notch": "刘海灵动岛（媒体/日历/计时器/Shelf）",
    ]
}

// MARK: - 模块面板 ⌘, 直达设置

/// 模块面板内按 ⌘,（macOS 偏好设置惯例）打开设置并直达该模块页。
/// local monitor + 窗口判定（无焦点依赖，面板内任意状态可靠生效）；
/// 常驻面板 install 一次即可，短命窗口重复 install 也安全（weak 窗口）
@MainActor
enum ModuleSettingsShortcut {
    private static var monitors: [ObjectIdentifier: Any] = [:]

    /// 为指定窗口安装 ⌘, 监听（同窗口幂等）
    static func install(for window: NSWindow, moduleID: String) {
        let key = ObjectIdentifier(window)
        guard monitors[key] == nil else { return }
        monitors[key] = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            guard let window,
                  event.keyCode == 43, // kVK_ANSI_Comma
                  event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
                  event.window === window
            else { return event }
            open(moduleID: moduleID)
            return nil
        }
    }

    /// 路由到模块设置页并前置设置窗口
    static func open(moduleID: String) {
        iMacSettingsRouter.shared.selectedID = moduleID
        SettingsWindowController.shared.showWindow()
    }
}
