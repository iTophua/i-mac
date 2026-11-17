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

    struct Pane: Identifiable {
        let id = UUID()
        let view: LocalProcessTerminalView
    }

    struct Session: Identifiable {
        let id = UUID()
        var panes: [Pane]
        var layout: SplitLayout = .single
        var title: String
        var startedAt = Date()
    }

    @Published private(set) var sessions: [Session] = []
    @Published var selectedID: UUID?
    /// 已启动 shell 的 pane（惰性启动：视图首次挂载时才 startProcess，
    /// 见 startProcessIfNeeded）
    private var startedPaneIDs: Set<UUID> = []
    /// shell 启动前收到的注入命令（SSH 直连/助手插入），启动后按序补发
    private var pendingCommands: [String] = []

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

    /// 焦点 pane（first responder 命中检测）
    func focusedPaneIndex() -> Int? {
        guard let session = currentSession else { return nil }
        let responder = NSApp.keyWindow?.firstResponder
        guard let view = responder as? NSView else { return 0 }
        return session.panes.firstIndex { pane in
            view === pane.view || view.isDescendant(of: pane.view)
        } ?? 0
    }

    /// 键盘焦点所在的终端视图（跨标签；⌘C/⌘V 剪贴板路由用）
    func focusedPaneView() -> LocalProcessTerminalView? {
        guard let responder = NSApp.keyWindow?.firstResponder as? NSView else { return nil }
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
    func closeCurrent() {
        guard let index = currentIndex else { return }
        if sessions[index].panes.count > 1 {
            let paneIndex = focusedPaneIndex() ?? sessions[index].panes.count - 1
            let pane = sessions[index].panes[paneIndex]
            pane.view.process?.terminate()
            sessions[index].panes.remove(at: paneIndex)
            sessions[index].layout = .single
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
                sessions[index].panes.remove(at: paneIndex)
                sessions[index].layout = .single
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

    /// 向当前会话首个 pane 输入（SSH 直连/命令注入用）。
    /// shell 是挂载时惰性启动的——若此刻还没启动，先排队，启动后补发
    func send(txt: String) {
        if currentSession == nil {
            newSession()
        }
        guard let pane = currentSession?.panes.first else { return }
        if startedPaneIDs.contains(pane.id) {
            pane.view.send(txt: txt)
        } else {
            pendingCommands.append(txt)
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
        // 补发 shell 启动前收到的注入命令（SSH 直连先呼抽屉后注入的时序）
        if session.panes.first?.id == pane.id, !pendingCommands.isEmpty {
            let commands = pendingCommands
            pendingCommands.removeAll()
            // 给 shell 一点时间过完 zshrc（登录 shell 加载 p10k 等）；
            // 数据先进 pty 缓冲，prompt 就绪后按行执行
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                for command in commands {
                    self?.currentSession?.panes.first?.view.send(txt: command)
                }
            }
        }
    }

    private static func makeTerminalView() -> LocalProcessTerminalView {
        // 终端选项（回滚缓冲经 TerminalOptions 构造传入）
        let scrollback = Int(UserDefaults.standard.double(forKey: "terminal.scrollback"))
        var options = TerminalOptions.default
        if scrollback > 0 { options.scrollback = scrollback }

        let view = AppTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480), options: options)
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

    /// 设置页改动即时生效：把字号与 Option-Meta 套到所有活着终端视图上。
    /// 这两个值原先只在 makeTerminalView 里读一次，改完设置必须新开标签
    /// 才看得见（用户视角 = "设置没用"）。
    /// 注：回滚缓冲是会话构造时写死给终端实例的，无法热改，那一项只能
    /// 对新标签生效，设置页对此单独标注。
    static func applyAppearance() {
        let font = Self.resolvedFont()
        let meta = UserDefaults.standard.bool(forKey: "terminal.optionAsMeta")
        for viewModel in TerminalKeysMonitor.liveViewModels {
            for session in viewModel.sessions {
                for pane in session.panes {
                    pane.view.font = font
                    pane.view.optionAsMetaKey = meta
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
    }
}

/// 视图 → 会话映射（标签标题更新用；弱引用防泄漏）
@MainActor
final class TerminalSessionRegistry {
    static let shared = TerminalSessionRegistry()
    private var mapping: [ObjectIdentifier: (UUID, WeakViewModel)] = [:]

    func register(view: LocalProcessTerminalView, sessionID: UUID, viewModel: TerminalSessionsViewModel) {
        mapping[ObjectIdentifier(view)] = (sessionID, WeakViewModel(viewModel))
        if mapping.count > 64 { cleanup() }
    }

    func updateTitle(for view: LocalProcessTerminalView, title: String) {
        guard let (sessionID, weakVM) = mapping[ObjectIdentifier(view)],
              let viewModel = weakVM.viewModel
        else { return }
        viewModel.updateTitle(of: sessionID, title: title)
    }

    /// 右键菜单：视图 → 所属会话/VM
    func context(for view: LocalProcessTerminalView) -> (sessionID: UUID, viewModel: TerminalSessionsViewModel)? {
        guard let (sessionID, weakVM) = mapping[ObjectIdentifier(view)],
              let viewModel = weakVM.viewModel
        else { return nil }
        return (sessionID, viewModel)
    }

    private func cleanup() {
        mapping = mapping.filter { $0.value.1.viewModel != nil }
    }

    final class WeakViewModel {
        weak var viewModel: TerminalSessionsViewModel?
        init(_ viewModel: TerminalSessionsViewModel?) {
            self.viewModel = viewModel
        }
    }
}

/// 接管右键的终端视图：弹出剪贴板 + 会话管理菜单（SwiftTerm 自身无右键菜单）
final class AppTerminalView: LocalProcessTerminalView {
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
            view?.copy(view)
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

/// 键盘命令监控（⌘T 标签 / ⌘D·⇧⌘D 分屏 / ⌘W 关闭）——
/// 抽屉与多个独立窗口可同时在场：按第一响应者把命令路由到
/// 所在容器的 VM，命中不了则回退最近挂载的容器。
@MainActor
final class TerminalKeysMonitor {
    private static var monitor: Any?
    private static var viewModels: [WeakBox] = []

    static func install(_ viewModel: TerminalSessionsViewModel) {
        viewModels.removeAll { $0.viewModel == nil || $0.viewModel === viewModel }
        viewModels.append(WeakBox(viewModel))
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { Self.handle(event) }
        }
    }

    static func uninstall(_ viewModel: TerminalSessionsViewModel) {
        viewModels.removeAll { $0.viewModel == nil || $0.viewModel === viewModel }
        guard viewModels.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// 当前挂载的全部终端容器 VM（设置页热更新外观用；注册表就在本类，
    /// 每个容器 onAppear 注册 / onDisappear 注销，天然等于存活清单）
    static var liveViewModels: [TerminalSessionsViewModel] {
        viewModels.compactMap(\.viewModel)
    }

    private static func handle(_ event: NSEvent) -> NSEvent? {
        guard let viewModel = viewModel(for: event) else { return event }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers
        if flags == .command, key == "t" {
            viewModel.newSession()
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
            viewModel.closeCurrent()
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
        // ⌘C 拷贝选中（无选中不动作、不误清剪贴板）；⌘V 粘贴
        if flags == .command, key == "c" {
            if let view = viewModel.focusedPaneView(), view.selectionActive {
                view.copy(view)
            }
            return nil
        }
        if flags == .command, key == "v" {
            if let view = viewModel.focusedPaneView() {
                view.paste(view)
            }
            return nil
        }
        return event
    }

    /// 第一响应者落在哪个容器的终端视图里，命令就归谁；命中不了时仅在
    /// 事件窗口恰为某终端容器所在窗口（抽屉面板/终端窗口）时回退到该
    /// 容器。此前无条件回退到最近挂载的容器——在启动台/设置等其他窗口
    /// 里按 ⌘T/⌘W 也会误触终端动作
    private static func viewModel(for event: NSEvent) -> TerminalSessionsViewModel? {
        if let responder = event.window?.firstResponder as? NSView {
            for box in viewModels.reversed() {
                guard let viewModel = box.viewModel else { continue }
                let ownsResponder = viewModel.sessions.contains { session in
                    session.panes.contains {
                        $0.view === responder || responder.isDescendant(of: $0.view)
                    }
                }
                if ownsResponder { return viewModel }
            }
        }
        for box in viewModels.reversed() {
            guard let viewModel = box.viewModel else { continue }
            let ownsWindow = viewModel.sessions.contains { session in
                session.panes.contains { $0.view.window === event.window }
            }
            if ownsWindow { return viewModel }
        }
        return nil
    }

    private final class WeakBox {
        weak var viewModel: TerminalSessionsViewModel?
        init(_ viewModel: TerminalSessionsViewModel?) {
            self.viewModel = viewModel
        }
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
            barControls
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .background(Color.white.opacity(0.045))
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
                // 会与实际不符（用户改成 ⌃` 后仍提示 ⌥⇧Space，按了没反应）
                Text("⌘T 新建 · ⌘←→ 切换 · ⌘D 分屏 · ⌘W 关闭 · \(hideHotkeyDisplay) 隐藏")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.32))
                    .lineLimit(1)
                    .fixedSize()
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
    }

    private func tabChip(_ session: TerminalSessionsViewModel.Session) -> some View {
        let isSelected = viewModel.selectedID == session.id
        return HStack(spacing: 6) {
            Text(session.title)
                .font(.caption)
                .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.55))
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
            Capsule().fill(
                isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.05)
            )
        )
        .contentShape(Capsule())
        .onTapGesture { viewModel.select(session.id) }
        .animation(.easeInOut(duration: 0.12), value: viewModel.selectedID)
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
