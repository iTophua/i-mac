import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// 终端会话管理器：多标签 + 每标签可分屏（v1 最多两格），
/// 视图由 VM 持有——切换/隐藏不重启 shell（会话保活）。
@MainActor
final class TerminalSessionsViewModel: ObservableObject {
    enum SplitLayout {
        case single
        case sideBySide // ⌘D 左右
        case stacked    // ⇧⌘D 上下
    }

    /// shell 已退出（exit / 被 kill）：格子停在最后一屏，等用户重开或关闭
    enum PaneState: Equatable {
        case running
        case exited(Int32?)
    }

    struct Pane: Identifiable {
        let id = UUID()
        let view: LocalProcessTerminalView
        var state: PaneState = .running
    }

    struct Session: Identifiable {
        let id = UUID()
        var panes: [Pane]
        var layout: SplitLayout = .single
        var title: String
        var startedAt = Date()
    }

    @Published private(set) var sessions: [Session] = []
    @Published var selectedID: UUID? {
        // 查找条跟着当前标签走：换了标签就换搜索目标（关键词留着，重新搜一遍）
        didSet {
            if isSearching, oldValue != selectedID {
                retargetSearch()
            }
        }
    }
    /// ⌘F 查找（按容器）：关键词、当前位置 / 总数；搜索目标另记一个格子 id
    @Published var isSearching = false
    @Published var searchText = "" {
        didSet { scheduleSearch() }
    }
    @Published private(set) var searchIndex = 0
    @Published private(set) var searchTotal = 0
    /// 变一下就把焦点送回查找输入框（⌘F 在查找条已开着时按下的情形）
    @Published private(set) var searchFocusToken = 0
    private var searchPaneID: UUID?
    private var searchTask: Task<Void, Never>?
    /// 关键词改了但还没搜
    private var searchDirty = false
    private var lastSearchQuery = ""
    /// 「关掉查找条后把焦点还给终端」的凭证：期间又打开就不还
    private var searchFocusTicket = UUID()
    /// 已启动 shell 的 pane（惰性启动：视图首次挂载时才 startProcess，
    /// 见 startProcessIfNeeded）
    private(set) var startedPaneIDs: Set<UUID> = []
    /// shell 启动前收到的注入命令（SSH 直连/助手插入），按目标格子排队，该格的 shell
    /// 起来后按序补发。此前是整个 VM 一条队列，补发时发给「当时的当前标签」——
    /// 排队后切一下标签，ssh 命令就打进别的终端里了
    private var pendingCommands: [UUID: [String]] = [:]

    var currentSession: Session? {
        sessions.first { $0.id == selectedID }
    }

    var currentView: LocalProcessTerminalView? {
        currentSession?.panes.first?.view
    }

    var currentIndex: Int? {
        sessions.firstIndex { $0.id == selectedID }
    }

    init() {
        newSession()
    }

    @discardableResult
    func newSession() -> Session {
        let view = Self.makeTerminalView()
        let session = Session(panes: [Pane(view: view)], title: "zsh")
        sessions.append(session)
        selectedID = session.id
        focusCurrent()
        return session
    }

    // MARK: - 分屏

    /// ⌘D 左右分屏 / ⇧⌘D 上下分屏（v1 最多两格）
    func splitCurrent(stacked: Bool) {
        guard let index = currentIndex else { return }
        split(sessionIndex: index, stacked: stacked)
    }

    /// 右键菜单：按点击的终端视图定位分屏（不依赖键盘焦点）
    func split(at view: LocalProcessTerminalView, stacked: Bool) {
        guard let index = sessions.firstIndex(where: { session in
            session.panes.contains { $0.view === view }
        }) else { return }
        split(sessionIndex: index, stacked: stacked)
    }

    private func split(sessionIndex index: Int, stacked: Bool) {
        guard sessions[index].layout == .single, sessions[index].panes.count == 1 else {
            NSSound.beep() // 已分屏
            return
        }
        let pane = Pane(view: Self.makeTerminalView())
        sessions[index].panes.append(pane)
        sessions[index].layout = stacked ? .stacked : .sideBySide
        selectedID = sessions[index].id
        focusCurrent()
    }

    /// 焦点 pane（first responder 命中检测）。默认看 key 窗口；键盘命令把事件
    /// 自己的窗口传进来——抽屉是不激活面板，不依赖 NSApp.keyWindow 是否指向它
    func focusedPaneIndex(in window: NSWindow? = nil) -> Int? {
        guard let session = currentSession else { return nil }
        let responder = (window ?? NSApp.keyWindow)?.firstResponder
        guard let view = responder as? NSView else { return 0 }
        return session.panes.firstIndex { pane in
            view === pane.view || view.isDescendant(of: pane.view)
        } ?? 0
    }

    /// 键盘焦点所在的终端视图（跨标签；⌘C/⌘V 剪贴板路由用）
    func focusedPaneView(in window: NSWindow? = nil) -> LocalProcessTerminalView? {
        guard let responder = (window ?? NSApp.keyWindow)?.firstResponder as? NSView else { return nil }
        for session in sessions {
            for pane in session.panes
            where pane.view === responder || responder.isDescendant(of: pane.view) {
                return pane.view
            }
        }
        return nil
    }

    /// 包含指定终端视图的会话（右键菜单定位用）
    func session(containing view: LocalProcessTerminalView) -> Session? {
        sessions.first { $0.panes.contains { $0.view === view } }
    }

    /// ⌘W：分屏时关焦点格，单格时关标签
    func closeCurrent(in window: NSWindow? = nil) {
        guard let index = currentIndex else { return }
        if sessions[index].panes.count > 1 {
            let paneIndex = focusedPaneIndex(in: window) ?? sessions[index].panes.count - 1
            let pane = sessions[index].panes[paneIndex]
            pane.view.process?.terminate()
            sessions[index].panes.remove(at: paneIndex)
            sessions[index].layout = .single
            searchTargetRemoved(pane.id)
            focusCurrent()
            return
        }
        close(id: sessions[index].id)
    }

