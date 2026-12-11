import AppKit
import Combine
import Foundation

/// 启动台视图模型：统一搜索应用 + 命令，拼音/首字母匹配，frecency 排序。
@MainActor
final class LauncherViewModel: ObservableObject {
    /// 统一结果条目
    enum Item: Identifiable, Hashable {
        case app(AppIndex.Entry)
        case command(CommandRegistry.Command)
        case file(FileSearchProvider.FileHit)
        case webSearch(String)
        /// 插件（keyword = 命中的触发词，payload = keyword 空格后的参数）
        case plugin(InstalledPlugin, keyword: String, payload: String)

        var id: String {
            switch self {
            case .app(let entry): return "app:" + entry.bundleID
            case .command(let command): return "cmd:" + command.id
            case .file(let hit): return "file:" + hit.path
            case .webSearch(let query): return "web:" + query
            case .plugin(let plugin, _, let payload): return "plugin:\(plugin.id):\(payload)"
            }
        }

        var title: String {
            switch self {
            case .app(let entry): return entry.name
            case .command(let command): return command.title
            case .file(let hit): return hit.name
            case .webSearch(let query): return "网页搜索「\(query)」"
            case .plugin(let plugin, _, let payload):
                return payload.isEmpty ? plugin.name : "\(plugin.name)：\(payload)"
            }
        }

        var subtitle: String {
            switch self {
            case .app: return "应用"
            case .command(let command): return command.subtitle
            case .file(let hit): return (hit.isDirectory ? "文件夹 · " : "文件 · ") + hit.path
            case .webSearch: return "用默认搜索引擎打开"
            case .plugin(let plugin, let keyword, _):
                let label = keyword.isEmpty ? (plugin.manifest.keywords.first ?? "") : keyword
                return "插件\(label.isEmpty ? "" : " · \(label)")\(plugin.isDev ? " · 开发" : "")"
            }
        }
    }

    @Published var query = ""
    /// 打开重置信号（模块 show() 时 +1，视图据此收起展开态）
    @Published var resetToken = 0
    /// 焦点请求信号（每次呼出 +1）：视图把焦点交还搜索框——恢复插件态
    /// 时页面可能在 WebView 里持有焦点，⌥Space 后直接打字会落错地方
    @Published var focusRequestToken = 0
    /// 本次显示以来指针是否移动过（面板可能弹在静止光标下方，
    /// onHover 会误报一次进入事件，用它门闸“悬停自动展开”）
    /// 面板呼出时的光标位置（屏幕坐标），配合 pointerReallyMoved 做防误报门闸
    var initialMouseLocation: NSPoint?

    /// 指针自面板呼出后是否真实移动过（距初始位置 > 6pt）。
    /// 不依赖 mouseMoved 事件监听——nonactivating 面板默认不接收移动事件，
    /// 光标在面板内移动时监听收不到，门闸会永远不放行（只能点击展开）。
    var pointerReallyMoved: Bool {
        guard let initial = initialMouseLocation else { return true }
        let now = NSEvent.mouseLocation
        return hypot(now.x - initial.x, now.y - initial.y) > 6
    }
    @Published private(set) var results: [Item] = []
    @Published var selectedIndex = 0
    /// 插件态：接管面板的插件（nil = 普通启动台）。输入条保留为 query
    /// 来源，结果区由 PluginRunnerView 顶替
    @Published var activePlugin: InstalledPlugin?
    /// 触发本插件的关键字（如 "json"）：随 query 推给插件页，多工具插件
    /// 据此直达对应 Tab；空 = 按名称/拼音进入，无指定工具
    @Published private(set) var activeKeyword = ""
    /// 插件请求的面板宽度（manifest.window.width 或 setWindowSize；
    /// 启动台据此自适应，按屏幕可视区 clamp）
    @Published private(set) var pluginPanelWidth: CGFloat = 680

