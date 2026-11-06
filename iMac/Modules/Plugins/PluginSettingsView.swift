import AppKit
import SwiftUI

/// 插件设置页：已安装管理 + 从文件夹安装 + 开发目录 + 仓库入口。
/// 总开关在设置页头部（ModuleRegistry 模块启停，关闭即零资源——扫描/
/// 命令/WebView 全部释放）
struct PluginSettingsView: View {
    @ObservedObject private var store = PluginStore.shared
    @State private var uninstallTarget: InstalledPlugin?
    @State private var installError: String?

    var body: some View {
        Form {
            Section {
                Text("启动台输入插件关键字（或 keyword + 空格 + 内容直达传参）即可打开插件；关闭总开关后不占用任何系统资源。插件在独立仓库维护：i-mac-plugins")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("说明")
            }

            installedSection
            installSection
            devSection
        }
        .formStyle(.grouped)
        .navigationTitle("插件")
        .confirmationDialog(
            "卸载「\(uninstallTarget?.name ?? "")」？",
            isPresented: Binding(
                get: { uninstallTarget != nil },
                set: { if !$0 { uninstallTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("卸载（移到废纸篓）", role: .destructive) {
                if let target = uninstallTarget {
                    store.uninstall(target)
                }
                uninstallTarget = nil
            }
            Button("取消", role: .cancel) { uninstallTarget = nil }
        } message: {
            Text("安装的插件移到废纸篓可找回；开发目录插件只从列表移除，不动源码。")
        }
        .alert("安装失败", isPresented: Binding(
            get: { installError != nil },
            set: { if !$0 { installError = nil } }
        )) {
            Button("好", role: .cancel) { installError = nil }
        } message: {
            Text(installError ?? "")
        }
    }

    // MARK: - 已安装

    @ViewBuilder
    private var installedSection: some View {
        Section {
            if store.plugins.isEmpty {
                Text("暂无插件。从下面的「插件仓库」克隆后把 plugins/ 加进开发目录即可一键加载全部，或从文件夹安装单个插件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.plugins) { plugin in
                    PluginRow(plugin: plugin) {
                        uninstallTarget = plugin
                    }
                }
            }
        } header: {
            Text("已安装（\(store.plugins.count)）")
        }
    }

    // MARK: - 安装

    private var installSection: some View {
        Section {
            HStack {
                Button("从文件夹安装…") { chooseFolderToInstall() }
                Button("打开安装目录") { revealInstallRoot() }
                Spacer()
                Button("重新扫描") { store.rescan() }
            }
        } header: {
            Text("安装")
        }
    }

    // MARK: - 开发目录（把仓库 plugins/ 加进来 = 全量加载）

    private var devSection: some View {
        Section {
            ForEach(store.devPaths, id: \.self) { path in
                HStack {
                    Image(systemName: "folder.badge.gear")
                        .foregroundStyle(.secondary)
                    Text(path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("移除") {
                        store.removeDevPath(path)
                    }
                }
            }
            HStack {
                Button("添加开发目录…") { chooseDevFolder() }
                Spacer()
                if let url = URL(string: "https://github.com/iTophua/i-mac-plugins") {
                    Link("插件仓库 →", destination: url)
                        .font(.callout)
                }
            }
            Text("开发目录中的插件以「开发」标记运行（改完代码在插件内点「重载」即生效）；把克隆的 i-mac-plugins/plugins 添加进来可同时加载全部插件。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("开发目录（\(store.devPaths.count)）")
        }
    }

    // MARK: - 动作

    private func chooseFolderToInstall() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择包含 plugin.json 的插件文件夹"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.install(from: url)
        } catch {
            installError = error.localizedDescription
        }
    }

    private func chooseDevFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择插件目录（其每个子目录都可以是一个插件，如克隆的 i-mac-plugins/plugins）"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.addDevPath(url.path)
    }

    private func revealInstallRoot() {
        try? FileManager.default.createDirectory(at: PluginStore.installRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.open(PluginStore.installRoot)
    }
}

/// 单个插件行：图标 + 名称/版本/作者 + 关键字 + 启停/查看/卸载
private struct PluginRow: View {
    let plugin: InstalledPlugin
    let onUninstall: () -> Void
    @ObservedObject private var store = PluginStore.shared

    private var isEnabled: Bool { store.isPluginEnabled(plugin) }

    var body: some View {
        HStack(spacing: 10) {
            if let icon = plugin.manifest.iconImage(in: plugin.directory) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
            } else {
                GradientTile(
                    systemImage: plugin.manifest.resolvedSymbol,
                    colors: GradientTile.gradient(.orange, .pink),
                    size: 28
                )
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(plugin.name).font(.callout.weight(.medium))
                    Text("v\(plugin.manifest.version)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if plugin.isDev {
                        Text("开发")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.18)))
                    }
                    if let author = plugin.manifest.author {
                        Text(author).font(.caption2).foregroundStyle(.tertiary)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(plugin.manifest.keywords.prefix(3), id: \.self) { keyword in
                        Text(keyword)
                            .font(.system(size: 10))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    if let description = plugin.manifest.description {
                        Text(description)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { isEnabled },
                set: { store.setPluginEnabled(plugin, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            Menu {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([plugin.directory])
                }
                if !plugin.isDev {
                    Button("卸载…", role: .destructive) { onUninstall() }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}