    /// 按视图关闭分屏格（右键菜单/格子关闭按钮）；最后一个格等价关闭标签
    func closePane(view: LocalProcessTerminalView) {
        guard let session = session(containing: view),
              let index = sessions.firstIndex(where: { $0.id == session.id })
        else { return }
        if session.panes.count > 1 {
            view.process?.terminate()
            if let paneIndex = sessions[index].panes.firstIndex(where: { $0.view === view }) {
                let removedID = sessions[index].panes[paneIndex].id
                sessions[index].panes.remove(at: paneIndex)
                sessions[index].layout = .single
                searchTargetRemoved(removedID)
            }
            selectedID = session.id
            focusCurrent()
        } else {
            close(id: session.id)
        }
    }

    // MARK: - 标签管理

    func close(id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions[index]
        sessions.remove(at: index)
        // 结束全部 pane 进程
        for pane in session.panes {
            pane.view.process?.terminate()
        }
        if selectedID == id, !sessions.isEmpty {
            selectedID = sessions[min(index, sessions.count - 1)].id
        }
        if sessions.isEmpty {
            newSession()
        }
    }

    func select(_ id: UUID) {
        selectedID = id
        focusCurrent()
    }

    /// 摘除当前会话（进程保活、视图不销毁）——「当前标签转独立窗口」
    /// 的迁移源。抽屉里只剩这一个标签时补一个新标签，抽屉不空转
    func takeCurrentSession() -> Session? {
        guard let index = currentIndex else { return nil }
        let session = sessions.remove(at: index)
        if sessions.isEmpty {
            newSession()
        } else {
            selectedID = sessions[min(index, sessions.count - 1)].id
            focusCurrent()
        }
        return session
    }

    /// 收编一个现成会话作为唯一内容（「当前标签转独立窗口」的目标窗口）。
    /// init 自建的空会话被替换——shell 惰性启动，它的视图没起过进程，无泄漏。
    /// 迁入会话的 pane 标记为已启动：shell 已在跑，重挂载时不能再次
    /// startProcess（会在同一视图上再起一个进程）
    func adopt(session: Session) {
        sessions = [session]
        startedPaneIDs.formUnion(session.panes.map(\.id))
        selectedID = session.id
        focusCurrent()
    }

    /// ⌘←/⌘→：上一个/下一个标签（循环）
    func selectNeighbor(_ delta: Int) {
        guard !sessions.isEmpty else { return }
        let index = currentIndex ?? 0
        let next = (index + delta + sessions.count) % sessions.count
        selectedID = sessions[next].id
        focusCurrent()
    }

