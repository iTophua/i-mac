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
        case overview, monitor, clean, uninstall, space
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
            case .clean: cleanSettings
            case .uninstall: SubPageView(title: "应用卸载", icon: "trash.slash", tint: .indigo, back: { subpage = .overview }) {
                Text("勾选一个或多个应用批量卸载：先注销服务与登录项、退出应用及帮手进程，再把应用本体与偏好、缓存、容器等关联文件一并移入废纸篓，可随时找回。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("顽固应用（带常驻进程/开机自启）也能卸干净；系统级守护进程会提示手动处理。按大小/最近使用排序，快速找出吃灰应用。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("打开应用卸载") { CleanModule.shared.openScanWindowPublic(page: .appUninstall) }
            }
            case .space: SubPageView(title: "空间回收", icon: "doc.on.doc.fill", tint: .orange, back: { subpage = .overview }) {
                Text("重复文件：在下载/文稿/桌面/影片目录做逐字节校验查重，每组默认保留最新一份。")
                    .font(.callout).foregroundStyle(.secondary)
                Text("快照空间：查看并清理 Time Machine 本地快照——它们由系统自动创建，常悄悄占走几十 GB。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("打开重复文件查找") { CleanModule.shared.openScanWindowPublic(page: .duplicates) }
                Button("打开快照空间") { CleanModule.shared.openScanWindowPublic(page: .snapshots) }
            }
            }
        }
        .navigationTitle(subpage == .overview ? "系统维护" : "")
    }

    // 启动台热键可改，文案跟着实际按键走
    private var launcherHotkey: String {
        HotkeyCenter.resolveCombo(key: "launcher.toggle", default: KeyCombo(keyCode: VK.space, modifiers: [.option])).displayString
    }

    // 总览：功能卡片（图标磁贴 + 描述 + 进入）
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
                    detail: "系统垃圾 · 沙盒缓存 · 开发垃圾 · 废纸篓 · 大文件 · 应用残留，安全项自动勾选",
                    action: "打开智能扫描", secondary: "了解详情",
                    primaryAction: { CleanModule.shared.openScanWindowPublic(page: .smartScan) },
                    enter: { subpage = .clean }
                )
                card(
                    icon: "arrow.down.app.fill", tint: .indigo,
                    title: "应用卸载",
                    detail: "注销服务与登录项 · 退出帮手进程 · 关联残留一并清理（进废纸篓可找回）",
                    action: "打开应用卸载", secondary: "了解详情",
                    primaryAction: { CleanModule.shared.openScanWindowPublic(page: .appUninstall) },
                    enter: { subpage = .uninstall }
                )
                card(
                    icon: "doc.on.doc.fill", tint: .orange,
                    title: "空间回收",
                    detail: "重复文件逐字节查重 · Time Machine 本地快照清理",
                    action: "打开", secondary: "了解详情",
                    primaryAction: { CleanModule.shared.openScanWindowPublic(page: .duplicates) },
                    enter: { subpage = .space }
                )

                HStack(spacing: 4) {
                    Image(systemName: "lightbulb").foregroundStyle(.secondary)
                    Text("左键点菜单栏 iMac 图标直接打开监控面板；全部功能也可从启动台（\(launcherHotkey)）进入。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
            .padding(16)
        }
    }

    // 智能清理设置：说明 + 每周自动清理开关 + 排除清单 + 累计统计
    private var cleanSettings: some View {
        SubPageView(title: "智能清理", icon: "sparkles", tint: .cyan, back: { subpage = .overview }) {
            Text("扫描系统垃圾、沙盒缓存、开发垃圾、废纸篓、大文件、应用残留与长期未用应用；「安全」级缓存、日志与废纸篓自动勾选，「谨慎」级（归档、残留、大文件）逐项确认。移入废纸篓的可随时找回；废纸篓里的条目是永久删除，清理前会单独提示。")
                .font(.callout).foregroundStyle(.secondary)
            Button("打开智能扫描") { CleanModule.shared.openScanWindowPublic(page: .smartScan) }
            Button("打开垃圾清理") { CleanModule.shared.openScanWindowPublic(page: .junkClean) }

            Divider().padding(.vertical, 6)
            CleanAutomationSettings()
            Divider().padding(.vertical, 6)
            CleanExclusionsEditor()
            Divider().padding(.vertical, 6)
            CleanHistorySummary()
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

/// 每周自动清理开关（仅安全级缓存，全部进废纸篓）
private struct CleanAutomationSettings: View {
    @State private var enabled = UserDefaults.standard.bool(forKey: "clean.autoClean.enabled")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("每周自动清理安全缓存", isOn: $enabled)
                .onChange(of: enabled) { _, newValue in
                    UserDefaults.standard.set(newValue, forKey: "clean.autoClean.enabled")
                    if newValue {
                        // 打开开关立即做一次到期检查（不满 7 天不会执行，只补首跑）
                        CleanModule.shared.checkAutoCleanNow()
                        // 清理完成会发系统通知，需要先拿通知授权
                        CleanModule.shared.requestAutoCleanNotificationAuth()
                    }
                }
            Text("仅清理「安全」级（应用缓存 / 日志 / 开发缓存）且所属应用未运行的项目，运行中应用的缓存一律跳过，全部进废纸篓。不动废纸篓。默认关闭。")
                .font(.caption).foregroundStyle(.secondary)
            if let last = UserDefaults.standard.object(forKey: "clean.autoClean.last") as? Date {
                Text("上次自动清理：\(Self.dateTime(last))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func dateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/M/d HH:mm"
        return formatter.string(from: date)
    }
}

/// 排除清单编辑：扫描时跳过匹配的目录/文件（名称或路径，含子路径）
private struct CleanExclusionsEditor: View {
    @ObservedObject private var store = CleanExclusionsStore.shared
    @State private var newEntry = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("扫描排除清单").font(.body.weight(.semibold))
            Text("匹配名称或路径的条目及其子内容不扫描、不清理（如 Downloads 可排除整个下载目录）。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(store.items, id: \.self) { item in
                HStack {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.red.opacity(0.7))
                    Text(item).font(.callout.monospaced())
                    Spacer()
                    if store.isBuiltIn(item) {
                        Text("内置").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Button("移除") { store.remove(item) }
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
            HStack {
                TextField("添加名称或路径（如 Chrome、Downloads）", text: $newEntry)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("添加", action: add)
                    .disabled(newEntry.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func add() {
        store.add(newEntry)
        newEntry = ""
    }
}

/// 累计清理统计
private struct CleanHistorySummary: View {
    @ObservedObject private var history = CleanHistoryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("清理战绩").font(.body.weight(.semibold))
            if history.totalCount == 0 {
                Text("还没有清理记录——跑一次智能扫描试试。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("累计清理 \(history.totalCount) 次 · 共释放 \(ByteCountFormatter.string(fromByteCount: history.totalFreedBytes, countStyle: .file))")
                    .font(.callout)
                ForEach(history.records.prefix(5)) { record in
                    HStack {
                        Text("\(CleanAutomationSettings.dateTime(record.date))\(record.isAuto ? "（自动）" : "")")
                            .font(.caption.monospacedDigit())
                        Spacer()
                        Text("释放 \(ByteCountFormatter.string(fromByteCount: record.freedBytes, countStyle: .file))")
                            .font(.caption.monospacedDigit())
                        Text(record.breakdown.keys.sorted().joined(separator: "、"))
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 1)
                }
            }
        }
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
