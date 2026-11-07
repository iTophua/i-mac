import AppKit
import Combine
import Foundation

/// 插件仓库：扫描安装目录与开发目录、启停、安装/卸载、向命令面板注册。
///
/// 资源模型（对应设置里的总开关 = ModuleRegistry 模块开关）：
/// - activate → rescan + 注册命令（一次性磁盘扫描，无常驻定时器）；
/// - deactivate → 清空列表/撤命令/退出插件态——关闭即零资源。
/// 单个插件的启停不重扫磁盘，只动 UserDefaults 标志位。
@MainActor
final class PluginStore: ObservableObject {
    static let shared = PluginStore()

    /// 已加载插件（总开关关闭时恒为空——启动台/命令面板据此零展示）
    @Published private(set) var plugins: [InstalledPlugin] = []

    /// 安装目录（复制式安装的落点）
    static let installRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("iMac/Plugins", isDirectory: true)
    }()

    /// 模块总开关是否开启（ModuleRegistry 的模块启停即总开关）
    var moduleEnabled: Bool {
        ModuleRegistry.shared.isEnabled("plugins")
    }

    private init() {}

    // MARK: - 扫描

    /// 重扫安装目录 + 全部开发目录（ activate / 设置页动作 / 手动刷新时才跑）
    func rescan() {
        guard moduleEnabled else {
            plugins = []
            return
        }
        var found: [InstalledPlugin] = []
        var seen = Set<String>()

        // 开发目录**优先**：同 id 时遮蔽安装副本——你正在开发迭代它，
        // 装过的旧 .imacpkg 不该悄悄挡住源码目录（曾导致热重载按钮
        // 消失、权限声明停留在旧版）
        for devPath in devPaths {
            let url = URL(fileURLWithPath: devPath)
            found.append(contentsOf: scanDirectory(url, isDev: true, seen: &seen))
        }
        // 安装目录补齐开发目录没有的 id
        found.append(contentsOf: scanDirectory(Self.installRoot, isDev: false, seen: &seen))

        plugins = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        refreshCommands()
    }

    private func scanDirectory(_ root: URL, isDev: Bool, seen: inout Set<String>) -> [InstalledPlugin] {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return []
        }
        var result: [InstalledPlugin] = []
        for child in children {
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            guard let plugin = loadPlugin(at: child, isDev: isDev), seen.insert(plugin.id).inserted else { continue }
            result.append(plugin)
        }
        return result
    }

    /// 读单个插件目录的 plugin.json（读取权限也只授予该目录）
    private func loadPlugin(at directory: URL, isDev: Bool) -> InstalledPlugin? {
        let manifestURL = directory.appendingPathComponent("plugin.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
              !manifest.id.isEmpty, !manifest.name.isEmpty
        else { return nil }
        // 入口文件必须存在（开发中改结构时不至于加载出打不开的条目）
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(manifest.main).path) else {
            return nil
        }
        return InstalledPlugin(manifest: manifest, directory: directory, isDev: isDev)
    }

    /// 总开关关闭时的全量释放：清列表、撤命令、退出插件态
    func shutdown() {
        PluginRuntime.shared.closeActiveSession()
        plugins = []
        refreshCommands()
    }

    // MARK: - 单插件启停（UserDefaults 标志，不动磁盘）

    func isPluginEnabled(_ plugin: InstalledPlugin) -> Bool {
        UserDefaults.standard.object(forKey: "plugin.enabled.\(plugin.id)") as? Bool ?? true
    }

    func setPluginEnabled(_ plugin: InstalledPlugin, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "plugin.enabled.\(plugin.id)")
        if !on, PluginRuntime.shared.isActive(plugin: plugin) {
            PluginRuntime.shared.closeActiveSession()
        }
        refreshCommands()
        objectWillChange.send()
    }

    // MARK: - 安装 / 卸载

    /// 预读清单（安装确认弹窗展示用；目录无效返回 nil）
    static func loadManifest(at directory: URL) -> PluginManifest? {
        let url = directory.appendingPathComponent("plugin.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data)
        else { return nil }
        return manifest
    }

    /// 解包 .imacpkg / .zip 到临时目录（ditto 解压）。返回暂存目录，
    /// 随后 locatePluginDir 找插件根
    static func unpackPackage(_ archive: URL) throws -> URL {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("imac-pkg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, staging.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PluginError.invalidPackage
        }
        return staging
    }

    /// 在解包目录里定位插件根（plugin.json 所在层：根目录或某个子目录，
    /// 自动跳过 __MACOSX 等 zip 杂项）
    static func locatePluginDir(in root: URL) -> URL? {
        if loadManifest(at: root) != nil { return root }
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return nil }
        let dirs = children.filter { child in
            guard !child.lastPathComponent.hasPrefix("__"),
                  !child.lastPathComponent.hasPrefix("."),
                  let values = try? child.resourceValues(forKeys: [.isDirectoryKey])
            else { return false }
            return values.isDirectory == true
        }
        return dirs.first { loadManifest(at: $0) != nil }
    }

    /// 从文件夹安装：复制进安装目录（id 冲突覆盖 = 升级）。
    /// 调用方（设置页）应先做权限确认——store 只管落盘
    func install(from source: URL) throws {
        try installStaged(from: source)
    }

    /// 解包/选定目录的统一落盘
    func installStaged(from pluginDir: URL) throws {
        guard let manifest = Self.loadManifest(at: pluginDir) else {
            throw PluginError.invalidManifest
        }
        // 版本协商：包要求的 API 比宿主新 → 拒绝安装（提示升级宿主）
        guard manifest.apiVersion <= PluginAPI.current else {
            throw PluginError.apiTooNew(manifest.apiVersion)
        }
        let fm = FileManager.default
        let dest = Self.installRoot.appendingPathComponent(manifest.id, isDirectory: true)
        try fm.createDirectory(at: Self.installRoot, withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: pluginDir, to: dest)
        // 升级正在运行的插件：先关面板内会话与独立窗口——旧 WebView 还
        // 挂在被替换的文件上，行为未定义；关掉后下次打开即新版本
        if PluginRuntime.shared.isActive(plugin: InstalledPlugin(
            manifest: manifest, directory: dest, isDev: false
        )) {
            PluginRuntime.shared.closeActiveSession()
        }
        PluginPopoutController.shared.closeWindows(for: manifest.id)
        rescan()
    }

    /// 卸载：安装目录 → 移废纸篓（可找回，与清洁模块同一安全惯例）；
    /// 开发目录插件只从列表消失（不动源码）
    func uninstall(_ plugin: InstalledPlugin) {
        if PluginRuntime.shared.isActive(plugin: plugin) {
            PluginRuntime.shared.closeActiveSession()
        }
        if !plugin.isDev {
            // 同步进废纸篓：随后的 rescan 才能立刻看到目录已消失
            //（NSWorkspace.recycle 是异步的，会出现"卸载后仍在列表"）
            try? FileManager.default.trashItem(at: plugin.directory, resultingItemURL: nil)
        }
        UserDefaults.standard.removeObject(forKey: "plugin.enabled.\(plugin.id)")
        rescan()
    }

    enum PluginError: LocalizedError {
        case invalidManifest
        case invalidPackage
        case apiTooNew(Int)

        var errorDescription: String? {
            switch self {
            case .invalidManifest:
                return "缺少有效的 plugin.json（或入口文件不存在）"
            case .invalidPackage:
                return "无法解压安装包（不是有效的 .imacpkg / .zip）"
            case .apiTooNew(let version):
                return "该插件需要插件 API v\(version)，当前宿主为 v\(PluginAPI.current)，请先升级 iMac"
            }
        }
    }

    // MARK: - 开发目录（UserDefaults 存路径；加仓库 plugins/ 即全量加载）

    var devPaths: [String] {
        UserDefaults.standard.stringArray(forKey: "plugin.devPaths") ?? []
    }

    func addDevPath(_ path: String) {
        var paths = devPaths
        guard !paths.contains(path) else { return }
        paths.append(path)
        UserDefaults.standard.set(paths, forKey: "plugin.devPaths")
        rescan()
    }

    func removeDevPath(_ path: String) {
        var paths = devPaths
        paths.removeAll { $0 == path }
        UserDefaults.standard.set(paths, forKey: "plugin.devPaths")
        rescan()
    }

    // MARK: - 命令面板注册（插件管理 + 各插件声明的命令入口）

    /// 插件整体**不**注册命令（启动台 .plugin 条目就是整体入口，注册了会
    /// 重复出现两次）；但插件可在 plugin.json 里声明 commands，每个命令
    /// 单独成一条——多工具插件据此把每个工具都变成可搜入口
    private func refreshCommands() {
        // 先撤旧命令（含已删除插件/命令的残留）
        for command in CommandRegistry.shared.commands
        where command.id == "plugins.manage" || command.id.hasPrefix("plugin.") {
            CommandRegistry.shared.unregister(id: command.id)
        }
        guard moduleEnabled else { return }

        CommandRegistry.shared.register(CommandRegistry.Command(
            id: "plugins.manage",
            title: "插件管理",
            subtitle: "插件 · 安装 / 启停 / 开发目录",
            symbolName: "puzzlepiece.extension",
            keywords: ["插件", "plugin", "cj"]
        ) {
            ModuleSettingsShortcut.open(moduleID: "plugins")
        })

        for plugin in plugins where isPluginEnabled(plugin) {
            for spec in plugin.manifest.commands {
                CommandRegistry.shared.register(CommandRegistry.Command(
                    id: "plugin.\(plugin.id).\(spec.id)",
                    title: spec.title,
                    subtitle: "插件 · \(plugin.name)",
                    symbolName: spec.symbol ?? plugin.manifest.resolvedSymbol,
                    keywords: spec.keywords + [spec.title]
                ) { [weak self] in
                    guard let self,
                          let live = self.plugins.first(where: { $0.id == plugin.id }),
                          self.isPluginEnabled(live) else { return }
                    LauncherModule.shared.openPlugin(
                        live,
                        keyword: spec.keyword ?? spec.id,
                        query: ""
                    )
                })
            }
        }
    }
}