    private func focusCurrent() {
        let views = currentSession?.panes.map(\.view) ?? []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            if let view = views.last ?? views.first {
                view.window?.makeFirstResponder(view)
            }
        }
    }

    func updateTitle(of id: UUID, title: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        sessions[index].title = String(cleaned.prefix(24))
    }

    // MARK: - 查找（⌘F）

    /// 当前搜索目标：用户在查找条开着时点进了当前标签的另一格，就以那一格为准；
    /// 否则是记录的那一格
    private var searchPaneView: LocalProcessTerminalView? {
        if let focused = focusedPaneView(),
           let session = currentSession,
           let pane = session.panes.first(where: { $0.view === focused }) {
            searchPaneID = pane.id
            return focused
        }
        return sessions.flatMap(\.panes).first { $0.id == searchPaneID }?.view
    }

    /// 「第几处 / 共几处」，给查找条显示
    var searchSummary: String {
        guard !searchText.isEmpty else { return "" }
        if searchTotal == 0 { return "无结果" }
        return searchTotal >= Self.searchCountLimit ? "\(searchIndex)/\(Self.searchCountLimit)+" : "\(searchIndex)/\(searchTotal)"
    }

    /// 计数上限：超过就显示「1000+」，不去数完
    static let searchCountLimit = 1000

    func beginSearch() {
        guard let session = currentSession else { return }
        let focused = focusedPaneView()
        guard let target = session.panes.first(where: { $0.view === focused }) ?? session.panes.first else { return }
        if isSearching {
            searchFocusToken &+= 1 // 已开着：焦点回输入框
            return
        }
        searchFocusTicket = UUID() // 作废「关掉后把焦点还给终端」的待办
        searchPaneID = target.id
        // 选区是一段单行短文本就拿它当关键词（macOS 查找惯例），否则沿用上次的关键词
        if let selected = target.view.getSelection(), !selected.isEmpty, !selected.contains("\n"), selected.count <= 200 {
            searchText = selected
        } else if !lastSearchQuery.isEmpty {
            searchText = lastSearchQuery
        }
        isSearching = true
        scheduleSearch()
    }

    /// Esc / 关闭按钮：清掉高亮，焦点还给终端
    func endSearch() {
        guard isSearching else { return }
        isSearching = false
        searchTask?.cancel()
        searchTask = nil
        lastSearchQuery = searchText
        searchPaneView?.clearSearch()
        searchIndex = 0
        searchTotal = 0
        // 等查找条的输入框从视图树里撤掉再把焦点交给终端；这期间查找条又被打开
        // （或焦点去了别处）就不抢
        let view = searchPaneView
        searchFocusTicket = UUID()
        let ticket = searchFocusTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak view] in
            guard let self, !self.isSearching, self.searchFocusTicket == ticket else { return }
            view?.window?.makeFirstResponder(view)
        }
    }

    /// ⌘G / Enter：下一处
    func findNext() { stepSearch(forward: true) }

    /// ⇧⌘G / ⇧Enter：上一处
    func findPrevious() { stepSearch(forward: false) }

    private func stepSearch(forward: Bool) {
        guard isSearching, let view = searchPaneView else { return }
        let term = searchText
        guard !term.isEmpty else { return }
        // 关键词刚改、防抖还没到点：这一下按的是「从头搜新关键词」，不是从旧位置接着走
        if searchDirty {
            searchTask?.cancel()
            searchTask = nil
            runViewportSearch()
            return
        }
        let options = Self.searchOptions(for: term)
        let found = forward ? view.findNext(term, options: options) : view.findPrevious(term, options: options)
        updateSearchSummary(term, options, found: found)
    }

    /// 换了标签 / 目标格被关：目标换成当前标签的第一格，关键词非空就重新搜
    private func retargetSearch() {
        guard isSearching else { return }
        searchPaneID = currentSession?.panes.first?.id
        if !searchText.isEmpty {
            searchTask?.cancel()
            searchTask = nil
            runViewportSearch()
        }
    }

    private func searchTargetRemoved(_ paneID: UUID) {
        if searchPaneID == paneID {
            retargetSearch()
        }
    }

    /// 关键词变了：停顿一小会儿再搜。一万行缓冲里搜不到的词要全量扫一遍（约 80ms），
    /// 每敲一个字母都同步跑会卡输入
    private func scheduleSearch() {
        searchTask?.cancel()
        searchDirty = true
        guard isSearching else { return }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled, let self, self.isSearching else { return }
            self.runViewportSearch()
        }
    }

    /// 从可视区顶部起找（SwiftTerm 的 findNext 没有选区时从回滚缓冲第一行找，
    /// 一敲字母视图就被拽到几千行之前）
    private func runViewportSearch() {
        searchDirty = false
        let term = searchText
        guard let view = searchPaneView else { return }
        guard !term.isEmpty else {
            view.clearSearch()
            searchIndex = 0
            searchTotal = 0
            return
        }
        let options = Self.searchOptions(for: term)
        let found = view.findNextFromViewport(term, options: options)
        updateSearchSummary(term, options, found: found)
    }

    private func updateSearchSummary(_ term: String, _ options: SearchOptions, found: Bool) {
        guard found, let view = searchPaneView else {
            // 没找到就是 0 处，不必再扫一遍缓冲去数
            searchIndex = 0
            searchTotal = 0
            return
        }
        let summary = view.searchMatchSummary(term, options: options, limit: Self.searchCountLimit)
        searchIndex = summary.index
        searchTotal = summary.total
    }

    /// 大小写智能判断：关键词里有大写字母才区分大小写（查 ERROR 不想被 error 淹没，
    /// 查 error 两种都要）
    static func searchOptions(for term: String) -> SearchOptions {
        SearchOptions(caseSensitive: term.contains { $0.isUppercase })
    }

    /// 向当前会话输入（SSH 直连/命令注入用）：键盘焦点所在的格子，没有焦点则首个格子。
    /// shell 是挂载时惰性启动的——若这一格还没启动，先给它排队，启动后补发
    func send(txt: String) {
        if currentSession == nil {
            newSession()
        }
        guard let session = currentSession else { return }
        let pane = session.panes.first { $0.view === focusedPaneView() } ?? session.panes[0]
        if startedPaneIDs.contains(pane.id) {
            pane.view.send(txt: txt)
        } else {
            pendingCommands[pane.id, default: []].append(txt)
        }
    }

    /// pane 首次挂载时启动 shell（幂等）。此前 shell 在 newSession 就预热，
    /// 首个标签的 shell 在应用启动时跑完了第一轮 prompt——它上报的
    /// OSC 标题（zsh 每条 prompt 都会报 user@host/目录）落在标签视图
    /// 尚未注册的窗口期，首个标签永远停在兜底名 "zsh"。
    /// 挂载后启动保证上报有接收方，标签名即刻跟手
    func startProcessIfNeeded(sessionID: UUID, pane: Pane) {
        guard let session = sessions.first(where: { $0.id == sessionID }),
              session.panes.contains(where: { $0.id == pane.id }),
              startedPaneIDs.insert(pane.id).inserted
        else { return }
        Self.launchShell(in: pane.view)
        // 启动即登记：进程结束的回调要靠 Registry 找回所属格子，不依赖 SwiftUI 的挂载时序
        TerminalSessionRegistry.shared.register(view: pane.view, sessionID: sessionID, viewModel: self)
        // 补发 shell 启动前排给这一格的命令（SSH 直连先呼抽屉后注入的时序）
        guard let commands = pendingCommands.removeValue(forKey: pane.id), !commands.isEmpty else { return }
        let view = pane.view
        // 给 shell 一点时间过完 zshrc（登录 shell 加载 p10k 等）；
        // 数据先进 pty 缓冲，prompt 就绪后按行执行
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak view] in
            // 这期间格子被关掉了就不发（视图已随会话释放）
            guard let view else { return }
            for command in commands {
                view.send(txt: command)
            }
        }
    }

    /// shell 退出（exit / 被 kill）：标成已结束，格子由视图给出重开 / 关闭的出口。
    /// 此前只打一行日志，格子看上去还活着，敲什么都没反应
    func processExited(view: LocalProcessTerminalView, exitCode: Int32?) {
        guard let index = sessions.firstIndex(where: { $0.panes.contains { $0.view === view } }),
              let paneIndex = sessions[index].panes.firstIndex(where: { $0.view === view })
        else { return }
        sessions[index].panes[paneIndex].state = .exited(exitCode)
    }

    /// 已结束的格子原地重开 shell（上一轮的输出留在屏幕上）
    func restart(paneID: UUID) {
        guard let index = sessions.firstIndex(where: { $0.panes.contains { $0.id == paneID } }),
              let paneIndex = sessions[index].panes.firstIndex(where: { $0.id == paneID }),
              case .exited = sessions[index].panes[paneIndex].state
        else { return }
        let view = sessions[index].panes[paneIndex].view
        // SwiftTerm：上一轮的退出回调送完之前不接新的 startProcess
        guard !view.process.running, !view.process.windingDown else { return }
        Self.launchShell(in: view)
        sessions[index].panes[paneIndex].state = .running
        selectedID = sessions[index].id
        focusCurrent()
    }

    /// 回滚缓冲行数：设置项缺省或越界兜底到 10000——SwiftTerm 自带的缺省是 500 行，
    /// 而设置页显示的是 10000；不碰一下步进器，两边就对不上
    static let defaultScrollback = 10000
    static var resolvedScrollback: Int {
        let lines = Int(UserDefaults.standard.double(forKey: "terminal.scrollback"))
        return (1000...100_000).contains(lines) ? lines : defaultScrollback
    }

    private static func makeTerminalView() -> LocalProcessTerminalView {
        let view = AppTerminalView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 480),
            options: TerminalOptions(scrollback: resolvedScrollback)
        )
        let delegate = TerminalTabDelegate.shared
        view.processDelegate = delegate
        view.font = Self.resolvedFont()
        // 不透明纯黑底：iTerm2 风格深色满铺（曾用半透明叠毛玻璃，现已整体深色化）
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = .white
        view.optionAsMetaKey = UserDefaults.standard.bool(forKey: "terminal.optionAsMeta")
        return view
    }


    private static func launchShell(in view: LocalProcessTerminalView) {
        #if DEBUG
        // 自检用：拿一个无配置的可执行文件顶替登录 shell（在真实进程里验证抽屉时不去跑
        // 用户的 zshrc）。启动参数 -terminal.debugShell /bin/sh 指定，发布构建里没有
        if let debugShell = UserDefaults.standard.string(forKey: "terminal.debugShell") {
            view.startProcess(
                executable: debugShell,
                args: ["-i"],
                environment: ["PATH=/usr/bin:/bin", "TERM=xterm-256color", "HOME=/tmp/imac-terminalreview/home"],
                execName: URL(fileURLWithPath: debugShell).lastPathComponent,
                currentDirectory: "/tmp/imac-terminalreview/home"
            )
            return
        }
        #endif
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        view.startProcess(
            executable: shell,
            // 登录 shell（与 Terminal.app/iTerm2 一致）：/etc/zprofile 的 path_helper
            // 会设置 PATH；否则 zshrc 工具链（p10k 等）初始化时找不到命令报错，
            // 触发 Powerlevel10k「console output during initialization」警告
            args: ["-l", "-i"],
            environment: makeShellEnvironment(),
            execName: URL(fileURLWithPath: shell).lastPathComponent,
            currentDirectory: NSHomeDirectory() // 会话默认在用户目录
        )
    }

    /// 终端等宽字号：读设置项，缺省或越界值兜底到 13pt
    private static func resolvedFont() -> NSFont {
        let size = UserDefaults.standard.double(forKey: "terminal.fontSize")
        return NSFont.monospacedSystemFont(ofSize: size > 0 ? size : 13, weight: .regular)
    }

    /// 设置页改动即时生效：把字号、Option-Meta、回滚缓冲套到所有活着终端视图上。
    /// 这几个值原先只在 makeTerminalView 里读一次，改完设置必须新开标签
    /// 才看得见（用户视角 = "设置没用"）。回滚缓冲走 SwiftTerm 的运行时接口，
    /// 已开的标签同样立刻生效
    static func applySettings() {
        let font = Self.resolvedFont()
        let meta = UserDefaults.standard.bool(forKey: "terminal.optionAsMeta")
        let scrollback = resolvedScrollback
        AppTerminalView.copyOnSelect = UserDefaults.standard.bool(forKey: "terminal.copyOnSelect")
        for viewModel in TerminalKeysMonitor.liveViewModels {
            for session in viewModel.sessions {
                for pane in session.panes {
                    pane.view.font = font
                    pane.view.optionAsMetaKey = meta
                    pane.view.changeScrollback(scrollback)
                    // 字号变了 → cell 尺寸变了，逼一次 re-layout 让行列数重算
                    pane.view.needsLayout = true
                    pane.view.layoutSubtreeIfNeeded()
                }
            }
        }
    }

    /// 完整登录环境：SwiftTerm 的 nil 默认环境故意不带 PATH（zshrc 工具全哑），
    /// 这里继承 app 环境再补终端标识
    private static func makeShellEnvironment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "iMac"
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        return env.map { "\($0.key)=\($0.value)" }
    }
}

