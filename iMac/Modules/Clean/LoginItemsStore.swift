import AppKit
import Combine
import CoreServices
import Darwin
import Foundation

// MARK: - 启动项（监控维护中心第九页）
//
// 数据三处，都是只读、都不需要授权（不会弹系统的密码框）：
// ① 配置文件目录：~/Library/LaunchAgents、/Library/LaunchAgents、/Library/LaunchDaemons
// ② launchctl：print gui/<uid> / system（此刻跑没跑、上次退出码），print-disabled（停用覆盖表）
// ③ 系统的「登录时打开」清单：LSSharedFileList（没有替代的公开接口；函数从 10.11 起标记弃用，
//    用 dlsym 取——哪天系统真删了，这里读到空，只是少列这一类）
//
// 不用 sfltool dumpbtm（系统设置的「登录项与扩展」读的那份库）：它要 system.privilege.admin
// 授权，缓存一过期就弹管理员密码框（2026-12-07 实测），菜单栏 app 不能这么干。代价是看不到
// 应用包里的登录项帮助程序，也没有库里的「上次使用」时间
//
// 能动的只有一类：当前用户会话里的 LaunchAgent（launchctl disable / bootout 不需要管理员密码，
// 不删文件、随时恢复）。登录时打开的应用、系统级守护进程没有公开接口可改，只列出来 + 跳系统
// 设置。所有动作都由用户在这一页点了才执行，停用一律先确认

/// 一个启动项：登录时打开的应用、用户会话里的 LaunchAgent、系统级的 LaunchDaemon
struct LoginItem: Identifiable, Hashable {
    enum Kind: String, CaseIterable {
        case loginApp = "登录时打开"
        case agent = "后台项目"
        case daemon = "系统级服务"
    }

    /// 能不能在这个页面里改
    enum Control: Hashable {
        /// 用户会话里的 LaunchAgent：launchctl disable / bootout 不需要管理员密码
        case toggleable
        /// 由系统管理，只能到「系统设置 › 登录项与扩展」里改：登录时打开的应用、
        /// 系统级守护进程
        case systemSettingsOnly
        /// 配置文件坏了，系统不会加载它。canTrash：在用户自己的 LaunchAgents 目录里才移得动
        case broken(reason: String, canTrash: Bool)
    }

    /// LaunchAgent / LaunchDaemon 的 Label；登录时打开的应用是 "login:" + 路径，
    /// 没有 Label 的坏文件是 "file:" + 路径
    var id: String
    /// 详情里名字下面那行：Label 或 bundle id
    let identifier: String
    let kind: Kind
    /// 行标题：来源应用的名字；找不到来源应用的直接用 Label
    var title: String
    /// 同一个来源有多个项目时，用来区分的那一段（Label 的最后一段，如「desktopagent」）；
    /// 放在第二行小字里，不挤标题。只有一个项目时是空串
    var tail: String = ""
    /// 来源应用；找不到时是空串
    let owner: String
    var control: Control
    var isEnabled: Bool
    /// 此刻在跑的进程；nil = 没在跑
    var pid: Int32?
    var memoryBytes: Int64?
    /// 在跑的进程是什么时候启动的（root 的守护进程读不到）
    var startedAt: Date?
    /// 上次退出码（launchd 记的）；还在跑的、或者没退出过的是 nil
    let lastExit: Int32?
    /// 配置文件要运行的是一个绝对路径，而那个文件已经不在了——每次登录都会启动失败
    let programMissing: Bool
    /// 触发方式：登录时启动 / 常驻 / 定时 / 监听路径
    let triggers: [String]
    let executable: String
    let plistPath: String?
    /// 来源应用的路径（取图标、定位用）；纯脚本启动的项目没有
    let appPath: String?
    /// 没有应用图标时占位的符号
    let symbolName: String
    /// 登录时打开的应用：按它查此刻跑没跑
    var bundleIdentifier: String? = nil

    /// 能在这里停用 / 恢复：配置文件完好的 LaunchAgent
    var canToggle: Bool {
        if case .toggleable = control { return true }
        return false
    }

    /// 列表里给不给勾选圈：能在这里停用、而且此刻是启用的（已停用的在详情里恢复）
    var canSelect: Bool {
        canToggle && isEnabled
    }

    /// 配置文件失效的原因；不是失效项就是 nil
    var brokenReason: String? {
        if case .broken(let reason, _) = control { return reason }
        return nil
    }

