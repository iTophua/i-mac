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
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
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
/// 由 TabsView 统一安装/卸载，避免多容器重复响应。
@MainActor
final class TerminalKeysMonitor {
    private static var monitor: Any?

    static func install(_ viewModel: TerminalSessionsViewModel) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let key = event.charactersIgnoringModifiers
            if flags == .command, key == "t" {
                MainActor.assumeIsolated { viewModel.newSession() }
                return nil
            }
            if flags == .command, key == "d" {
                MainActor.assumeIsolated { viewModel.splitCurrent(stacked: false) }
                return nil
            }
            if flags == [.command, .shift], key == "d" {
                MainActor.assumeIsolated { viewModel.splitCurrent(stacked: true) }
                return nil
            }
            if flags == .command, key == "w" {
                MainActor.assumeIsolated { viewModel.closeCurrent() }
                return nil
            }
            return event
        }
    }

    static func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}


/// 标签栏 + 终端区
struct TerminalTabsView: View {
    @ObservedObject var viewModel: TerminalSessionsViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s1) {
                // 标签
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(viewModel.sessions) { session in
                            tabChip(session)
                        }
                    }
                }
                // 新建
                Button {
                    viewModel.newSession()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.medium))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("新标签 (⌘T)")
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.top, DS.Space.s2)
            .padding(.bottom, DS.Space.s1)

            Divider().opacity(0.35)

            terminalArea
                .padding(.horizontal, 6)
                .padding(.vertical, DS.Space.s1)
        }
        .onAppear { TerminalKeysMonitor.install(viewModel) }
        .onDisappear { TerminalKeysMonitor.uninstall() }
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
        return HStack(spacing: DS.Space.s1) {
            Text(session.title)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: 120)
            Button {
                viewModel.close(id: session.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭标签 (⌘W)")
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(isSelected ? AnyShapeStyle(Color.primary.opacity(0.12)) : AnyShapeStyle(Color.primary.opacity(0.04)))
        )
        .onTapGesture { viewModel.select(session.id) }
        .animation(.easeInOut(duration: 0.12), value: viewModel.selectedID)
    }
}
