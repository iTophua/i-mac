import AppKit
import SwiftTerm
import SwiftUI

/// 全局终端模块：底部热键窗（⌥⇧Space，会话保活）+ 普通窗口（⌘N）+ Dock 动态显隐。
@MainActor
final class TerminalModule: NSObject, AppModule {
    static let shared = TerminalModule()

    let id = "terminal"
    let displayName = "终端"
    let symbolName = "terminal"

    private var hotkeyID: UInt32?
    private var drawer: BottomDrawerController?
    /// 抽屉会话管理（SSH 直连/命令注入用）
    private var drawerSessions = TerminalSessionsViewModel()
    /// 普通终端窗口
    private var normalWindows: [NSWindow] = []

    private override init() {
        super.init()
    }

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "terminal.toggle", default: KeyCombo(keyCode: VK.space, modifiers: [.option, .shift]))
        ) { [weak self] in
            self?.toggleDrawer()
        }
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "terminal.toggle",
                title: "打开终端",
                subtitle: "终端模块 · ⌥⇧Space",
                symbolName: "terminal",
                keywords: ["terminal", "zd", "终端", "shell", "zsh"]
            ) { [weak self] in
                self?.toggleDrawer()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "terminal.newWindow",
                title: "新建终端窗口",
                subtitle: "终端模块 · 普通窗口",
                symbolName: "macwindow.on.rectangle",
                keywords: ["terminal", "window", "终端窗口"]
            ) { [weak self] in
                self?.openNormalWindow()
            }
        )
        // SSH 主机命令
        for host in SSHStore.shared.all() {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: "terminal.ssh.\(host.id)",
                    title: "SSH: \(host.name)",
                    subtitle: "终端模块 · \(host.user)@\(host.host)\(host.port != 22 ? ":\(host.port)" : "")",
                    symbolName: "point.3.connected.trianglepath.dotted",
                    keywords: ["ssh", host.name.lowercased(), host.host]
                ) { [weak self] in
                    self?.connectSSH(host)
                }
            )
        }
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        drawer?.hide()
        normalWindows.forEach { $0.close() }
        normalWindows.removeAll()
    }

    deinit {
        // 抽屉会话随模块释放
    }

    func menuItems() -> [NSMenuItem] {
        let drawerItem = NSMenuItem(
            title: "打开终端  ⌥⇧Space",
            action: #selector(toggleDrawerFromMenu),
            keyEquivalent: ""
        )
        drawerItem.target = self

        let windowItem = NSMenuItem(
            title: "新建终端窗口",
            action: #selector(openNormalWindowFromMenu),
            keyEquivalent: ""
        )
        windowItem.target = self

        let assistantItem = NSMenuItem(
            title: "AI 命令助手…",
            action: #selector(openAssistantFromMenu),
            keyEquivalent: ""
        )
        assistantItem.target = self

        return [drawerItem, windowItem, assistantItem]
    }

    var settingsView: AnyView? {
        AnyView(TerminalSettingsView())
    }

    // MARK: - 热键抽屉（会话保活）

    func toggleDrawer() {
        if drawer == nil {
            let hosting = NSHostingView(
                rootView: TerminalDrawerView(
                    viewModel: drawerSessions,
                    onDetach: { [weak self] in self?.detachDrawer() },
                    onDetachCurrent: { [weak self] in self?.detachCurrentTab() }
                )
            )
            hosting.autoresizingMask = [.width, .height]
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.85, height: 540)
        }
        drawer?.toggle()
    }

    // MARK: - 抽屉转独立窗口

    /// 当前全局终端整体转为独立窗口：会话随窗口迁移；全局终端重置为新会话，
    /// 下次 ⌥⇧Space 呼出即是全新终端（与独立窗口互不相干）。
    func detachDrawer() {
        guard drawer != nil else { return }
        let sessions = drawerSessions
        drawer?.hide() // 收起动画的 completion 强持有面板，直接释放引用无残留
        drawer = nil // 下次呼出重建抽屉（承载新 VM 的宿主视图）
        drawerSessions = TerminalSessionsViewModel()
        openWindow(with: sessions)
    }

    /// 仅当前标签转为独立窗口（会话保活迁移）；抽屉留在原地，
    /// 剩余标签不变，只剩一个时抽屉补新标签
    func detachCurrentTab() {
        guard drawer != nil,
              let session = drawerSessions.takeCurrentSession() else { return }
        let sessions = TerminalSessionsViewModel()
        sessions.adopt(session: session)
        openWindow(with: sessions)
    }

    // MARK: - 普通窗口

    func openNormalWindow() {
        openWindow(with: TerminalSessionsViewModel())
    }

    /// 统一开窗：⌘N 新窗口传新 VM；抽屉转出传迁移 VM（会话保活）
    private func openWindow(with sessions: TerminalSessionsViewModel) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "终端"
        // iTerm2 式深色一体化：透明标题栏 + 黑底，红绿灯悬浮其上
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .black
        window.appearance = NSAppearance(named: .darkAqua)
        // ⌘, 直达终端设置
        ModuleSettingsShortcut.install(for: window, moduleID: "terminal")
        window.contentView = NSHostingView(rootView: TerminalTabsView(viewModel: sessions))
        windowSessionsMetadata[ObjectIdentifier(window)] = sessions
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("iMacTerminalWindow")
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // 焦点直达终端（转出场景立即可输入）
        if let view = sessions.currentView {
            DispatchQueue.main.async {
                window.makeFirstResponder(view)
            }
        }
        normalWindows.append(window)
        DockPolicyManager.shared.push()
    }

    /// 窗口 → 会话映射（关闭窗口时终止其全部会话）
    private var windowSessionsMetadata: [ObjectIdentifier: TerminalSessionsViewModel] = [:]

    // MARK: - SSH 直连

    /// 公开入口（SSHStore 命令刷新用）
    func connectSSHPublic(_ host: SSHHost) {
        connectSSH(host)
    }

    private func connectSSH(_ host: SSHHost) {
        toggleDrawer() // 确保抽屉可见
        var command = "ssh \(host.user)@\(host.host)"
        if host.port != 22 {
            command += " -p \(host.port)"
        }
        if !host.keyPath.isEmpty {
            command += " -i \(host.keyPath.replacingOccurrences(of: " ", with: "\\ "))"
        }
        drawerSessions.send(txt: command + "\n")
    }

    // MARK: - AI 命令助手

    private var assistantWindow: NSPanel?

    func openAssistant() {
        if assistantWindow == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.title = "AI 命令助手"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(
                rootView: TerminalAssistantView { [weak self] command in
                    self?.insertCommandToTerminal(command)
                    self?.assistantWindow?.orderOut(nil)
                }
            )
            assistantWindow = panel
        }
        if let screen = ScreenPicker.preferred() {
            let frame = screen.visibleFrame
            assistantWindow?.setFrameOrigin(NSPoint(x: frame.midX - 230, y: frame.midY))
        }
        NSApp.activate(ignoringOtherApps: true)
        assistantWindow?.makeKeyAndOrderFront(nil)
    }

    /// 把命令插入终端（回车由用户检查后自行按，避免误执行）
    func insertCommandToTerminal(_ command: String) {
        toggleDrawer()
        drawerSessions.send(txt: command)
    }

    // MARK: - 菜单触发

    @objc private func toggleDrawerFromMenu() {
        toggleDrawer()
    }

    @objc private func openNormalWindowFromMenu() {
        openNormalWindow()
    }

    @objc private func openAssistantFromMenu() {
        openAssistant()
    }
}

// MARK: - 窗口代理（关闭时更新 Dock 策略）

extension TerminalModule: NSWindowDelegate {
    nonisolated func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        Task { @MainActor in
            self.normalWindows.removeAll { $0 === window }
            // 终止该窗口全部终端会话
            if let sessions = self.windowSessionsMetadata.removeValue(forKey: ObjectIdentifier(window)) {
                for session in sessions.sessions {
                    for pane in session.panes {
                        pane.view.process?.terminate()
                    }
                }
            }
            DockPolicyManager.shared.pop()
        }
    }
}