    /// 失效的配置文件能不能在这里移到废纸篓
    var canTrash: Bool {
        if case .broken(_, let canTrash) = control { return canTrash }
        return false
    }

    /// 列表第二行：「后台项目 · desktopagent · 登录时启动」
    var summary: String {
        ([kind.rawValue, tail] + Array(triggers.prefix(1))).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum LoginItemFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case loginApp = "登录时打开"
    case agent = "后台项目"
    case daemon = "系统级服务"

    var id: String { rawValue }

    func matches(_ item: LoginItem) -> Bool {
        self == .all || item.kind.rawValue == rawValue
    }
}

/// 一次动作的结果：一行结论 + 没成的项目
struct LoginItemResult: Equatable {
    var message: String
    /// 没成功的项目及原因；空 = 全成了
    var failures: [String] = []
}

// MARK: - 读取与操作

enum LoginItemsReader {
    static let launchctl = "/bin/launchctl"

    /// `launchctl print` 里的一行服务条目
    struct ServiceState: Equatable {
        /// nil = 此刻没在跑
        var pid: Int32?
        /// 上次退出码；没退出过（或在跑）是 nil
        var lastExit: Int32?
    }

    /// 配置文件目录里的一份 plist
    struct AgentPlist: Equatable {
        enum Scope: Equatable {
            case userAgent
            case systemAgent
            case daemon
        }

        var scope: Scope
        var path: String
        var label: String?
        /// 要运行的可执行文件（Program / ProgramArguments 的第一个）
        var program: String?
        var arguments: [String]
        var triggers: [String]
        var associatedBundleIDs: [String]
        var isDisabled: Bool
        /// nil = 能用；否则是它不能用的原因（系统不会加载）
        var problem: String?

        var isUsable: Bool { problem == nil && label != nil }
    }

    /// 系统的「登录时打开」清单里的一项
    struct LoginAppRecord: Equatable {
        var name: String
        var url: String
    }

    // MARK: 对外：读一遍

    /// 读全部启动项。launchctl 和目录读取放后台并行跑，查应用、查启动时间的那几步回主线程
    @MainActor
    static func read() async -> [LoginItem] {
        let uid = Int32(getuid())
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        async let gui = run(launchctl, ["print", "gui/\(uid)"])
        async let system = run(launchctl, ["print", "system"])
        async let disabled = run(launchctl, ["print-disabled", "gui/\(uid)"])
        async let plists = Task.detached { scanPlists(home: home) }.value

        let guiServices = services(await gui)
        let systemServices = services(await system)
        let disabledRun = await disabled
        let disabledLabels = (disabledRun?.status == 0) ? parseDisabledLabels(disabledRun?.output ?? "") : []

        let items = assemble(
            plists: await plists,
            guiServices: guiServices,
            systemServices: systemServices,
            disabledLabels: disabledLabels,
            loginApps: loginAppRecords(),
            home: home,
            resolveBundle: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }
        )
        return withRunningState(items)
    }

    private nonisolated static func services(
        _ result: (status: Int32, output: String, error: String)?
    ) -> [String: ServiceState] {
        (result?.status == 0) ? parseLaunchdServices(result?.output ?? "", block: "services") : [:]
    }

    /// 在跑的占多少内存、什么时候启动的；登录时打开的应用按 bundle id 查此刻跑没跑
    @MainActor
    private static func withRunningState(_ items: [LoginItem]) -> [LoginItem] {
        items.map { item in
            var copy = item
            if item.kind == .loginApp, let bundleIdentifier = item.bundleIdentifier,
               let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first?.processIdentifier {
                copy.pid = pid
            }
            if let pid = copy.pid {
                copy.startedAt = startTime(pid: pid)
                copy.memoryBytes = memoryBytes(pid: pid)
            }
            return copy
        }
    }

    /// 进程的启动时间。只有本用户的进程读得到（root 的守护进程返回 nil）
    nonisolated static func startTime(pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, Int32(PROC_PIDTBSDINFO), 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
    }

    /// 常驻内存。同样只有本用户的进程读得到
    nonisolated static func memoryBytes(pid: Int32) -> Int64? {
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? Int64(info.ri_phys_footprint) : nil
    }

