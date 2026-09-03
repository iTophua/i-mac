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

// MARK: - 设置页（三子功能分区 + 直达入口）

private struct SystemCareSettingsView: View {
    var body: some View {
        Form {
            Section {
                featureRow(
                    icon: "chart.xyaxis.line",
                    tint: .red,
                    title: "系统监控",
                    detail: "卡片式面板：CPU/内存/网络/电池/传感器/蓝牙外设，网速测速与告警",
                    button: "打开监控面板",
                    action: { CommandRegistry.shared.perform(id: "monitor.panel") }
                )
                featureRow(
                    icon: "sparkles",
                    tint: .cyan,
                    title: "智能清理",
                    detail: "垃圾扫描、大文件定位、安全清理",
                    button: "立即扫描",
                    action: { CommandRegistry.shared.perform(id: "clean.smartScan") }
                )
                featureRow(
                    icon: "trash.slash",
                    tint: .indigo,
                    title: "应用卸载",
                    detail: "彻底卸载（含残留文件）、Space Lens 磁盘透视",
                    button: "打开卸载器",
                    action: { CommandRegistry.shared.perform(id: "console.open") }
                )
            } header: {
                Text("子功能")
            } footer: {
                Text("左键点击托盘图标可直接打开监控面板；清理与卸载器也可从启动台命令进入。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("系统维护")
    }

    private func featureRow(
        icon: String,
        tint: Color,
        title: String,
        detail: String,
        button: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(button, action: action)
                .controlSize(.small)
        }
    }
}