/// 会话标题回调（OSC 标题更新 → 对应标签改名）
final class TerminalTabDelegate: NSObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalTabDelegate()

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        // 视图 → 会话映射由容器维护（SwingTerm 视图无反向引用）
        Task { @MainActor in
            TerminalSessionRegistry.shared.updateTitle(for: source, title: title)
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {}

    func scrolled(source: TerminalView, position: Double) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        NSLog("[iMac] 终端会话结束 exit=\(exitCode.map(String.init) ?? "?")")
        // 视图 → 格子 的映射同样经 Registry 路由
        if let view = source as? LocalProcessTerminalView {
            TerminalSessionRegistry.shared.processExited(view: view, exitCode: exitCode)
        }
    }
}

/// 视图 → 会话映射（标签标题更新 / 进程结束回写用；弱引用防泄漏）
@MainActor
final class TerminalSessionRegistry {
    static let shared = TerminalSessionRegistry()
    private var mapping: [ObjectIdentifier: WeakEntry] = [:]

    func register(view: LocalProcessTerminalView, sessionID: UUID, viewModel: TerminalSessionsViewModel) {
        // 视图地址会被新视图复用：每次登记先清掉视图 / VM 已释放的旧条目，
        // 不等条目数过阈值——VM 活着期间关掉的标签原本永远留在表里
        mapping = mapping.filter { $0.value.view != nil && $0.value.viewModel != nil }
        mapping[ObjectIdentifier(view)] = WeakEntry(sessionID: sessionID, viewModel: viewModel, view: view)
    }