    /// 系统的「登录时打开」清单（和系统设置里那份一致）。只收应用；脚本、文件夹这类
    /// 登录项这里不管
    nonisolated static func loginAppRecords() -> [LoginAppRecord] {
        typealias CreateFn = @convention(c) (CFAllocator?, CFString, CFOptionFlags) -> Unmanaged<LSSharedFileList>?
        typealias SnapshotFn = @convention(c) (LSSharedFileList, UnsafeMutablePointer<UInt32>) -> Unmanaged<CFArray>?
        typealias NameFn = @convention(c) (LSSharedFileListItem) -> Unmanaged<CFString>?
        typealias URLFn = @convention(c) (LSSharedFileListItem, UInt32, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?

        func lookup<T>(_ name: String, _ type: T.Type) -> T? {
            guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        guard let create = lookup("LSSharedFileListCreate", CreateFn.self),
              let snapshot = lookup("LSSharedFileListCopySnapshot", SnapshotFn.self),
              let displayName = lookup("LSSharedFileListItemCopyDisplayName", NameFn.self),
              let resolvedURL = lookup("LSSharedFileListItemCopyResolvedURL", URLFn.self) else {
            return []
        }
        // kLSSharedFileListSessionLoginItems 的值（这个常量自己也标了弃用，直接写值）
        let session = "com.apple.LSSharedFileList.SessionLoginItems" as CFString
        guard let list = create(nil, session, 0)?.takeRetainedValue() else { return [] }
        var seed: UInt32 = 0
        let items = snapshot(list, &seed)?.takeRetainedValue() as? [LSSharedFileListItem] ?? []
        return items.compactMap { item in
            var error: Unmanaged<CFError>?
            guard let url = resolvedURL(item, 0, &error)?.takeRetainedValue() as URL?,
                  url.path.hasSuffix(".app") else { return nil }
            let name = (displayName(item)?.takeRetainedValue() as String?)
                ?? url.deletingPathExtension().lastPathComponent
            return LoginAppRecord(name: name, url: url.path)
        }
    }

    // MARK: 拼装（纯函数，离线测试直接喂数据）

    /// launchctl 要用的 Label：只给配置文件完好、字符也正常的 LaunchAgent
    nonisolated static func launchdLabel(for item: LoginItem) -> String? {
        guard item.canToggle else { return nil }
        return item.id.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil ? item.id : nil
    }

    nonisolated static func assemble(
        plists: [AgentPlist],
        guiServices: [String: ServiceState],
        systemServices: [String: ServiceState],
        disabledLabels: Set<String>,
        loginApps: [LoginAppRecord],
        home: String,
        resolveBundle: (String) -> String?
    ) -> [LoginItem] {
        var items: [LoginItem] = []
        var seenPaths = Set<String>()

        // 只收应用：登录项清单里也可能有脚本、文件夹
        for app in loginApps where app.url.hasSuffix(".app") && seenPaths.insert(app.url).inserted {
            let bundleID = Bundle(url: URL(fileURLWithPath: app.url))?.bundleIdentifier
            items.append(LoginItem(
                id: "login:" + app.url,
                identifier: bundleID ?? app.url,
                kind: .loginApp,
                title: app.name,
                owner: app.name,
                control: .systemSettingsOnly,
                isEnabled: true,
                pid: nil,
                memoryBytes: nil,
                startedAt: nil,
                lastExit: nil,
                programMissing: false,
                triggers: [],
                executable: app.url,
                plistPath: nil,
                appPath: app.url,
                symbolName: "arrow.up.forward.app",
                bundleIdentifier: bundleID
            ))
        }

        for plist in plists {
            let kind: LoginItem.Kind = plist.scope == .daemon ? .daemon : .agent
            let displayPath = abbreviateHome(plist.path, home: home)
            let fileName = URL(fileURLWithPath: plist.path).lastPathComponent

            // 坏文件：系统不会加载它
            guard let label = plist.label, plist.isUsable else {
                items.append(LoginItem(
                    id: "file:" + plist.path,
                    identifier: fileName,
                    kind: kind,
                    title: fileName.hasSuffix(".plist") ? String(fileName.dropLast(".plist".count)) : fileName,
                    owner: "",
                    control: .broken(reason: plist.problem ?? "读不出 Label", canTrash: trashable(plist, home: home)),
                    isEnabled: false,
                    pid: nil,
                    memoryBytes: nil,
                    startedAt: nil,
                    lastExit: nil,
                    programMissing: false,
                    triggers: [],
                    executable: "",
                    plistPath: displayPath,
                    appPath: nil,
                    symbolName: "questionmark.folder"
                ))
                continue
            }

            // 同一个 Label 用户目录和系统目录各有一份时 launchd 只加载一份（扫描先扫用户目录）：列一次
            guard !items.contains(where: { $0.id == label }) else { continue }
            let appURL = appPath(program: plist.program, bundleIDs: plist.associatedBundleIDs, resolveBundle: resolveBundle)
            let owner = ownerName(appPath: appURL)
            let service = (kind == .agent ? guiServices : systemServices)[label] ?? ServiceState(pid: nil, lastExit: nil)
            let program = plist.program ?? ""
            items.append(LoginItem(
                id: label,
                identifier: label,
                kind: kind,
                title: owner.isEmpty ? label : owner,
                owner: owner,
                control: kind == .agent ? .toggleable : .systemSettingsOnly,
                isEnabled: !disabledLabels.contains(label) && !plist.isDisabled,
                pid: service.pid,
                memoryBytes: nil,
                startedAt: nil,
                lastExit: service.lastExit,
                programMissing: programHasMoved(program),
                triggers: plist.triggers,
                executable: executableText(plist, home: home),
                plistPath: displayPath,
                appPath: appURL,
                symbolName: "gearshape"
            ))
        }

        return sortForDisplay(assignTails(items))
    }

    /// 同一个来源有多个项目时给出用来区分的那一段：Label 的最后一段（「desktopagent」），
    /// 登录时打开的应用是「应用本体」。最后一段还撞（同一个来源两个 startup）就用整个 Label
    nonisolated static func assignTails(_ items: [LoginItem]) -> [LoginItem] {
        var groups: [String: [Int]] = [:]
        for (index, item) in items.enumerated() where !item.owner.isEmpty {
            groups[item.owner, default: []].append(index)
        }
        var result = items
        for indices in groups.values where indices.count > 1 {
            func tail(_ index: Int) -> String {
                let item = result[index]
                if item.kind == .loginApp { return "应用本体" }
                if item.id.hasPrefix("file:") { return item.title }
                return item.id.split(separator: ".").last.map(String.init) ?? item.id
            }
            let tails = indices.map(tail)
            for (position, index) in indices.enumerated() {
                let own = tails[position]
                result[index].tail = tails.filter { $0 == own }.count > 1 ? result[index].id : own
            }
        }
        return result
    }

    nonisolated static func sortForDisplay(_ items: [LoginItem]) -> [LoginItem] {
        items.sorted { lhs, rhs in
            let lhsOrder = LoginItem.Kind.allCases.firstIndex(of: lhs.kind) ?? 0
            let rhsOrder = LoginItem.Kind.allCases.firstIndex(of: rhs.kind) ?? 0
            if lhsOrder != rhsOrder { return lhsOrder < rhsOrder }
            if lhs.owner != rhs.owner { return lhs.owner.localizedStandardCompare(rhs.owner) == .orderedAscending }
            if lhs.title != rhs.title { return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending }
            return lhs.tail.localizedStandardCompare(rhs.tail) == .orderedAscending
        }
    }

    /// 来源应用的路径：先认可执行文件所在的 .app（最外层那个），再按 plist 里登记的关联 bundle id 找
    nonisolated static func appPath(
        program: String?, bundleIDs: [String], resolveBundle: (String) -> String?
    ) -> String? {
        if let program, let bundle = outermostBundle(in: program),
           FileManager.default.fileExists(atPath: bundle) {
            return bundle
        }
        for bundleID in bundleIDs {
            if let path = resolveBundle(bundleID) { return path }
        }
        return nil
    }

    nonisolated static func ownerName(appPath: String?) -> String {
        guard let appPath else { return "" }
        let fallback = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
        return AppDisplayName.localized(bundlePath: appPath, fallback: fallback)
    }

    /// 配置文件写的是一个绝对路径、而文件已经不在了：launchd 加载得了，但每次都启动失败
    nonisolated static func programHasMoved(_ program: String) -> Bool {
        guard program.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: program)
    }

    /// 失效的配置文件能不能在这里移到废纸篓：只有用户自己的 LaunchAgents 目录里的。
    /// 系统目录、守护进程都要管理员密码，不该由这里动
    nonisolated static func trashable(_ plist: AgentPlist, home: String) -> Bool {
        plist.scope == .userAgent && isUnderHome(plist.path, home: home)
    }

    // MARK: launchctl 的输出

    /// `launchctl print` 里 `services` 那一块：每行「pid 上次退出码 Label」，制表符缩进
    nonisolated static func parseLaunchdServices(_ text: String, block: String) -> [String: ServiceState] {
        var result: [String: ServiceState] = [:]
        var inside = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = Substring(rawLine)
            if !inside {
                if line == "\t\(block) = {" { inside = true }
                continue
            }
            if line.hasPrefix("\t}") { break }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3, let pid = Int32(parts[0]) else { continue }
            let label = parts[2...].joined(separator: " ")
            result[label] = ServiceState(pid: pid == 0 ? nil : pid, lastExit: Int32(parts[1]))
        }
        return result
    }

