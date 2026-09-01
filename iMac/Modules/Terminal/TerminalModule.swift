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
    /// 抽屉里的终端视图引用（SSH 直连/命令注入用）
    private var drawerTerminal: LocalProcessTerminalView?
    /// 普通终端窗口
    private var normalWindows: [NSWindow] = []

    private override init() {
        super.init()
    }

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(
            KeyCombo(keyCode: VK.space, modifiers: [.option, .shift])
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
        updateDockPolicy()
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
            let hosting = NSHostingView(rootView: TerminalDrawerView())
            hosting.autoresizingMask = [.width, .height]
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.7, height: 420)
            // 取出实际终端视图引用（hosting 层级里找 LocalProcessTerminalView）
            drawerTerminal = findTerminalView(in: hosting)
        }
        drawer?.toggle()
    }

    private func findTerminalView(in view: NSView) -> LocalProcessTerminalView? {
        if let terminal = view as? LocalProcessTerminalView {
            return terminal
        }
        for subview in view.subviews {
            if let found = findTerminalView(in: subview) {
                return found
            }
        }
        return nil
    }

    // MARK: - 普通窗口

    func openNormalWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "终端"
        window.contentView = NSHostingView(rootView: TerminalHostView())
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("iMacTerminalWindow")
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        normalWindows.append(window)
        updateDockPolicy()
    }

    // MARK: - Dock 动态显隐

    /// 有普通窗口 → 显示 Dock；全部关闭 → 隐藏（LSUIElement 默认形态）
    private func updateDockPolicy() {
        let hasVisibleWindows = !normalWindows.filter(\.isVisible).isEmpty
        let target: NSApplication.ActivationPolicy = hasVisibleWindows ? .regular : .accessory
        guard NSApp.activationPolicy() != target else { return }
        NSApp.setActivationPolicy(target)
    }

    // MARK: - SSH 直连

    /// 公开入口（SSHStore 命令刷新用）
    func connectSSHPublic(_ host: SSHHost) {
        connectSSH(host)
    }

    private func connectSSH(_ host: SSHHost) {
        toggleDrawer() // 确保抽屉可见
        guard let terminal = drawerTerminal else { return }
        var command = "ssh \(host.user)@\(host.host)"
        if host.port != 22 {
            command += " -p \(host.port)"
        }
        if !host.keyPath.isEmpty {
            command += " -i \(host.keyPath.replacingOccurrences(of: " ", with: "\\ "))"
        }
        terminal.send(txt: command + "\n")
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
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            assistantWindow?.setFrameOrigin(NSPoint(x: frame.midX - 230, y: frame.midY))
        }
        NSApp.activate(ignoringOtherApps: true)
        assistantWindow?.makeKeyAndOrderFront(nil)
    }

    /// 把命令插入终端（回车由用户检查后自行按，避免误执行）
    func insertCommandToTerminal(_ command: String) {
        toggleDrawer()
        drawerTerminal?.send(txt: command)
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
            self.updateDockPolicy()
        }
    }
}
