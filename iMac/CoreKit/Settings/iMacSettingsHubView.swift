import AppKit
import SwiftUI

/// iMac 功能设置 Hub：统一设置窗口侧栏的「iMac」页。
/// - 每个模块一行：图标 + 名称 + 摘要 + 总开关（关闭即注销热键/停止采集/释放资源）
/// - 有专属设置的模块可点进详情页
/// 灵动岛内部的原生细粒度设置在侧栏其他 Atoll 原生页面，不在此重复。
struct iMacSettingsHubView: View {
    @ObservedObject private var registry = ModuleRegistry.shared
    @State private var path: [String] = []

    private static let summaries: [String: String] = [
        "clipboard": "历史剪贴板面板、搜索回贴、收藏固定",
        "launcher": "全局启动台（Option+空格）、拼音搜索、快速打开",
        "terminal": "全局终端、标签与分屏、SSH 会话",
        "screenshot": "区域截图、录屏、滚动截屏、OCR 取词",
        "translate": "划词翻译、多引擎自动降级",
        "monitor": "卡片式监控面板、传感器、网速测速、告警",
        "clean": "智能清理、垃圾扫描、大文件定位",
        "console": "应用彻底卸载、Space Lens 磁盘透视",
        "menubar": "菜单栏应用隐藏与管理面板",
        "notch": "刘海灵动岛（Atoll 原生：媒体/日历/计时器/Shelf）",
    ]

    private static let tints: [String: Color] = [
        "clipboard": .blue, "launcher": .orange, "terminal": .gray,
        "screenshot": .purple, "translate": .green, "monitor": .red,
        "clean": .cyan, "console": .indigo, "menubar": .mint, "notch": .black,
    ]

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(registry.modules, id: \.id) { module in
                        moduleRow(module)
                    }
                } header: {
                    Text("功能模块与总开关")
                } footer: {
                    Text("关闭模块会注销其全局热键、停止后台采集并释放资源；设置会保留，随时可重新打开。")
                }
            }
            .navigationDestination(for: String.self) { id in
                moduleDetail(id: id)
            }
        }
    }

    @ViewBuilder
    private func moduleRow(_ module: AppModule) -> some View {
        HStack(spacing: 12) {
            Image(systemName: module.symbolName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Self.tints[module.id] ?? .accentColor)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(module.displayName)
                    .font(.body)
                if let summary = Self.summaries[module.id] {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            if registry.module(id: module.id)?.settingsView != nil {
                NavigationLink(value: module.id) {
                    EmptyView()
                }
                .frame(width: 12)
            }

            Toggle(
                "启用\(module.displayName)",
                isOn: toggleBinding(for: module)
            )
            .labelsHidden()
            .toggleStyle(.switch)
        }
        .padding(.vertical, 2)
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

    private func toggleBinding(for module: AppModule) -> Binding<Bool> {
        Binding(
            get: { registry.isEnabled(module.id) },
            set: { registry.setEnabled(module.id, $0) }
        )
    }
}