    /// `launchctl print-disabled`：`"Label" => disabled` 的那些
    nonisolated static func parseDisabledLabels(_ text: String) -> Set<String> {
        var result = Set<String>()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\""), line.hasSuffix("=> disabled") else { continue }
            result.insert(String(line.dropFirst().prefix(while: { $0 != "\"" })))
        }
        return result
    }

    // MARK: 配置文件

    nonisolated static func agentDirectories(home: String) -> [(path: String, scope: AgentPlist.Scope)] {
        [
            (home + "/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .systemAgent),
            ("/Library/LaunchDaemons", .daemon),
        ]
    }

    nonisolated static func scanPlists(home: String) -> [AgentPlist] {
        var result: [AgentPlist] = []
        for directory in agentDirectories(home: home) {
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in children.sorted() where name.hasSuffix(".plist") {
                result.append(readPlist(path: directory.path + "/" + name, scope: directory.scope))
            }
        }
        return result
    }

    nonisolated static func readPlist(path: String, scope: AgentPlist.Scope) -> AgentPlist {
        var plist = AgentPlist(
            scope: scope, path: path, label: nil, program: nil, arguments: [],
            triggers: [], associatedBundleIDs: [], isDisabled: false, problem: nil
        )
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            plist.problem = "读不了"
            return plist
        }
        guard !data.isEmpty else {
            plist.problem = "是空的"
            return plist
        }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            plist.problem = "不是有效的配置文件"
            return plist
        }
        if dict.isEmpty {
            // Google 的更新器卸载后留下的是 `{}`：文件不空，内容是空的
            plist.problem = "是空的"
            return plist
        }
        plist.label = (dict["Label"] as? String)?.trimmingCharacters(in: .whitespaces)
        guard let label = plist.label, !label.isEmpty else {
            plist.label = nil
            plist.problem = "没有 Label"
            return plist
        }
        plist.isDisabled = (dict["Disabled"] as? Bool) ?? false
        plist.associatedBundleIDs = dict["AssociatedBundleIdentifiers"] as? [String] ?? []

        var arguments = dict["ProgramArguments"] as? [String] ?? []
        if let program = dict["Program"] as? String, !program.isEmpty {
            // 写了 Program 就不看 ProgramArguments 了（launchd 也是这个规矩）
            plist.program = program
            arguments = []
        } else if let first = arguments.first {
            arguments.removeFirst()
            plist.program = first
        } else if let bundleProgram = dict["BundleProgram"] as? String, !bundleProgram.isEmpty {
            plist.program = bundleProgram
        } else {
            plist.problem = "没有写要运行什么"
            return plist
        }
        plist.arguments = arguments

        var triggers: [String] = []
        if (dict["RunAtLoad"] as? Bool) == true { triggers.append("登录时启动") }
        if let keepAlive = dict["KeepAlive"] {
            if let flag = keepAlive as? Bool, flag { triggers.append("常驻") }
            if let conditions = keepAlive as? [String: Any], !conditions.isEmpty { triggers.append("常驻") }
        }
        if let interval = dict["StartInterval"] as? NSNumber, interval.doubleValue > 0 {
            let seconds = interval.doubleValue
            triggers.append(seconds.truncatingRemainder(dividingBy: 60) == 0
                ? "每 \(Int(seconds / 60)) 分钟定时"
                : "每 \(Int(seconds)) 秒定时")
        }
        if dict["StartCalendarInterval"] != nil { triggers.append("定时") }
        if let paths = dict["WatchPaths"] as? [String], !paths.isEmpty { triggers.append("监听路径") }
        plist.triggers = triggers
        return plist
    }

    /// 可执行文件所在的 .app（最外层那个）：嵌在应用里的帮助程序也认得出来源
    nonisolated static func outermostBundle(in executable: String) -> String? {
        guard executable.hasPrefix("/") else { return nil }
        var prefix = ""
        for part in executable.split(separator: "/", omittingEmptySubsequences: true) {
            prefix += "/" + part
            if part.hasSuffix(".app") { return prefix }
        }
        return nil
    }

    nonisolated static func executableText(_ plist: AgentPlist, home: String) -> String {
        guard let program = plist.program else { return "" }
        let text = plist.arguments.isEmpty ? program : program + " " + plist.arguments.joined(separator: " ")
        return abbreviateHome(text, home: home)
    }

    nonisolated static func isUnderHome(_ path: String, home: String) -> Bool {
        path.hasPrefix(home + "/")
    }

    nonisolated static func abbreviateHome(_ path: String, home: String) -> String {
        path.hasPrefix(home + "/") ? "~/" + path.dropFirst(home.count + 1) : path
    }

    nonisolated static func expandHome(_ path: String) -> String {
        guard path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/" + path.dropFirst(2)
    }

    // MARK: 动作

    /// 停用 / 恢复用户会话里的 LaunchAgent，返回没成的（项目 id → 原因）。只认能在这里改、
    /// Label 字符正常的项目；别的（登录时打开的应用、系统级守护进程、坏文件）一律不动
    nonisolated static func setEnabled(_ enabled: Bool, items: [LoginItem]) async -> [String: String] {
        let uid = Int32(getuid())
        var failures: [String: String] = [:]
        for item in items {
            if let reason = await setEnabled(enabled, item: item, uid: uid) {
                failures[item.id] = reason
            }
        }
        return failures
    }

    nonisolated private static func setEnabled(_ enabled: Bool, item: LoginItem, uid: Int32) async -> String? {
        guard let label = launchdLabel(for: item), let plistPath = item.plistPath else {
            return "只能到系统设置里改"
        }
        let domain = "gui/\(uid)"
        if !enabled {
            // 先记下「不再启动」，再收掉此刻在跑的（没在跑时 bootout 报找不到，不算失败）
            guard await run(launchctl, ["disable", "\(domain)/\(label)"])?.status == 0 else {
                return "launchctl disable 没成功"
            }
            _ = await run(launchctl, ["bootout", "\(domain)/\(label)"])
            return nil
        }
        guard await run(launchctl, ["enable", "\(domain)/\(label)"])?.status == 0 else {
            return "launchctl enable 没成功"
        }
        // 配置文件已经不在了就只解除停用，不加回去
        let absolute = expandHome(plistPath)
        guard FileManager.default.fileExists(atPath: absolute) else { return nil }
        let boot = await run(launchctl, ["bootstrap", domain, absolute])
        if boot?.status == 0 { return nil }
        // 已经加载着的话 bootstrap 会报错，但这时候它确实是加载着的
        let loaded = await run(launchctl, ["print", "\(domain)/\(label)"])
        return loaded?.status == 0 ? nil : "launchctl bootstrap 没成功"
    }

    /// 失效的配置文件移到废纸篓（可找回）。只认用户 LaunchAgents 目录里标记为可移的
    nonisolated static func trashBroken(_ item: LoginItem) async -> [String] {
        guard item.canTrash, let plistPath = item.plistPath else {
            return ["\(item.title)（这一项不能在这里移到废纸篓）"]
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let url = URL(fileURLWithPath: expandHome(plistPath))
        guard url.path.hasPrefix(home + "/Library/LaunchAgents/") else {
            return ["\(item.title)（这一项不能在这里移到废纸篓）"]
        }
        let outcome = await TrashRecycler.recycle([url])
        return outcome.failed.map { _ in "\(item.title)（没能移到废纸篓）" }
    }

    // MARK: 命令

    /// 跑一条命令拿输出；跑不起来是 nil。超过时限先终止、再过两秒强杀——launchctl 平时
    /// 几毫秒，卡住时不能让这一页一直转。输出边跑边收：system 域的清单有一千多行，
    /// 等它退出再读会有把管道写满的风险
    nonisolated static func run(
        _ launchPath: String, _ arguments: [String], timeout: TimeInterval = 8
    ) async -> (status: Int32, output: String, error: String)? {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launchPath)
            process.arguments = arguments
            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            let out = OutputCollector()
            let err = OutputCollector()
            outPipe.fileHandleForReading.readabilityHandler = { out.append($0.availableData) }
            errPipe.fileHandleForReading.readabilityHandler = { err.append($0.availableData) }
            do {
                try process.run()
            } catch {
                return nil
            }
            let killer = Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, process.isRunning else { return }
                process.terminate()
                try? await Task.sleep(for: .seconds(2))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
            killer.cancel()
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            // 进程退出后管道里可能还剩没回调完的尾巴：摘掉回调自己读到 EOF
            out.append(outPipe.fileHandleForReading.readDataToEndOfFile())
            err.append(errPipe.fileHandleForReading.readDataToEndOfFile())
            return (process.terminationStatus, out.text, err.text)
        }.value
    }

    /// 输出收集器：readabilityHandler 在后台队列上回调
    private final class OutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }
}