    /// 插件更新面板宽度（imac.setWindowSize 或 manifest 声明）
    func updatePluginPanelWidth(_ width: CGFloat) {
        let maxWidth = (NSScreen.main?.visibleFrame.width ?? 1440) - 60
        pluginPanelWidth = min(max(width, 480), maxWidth)
    }

    /// 网格列数（小尺寸卡片，导航 ↑↓ 步进用）
    static let columnsPerRow = 7

    // MARK: - 分区数据源（紧凑/展开态）

    /// 最近使用（默认 2 行 × 7 列）：frecency 优先，不足用高频应用补齐
    var recentItems: [Item] {
        let limit = Self.columnsPerRow * 2
        let recent = frecency.recentIDs(limit: limit)
        let byID = Dictionary(uniqueKeysWithValues: appIndex.entries.map { ($0.bundleID, $0) })
        var items = recent.compactMap { byID[$0].map(Item.app) }
        if items.count < limit {
            let rest = appIndex.entries
                .filter { !recent.contains($0.bundleID) }
                .sorted { frecency.score(id: $0.bundleID) > frecency.score(id: $1.bundleID) }
            items.append(contentsOf: rest.prefix(limit - items.count).map(Item.app))
        }
        return items
    }

    /// 全部应用（frecency 排序，展开态滚动浏览）
    var allAppItems: [Item] {
        appIndex.entries
            .sorted { frecency.score(id: $0.bundleID) > frecency.score(id: $1.bundleID) }
            .map(Item.app)
    }

    /// 命令面板（展开态独立分区）
    var commandItems: [Item] {
        // 与插件同名的命令不进命令分区：插件分区里已经有同名的那块磁贴
        let aliases = PluginStore.shared.aliasCommandIDs
        return commands.commands
            .filter { aliases.isEmpty || !aliases.contains($0.id) }
            .map(Item.command)
    }

    /// 启用中的插件（展开态独立分区；搜索态由 search() 按分数混排）
    var pluginItems: [Item] {
        guard PluginStore.shared.moduleEnabled else { return [] }
        return PluginStore.shared.plugins
            .filter { PluginStore.shared.isPluginEnabled($0) }
            .map { Item.plugin($0, keyword: "", payload: "") }
    }

    private let appIndex: AppIndex
    private let commands: CommandRegistry
    private let frecency: FrecencyStore
    let fileSearch = FileSearchProvider()
    private var cancellables: Set<AnyCancellable> = []

    var onDismiss: (() -> Void)?

    init(
        appIndex: AppIndex,
        commands: CommandRegistry? = nil,
        frecency: FrecencyStore? = nil
    ) {
        self.appIndex = appIndex
        // 默认参数不能引用 MainActor 单例，用 nil 兜底在隔离体内解析
        let registry = commands ?? CommandRegistry.shared
        self.commands = registry
        self.frecency = frecency ?? FrecencyStore.shared

        appIndex.$entries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshForBackgroundChange() }
            .store(in: &cancellables)

