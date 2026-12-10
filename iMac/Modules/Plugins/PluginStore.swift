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
    static var installRoot: URL {
        #if DEBUG
        // 离线测试的注入点：指到临时目录，绝不碰用户真实的插件目录
        if let installRootOverride { return installRootOverride }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("iMac/Plugins", isDirectory: true)
    }

    #if DEBUG
    nonisolated(unsafe) static var installRootOverride: URL?
    #endif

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
        // 源码目录已经不在的隐藏记录顺手清掉
        hiddenDevPaths = hiddenDevPaths.filter { FileManager.default.fileExists(atPath: $0) }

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
            // 点开头的目录不碰：安装时换版本用的临时目录也在这里
            guard !child.lastPathComponent.hasPrefix("."),
                  (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else { continue }
            guard !isDev || !isHiddenDevPlugin(child) else { continue }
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
              !manifest.name.isEmpty,
              Self.isLoadable(manifest, in: directory)
        else { return nil }
        return InstalledPlugin(manifest: manifest, directory: directory, isDev: isDev)
    }

    /// 清单能不能用：标识合法，入口文件在插件目录里且存在（开发中改结构时
    /// 不至于加载出打不开的条目），图标（如有）也在目录里
    static func isLoadable(_ manifest: PluginManifest, in directory: URL) -> Bool {
        guard PluginManifest.isSafeID(manifest.id),
              PluginManifest.isInsideDirectory(manifest.main, directory),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(manifest.main).path)
        else { return false }
        if let icon = manifest.icon {
            return PluginManifest.isInsideDirectory(icon, directory)
        }
        return true
    }

    /// 总开关关闭时的全量释放：清列表、撤命令、退出插件态
    func shutdown() {
        PluginRuntime.shared.closeActiveSession()
        // 独立窗口不随面板会话走：总开关关掉时一并收掉，否则 WebView 还挂在后台
        PluginPopoutController.shared.closeAll()
        plugins = []
        refreshCommands()
    }

    // MARK: - 单插件启停（UserDefaults 标志，不动磁盘）

    func isPluginEnabled(_ plugin: InstalledPlugin) -> Bool {
        UserDefaults.standard.object(forKey: "plugin.enabled.\(plugin.id)") as? Bool ?? true
    }

    func setPluginEnabled(_ plugin: InstalledPlugin, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "plugin.enabled.\(plugin.id)")
        if !on {
            release(plugin)
        }
        refreshCommands()
        objectWillChange.send()
    }

    /// 关掉一个插件的全部运行形态：面板内会话 + 独立窗口（停用 / 升级 / 移除 / 卸载共用）
    private func release(_ plugin: InstalledPlugin) {
        if PluginRuntime.shared.isActive(plugin: plugin) {
            PluginRuntime.shared.closeActiveSession()
        }
        PluginPopoutController.shared.closeWindows(for: plugin.id)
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

    /// 清掉解包时的暂存目录。只认临时目录下自己建的 imac-pkg-*，别的路径一律不动
    static func discardStaging(_ root: URL?) {
        guard let root else { return }
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard root.lastPathComponent.hasPrefix("imac-pkg-"),
              root.resolvingSymlinksInPath().path.hasPrefix(temp + "/")
        else { return }
        try? FileManager.default.removeItem(at: root)
    }

    /// 从文件夹安装：复制进安装目录（id 冲突覆盖 = 升级）。
    /// 调用方（设置页）应先做权限确认——store 只管落盘
    func install(from source: URL) throws {
        try installStaged(from: source)
    }

    /// 落盘前的校验：API 版本、标识、入口文件都得过关。确认弹窗之前就可以调，
    /// 不合法的包连「安装？」都不问
    static func checkInstallable(_ manifest: PluginManifest, in directory: URL) throws {
        // 版本协商：包要求的 API 比宿主新 → 拒绝安装（提示升级宿主）
        guard manifest.apiVersion <= PluginAPI.current else {
            throw PluginError.apiTooNew(manifest.apiVersion)
        }
        guard PluginManifest.isSafeID(manifest.id) else {
            throw PluginError.unsafeID(manifest.id)
        }
        guard PluginManifest.isInsideDirectory(manifest.main, directory),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent(manifest.main).path)
        else { throw PluginError.fileOutsideDirectory(manifest.main) }
        if let icon = manifest.icon, !PluginManifest.isInsideDirectory(icon, directory) {
            throw PluginError.fileOutsideDirectory(icon)
        }
    }

    /// 解包/选定目录的统一落盘
    func installStaged(from pluginDir: URL) throws {
        guard let manifest = Self.loadManifest(at: pluginDir) else {
            throw PluginError.invalidManifest
        }
        try Self.checkInstallable(manifest, in: pluginDir)
        let fm = FileManager.default
        try fm.createDirectory(at: Self.installRoot, withIntermediateDirectories: true)
        let dest = Self.installRoot.appendingPathComponent(manifest.id, isDirectory: true)
        // 先在旁边完整复制一份，再换掉旧版本：复制中途出错时，装着的那版原样留着
        let incoming = Self.installRoot.appendingPathComponent(".incoming-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.copyItem(at: pluginDir, to: incoming)
            guard Self.loadManifest(at: incoming) != nil else { throw PluginError.invalidManifest }
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }
        if fm.fileExists(atPath: dest.path) {
            let outgoing = Self.installRoot.appendingPathComponent(".outgoing-\(UUID().uuidString)", isDirectory: true)
            try fm.moveItem(at: dest, to: outgoing)
            do {
                try fm.moveItem(at: incoming, to: dest)
            } catch {
                try? fm.moveItem(at: outgoing, to: dest)
                try? fm.removeItem(at: incoming)
                throw error
            }
            try? fm.removeItem(at: outgoing)
        } else {
            try fm.moveItem(at: incoming, to: dest)
        }
        // 升级正在运行的插件：先关面板内会话与独立窗口——旧 WebView 还
        // 挂在被替换的文件上，行为未定义；关掉后下次打开即新版本
        release(InstalledPlugin(manifest: manifest, directory: dest, isDev: false))
        rescan()
    }

    /// 卸载：安装目录 → 移废纸篓（可找回，与清洁模块同一安全惯例）；
    /// 开发目录插件只从列表消失（不动源码）。移不进废纸篓时抛错，目录原样保留
    func uninstall(_ plugin: InstalledPlugin) async throws {
        release(plugin)
        if !plugin.isDev {
            // 走统一的废纸篓入口并等它完成：随后的 rescan 才能立刻看到目录已消失。
            // FileManager.trashItem 需要全盘访问，没有时静默失败，卸载就成了
            // 「点了没反应、插件还在列表里」
            let outcome = await TrashRecycler.recycle([plugin.directory])
            guard outcome.failed.isEmpty else {
                throw PluginError.uninstallFailed(outcome.error?.localizedDescription ?? "未知原因")
            }
        }
        UserDefaults.standard.removeObject(forKey: "plugin.enabled.\(plugin.id)")
        rescan()
    }

    enum PluginError: LocalizedError {
        case invalidManifest
        case invalidPackage
        case apiTooNew(Int)
        case unsafeID(String)
        case fileOutsideDirectory(String)
        case uninstallFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidManifest:
                return "缺少有效的 plugin.json（或入口文件不存在）"
            case .invalidPackage:
                return "无法解压安装包（不是有效的 .imacpkg / .zip）"
            case .apiTooNew(let version):
                return "该插件需要插件 API v\(version)，当前宿主为 v\(PluginAPI.current)，请先升级 iMac"
            case .unsafeID(let id):
                return "插件标识不合法（「\(id)」）：只能用字母、数字和 . _ -，且不能以 . 开头"
            case .fileOutsideDirectory(let file):
                return "清单里的「\(file)」指向插件目录之外，已拒绝"
            case .uninstallFailed(let reason):
                return "无法把插件移入废纸篓：\(reason)"
            }
        }
    }

    // MARK: - 开发目录（UserDefaults 存路径；加仓库 plugins/ 即全量加载）

    private static let devPathsKey = "plugin.devPaths"

    var devPaths: [String] {
        UserDefaults.standard.stringArray(forKey: Self.devPathsKey) ?? []
    }

    func addDevPath(_ path: String) {
        var paths = devPaths
        guard !paths.contains(path) else { return }
        paths.append(path)
        UserDefaults.standard.set(paths, forKey: Self.devPathsKey)
        // 重新添加 = 重新开始：这个目录下被「从列表移除」过的插件恢复显示
        hiddenDevPaths = hiddenDevPaths.filter { !Self.isPath($0, under: path) }
        rescan()
    }

    func removeDevPath(_ path: String) {
        var paths = devPaths
        paths.removeAll { $0 == path }
        UserDefaults.standard.set(paths, forKey: Self.devPathsKey)
        hiddenDevPaths = hiddenDevPaths.filter { !Self.isPath($0, under: path) }
        rescan()
    }

    /// 开发目录里被「从列表移除」的插件（记目录路径；源码不动）
    private static let devHiddenKey = "plugin.devHidden"

    private var hiddenDevPaths: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.devHiddenKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.devHiddenKey) }
    }

    private func isHiddenDevPlugin(_ directory: URL) -> Bool {
        hiddenDevPaths.contains { Self.sameLocation($0, directory.path) }
    }

    /// 两个路径是否指向同一处（都先解析符号链接：/tmp 与 /private/tmp 是一个地方）
    private static func sameLocation(_ lhs: String, _ rhs: String) -> Bool {
        URL(fileURLWithPath: lhs).resolvingSymlinksInPath().path == URL(fileURLWithPath: rhs).resolvingSymlinksInPath().path
    }

    /// `child` 是否在 `parent` 目录之下
    private static func isPath(_ child: String, under parent: String) -> Bool {
        let root = URL(fileURLWithPath: parent).resolvingSymlinksInPath().path
        let path = URL(fileURLWithPath: child).resolvingSymlinksInPath().path
        return path.hasPrefix(root + "/")
    }

    /// 「从列表移除」开发目录里的一个插件：只隐藏这一个，同一开发目录里的其它
    /// 插件不受影响，也不动源码。重新添加该开发目录即恢复显示。返回因此从列表
    /// 消失的插件数
    @discardableResult
    func removeDevPlugin(_ plugin: InstalledPlugin) -> Int {
        guard plugin.isDev else { return 0 }
        release(plugin)
        if !isHiddenDevPlugin(plugin.directory) {
            hiddenDevPaths.append(plugin.directory.path)
        }
        let before = plugins.count
        rescan()
        return before - plugins.count
    }

    // MARK: - 命令面板注册（插件管理 + 各插件声明的命令入口）

    /// 与插件同名的命令（id 形如 plugin.<插件 id>.<命令 id>）。单工具插件常这么写：
    /// 那条命令就是插件整体入口，多出来的只是触发词。启动台里插件自己已经有一块
    /// 磁贴，这类命令只在搜索里顶替插件条目、不进命令分区（见 LauncherViewModel）
    private(set) var aliasCommandIDs: Set<String> = []

    /// 插件整体**不**注册命令（启动台 .plugin 条目就是整体入口，注册了会
    /// 重复出现两次）；但插件可在 plugin.json 里声明 commands，每个命令
    /// 单独成一条——多工具插件据此把每个工具都变成可搜入口
    private func refreshCommands() {
        // 先撤旧命令（含已删除插件/命令的残留）
        for command in CommandRegistry.shared.commands
        where command.id == "plugins.manage" || command.id.hasPrefix("plugin.") {
            CommandRegistry.shared.unregister(id: command.id)
        }
        aliasCommandIDs = []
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
                let id = "plugin.\(plugin.id).\(spec.id)"
                if spec.title.caseInsensitiveCompare(plugin.name) == .orderedSame {
                    aliasCommandIDs.insert(id)
                }
                CommandRegistry.shared.register(CommandRegistry.Command(
                    id: id,
                    title: spec.title,
                    subtitle: "插件 · \(plugin.name)",
                    symbolName: spec.symbol ?? plugin.manifest.resolvedSymbol,
                    keywords: spec.keywords + [spec.title],
                    // 入口的颜色由插件清单说了算（命令自己的 color，没有就用插件的）；
                    // 都没声明时是 nil，启动台给插件模块的默认色
                    accent: spec.accent(in: plugin.manifest)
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