// MARK: - 页面状态

@MainActor
final class LoginItemsStore: ObservableObject {
    @Published private(set) var items: [LoginItem] = []
    @Published private(set) var loadedAt: Date?
    /// 第一次读：列表还没有东西，转圈
    @Published private(set) var isLoading = false
    /// 停用 / 恢复 / 移到废纸篓进行中
    @Published private(set) var isWorking = false
    /// 最近一次动作的结果
    @Published private(set) var result: LoginItemResult?

    private var loadTask: Task<Void, Never>?

    /// 进页面时调：第一次转圈读；之后静默刷新（列表照常显示，读完了原地更新），
    /// 30 秒内进进出出不重复读
    func loadIfNeeded() {
        guard loadTask == nil else { return }
        if let loadedAt, Date().timeIntervalSince(loadedAt) <= 30 { return }
        reload()
    }

    /// 「重新检测」
    func load(force: Bool) {
        reload()
    }

    /// 把最近一次动作的结果收起来
    func clearResult() {
        result = nil
    }

    private func reload() {
        loadTask?.cancel()
        let showsSpinner = loadedAt == nil
        isLoading = showsSpinner
        loadTask = Task { [weak self] in
            let items = await LoginItemsReader.read()
            guard let self, !Task.isCancelled else { return }
            self.items = items
            self.loadedAt = Date()
            self.isLoading = false
            self.loadTask = nil
        }
    }