        registry.$commands
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshForBackgroundChange() }
            .store(in: &cancellables)

        // 插件变化 → 搜索结果跟随。订阅 objectWillChange 而非 $plugins：
        // 单插件启停只动 UserDefaults 标志、不改列表，也要让结果刷新
        PluginStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshForBackgroundChange() }
            .store(in: &cancellables)

        // 文件结果是异步到的：Spotlight 查完把命中写进 results，得有人叫
        // 列表重排——不然只有再敲一个字符时才会带出上一次查询的结果
        fileSearch.$results
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshForBackgroundChange() }
            .store(in: &cancellables)

        refresh()
    }

    /// 面板展开态（键盘导航域跟随：默认态=最近使用可见项，展开态=全部
    /// 应用+命令可见项）。否则方向键在"看不见的列表"里移动，回车启动
    /// 的不是眼前高亮的应用
    private(set) var expandedMode = false

    func setExpanded(_ on: Bool) {
        guard expandedMode != on else { return }
        expandedMode = on
        selectedIndex = 0 // 域切换：旧 index 在新列表里无意义
        refresh()
    }

    #if DEBUG
    /// 自检期间钉住的条目（imac://launcher-debugcards）：面板照常呼出，列表内容换成它。
    /// 配色 / 图标这类纯视觉的改动要在真实窗口里看像素，又不能往用户正在用的窗口里
    /// 投真实鼠标键盘。每次呼出面板都会清掉，不会留到用户的下一次使用里
    private var debugCards: [Item]?

    /// 把一组条目钉进列表（见 debugCards）
    func debugPin(_ items: [Item]) {
        debugCards = items
        query = ""
        selectedIndex = 0
        refresh()
    }

    /// 自检探针（imac://launcher-debugsearch?q=… 用）：拿临时视图模型按原样搜一次，
    /// 回前几条结果的标题——验证新入口搜得到，不用往用户的面板里打字
    static func debugSearchProbe(_ query: String, limit: Int = 6) -> [String] {
        let probe = LauncherViewModel(
            appIndex: AppIndex.shared,
            commands: CommandRegistry.shared,
            frecency: FrecencyStore.shared
        )
        return probe.search(query).prefix(limit).map(\.title)
    }

    /// 自检探针（imac://plugins-debugstate 用）：每个启用中的插件拿自己名字的前三个字
    /// 搜一次，和插件同名的结果只能有一块——单工具插件的命令跟插件同名，去重没生效
    /// 就会出两块。拿一个临时的视图模型跑，不动面板自己那份的状态
    static func debugAliasProbe(_ plugins: [InstalledPlugin]) -> String {
        let probe = LauncherViewModel(
            appIndex: AppIndex.shared,
            commands: CommandRegistry.shared,
            frecency: FrecencyStore.shared
        )
        var singles = 0
        var duplicates: [String] = []
        for plugin in plugins {
            let prefix = String(plugin.name.prefix(3)).lowercased()
            let hits = probe.search(prefix).filter { item in
                switch item {
                case .file, .webSearch: return false
                default: return item.title.caseInsensitiveCompare(plugin.name) == .orderedSame
                }
            }
            if hits.count == 1 { singles += 1 } else { duplicates.append("\(plugin.name)×\(hits.count)") }
        }
        return "launcher=\(singles)/\(plugins.count)"
            + (duplicates.isEmpty ? "" : " dup=" + duplicates.joined(separator: ","))
    }
    #endif

    /// 面板每次呼出的显式重置。VM 与面板窗口常驻复用、SwiftUI 视图树
    /// 不销毁（onAppear 只在首次跑）——上次会话的 expandedMode/query
    /// 会残留，视图显示"最近使用"网格而键盘域还是上次的"全部应用"，
    /// 高亮 A 回车启动 B 的根源
    func resetForAppearance() {
        expandedMode = false
        activePlugin = nil
        #if DEBUG
        debugCards = nil
        #endif
        // 插件态的宽度/关键字必须一并复位：点面板外关闭不会走
        // exitPluginMode，残留的 900 宽会让下次呼出的启动台"变大"
        activeKeyword = ""
        pluginPanelWidth = 680
        query = ""
        fileSearch.cancel()
        refresh()
        selectedIndex = 0
    }

    /// 展开态分区视图源（与键盘域 results 同一切片，顺序严格一致）
    var resultApps: [Item] {
        results.filter { item in
            if case .app = item { return true }
            return false
        }
    }

    var resultPlugins: [Item] {
        results.filter { item in
            if case .plugin = item { return true }
            return false
        }
    }

    var resultCommands: [Item] {
        results.filter { item in
            if case .command = item { return true }
            return false
        }
    }

    func refresh() {
        rebuildResults(rerunFileSearch: true)
    }

    /// 后台变化后的重排：Spotlight 查询不重发（文件结果到达本身就会走到这里，
    /// 重发就成了自己触发自己的循环），选中项按 id 跟着原来那条走——
    /// 文件结果比按键晚到几百毫秒，那时用户可能已经用方向键挪过选中
    private func refreshForBackgroundChange() {
        guard activePlugin == nil else { return }
        let previousID = selectedItem?.id
        rebuildResults(rerunFileSearch: false)
        if let previousID, let index = results.firstIndex(where: { $0.id == previousID }) {
            selectedIndex = index
        }
    }

    private func rebuildResults(rerunFileSearch: Bool) {
        // 插件态不跑搜索（结果区被插件页面顶替，输入由 runner 转发）
        guard activePlugin == nil else { return }
        #if DEBUG
        // 自检钉住了条目：不搜索、不出文件结果，列表里只有钉进去的那几张
        if let debugCards {
            results = debugCards
            selectedIndex = min(selectedIndex, max(results.count - 1, 0))
            return
        }
        #endif
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            fileSearch.cancel()
            // 键盘域 = 当前界面可见项：默认态只有最近使用网格；
            // 展开态是全部应用 + 插件 + 命令分区
            results = expandedMode ? (allAppItems + pluginItems + commandItems) : recentItems
            selectedIndex = min(selectedIndex, max(results.count - 1, 0))
        } else {
            if rerunFileSearch {
                fileSearch.search(trimmed)
            }
            results = search(trimmed.lowercased())
            selectedIndex = 0 // 新搜索：从头选起
        }
    }

    // MARK: - 搜索与打分

    private func search(_ query: String) -> [Item] {
        struct Scored {
            let item: Item
            let score: Double
        }
        var scored: [Scored] = []

        for entry in appIndex.entries {
            // 一个应用可能有中英两个名字（微信 / WeChat），任一名字命中即可
            let base = entry.searchNames
                .map { matchScore(query: query, name: $0, keywords: []) }
                .max() ?? 0
            // 有查询时必须真实匹配（frecency 只做排序加权，不能把 0 匹配的
            // 最近使用 app 混进结果——否则搜「qq」会带出 IDEA/Xcode）
            guard query.isEmpty || base > 0 else { continue }
            scored.append(Scored(item: .app(entry), score: base + frecency.score(id: entry.bundleID)))
        }

        for command in commands.commands {
            let base = matchScore(query: query, name: searchName(for: command.title), keywords: command.keywords)
            guard query.isEmpty || base > 0 else { continue }
            scored.append(Scored(item: .command(command), score: base))
        }

        // 文件结果（Spotlight，固定次级权重）。Spotlight 是异步的，results
        // 里可能还是上一次查询的命中——只留名字里确实含当前查询词的
        for hit in fileSearch.results
        where hit.name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            scored.append(Scored(item: .file(hit), score: 45))
        }

        // 这次搜索结果里，与所属插件同名的命令（单工具插件：那条命令就是插件
        // 整体入口）。先记下来，下面出插件条目时据此去重
        var matchedAliases = Set<String>()
        for case .command(let command) in scored.map(\.item)
        where PluginStore.shared.aliasCommandIDs.contains(command.id) {
            matchedAliases.insert(command.id)
        }

        // 插件（总开关开启才有列表）：keyword + 空格 = 带参直达（uTools
        // 语法，最高优先）；否则按名称/关键字/拼音常规匹配
        if PluginStore.shared.moduleEnabled {
            for plugin in PluginStore.shared.plugins where PluginStore.shared.isPluginEnabled(plugin) {
                if let direct = pluginDirectPayload(query: query, plugin: plugin) {
                    scored.append(Scored(
                        item: .plugin(plugin, keyword: direct.keyword, payload: direct.payload),
                        score: 97
                    ))
                    continue
                }
                let base = matchScore(
                    query: query,
                    name: searchName(for: plugin.name),
                    keywords: plugin.manifest.keywords
                )
                guard base > 0 else { continue }
                // 同名命令这次也命中了 → 只留命令那一条。不分整词还是前缀 /
                // 子串命中：两块磁贴同名同图标，用户分不出彼此（只在整词命中时
                // 去重的话，搜「hos」出两块「Hosts 管理」，搜「hosts」才只剩一块）
                if !matchedAliases.isEmpty,
                   matchedAliases.contains(where: { $0.hasPrefix("plugin.\(plugin.id).") }) {
                    continue
                }
                // 整词等于某关键字（多工具插件如 dev 的 json/b64）→ 带上
                // 关键字直达对应工具
                let matchedKeyword = plugin.manifest.keywords
                    .first { $0.lowercased() == query } ?? ""
                // 该查询已被插件声明的某个命令入口（如"JSON"工具）精确命中
                // → 只留命令那一条，不再重复出插件整体条目
                if !matchedKeyword.isEmpty,
                   plugin.manifest.commands.contains(where: { spec in
                       spec.keywords.contains { $0.lowercased() == query }
                           || spec.keyword?.lowercased() == query
                           || spec.title.lowercased() == query
                   }) {
                    continue
                }
                scored.append(Scored(
                    item: .plugin(plugin, keyword: matchedKeyword, payload: ""),
                    score: base + 2
                ))
            }
        }

        return scored
            .sorted { $0.score > $1.score }
            .prefix(30)
            .map(\.item)
            + [.webSearch(query)] // 网页搜索恒为最后一项
    }

    /// keyword>query 直达判定："json {…}" 且 json 是该插件关键字（或插件
    /// 名）→ 返回命中的关键字与空格后的参数；不满足返回 nil
    private func pluginDirectPayload(
        query: String,
        plugin: InstalledPlugin
    ) -> (keyword: String, payload: String)? {
        guard let firstSpace = query.firstIndex(of: " ") else { return nil }
        let head = String(query[query.startIndex..<firstSpace]).lowercased()
        let payload = String(query[query.index(after: firstSpace)...])
            .trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty else { return nil }
        if let keyword = plugin.manifest.keywords.first(where: { $0.lowercased() == head }) {
            return (keyword, payload)
        }
        if plugin.name.lowercased() == head {
            return ("", payload)
        }
        return nil
    }

    /// 命令标题 / 插件名的搜索形态，按原文缓存：标题是有限集合，而每次按键
    /// 都要对全部条目各做三遍 CFStringTransform（80 条命令约 3.7ms）
    private var searchNameCache: [String: LauncherSearchName] = [:]

    private func searchName(for text: String) -> LauncherSearchName {
        if let cached = searchNameCache[text] { return cached }
        // 标题理论上都是固定文案；万一有条目拿不断变化的文字当标题，
        // 缓存也不至于无限涨
        if searchNameCache.count > 2000 { searchNameCache.removeAll() }
        let name = LauncherSearchName(text: text)
        searchNameCache[text] = name
        return name
    }

    private func matchScore(query: String, name: LauncherSearchName, keywords: [String]) -> Double {
        matchScore(query: query, name: name.text, pinyinFull: name.pinyinFull,
                   pinyinInitials: name.pinyinInitials, acronym: name.acronym, keywords: keywords)
    }

    private func matchScore(
        query: String,
        name: String,
        pinyinFull: String,
        pinyinInitials: String,
        acronym: String,
        keywords: [String]
    ) -> Double {
        let lowerName = name.lowercased()
        var score = 0.0

        if lowerName.hasPrefix(query) {
            score = max(score, 100)
        } else if lowerName.contains(query) {
            score = max(score, 60)
        }

        if pinyinInitials.hasPrefix(query) {
            score = max(score, 90) // wx → 微信
        } else if pinyinInitials.contains(query) {
            score = max(score, 50)
        } else if query.count >= 2, Self.isSubsequence(query, of: pinyinInitials) {
            score = max(score, 45) // qw → 企业微信(qywx)：首字母按序命中
        }

        if pinyinFull.contains(query) {
            score = max(score, 55) // weixin → 微信
        }

        // 英文名按序子串（≥3 字符，忽略空格）：vscode → Visual Studio Code、
        // gchrome → Google Chrome。排在最低一档——宁可多给一条候选，也不能
        // 压过正经的名字命中；两字符的查询几乎谁都能命中，不做
        if query.count >= 3,
           Self.isSubsequence(query, of: lowerName.replacingOccurrences(of: " ", with: "")) {
            score = max(score, 35)
        }

        // 英文缩写：dsh → DeepSeek Harness、idbl → iDBLink。词首字母只取到
        // 空格边界（"DeepSeek Harness" 仅 "dh"），驼峰词内的首字母补上
        if acronym.hasPrefix(query) {
            score = max(score, 88)
        } else if query.count >= 2, acronym.contains(query) {
            score = max(score, 48)
        }

        for keyword in keywords where keyword.lowercased().hasPrefix(query) {
            score = max(score, 70)
        }

        return score
    }

    /// 有序子序列匹配："qw" 命中 "qywx"（q 之后按顺序出现 w，中间可跳过字符）。
    /// 首字母缩写输入的常见形态——用户记得头两个字母但记不全。
    private static func isSubsequence(_ query: String, of target: String) -> Bool {
        var index = target.startIndex
        for char in query {
            while index < target.endIndex, target[index] != char {
                index = target.index(after: index)
            }
            guard index < target.endIndex else { return false }
            index = target.index(after: index)
        }
        return !query.isEmpty
    }

    // MARK: - 动作

    var selectedItem: Item? {
        guard results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + results.count) % results.count
    }

    func moveVertically(_ delta: Int) {
        let target = selectedIndex + delta * Self.columnsPerRow
        if results.indices.contains(target) {
            selectedIndex = target
        }
    }

    func openSelected() {
        guard let item = selectedItem else { return }
        openItem(item)
    }

    /// 打开任意条目（展开态网格不经过 selectedIndex）
    func openItem(_ item: Item) {
        #if DEBUG
        // 自检钉住的条目不是给用户点的：这期间落在面板上的回车 / 点击一律不执行
        guard debugCards == nil else { return }
        #endif
        switch item {
        case .app(let entry):
            frecency.record(id: entry.bundleID)
            let configuration = NSWorkspace.OpenConfiguration()
            Task {
                do {
                    _ = try await NSWorkspace.shared.openApplication(
                        at: entry.url,
                        configuration: configuration
                    )
                } catch {
                    // 面板此时已经收起：不吭声的话就是「按了回车什么都没发生」
                    Self.showOpenError(name: entry.name, reason: error.localizedDescription)
                }
            }
        case .command(let command):
            command.action()
            // 命令可能打开了插件态（如"JSON 工具"）：面板要保持打开，
            // 不能走下面的 onDismiss（否则刚进去就被关掉）
            if activePlugin != nil { return }
        case .file(let hit):
            if !NSWorkspace.shared.open(URL(fileURLWithPath: hit.path)) {
                Self.showOpenError(name: hit.name, reason: "文件可能已被移走，或没有能打开它的应用。")
            }
        case .webSearch(let text):
            if let url = Self.webSearchURL(for: text) {
                NSWorkspace.shared.open(url)
            }
        case .plugin(let plugin, let keyword, let payload):
            // 插件态接管面板：不触发 onDismiss（面板保持打开）
            enterPlugin(plugin, keyword: keyword, query: payload)
            return
        }
        onDismiss?()
    }

    /// 点击卡片：选中态同步到被点的那条，再打开。下标按 id 现找——列表是
    /// 异步刷新的，卡片闭包里捕获的旧下标可能已经指向别的条目
    func openItemFromTap(_ item: Item) {
        if let index = results.firstIndex(where: { $0.id == item.id }) {
            selectedIndex = index
        }
        openItem(item)
    }

    /// 网页搜索链接。查询词要按「一个完整的查询参数」转义：直接拼
    /// urlQueryAllowed 的结果不行——`+`、`&` 原样留着，搜「c++」会被
    /// 搜索引擎当成空格，搜「a&b」会被拆成两个参数
    static func webSearchURL(for text: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: text)]
        // URLComponents 把「+」当成查询串里的合法字符原样留着（`&` 它会处理），
        // 而表单语义里 + 就是空格——搜「c++」得再补一刀
        if let encoded = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        return components?.url
    }

    /// 打开失败的提示。菜单栏 app 不在前台，得先把自己拉到前台，弹窗才看得见
    private static func showOpenError(name: String, reason: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "无法打开「\(name)」"
        alert.informativeText = reason
        alert.alertStyle = .informational
        alert.runModal()
    }

    /// 应用是否正在运行（右键菜单据此决定要不要给「退出」）
    static func isAppRunning(bundleID: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }

    /// 右键「退出」：等同 ⌘Q，应用照常有机会询问是否保存
    static func quitApp(bundleID: String) {
        NSWorkspace.shared.runningApplications
            .first { $0.bundleIdentifier == bundleID }?
            .terminate()
    }

    /// 「显示简介」：Finder 的简介窗口没有公开 API，只能走 AppleScript（首次
    /// 会弹一次「控制 Finder」的授权）。AppleScript 是同步调用，放后台线程，
    /// 免得 Finder 响应慢时卡住主线程；没成功就退回在 Finder 中显示
    static func showInfoInFinder(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            var opened = false
            autoreleasepool {
                let escaped = url.path
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let source = "tell application \"Finder\"\nopen information window of (POSIX file \"\(escaped)\" as alias)\nend tell"
                var error: NSDictionary?
                opened = NSAppleScript(source: source)?.executeAndReturnError(&error) != nil
            }
            if !opened {
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    // MARK: - 插件态（uTools 式：输入条保留为 query 源，结果区换插件页）

    func enterPlugin(_ plugin: InstalledPlugin, keyword: String, query payload: String) {
        guard PluginStore.shared.moduleEnabled,
              PluginStore.shared.isPluginEnabled(plugin) else { return }
        // 版本协商：插件要求的 API 比宿主新 → 拒绝打开并说明（一次性弹窗，
        // 避免插件在未知 API 上行为错乱）
        guard plugin.manifest.apiVersion <= PluginAPI.current else {
            let alert = NSAlert()
            alert.messageText = "无法打开「\(plugin.name)」"
            alert.informativeText = "该插件需要插件 API v\(plugin.manifest.apiVersion)，当前 iMac 为 v\(PluginAPI.current)。请升级 iMac 或插件。"
            alert.runModal()
            return
        }
        activePlugin = plugin
        activeKeyword = keyword
        // 尺寸取插件声明（缺省回 680），随后插件仍可 setWindowSize 动态改
        updatePluginPanelWidth(plugin.manifest.window?.width ?? 680)
        // 输入框换成参数原文：所见即所传（onChange 会推给插件页面）
        query = payload
    }

    /// 退出插件态回启动台列表（Esc / imac.outPlugin / 会话关闭共用）
    func exitPluginMode() {
        guard activePlugin != nil else { return }
        activePlugin = nil
        activeKeyword = ""
        pluginPanelWidth = 680
        query = ""
        refresh()
    }

    /// ⌘回车：在 Finder 中显示（应用/文件）
    func revealSelectedInFinder() {
        switch selectedItem {
        case .app(let entry):
            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            onDismiss?()
        case .file(let hit):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: hit.path)])
            onDismiss?()
        default:
            break
        }
    }

    // MARK: - 键盘处理（与剪贴板面板同思路）

    func handleEnter(command: Bool) {
        command ? revealSelectedInFinder() : openSelected()
    }
}