    func updateTitle(for view: LocalProcessTerminalView, title: String) {
        guard let entry = mapping[ObjectIdentifier(view)], let viewModel = entry.viewModel else { return }
        viewModel.updateTitle(of: entry.sessionID, title: title)
    }

    func processExited(view: LocalProcessTerminalView, exitCode: Int32?) {
        mapping[ObjectIdentifier(view)]?.viewModel?.processExited(view: view, exitCode: exitCode)
    }

    /// 右键菜单：视图 → 所属会话/VM
    func context(for view: LocalProcessTerminalView) -> (sessionID: UUID, viewModel: TerminalSessionsViewModel)? {
        guard let entry = mapping[ObjectIdentifier(view)], let viewModel = entry.viewModel else { return nil }
        return (entry.sessionID, viewModel)
    }

    private final class WeakEntry {
        let sessionID: UUID
        weak var viewModel: TerminalSessionsViewModel?
        weak var view: LocalProcessTerminalView?

        init(sessionID: UUID, viewModel: TerminalSessionsViewModel, view: LocalProcessTerminalView) {
            self.sessionID = sessionID
            self.viewModel = viewModel
            self.view = view
        }
    }
}

/// 终端里的复制统一出口（⌘C、右键拷贝、选中即复制）：剪贴板模块启用时走它的入史
/// 通道，来源记 iMac——抽屉是不激活面板，靠轮询取到的「前台 app」会是别的程序；
/// 隐身模式下那边会自己跳过入史。剪贴板模块没启用就只写剪贴板
@MainActor
enum TerminalCopy {
    static func copy(_ text: String) {
        guard !text.isEmpty else { return }
        let write = {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        if ModuleRegistry.shared.isEnabled("clipboard") {
            ClipboardMonitor.shared.performUserCopy(write)
        } else {
            write()
        }
    }
}

/// 接管右键的终端视图：弹出剪贴板 + 会话管理菜单（SwiftTerm 自身无右键菜单）
final class AppTerminalView: LocalProcessTerminalView {
    /// 选中即复制（设置项 terminal.copyOnSelect，默认关）；设置页改动经 applySettings 推过来
    static var copyOnSelect = UserDefaults.standard.bool(forKey: "terminal.copyOnSelect")

    /// 按下时的选区文本。松开时选区原样没变，说明这次点击没有产生新选区（比如鼠标
    /// 上报模式下的普通点击不会清旧选区），不复制
    private var selectionOnMouseDown: String?

    override func mouseDown(with event: NSEvent) {
        selectionOnMouseDown = selectionActive ? getSelection() : nil
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        // 松开时选区还在、而且是新的：拖选、双击选词、三击选行、Shift 扩选都算。
        // 查找命中的选区是程序设的，不经过鼠标，不会被这里拷走
        guard Self.copyOnSelect, selectionActive,
              let text = getSelection(), text != selectionOnMouseDown
        else { return }
        TerminalCopy.copy(text)
    }

    override func rightMouseDown(with event: NSEvent) {
        MainActor.assumeIsolated {
            // 右键不扰动选中；把焦点拿到本格，后续 ⌘W/⌘C 作用对象明确
            window?.makeFirstResponder(self)
            TerminalContextMenu.show(for: self, at: convert(event.locationInWindow, from: nil))
        }
    }
}

/// 终端右键菜单：拷贝/粘贴/全选 + 标签/分屏管理（动作经 Registry 路由到所属 VM）
@MainActor
enum TerminalContextMenu {
    static func show(for view: AppTerminalView, at location: NSPoint) {
        guard let (sessionID, viewModel) = TerminalSessionRegistry.shared.context(for: view) else { return }
        let menu = NSMenu()
        // popUp 是同步模态循环：局部强引用让 target 活过弹窗
        let box = ActionBox()

        func addItem(_ title: String, key: String = "", enabled: Bool = true, action: (() -> Void)? = nil) {
            let item = NSMenuItem(title: title, action: #selector(ActionBox.run(_:)), keyEquivalent: key)
            item.target = box
            item.isEnabled = enabled
            item.representedObject = action
            menu.addItem(item)
        }

        addItem("拷贝", key: "c", enabled: view.selectionActive) { [weak view] in
            if let text = view?.getSelection() {
                TerminalCopy.copy(text)
            }
        }
        addItem("粘贴", key: "v") { [weak view] in
            view?.paste(view)
        }
        addItem("全选") { [weak view] in
            view?.selectAll(nil)
        }
        menu.addItem(.separator())
        addItem("新建标签", key: "t") {
            viewModel.newSession()
        }
        addItem("左右分屏", key: "d") {
            viewModel.split(at: view, stacked: false)
        }
        addItem("上下分屏", key: "D") {
            viewModel.split(at: view, stacked: true)
        }
        if (viewModel.session(containing: view)?.panes.count ?? 0) > 1 {
            addItem("关闭此分屏") {
                viewModel.closePane(view: view)
            }
        }
        menu.addItem(.separator())
        addItem("关闭标签", key: "w") {
            viewModel.close(id: sessionID)
        }

        menu.popUp(positioning: nil, at: location, in: view)
    }

    private final class ActionBox: NSObject {
        @objc func run(_ sender: NSMenuItem) {
            MainActor.assumeIsolated {
                (sender.representedObject as? () -> Void)?()
            }
        }
    }
}

/// 单 pane 挂载（NSView 由 VM 持有，视图树装卸不影响进程）；
/// 外垫一层容器提供内容内边距（终端视图自身无内容边距 API）
struct TerminalPaneHost: NSViewRepresentable {
    let pane: TerminalSessionsViewModel.Pane
    let sessionID: UUID
    let viewModel: TerminalSessionsViewModel

    /// 终端内容四周留白（黑底无缝，iTerm2 式呼吸感）
    static let contentInset: CGFloat = 6