    /// 批量或单个停用 / 恢复。只挑能在这里改的；先按结果改这一行，再原地重读一遍
    func setEnabled(_ enabled: Bool, for targets: [LoginItem]) {
        let safe = targets.filter { $0.canToggle && LoginItemsReader.launchdLabel(for: $0) != nil }
        guard !safe.isEmpty, !isWorking else { return }
        isWorking = true
        Task {
            let failed = await LoginItemsReader.setEnabled(enabled, items: safe)
            apply(enabled, to: safe.filter { failed[$0.id] == nil })
            result = LoginItemResult(
                message: enabled
                    ? "已恢复 \(safe.count - failed.count) 个启动项"
                    : "已停用 \(safe.count - failed.count) 个启动项",
                failures: safe.compactMap { item in failed[item.id].map { "\(item.title)（\($0)）" } }
            )
            isWorking = false
            reload()
        }
    }

    /// 动作成了的行先按结果改掉，列表不用等重读完才变——否则点完「停用」那行还写着「运行中」
    private func apply(_ enabled: Bool, to targets: [LoginItem]) {
        let ids = Set(targets.map(\.id))
        items = items.map { item in
            guard ids.contains(item.id) else { return item }
            var copy = item
            copy.isEnabled = enabled
            if !enabled {
                copy.pid = nil
                copy.memoryBytes = nil
                copy.startedAt = nil
            }
            return copy
        }
    }

    func moveToTrash(_ item: LoginItem) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let failures = await LoginItemsReader.trashBroken(item)
            result = LoginItemResult(
                message: failures.isEmpty ? "已移到废纸篓，可随时找回" : "没能移到废纸篓",
                failures: failures
            )
            isWorking = false
            reload()
        }
    }

    /// 配置文件优先，没有就定位来源应用
    func reveal(_ item: LoginItem) {
        let path = item.plistPath.map(LoginItemsReader.expandHome) ?? item.appPath
        guard let path, FileManager.default.fileExists(atPath: path) else {
            result = LoginItemResult(message: "找不到文件", failures: [item.title])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
