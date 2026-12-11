import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 插件设置页：已安装（卡片网格 → 详情）· 安装（文件夹/.imacpkg，带权限
/// 确认）· 浏览（索引市场，安装/更新）· 开发者（脚手架/开发目录/控制台/
/// Safari 调试）。总开关在设置页头部（ModuleRegistry 模块启停）
struct PluginSettingsView: View {
    @ObservedObject private var store = PluginStore.shared
    @ObservedObject private var runtime = PluginRuntime.shared

    // 安装确认流：选目录/解包成功后挂起，确认才落盘
    @State private var pendingInstall: PendingInstall?
    @State private var installError: String?
    @State private var detailPlugin: InstalledPlugin?

    // 卡片右键「卸载…」的确认流（与详情页同一套确认）
    @State private var uninstallTarget: InstalledPlugin?
    @State private var uninstallError: String?

    // 浏览（索引市场）
    @AppStorage("plugin.indexURL") private var indexURL = PluginSettingsView.defaultIndexURL
    @State private var indexEntries: [IndexEntry]?
    @State private var indexLoading = false
    @State private var indexError: String?

    // 脚手架
    @State private var showScaffold = false

    struct PendingInstall: Identifiable {
        let id = UUID()
        let manifest: PluginManifest
        let directory: URL
        let isPackage: Bool
        var upgrading: Bool
        /// 解包出来的暂存目录（文件夹安装没有）：确认 / 取消后都要清掉
        var staging: URL?
    }

    static let defaultIndexURL = "https://raw.githubusercontent.com/iTophua/i-mac-plugins/main/index.json"