    func makeNSView(context: Context) -> NSView {
        TerminalSessionRegistry.shared.register(
            view: pane.view, sessionID: sessionID, viewModel: viewModel
        )
        // 挂载即启动 shell（若尚未启动）——标题上报（OSC）自此有接收方
        viewModel.startProcessIfNeeded(sessionID: sessionID, pane: pane)
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor
        let terminal = pane.view
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.contentInset),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.contentInset),
            terminal.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.contentInset),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.contentInset),
        ])
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// 键盘命令监控（⌘T 标签 / ⌘N 窗口 / ⌘D·⇧⌘D 分屏 / ⌘W 关闭）——
/// 抽屉与多个独立窗口可同时在场：按第一响应者把命令路由到
/// 所在容器的 VM，命中不了则回退最近挂载的容器。
@MainActor
final class TerminalKeysMonitor {
    private static var monitor: Any?
    /// 每个挂载的容器记一次引用。同一个 VM 会同时挂在两处——抽屉整体转窗口的那
    /// 一瞬间，旧抽屉的宿主视图和新窗口各一份；旧抽屉收场触发的 onDisappear
    /// 只能把计数减回去，不能把新窗口那份一起注销
    private static var mounts: [Mount] = []
    /// ⌘N 新建普通窗口（窗口归 TerminalModule 管，由它在启用时挂上）
    static var newWindowHandler: (() -> Void)?

    private final class Mount {
        weak var viewModel: TerminalSessionsViewModel?
        var count = 1
        init(_ viewModel: TerminalSessionsViewModel) {
            self.viewModel = viewModel
        }
    }

    static func install(_ viewModel: TerminalSessionsViewModel) {
        mounts.removeAll { $0.viewModel == nil }
        if let existing = mounts.first(where: { $0.viewModel === viewModel }) {
            existing.count += 1
        } else {
            mounts.append(Mount(viewModel))
        }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Self.handle(event) }
        }
    }

    /// 监听器本身常驻：事件找不到所属终端就原样放行，留着没有代价。靠 onDisappear
    /// 摘监听不可靠——orderOut 不触发它，而窗口拆除时的那一次可能恰好在别的
    /// 容器注册之后到来，把监听摘掉，那个容器里的 ⌘T/⌘W/⌘C/⌘V 就全哑了
    static func uninstall(_ viewModel: TerminalSessionsViewModel) {
        for mount in mounts where mount.viewModel === viewModel {
            mount.count -= 1
        }
        mounts.removeAll { $0.viewModel == nil || $0.count <= 0 }
    }

    /// 当前挂载的全部终端容器 VM（设置页热更新外观用；注册表就在本类，
    /// 每个容器 onAppear 注册，天然等于存活清单）
    static var liveViewModels: [TerminalSessionsViewModel] {
        mounts.compactMap(\.viewModel)
    }

    private static func handle(_ event: NSEvent) -> NSEvent? {
        guard let viewModel = viewModel(for: event) else { return event }
        // 只看四个修饰键：Caps Lock / fn 亮着时 ⌘D 还是 ⌘D
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers
        let window = event.window
        if flags == .command, key == "t" {
            viewModel.newSession()
            return nil
        }
        if flags == .command, key == "n" {
            newWindowHandler?()
            return nil
        }
        if flags == .command, key == "d" {
            viewModel.splitCurrent(stacked: false)
            return nil
        }
        if flags == [.command, .shift], key == "d" {
            viewModel.splitCurrent(stacked: true)
            return nil
        }
        if flags == .command, key == "w" {
            viewModel.closeCurrent(in: window)
            return nil
        }
        // ⌘←/⌘→ 切换标签（Terminal.app/iTerm2 同款；箭头无字符输入语义，
        // 不与终端内容和启动台 ⌘数字速选冲突）
        if flags == .command, event.keyCode == 123 {
            viewModel.selectNeighbor(-1)
            return nil
        }
        if flags == .command, event.keyCode == 124 {
            viewModel.selectNeighbor(1)
            return nil
        }
        // ⌘Q 在终端容器（抽屉/独立窗口）里只关当前容器：终端窗口关窗
        // （会话随之终止），抽屉收起（会话保活）——用户在终端按 ⌘Q 的
        // 意图几乎从不是退出整个 iMac
        if flags == .command, key == "q" {
            event.window?.close()
            return nil
        }
        // ⌘C 拷贝选中；⌘V 粘贴。焦点格按事件自己的窗口找：抽屉是不激活面板，
        // NSApp.keyWindow 未必是它。焦点在终端格里时 ⌘C 没选中也不放行
        // （不会当 Ctrl-C，也不误清剪贴板）；焦点在别处（查找条的输入框）
        // 就原样放行，让那边能拷贝 / 粘贴
        if flags == .command, key == "c" {
            if let view = viewModel.focusedPaneView(in: window) {
                if view.selectionActive, let text = view.getSelection() {
                    TerminalCopy.copy(text)
                }
                return nil
            }
            return event
        }
        if flags == .command, key == "v" {
            if let view = viewModel.focusedPaneView(in: window) {
                view.paste(view)
                return nil
            }
            return event
        }
        // ⌘F 查找；查找条开着时 ⌘G / ⇧⌘G 下一处 / 上一处，Esc 关闭
        // （焦点在输入框里还是在终端里都一样）
        if flags == .command, key == "f" {
            viewModel.beginSearch()
            return nil
        }
        guard viewModel.isSearching else { return event }
        if flags == .command, key == "g" {
            viewModel.findNext()
            return nil
        }
        if flags == [.command, .shift], key == "g" {
            viewModel.findPrevious()
            return nil
        }
        if event.keyCode == 53 {
            // 输入法正在组词（拼音候选窗开着）：这个 Esc 是给输入法的，不关查找条
            if let editor = window?.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            viewModel.endSearch()
            return nil
        }
        return event
    }

    /// 第一响应者落在哪个容器的终端视图里，命令就归谁；命中不了时仅在
    /// 事件窗口恰为某终端容器所在窗口（抽屉面板/终端窗口）时回退到该
    /// 容器。此前无条件回退到最近挂载的容器——在启动台/设置等其他窗口
    /// 里按 ⌘T/⌘W 也会误触终端动作
    private static func viewModel(for event: NSEvent) -> TerminalSessionsViewModel? {
        // 没有窗口的事件不属于任何终端容器（否则「视图没挂上」的 pane 会和 nil 对上）
        guard let eventWindow = event.window else { return nil }
        if let responder = eventWindow.firstResponder as? NSView {
            for mount in mounts.reversed() {
                guard let viewModel = mount.viewModel else { continue }
                let ownsResponder = viewModel.sessions.contains { session in
                    session.panes.contains {
                        $0.view === responder || responder.isDescendant(of: $0.view)
                    }
                }
                if ownsResponder { return viewModel }
            }
        }
        for mount in mounts.reversed() {
            guard let viewModel = mount.viewModel else { continue }
            let ownsWindow = viewModel.sessions.contains { session in
                session.panes.contains { $0.view.window === eventWindow }
            }
            if ownsWindow { return viewModel }
        }
        return nil
    }
}


