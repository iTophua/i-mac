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
        guard sessions[index].layout == .single, sessions[index].panes.count == 1 else {
            NSSound.beep() // 已分屏
            return
        }
        let pane = Pane(view: Self.makeTerminalView())
        sessions[index].panes.append(pane)
        sessions[index].layout = stacked ? .stacked : .sideBySide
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

    /// 向当前会话首个 pane 输入（SSH 直连/命令注入用）
    func send(txt: String) {
        currentSession?.panes.first?.view.send(txt: txt)
    }

    private static func makeTerminalView() -> LocalProcessTerminalView {
        // 终端选项（回滚缓冲经 TerminalOptions 构造传入）
        let scrollback = Int(UserDefaults.standard.double(forKey: "terminal.scrollback"))
        var options = TerminalOptions.default
        if scrollback > 0 { options.scrollback = scrollback }

        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480), options: options)
        let delegate = TerminalTabDelegate.shared
        view.processDelegate = delegate
        let fontSize = UserDefaults.standard.double(forKey: "terminal.fontSize")
        view.font = NSFont.monospacedSystemFont(
            ofSize: fontSize > 0 ? fontSize : 13,
            weight: .regular
        )
        // 不透明纯黑底：iTerm2 风格深色满铺（曾用半透明叠毛玻璃，现已整体深色化）
        view.nativeBackgroundColor = .black
        view.nativeForegroundColor = .white
        view.optionAsMetaKey = UserDefaults.standard.bool(forKey: "terminal.optionAsMeta")

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        view.startProcess(
            executable: shell,
            args: ["-i"],
            environment: nil,
            execName: URL(fileURLWithPath: shell).lastPathComponent
        )
        return view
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

/// 单 pane 挂载（NSView 由 VM 持有，视图树装卸不影响进程）
struct TerminalPaneHost: NSViewRepresentable {
    let pane: TerminalSessionsViewModel.Pane
    let sessionID: UUID
    let viewModel: TerminalSessionsViewModel

    func makeNSView(context: Context) -> NSView {
        TerminalSessionRegistry.shared.register(
            view: pane.view, sessionID: sessionID, viewModel: viewModel
        )
        return pane.view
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
        return event
    }

    /// 第一响应者落在哪个容器的终端视图里，命令就归谁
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
        return viewModels.reversed().compactMap(\.viewModel).first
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
    /// 抽屉容器传入（右上角显示「转独立窗口」按钮）；独立窗口为 nil
    var onDetach: (() -> Void)? = nil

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
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(viewModel.sessions) { session in
                        tabChip(session)
                    }
                }
                .padding(.vertical, 1)
            }
            // 新建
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

            Spacer(minLength: DS.Space.s2)

            if let onDetach {
                Text("⌘T 标签 · ⌘D 分屏 · ⌥⇧Space 隐藏")
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.32))
                    .lineLimit(1)
                    .fixedSize()
                Button(action: onDetach) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("转为独立窗口（全局终端下次呼出为全新会话）")
            }
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.top, 10)
        .padding(.bottom, 7)
        .background(Color.white.opacity(0.045))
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
