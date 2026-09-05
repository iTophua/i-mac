import AppKit
import SwiftUI

/// 系统维护模块（聚合壳）：系统监控 + 智能清理 + 应用卸载 三合一。
/// 一个总开关控制三个子功能；命令/菜单/面板聚合呈现，子模块代码不动。
@MainActor
final class SystemCareModule: AppModule {
    static let shared = SystemCareModule()

    let id = "systemcare"
    let displayName = "系统维护"
    let symbolName = "sparkles.rectangle.stack"

    private let monitor = MonitorModule.shared
    private let clean = CleanModule.shared
    private let console = ConsoleModule.shared

    private init() {}

    func activate() {
        monitor.activate()
        clean.activate()
        console.activate()
    }

    func deactivate() {
        monitor.deactivate()
        clean.deactivate()
        console.deactivate()
    }

    func menuItems() -> [NSMenuItem] {
        var items = monitor.menuItems()
        items.append(.separator())
        items.append(contentsOf: clean.menuItems())
        items.append(.separator())
        items.append(contentsOf: console.menuItems())
        return items
    }

    var settingsView: AnyView? {
        AnyView(SystemCareSettingsView())
    }
}

// MARK: - 设置页（CleanMyMac 式功能卡片）

private struct SystemCareSettingsView: View {
    private enum SubPage: String, Identifiable {
        case overview, monitor, clean, uninstall
        var id: String { rawValue }
    }

    @State private var subpage: SubPage = .overview

    var body: some View {
        Group {
            switch subpage {
            case .overview: overview
            case .monitor: SubPageView(title: "系统监控", icon: "chart.xyaxis.line", tint: .red, back: { subpage = .overview }) {
                Text("监控面板从屏幕右上角划出：健康度、CPU/内存/存储/电池/网络/蓝牙卡片，点卡片展开详情。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("左键点击菜单栏 iMac 图标即可随时打开；点面板外任意处收起。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("打开监控面板") { CommandRegistry.shared.perform(id: "monitor.panel") }
            }
            case .clean: SubPageView(title: "智能清理", icon: "sparkles", tint: .cyan, back: { subpage = .overview }) {
                Text("扫描系统垃圾、开发垃圾、废纸篓与大文件，执行前逐项预览；「垃圾清理」菜单聚焦系统垃圾、开发垃圾与废纸篓三类。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("扫描结果按大小排序，勾选后一键安全清理。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("打开智能扫描") { CleanModule.shared.openScanWindowPublic(page: .smartScan) }
            }
            case .uninstall: SubPageView(title: "应用卸载", icon: "trash.slash", tint: .indigo, back: { subpage = .overview }) {
                Text("勾选一个或多个应用批量卸载：应用本体与偏好、缓存、容器等关联残留一并移入废纸篓，可随时找回。运行中的应用会先被退出。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("卸载入口在清理中心窗口的「应用卸载」菜单。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("打开应用卸载") { CleanModule.shared.openScanWindowPublic(page: .appUninstall) }
            }
            }
        }
        .navigationTitle(subpage == .overview ? "系统维护" : "")
    }

    // 总览：三张功能卡片（图标磁贴 + 描述 + 进入）
    private var overview: some View {
        ScrollView {
            VStack(spacing: 14) {
                card(
                    icon: "chart.xyaxis.line", tint: .red,
                    title: "系统监控",
                    detail: "CPU · 内存 · 存储 · 电池 · 网络 · 蓝牙外设，实时曲线与告警",
                    action: "打开面板", secondary: "了解详情",
                    primaryAction: { CommandRegistry.shared.perform(id: "monitor.panel") },
                    enter: { subpage = .monitor }
                )
                card(
                    icon: "sparkles", tint: .cyan,
                    title: "智能清理",
                    detail: "系统垃圾 · 开发垃圾 · 废纸篓 · 大文件，清理前预览",
                    action: "打开垃圾清理", secondary: "了解详情",
                    primaryAction: { CleanModule.shared.openScanWindowPublic(page: .junkClean) },
                    enter: { subpage = .clean }
                )
                card(
                    icon: "arrow.down.app.fill", tint: .indigo,
                    title: "应用卸载",
                    detail: "多选批量卸载 · 关联残留一并清理（进废纸篓可找回）",
                    action: "打开应用卸载", secondary: "了解详情",
                    primaryAction: { CleanModule.shared.openScanWindowPublic(page: .appUninstall) },
                    enter: { subpage = .uninstall }
                )

                HStack(spacing: 4) {
                    Image(systemName: "lightbulb").foregroundStyle(.secondary)
                    Text("左键点菜单栏 iMac 图标直接打开监控面板；全部功能也可从启动台（⌥Space）进入。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
            .padding(16)
        }
    }

    private func card(
        icon: String, tint: Color, title: String, detail: String,
        action: String, secondary: String,
        primaryAction: @escaping () -> Void, enter: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.85), tint.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                )
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action, action: primaryAction)
                .controlSize(.regular)
            Button {
                enter()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            .help(secondary)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture(perform: enter)
    }
}

/// 子功能说明页（返回总览）
private struct SubPageView<Content: View>: View {
    let title: String
    let icon: String
    let tint: Color
    var back: () -> Void = {}
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Button(action: back) {
                    Label("返回", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)

                HStack(spacing: 10) {
                    Image(systemName: icon)
                        .font(.system(size: 19))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(tint.opacity(0.8)))
                    Text(title).font(.title3.weight(.semibold))
                }
                content
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