/// 标签栏 + 终端区（iTerm2 风格深色满铺：终端占满标签栏以外的全部空间）
struct TerminalTabsView: View {
    @ObservedObject var viewModel: TerminalSessionsViewModel
    /// 抽屉容器传入（右上角显示「转独立窗口」菜单）；独立窗口为 nil
    var onDetach: (() -> Void)? = nil
    /// 仅当前标签转独立窗口（抽屉容器传入）
    var onDetachCurrent: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
            terminalArea
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .onAppear { TerminalKeysMonitor.install(viewModel) }
        .onDisappear { TerminalKeysMonitor.uninstall(viewModel) }
    }

    // MARK: - 标签栏

    private var tabBar: some View {
        HStack(spacing: DS.Space.s2) {
            tabStrip
            if viewModel.isSearching {
                TerminalFindBar(viewModel: viewModel)
            }
            barControls
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.top, 10)
        .padding(.bottom, 7)
        // 标签栏吃一层终端绿（模块身份色）：终端正文区是刻意的常驻深色满铺，
        // 模块色只落在这一条上
        .background {
            RadialGradient(
                colors: [ModuleIdentity.terminal.dark.halo.opacity(0.20), .clear],
                center: UnitPoint(x: 0.5, y: -0.5),
                startRadius: 0,
                endRadius: 520
            )
            .background(Color.white.opacity(0.045))
        }
    }

    /// 标签条：唯一的弹性元素（maxWidth 吃剩余宽度），标签自然横向铺开，
    /// 挤不下才内部滚动。两个坑（均有真实窗口截图验证）：
    /// 1. 横向 ScrollView 在 HStack 里理想宽度是 0——minWidth 保底 160，
    ///    否则整条塌缩成零宽、标签全部不可见；
    /// 2. 兄弟控件不能带贪婪 Spacer / layoutPriority——弹性空间会被
    ///    吃光，标签条停在保底宽度，两三个标签就开始滚动
    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(viewModel.sessions) { session in
                    tabChip(session)
                }
                // 加号跟在最后一个标签后（浏览器习惯），标签多时随条滚动，
                // 不钉在右缘
                newTabButton
            }
            .padding(.vertical, 1)
        }
        .frame(minWidth: 160, maxWidth: .infinity)
    }

    private var newTabButton: some View {
        Button {
            viewModel.newSession()
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.10)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("新标签 (⌘T)")
    }

    /// 当前生效的终端呼出/隐藏热键（与 TerminalModule 注册同源）
    private var hideHotkeyDisplay: String {
        HotkeyCenter.resolveCombo(
            key: "terminal.toggle",
            default: KeyCombo(keyCode: VK.space, modifiers: [.option, .shift])
        ).displayString
    }

    @ViewBuilder
    private var barControls: some View {
        // 抽屉才有这些（回调由抽屉注入）；独立窗口两个回调都是 nil，
        // 渲染出来会是多余控件 + 与窗口语境不符的「隐藏」提示
        if onDetach != nil || onDetachCurrent != nil {
            HStack(spacing: DS.Space.s2) {
                // 隐藏键位动态读当前注册值：热键可在设置里改，写死文案
                // 会与实际不符（用户改成 ⌃` 后仍提示 ⌥⇧Space，按了没反应）。
                // 查找条开着时让位给它
                if !viewModel.isSearching {
                    Text("⌘T 新建 · ⌘N 窗口 · ⌘←→ 切换 · ⌘D 分屏 · ⌘F 搜索 · ⌘W 关闭 · \(hideHotkeyDisplay) 隐藏")
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.32))
                        .lineLimit(1)
                        .fixedSize()
                }
                // 转独立窗口两个直出按钮（菜单要多一步展开，常用动作不值得；
                // 且 borderlessButton 菜单样式在新系统上渲染异常导致按钮不可见）
                if let onDetach {
                    BarIconButton(
                        icon: "arrow.up.left.and.arrow.down.right",
                        shortTip: "全部标签转窗口",
                        tip: "全部标签转独立窗口（抽屉重置为新会话）",
                        action: onDetach
                    )
                }
                if let onDetachCurrent {
                    BarIconButton(
                        icon: "arrow.up.right",
                        shortTip: "当前标签转窗口",
                        tip: "当前标签转独立窗口（会话保活迁移，抽屉保留其余标签）",
                        action: onDetachCurrent
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var terminalArea: some View {
        if let session = viewModel.sessions.first(where: { $0.id == viewModel.selectedID }) {
            switch session.layout {
            case .single:
                paneHost(session, paneIndex: 0)
            case .sideBySide:
                HSplitView {
                    paneHost(session, paneIndex: 0)
                    paneHost(session, paneIndex: 1)
                }
            case .stacked:
                VSplitView {
                    paneHost(session, paneIndex: 0)
                    paneHost(session, paneIndex: 1)
                }
            }
        }
    }

    private func paneHost(_ session: TerminalSessionsViewModel.Session, paneIndex: Int) -> some View {
        Group {
            if session.panes.indices.contains(paneIndex) {
                TerminalPaneHost(
                    pane: session.panes[paneIndex],
                    sessionID: session.id,
                    viewModel: viewModel
                )
                // 身份随 pane 走：NSViewRepresentable 在同一结构位点上默认
                // 走 updateNSView（空的）而不是重新 makeNSView——新建/切换
                // 标签时新终端视图从未挂载，⌘T/＋/⌘W 全部"无反应"的根因。
                // .id(pane.id) 让身份变化强制重挂载
                .id(session.panes[paneIndex].id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            // 分屏后每格右上角给显式关闭入口（⌘W 关焦点格之外的可见入口）
            if session.panes.count > 1, session.panes.indices.contains(paneIndex) {
                let paneView = session.panes[paneIndex].view
                PaneCloseOverlay {
                    viewModel.closePane(view: paneView)
                }
            }
        }
        .overlay(alignment: .bottom) {
            // shell 退出后的状态条：最后一屏留在原处，给出重开 / 关闭两个出口
            if session.panes.indices.contains(paneIndex),
               case .exited(let code) = session.panes[paneIndex].state {
                let pane = session.panes[paneIndex]
                ExitedBar(exitCode: code) {
                    viewModel.restart(paneID: pane.id)
                } onClose: {
                    viewModel.closePane(view: pane.view)
                }
            }
        }
    }

    private func tabChip(_ session: TerminalSessionsViewModel.Session) -> some View {
        let isSelected = viewModel.selectedID == session.id
        // 终端绿（深色面孔）：选中标签着模块色，与标签栏的绿色晕同源
        let identity = ModuleIdentity.terminal.dark
        return HStack(spacing: 6) {
            Text(session.title)
                .font(.caption)
                .foregroundStyle(isSelected ? identity.accent : Color.white.opacity(0.55))
                .lineLimit(1)
                .frame(maxWidth: 140)
            Button {
                viewModel.close(id: session.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.white.opacity(isSelected ? 0.6 : 0.4))
            }
            .buttonStyle(.plain)
            .help("关闭标签 (⌘W)")
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(isSelected ? identity.halo.opacity(0.20) : Color.white.opacity(0.05))
        )
        .overlay {
            if isSelected {
                Capsule().strokeBorder(identity.halo.opacity(0.5), lineWidth: 1)
            }
        }
        .contentShape(Capsule())
        .onTapGesture { viewModel.select(session.id) }
        .animation(.easeInOut(duration: 0.12), value: viewModel.selectedID)
    }
}

/// ⌘F 查找条：借标签栏右侧提示文案的位置——不另起浮层，也不挤占终端区
/// （终端一变高行列就重排，正在跑的程序会被 resize）
private struct TerminalFindBar: View {
    @ObservedObject var viewModel: TerminalSessionsViewModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: DS.Space.s2) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
            TextField("搜索", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.caption)
                .foregroundStyle(.white)
                .focused($fieldFocused)
                .frame(width: 150)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) {
                        viewModel.findPrevious()
                    } else {
                        viewModel.findNext()
                    }
                }
            Text(viewModel.searchSummary)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(viewModel.searchSummary == "无结果" ? Color.orange : Color.white.opacity(0.55))
                .frame(width: 44, alignment: .trailing)
            findButton("chevron.up", "上一处（⇧⌘G）") { viewModel.findPrevious() }
            findButton("chevron.down", "下一处（⌘G）") { viewModel.findNext() }
            findButton("xmark", "关闭（Esc）") { viewModel.endSearch() }
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.08))
        )
        .onAppear { fieldFocused = true }
        .onChange(of: viewModel.searchFocusToken) { _, _ in fieldFocused = true }
    }

    private func findButton(_ symbol: String, _ tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.75))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