    var body: some View {
        Form {
            installedSection
            installSection
            browseSection
            devSection
        }
        .formStyle(.grouped)
        .navigationTitle("插件")
        .sheet(item: $detailPlugin) { plugin in
            PluginDetailSheet(plugin: plugin)
                .frame(width: 480, height: 460)
        }
        .sheet(isPresented: $showScaffold) {
            ScaffoldSheet()
                .frame(width: 460, height: 380)
        }
        .confirmationDialog(
            "安装「\(pendingInstall?.manifest.name ?? "")」v\(pendingInstall?.manifest.version ?? "")？",
            isPresented: Binding(
                get: { pendingInstall != nil },
                set: { if !$0 { clearPendingInstall() } }
            ),
            titleVisibility: .visible
        ) {
            Button(pendingInstall?.upgrading == true ? "覆盖安装（升级）" : "安装") {
                if let pending = pendingInstall {
                    do {
                        try PluginStore.shared.installStaged(from: pending.directory)
                    } catch {
                        installError = error.localizedDescription
                    }
                }
                clearPendingInstall()
            }
            Button("取消", role: .cancel) { clearPendingInstall() }
        } message: {
            if let pending = pendingInstall {
                Text(Self.installSummary(pending.manifest))
            }
        }
        .alert("安装失败", isPresented: Binding(
            get: { installError != nil },
            set: { if !$0 { installError = nil } }
        )) {
            Button("好", role: .cancel) { installError = nil }
        } message: {
            Text(installError ?? "")
        }
        .confirmationDialog(
            "卸载「\(uninstallTarget?.name ?? "")」？",
            isPresented: Binding(
                get: { uninstallTarget != nil },
                set: { if !$0 { uninstallTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("卸载（移到废纸篓）", role: .destructive) {
                if let plugin = uninstallTarget {
                    runUninstall(plugin)
                }
                uninstallTarget = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(Self.uninstallMessage)
        }
        .alert("卸载失败", isPresented: Binding(
            get: { uninstallError != nil },
            set: { if !$0 { uninstallError = nil } }
        )) {
            Button("好", role: .cancel) { uninstallError = nil }
        } message: {
            Text(uninstallError ?? "")
        }
    }

    /// 结束挂起的安装：暂存目录无论装没装成都清掉
    private func clearPendingInstall() {
        PluginStore.discardStaging(pendingInstall?.staging)
        pendingInstall = nil
    }

    /// 卸载确认弹窗的说明（卡片右键菜单与详情页共用一份文案）
    static let uninstallMessage = "安装的插件移到废纸篓可找回；插件数据保留在 PluginDB，可在「数据」区清空。"

    /// 卸载：移进废纸篓失败时报错，不悄悄当成成功
    private func runUninstall(_ plugin: InstalledPlugin) {
        Task { @MainActor in
            do {
                try await store.uninstall(plugin)
            } catch {
                uninstallError = error.localizedDescription
            }
        }
    }

    /// 权限确认文案：作者 / 权限清单 / 网络白名单 / API 版本
    static func installSummary(_ manifest: PluginManifest) -> String {
        var lines: [String] = []
        if let author = manifest.author, !author.isEmpty {
            lines.append("作者：\(author)")
        }
        let permissionLabels: [String: String] = [
            "clipboard": "读写剪贴板",
            "storage": "本地数据存储",
            "notify": "系统通知",
            "network": "网络请求",
            "ocr": "文字识别 (OCR)",
            "llm": "AI 对话 (LLM)",
            "screen": "屏幕选区截图",
            "hosts": "读写系统 hosts 文件与写入备份（写入需系统授权）",
        ]
        let perms = manifest.permissions.compactMap { permissionLabels[$0] ?? $0 }
        lines.append(perms.isEmpty ? "无需特殊权限" : "权限：\(perms.joined(separator: "、"))")
        if manifest.permissions.contains("network") {
            let hosts = manifest.allowNetwork.isEmpty ? "（未声明任何域名）" : manifest.allowNetwork.joined(separator: "、")
            lines.append("可访问域名：\(hosts)")
        }
        lines.append("插件 API v\(manifest.apiVersion)（宿主 v\(PluginAPI.current)）")
        return lines.joined(separator: "\n")
    }

    // MARK: - 已安装（卡片网格）

    @ViewBuilder
    private var installedSection: some View {
        Section {
            if !store.moduleEnabled {
                Text("插件模块已关闭：打开本页顶部的总开关后，已安装的插件才会出现在这里。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if store.plugins.isEmpty {
                Text("暂无插件。从插件仓库克隆后把 plugins/ 加进开发目录即可一键加载全部；或从文件夹 / .imacpkg 安装单个插件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 10)], spacing: 10) {
                    ForEach(store.plugins) { plugin in
                        PluginCard(plugin: plugin)
                            .contentShape(Rectangle())
                            .onTapGesture { detailPlugin = plugin }
                            .contextMenu {
                                Button("打开详情") { detailPlugin = plugin }
                                Button("在 Finder 中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([plugin.directory])
                                }
                                if !plugin.isDev {
                                    // 与详情页同一套确认：卸载不该点一下就执行
                                    Button("卸载…", role: .destructive) {
                                        uninstallTarget = plugin
                                    }
                                }
                            }
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("已安装（\(store.plugins.count)）· 点击卡片查看详情")
        }
    }

    // MARK: - 安装

    private var installSection: some View {
        Section {
            HStack {
                Button("从文件夹安装…") { chooseFolderToInstall() }
                Button("从 .imacpkg 安装…") { choosePackageToInstall() }
                Spacer()
                Button("重新扫描") { store.rescan() }
            }
        } header: {
            Text("安装")
        }
    }

    // MARK: - 浏览（索引市场）

    private var browseSection: some View {
        Section {
            HStack {
                TextField("索引地址", text: $indexURL)
                    .font(.caption.monospaced())
                    .textFieldStyle(.roundedBorder)
                Button(indexLoading ? "加载中…" : "加载") { loadIndex() }
                    .disabled(indexLoading)
            }
            if let indexError {
                Text(indexError).font(.caption).foregroundStyle(.red)
            } else if let entries = indexEntries {
                if entries.isEmpty {
                    Text("索引为空").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(entries, id: \.id) { entry in
                        indexRow(entry)
                    }
                }
            } else {
                Text("从索引仓库浏览可用插件（默认指向 i-mac-plugins 的 index.json；私有仓库需改为可访问的地址）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("浏览")
        }
    }

    private func indexRow(_ entry: IndexEntry) -> some View {
        let installed = store.plugins.first { $0.id == entry.id }
        let upgradable = installed.map {
            Self.isVersion($0.manifest.version, olderThan: entry.version)
        } ?? false
        return HStack {
            GradientTile(
                systemImage: "puzzlepiece.extension",
                colors: GradientTile.gradient(.indigo, .purple),
                size: 26
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.callout.weight(.medium))
                Text("v\(entry.version) · API v\(entry.apiVersion)\(entry.description.isEmpty ? "" : " · \(entry.description)")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if installed == nil {
                Button("安装") { installFromIndex(entry) }
            } else if upgradable {
                Button("更新") { installFromIndex(entry) }
            } else {
                Text("已装 v\(installed!.manifest.version)")
                    .font(.caption2)
                    .foregroundStyle(Ink.textDim.color)
            }
        }
    }

    /// 语义化版本比较辅助（"2.10.0" > "2.9.1"）
    static func version(_ v: String) -> [Int] {
        v.split(separator: ".").map { Int($0) ?? 0 }
    }

    static func isVersion(_ lhs: String, olderThan rhs: String) -> Bool {
        let a = version(lhs)
        let b = version(rhs)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    // MARK: - 开发者

    private var devSection: some View {
        Section {
            HStack {
                Button("新建插件…") { showScaffold = true }
                Button("打开插件数据目录") {
                    NSWorkspace.shared.open(PluginDB.directory)
                }
                Spacer()
                Toggle("Safari 调试", isOn: $devToolsEnabled)
                    .help("开启后可在 Safari「开发」菜单检查插件 WebView（对已打开的插件即时生效）")
                    .onChange(of: devToolsEnabled) { _, on in
                        // 对存活的会话即时生效（新会话在 attach 时读取）
                        PluginRuntime.shared.session?.setInspectable(on)
                        PluginPopoutController.shared.setAllInspectable(on)
                    }
            }
            ForEach(store.devPaths, id: \.self) { path in
                HStack {
                    Image(systemName: "folder.badge.gear")
                        .foregroundStyle(.secondary)
                    Text(path)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("移除") { store.removeDevPath(path) }
                }
            }
            HStack {
                Button("添加开发目录…") { chooseDevFolder() }
                Spacer()
                if let url = URL(string: "https://github.com/iTophua/i-mac-plugins") {
                    Link("插件仓库 →", destination: url).font(.callout)
                }
            }
            Text("开发目录中的插件以「开发」标记运行，改动保存后插件头部出现「检测到改动 · 点击重载」；把克隆的 i-mac-plugins/plugins 添加进来可同时加载全部插件。")
                .font(.caption)
                .foregroundStyle(.secondary)
            consoleSection
        } header: {
            Text("开发者（\(store.devPaths.count) 个目录）")
        }
    }

    @AppStorage("plugin.devTools") private var devToolsEnabled = false

    /// 插件页 console / 未捕获异常 / 宿主事件（排错不再靠猜）
    @ViewBuilder
    private var consoleSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("控制台", systemImage: "terminal")
                    .font(.caption.bold())
                Spacer()
                Button("清空") { runtime.clearLogs() }
                    .font(.caption)
            }
            if runtime.logs.isEmpty {
                Text("暂无日志。插件页的 console 输出与错误会实时出现在这里。")
                    .font(.caption2)
                    .foregroundStyle(Ink.textDim.color)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .center)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(runtime.logs.suffix(200)) { entry in
                            HStack(alignment: .top, spacing: 6) {
                                Text(entry.time, style: .time)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(Ink.textDim.color)
                                    .frame(width: 44, alignment: .leading)
                                Text(entry.level)
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(color(for: entry.level))
                                    .frame(width: 34, alignment: .leading)
                                Text(entry.message)
                                    .font(.system(size: 10, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .frame(height: 150)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            }
        }
        .padding(.vertical, 4)
    }

    private func color(for level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .orange
        case "host": return .blue
        default: return .secondary
        }
    }

    // MARK: - 安装动作（选文件 → 预览 → 确认）

    private func chooseFolderToInstall() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "选择包含 plugin.json 的插件文件夹"
        guard panel.runModal() == .OK, let url = panel.url,
              let manifest = PluginStore.loadManifest(at: url) else {
            if panel.url != nil { installError = "所选文件夹缺少有效的 plugin.json" }
            return
        }
        // 确认弹窗之前验完：不合法的包不问「安装？」
        do {
            try PluginStore.checkInstallable(manifest, in: url)
        } catch {
            installError = error.localizedDescription
            return
        }
        pendingInstall = PendingInstall(
            manifest: manifest,
            directory: url,
            isPackage: false,
            upgrading: store.plugins.contains { $0.id == manifest.id },
            staging: nil
        )
    }

    private func choosePackageToInstall() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 .imacpkg 或 .zip 插件包"
        panel.allowedContentTypes = [
            .zip,
            UTType(filenameExtension: "imacpkg") ?? .data,
            .data,
        ]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 暂存目录交给挂起的安装保管；没走到那一步（出错 / 清单不合法）就当场清掉
        var staging: URL?
        defer {
            PluginStore.discardStaging(staging)
        }
        do {
            let unpacked = try PluginStore.unpackPackage(url)
            staging = unpacked
            guard let dir = PluginStore.locatePluginDir(in: unpacked),
                  let manifest = PluginStore.loadManifest(at: dir) else {
                throw PluginStore.PluginError.invalidManifest
            }
            try PluginStore.checkInstallable(manifest, in: dir)
            pendingInstall = PendingInstall(
                manifest: manifest,
                directory: dir,
                isPackage: true,
                upgrading: store.plugins.contains { $0.id == manifest.id },
                staging: unpacked
            )
            staging = nil
        } catch {
            installError = error.localizedDescription
        }
    }

    // MARK: - 索引加载与安装

    struct IndexEntry: Codable, Identifiable {
        let id: String
        let name: String
        let version: String
        let description: String
        let download: String
        let apiVersion: Int
    }

    struct IndexFile: Codable {
        let plugins: [IndexEntry]
    }

    private func loadIndex() {
        guard let url = URL(string: indexURL.trimmingCharacters(in: .whitespaces)) else {
            indexError = "索引地址无效"
            return
        }
        indexLoading = true
        indexError = nil
        indexEntries = nil
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let index = try JSONDecoder().decode(IndexFile.self, from: data)
                indexEntries = index.plugins.sorted { $0.name < $1.name }
            } catch {
                indexError = "加载失败：\(error.localizedDescription)"
            }
            indexLoading = false
        }
    }

    private func installFromIndex(_ entry: IndexEntry) {
        guard let url = URL(string: entry.download) else {
            installError = "下载地址无效"
            return
        }
        indexLoading = true
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("imac-dl-\(UUID().uuidString).zip")
                defer { try? FileManager.default.removeItem(at: tmp) }
                try data.write(to: tmp, options: .atomic)
                let unpacked = try PluginStore.unpackPackage(tmp)
                // 暂存目录交给挂起的安装保管；没走到那一步就当场清掉
                var handedOver = false
                defer {
                    if !handedOver { PluginStore.discardStaging(unpacked) }
                }
                guard let dir = PluginStore.locatePluginDir(in: unpacked),
                      let manifest = PluginStore.loadManifest(at: dir) else {
                    throw PluginStore.PluginError.invalidManifest
                }
                try PluginStore.checkInstallable(manifest, in: dir)
                pendingInstall = PendingInstall(
                    manifest: manifest,
                    directory: dir,
                    isPackage: true,
                    upgrading: store.plugins.contains { $0.id == manifest.id },
                    staging: unpacked
                )
                handedOver = true
            } catch {
                installError = error.localizedDescription
            }
            indexLoading = false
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
}

// MARK: - 已安装卡片

private struct PluginCard: View {
    let plugin: InstalledPlugin
    @ObservedObject private var store = PluginStore.shared

    private var isEnabled: Bool { store.isPluginEnabled(plugin) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let icon = plugin.manifest.iconImage(in: plugin.directory) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(width: 28, height: 28)
                } else {
                    GradientTile(
                        systemImage: plugin.manifest.resolvedSymbol,
                        colors: GradientTile.gradient(.orange, .pink),
                        size: 26
                    )
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(plugin.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text("v\(plugin.manifest.version)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Ink.textDim.color)
                }
                Spacer(minLength: 0)
                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { store.setPluginEnabled(plugin, $0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            HStack(spacing: 4) {
                ForEach(plugin.manifest.keywords.prefix(3), id: \.self) { keyword in
                    Text(keyword)
                        .font(.system(size: 9))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                if plugin.isDev {
                    Text("开发")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.orange.opacity(0.18)))
                }
                Spacer(minLength: 0)
                Text("\(plugin.manifest.commands.count) 命令")
                    .font(.system(size: 9))
                    .foregroundStyle(Ink.textDim.color)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isEnabled ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
        }
    }
}

// MARK: - 插件详情

private struct PluginDetailSheet: View {
    let plugin: InstalledPlugin
    @ObservedObject private var store = PluginStore.shared
    @State private var dataBytes: Int64 = 0
    @State private var confirmUninstall = false
    @State private var confirmClear = false
    @State private var uninstallError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Form {
                Section("信息") {
                    infoRow("标识", plugin.manifest.id)
                    if let author = plugin.manifest.author, !author.isEmpty {
                        infoRow("作者", author)
                    }
                    infoRow("版本", "v\(plugin.manifest.version) · 插件 API v\(plugin.manifest.apiVersion)")
                    infoRow("来源", plugin.isDev ? "开发目录（不随卸载删除源码）" : "已安装目录")
                    if let description = plugin.manifest.description, !description.isEmpty {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("触发") {
                    let keywords = plugin.manifest.keywords
                    if keywords.isEmpty {
                        Text("无关键字（仅命令面板/插件列表进入）")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(keywords.prefix(8), id: \.self) { keyword in
                                Text(keyword)
                                    .font(.system(size: 10))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                            }
                        }
                        Text("启动台输入「关键字 空格 内容」可带参直达。")
                            .font(.caption2).foregroundStyle(Ink.textDim.color)
                    }
                    if !plugin.manifest.commands.isEmpty {
                        infoRow("命令入口", plugin.manifest.commands.map(\.title).joined(separator: "、"))
                    }
                }
                Section("权限") {
                    ForEach(permissionRows, id: \.0) { label, granted in
                        HStack {
                            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dotted")
                                .foregroundStyle(granted ? Color.green : Color.secondary)
                            Text(label)
                            Spacer()
                            if !granted {
                                Text("未声明").font(.caption2).foregroundStyle(Ink.textDim.color)
                            }
                        }
                    }
                    if plugin.manifest.permissions.contains("network") {
                        infoRow(
                            "网络白名单",
                            plugin.manifest.allowNetwork.isEmpty ? "（空——fetch 会被拒绝）" : plugin.manifest.allowNetwork.joined(separator: "、")
                        )
                    }
                }
                Section("数据") {
                    HStack {
                        infoRow("存储占用", ByteCountFormatter.string(fromByteCount: dataBytes, countStyle: .file))
                        Spacer()
                        Button("清空…") { confirmClear = true }
                            .disabled(dataBytes == 0)
                        Button("打开目录") { openDataDir() }
                    }
                }
                Section {
                    HStack {
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([plugin.directory])
                        }
                        Spacer()
                        Button(plugin.isDev ? "从列表移除" : "卸载…", role: .destructive) {
                            if plugin.isDev {
                                // 只隐藏这一个插件：不动源码，也不影响同一开发目录里的其它插件
                                store.removeDevPlugin(plugin)
                                dismiss()
                            } else {
                                confirmUninstall = true
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .confirmationDialog(
            "卸载「\(plugin.name)」？",
            isPresented: $confirmUninstall,
            titleVisibility: .visible
        ) {
            Button("卸载（移到废纸篓）", role: .destructive) {
                Task { @MainActor in
                    do {
                        try await store.uninstall(plugin)
                        dismiss()
                    } catch {
                        uninstallError = error.localizedDescription
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(PluginSettingsView.uninstallMessage)
        }
        .confirmationDialog(
            "清空「\(plugin.name)」的数据？",
            isPresented: $confirmClear,
            titleVisibility: .visible
        ) {
            Button("清空", role: .destructive) { clearData() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除这个插件存在本机的数据（\(ByteCountFormatter.string(fromByteCount: dataBytes, countStyle: .file))），无法恢复；插件本身不受影响。")
        }
        .alert("卸载失败", isPresented: Binding(
            get: { uninstallError != nil },
            set: { if !$0 { uninstallError = nil } }
        )) {
            Button("好", role: .cancel) { uninstallError = nil }
        } message: {
            Text(uninstallError ?? "")
        }
        .onAppear {
            dataBytes = PluginDB(pluginID: plugin.id).fileSizeBytes
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let icon = plugin.manifest.iconImage(in: plugin.directory) {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 34, height: 34)
            } else {
                GradientTile(
                    systemImage: plugin.manifest.resolvedSymbol,
                    colors: GradientTile.gradient(.orange, .pink),
                    size: 30
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name).font(.headline)
                Text(plugin.isDev ? "开发目录插件" : "已安装插件")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { store.isPluginEnabled(plugin) },
                set: { store.setPluginEnabled(plugin, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    private var permissionRows: [(String, Bool)] {
        [
            ("读写剪贴板", plugin.manifest.permissions.contains("clipboard")),
            ("本地数据存储", plugin.manifest.permissions.contains("storage")),
            ("系统通知", plugin.manifest.permissions.contains("notify")),
            ("网络请求（fetch 白名单内）", plugin.manifest.permissions.contains("network")),
            ("文字识别 OCR", plugin.manifest.permissions.contains("ocr")),
            ("AI 对话 LLM", plugin.manifest.permissions.contains("llm")),
            ("屏幕选区截图", plugin.manifest.permissions.contains("screen")),
            ("读写系统 hosts 文件与写入备份（写入需系统授权）", plugin.manifest.permissions.contains("hosts")),
        ]
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.callout)
    }

    private func clearData() {
        PluginDB(pluginID: plugin.id).clear()
        dataBytes = PluginDB(pluginID: plugin.id).fileSizeBytes
    }

    private func openDataDir() {
        let dir = PluginDB.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

// MARK: - 新建插件（脚手架）

private struct ScaffoldSheet: View {
    @State private var pluginID = ""
    @State private var pluginName = ""
    @State private var parentPath: String = ""
    @State private var errorText: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建插件").font(.headline)
            Form {
                TextField("插件标识 id（如 imac.my-tool）", text: $pluginID)
                TextField("名称（如 我的工具）", text: $pluginName)
                HStack {
                    TextField("生成到目录", text: $parentPath)
                        .font(.caption.monospaced())
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.message = "选择生成父目录（建议 = 开发目录，如 i-mac-plugins/plugins）"
                        if panel.runModal() == .OK, let url = panel.url {
                            parentPath = url.path
                        }
                    }
                }
            }
            .formStyle(.grouped)
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }
            Text("生成 plugin.json（API v2）+ 起步页（生命周期/subInput/存储示例）；若父目录不在开发目录中会自动加入。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("创建", action: create).keyboardShortcut(.defaultAction)
                    .disabled(pluginID.isEmpty || pluginName.isEmpty || parentPath.isEmpty)
            }
        }
        .padding(16)
    }

    private func create() {
        let keyword = pluginName.lowercased()
            .replacingOccurrences(of: " ", with: "-")
        do {
            let dir = try PluginScaffold.create(.init(
                id: pluginID,
                name: pluginName,
                parent: URL(fileURLWithPath: parentPath),
                keyword: keyword
            ))
            // 父目录不在开发目录 → 自动加入，创建即可用
            if !PluginStore.shared.devPaths.contains(parentPath) {
                PluginStore.shared.addDevPath(parentPath)
            } else {
                PluginStore.shared.rescan()
            }
            _ = dir
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
