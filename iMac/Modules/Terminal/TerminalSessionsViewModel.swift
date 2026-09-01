import AppKit
import Combine
import SwiftTerm
import SwiftUI

/// 终端会话管理器：多标签会话，视图由 VM 持有——切换标签只是容器换子视图，
/// 隐藏/切换不重启 shell（会话保活）。
@MainActor
final class TerminalSessionsViewModel: ObservableObject {
    struct Session: Identifiable {
        let id = UUID()
        let view: LocalProcessTerminalView
        var title: String
        var startedAt = Date()
    }

    @Published private(set) var sessions: [Session] = []
    @Published var selectedID: UUID?

    var currentView: LocalProcessTerminalView? {
        sessions.first { $0.id == selectedID }?.view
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
        let session = Session(view: view, title: "zsh")
        sessions.append(session)
        selectedID = session.id
        // 新会话成为 first responder（容器挂载后）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.currentView?.window?.makeFirstResponder(self?.currentView)
        }
        return session
    }

    func close(id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let session = sessions[index]
        sessions.remove(at: index)
        // 结束进程（SwiftTerm 终止 PTY）
        session.view.process?.terminate()
        if selectedID == id, !sessions.isEmpty {
            // 切到相邻标签
            selectedID = sessions[min(index, sessions.count - 1)].id
        }
        if sessions.isEmpty {
            newSession() // 至少保留一个会话
        }
    }

    func closeCurrent() {
        guard let id = selectedID else { return }
        close(id: id)
    }

    func select(_ id: UUID) {
        selectedID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.currentView?.window?.makeFirstResponder(self?.currentView)
        }
    }

    func updateTitle(of id: UUID, title: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        sessions[index].title = String(cleaned.prefix(24))
    }

    /// 向当前会话输入（SSH 直连/命令插入用）
    func send(txt: String) {
        currentView?.send(txt: txt)
    }

    private static func makeTerminalView() -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        let delegate = TerminalTabDelegate.shared
        view.processDelegate = delegate
        let fontSize = UserDefaults.standard.double(forKey: "terminal.fontSize")
        view.font = NSFont.monospacedSystemFont(
            ofSize: fontSize > 0 ? fontSize : 13,
            weight: .regular
        )
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor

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

/// 终端容器：NSView 换子视图实现标签切换；本地监控 ⌘T/⌘W。
struct TerminalTabContainer: NSViewRepresentable {
    @ObservedObject var viewModel: TerminalSessionsViewModel

    func makeNSView(context: Context) -> SwapContainerView {
        let container = SwapContainerView()
        container.viewModel = viewModel
        return container
    }

    func updateNSView(_ container: SwapContainerView, context: Context) {
        container.viewModel = viewModel
        container.swapIfNeeded()
    }

    final class SwapContainerView: NSView {
        weak var viewModel: TerminalSessionsViewModel?
        private var mountedID: UUID?
        private var keyMonitor: Any?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installKeyMonitor()
                swapIfNeeded()
            } else {
                removeKeyMonitor()
            }
        }

        func swapIfNeeded() {
            guard let viewModel, let session = viewModel.sessions.first(where: { $0.id == viewModel.selectedID }) else {
                return
            }
            if mountedID != session.id {
                subviews.forEach { $0.removeFromSuperview() }
                session.view.frame = bounds
                session.view.autoresizingMask = [.width, .height]
                addSubview(session.view)
                mountedID = session.id
                TerminalSessionRegistry.shared.register(
                    view: session.view, sessionID: session.id, viewModel: viewModel
                )
                window?.makeFirstResponder(session.view)
            }
        }

        private func installKeyMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let viewModel = self.viewModel else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if flags == .command, event.charactersIgnoringModifiers == "t" {
                    viewModel.newSession()
                    return nil
                }
                if flags == .command, event.charactersIgnoringModifiers == "w" {
                    viewModel.closeCurrent()
                    return nil
                }
                return event
            }
        }

        private func removeKeyMonitor() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
            keyMonitor = nil
        }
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

            TerminalTabContainer(viewModel: viewModel)
                .padding(.horizontal, 6)
                .padding(.vertical, DS.Space.s1)
        }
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