/// shell 退出后贴在格子底部的状态条
private struct ExitedBar: View {
    let exitCode: Int32?
    let onRestart: () -> Void
    let onClose: () -> Void

    private var message: String {
        exitCode.map { "进程已结束（exit \($0)）" } ?? "进程已结束（被信号终止）"
    }

    var body: some View {
        HStack(spacing: DS.Space.s3) {
            Text(message)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.6))
            Spacer(minLength: 0)
            Button("重新启动", action: onRestart)
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            Button("关闭", action: onClose)
                .buttonStyle(.plain)
                .foregroundStyle(Color.white.opacity(0.6))
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
        .background(Color.black.opacity(0.92))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
        }
    }
}

/// 分屏格右上角关闭按钮（平时半透明，悬停点亮）
private struct PaneCloseOverlay: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Color.white.opacity(hovering ? 0.9 : 0.35))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(hovering ? 0.18 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(6)
        .onHover { hovering = $0 }
        .help("关闭此分屏")
    }
}

/// 标签栏圆形图标按钮：悬停点亮 + 左侧浮出动作短说明（系统 tooltip
/// 有秒级延迟且不显眼，常用动作要一眼看懂）
private struct BarIconButton: View {
    let icon: String
    let shortTip: String
    let tip: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if hovering {
                    Text(shortTip)
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .transition(.opacity)
                }
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(hovering ? 0.95 : 0.75))
                    .frame(width: 24, height: 22)
                    .background(Circle().fill(Color.white.opacity(hovering ? 0.22 : 0.08)))
                    .contentShape(Rectangle())
            }
            .animation(.easeInOut(duration: 0.12), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tip)
    }
}
