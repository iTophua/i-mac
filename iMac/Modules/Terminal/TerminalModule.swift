import AppKit
import ScreenCaptureKit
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
    /// 窗口 → 会话映射（关闭窗口时终止其全部会话）
    private var windowSessionsMetadata: [ObjectIdentifier: TerminalSessionsViewModel] = [:]
    private var assistantWindow: NSPanel?
    private var assistantCloseObserver: NSObjectProtocol?
    private let assistantViewModel = TerminalAssistantViewModel()

    private override init() {
        super.init()
    }

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(Self.toggleHotkey) { [weak self] in
            self?.toggleDrawer()
        }
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "terminal.toggle",
                title: "打开终端",
                subtitle: "终端模块 · \(Self.toggleHotkey.displayString)",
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
        // SSH 主机命令（已存的主机 + 之后设置页的增删都走这一个入口）
        SSHCommandRefresher.refresh()
        // 终端容器里的 ⌘N
        TerminalKeysMonitor.newWindowHandler = { [weak self] in self?.openNormalWindow() }
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://terminal-debugtoggle（抽屉开合）/
        // terminal-debugwindow（最近一个普通窗口开合）/ terminal-debugdetach（抽屉整体
        // 转窗口）/ terminal-debugstate（抽屉状态打到日志）/ terminal-debugfind
        // （让 shell 打几行输出、开查找条搜一处、落一张抽屉内容快照）
        for (id, title, action) in [
            ("terminal.debugtoggle", "终端抽屉自检", { [weak self] in self?.toggleDrawer() }),
            ("terminal.debugwindow", "终端窗口自检", { [weak self] in self?.debugToggleWindow() }),
            ("terminal.debugdetach", "终端抽屉转窗口自检", { [weak self] in self?.detachDrawer() }),
            ("terminal.debugstate", "终端状态自检", { [weak self] in self?.debugLogState() }),
            ("terminal.debugfind", "终端查找条自检", { [weak self] in self?.debugExerciseFind() }),
        ] {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: id,
                    title: title,
                    subtitle: "终端模块 · 开发自测",
                    symbolName: "terminal",
                    keywords: ["debug", "终端自检"]
                ) { action() }
            )
        }
        #endif
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        TerminalKeysMonitor.newWindowHandler = nil
        // 启动台命令一并摘掉（其他模块的惯例）：留着的话，停用后仍能从启动台点出
        // 抽屉 / 窗口，SSH 命令还会在设置页一改动时重新挂上去
        for command in CommandRegistry.shared.commands where Self.ownsCommand(command.id) {
            CommandRegistry.shared.unregister(id: command.id)
        }
        // 抽屉只收起不销毁：里面的会话保活，重新启用后原样回来
        drawer?.hide()
        // 关窗 / 关助手会连会话一起结束，只在用户停用模块时做——停用时启用状态已先
        // 写成 false。设置页改热键走的也是 deactivate + activate，那时不能把开着
        // 终端里的活儿杀了
        if !ModuleRegistry.shared.isEnabled("terminal") {
            assistantWindow?.close()
            normalWindows.forEach { $0.close() }
            normalWindows.removeAll()
        }
    }

    /// 本模块注册的启动台命令（停用时整批摘掉）
    private static func ownsCommand(_ id: String) -> Bool {
        id == "terminal.toggle" || id == "terminal.newWindow"
            || id.hasPrefix(SSHCommandRefresher.commandIDPrefix)
            || id.hasPrefix("terminal.debug")
    }

    /// 还在跑 shell 的格子数（抽屉 + 普通窗口）。重新启动 app 会结束它们，
    /// 在线更新装完要重启时拿这个数提示
    var runningPaneCount: Int {
        let models = [drawerSessions] + Array(windowSessionsMetadata.values)
        return models.reduce(0) { total, model in
            total + model.sessions.reduce(0) {
                $0 + $1.panes.filter { $0.state == .running && $0.view.process != nil }.count
            }
        }
    }

    deinit {
        // 抽屉会话随模块释放
    }

    func menuItems() -> [NSMenuItem] {
        let drawerItem = NSMenuItem(
            title: "打开终端  \(Self.toggleHotkey.displayString)",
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

    /// 呼出 / 隐藏热键（与注册同源；菜单、启动台里的文案跟着它走，不写死）
    private static var toggleHotkey: KeyCombo {
        HotkeyCenter.resolveCombo(key: "terminal.toggle", default: KeyCombo(keyCode: VK.space, modifiers: [.option, .shift]))
    }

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
            // Esc 在终端里是高频键（vim / less / vi 模式），不能被抽屉当成「收起」
            drawer = BottomDrawerController(content: hosting, widthFraction: 0.85, height: 540, closesOnEscape: false)
            if let panel = drawer?.panel {
                ModuleSettingsShortcut.install(for: panel, moduleID: "terminal")
            }
        }
        drawer?.toggle()
    }

    /// 确保抽屉在屏上（SSH 直连 / 助手插入用）。不能用 toggle：抽屉开着时 toggle 是收起，
    /// 命令会被打进一个看不见的终端里执行
    private func showDrawer() {
        if drawer == nil {
            toggleDrawer() // 首次呼出：建抽屉并显示
        } else if drawer?.isVisible != true {
            drawer?.show()
        }
    }

    // MARK: - 抽屉转独立窗口

    /// 当前全局终端整体转为独立窗口：会话随窗口迁移；全局终端重置为新会话，
    /// 下次 ⌥⇧Space 呼出即是全新终端（与独立窗口互不相干）。
    func detachDrawer() {
        guard let drawer else { return }
        #if DEBUG
        debugOldDrawer = drawer
        debugOldPanel = drawer.panel
        #endif
        let sessions = drawerSessions
        self.drawer = nil // 下次呼出重建抽屉（承载新 VM 的宿主视图）
        drawerSessions = TerminalSessionsViewModel()
        // 旧抽屉的视图树先把终端视图让出来。它和新窗口挂的是同一个 VM：收起动画期间
        // 只要再渲染一次（新标签、标题上报），就会把刚迁走的格子重新接回自己这边，
        // 新窗口里剩个空壳
        let blank = NSView()
        blank.wantsLayer = true
        blank.layer?.backgroundColor = NSColor.black.cgColor
        drawer.panel.contentView = blank
        openWindow(with: sessions)
        // 旧抽屉收起后彻底关掉：上过屏的面板光丢引用不保证释放，它的宿主视图会一直
        // 抓着迁走的会话（连同终端缓冲）
        drawer.hide { drawer.dispose() }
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
        window.isReleasedWhenClosed = false
        // ⌘, 直达终端设置
        ModuleSettingsShortcut.install(for: window, moduleID: "terminal")
        window.contentView = NSHostingView(rootView: TerminalTabsView(viewModel: sessions))
        windowSessionsMetadata[ObjectIdentifier(window)] = sessions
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

    // MARK: - SSH 直连

    /// 公开入口（SSHStore 命令刷新用）
    func connectSSHPublic(_ host: SSHHost) {
        connectSSH(host)
    }

    private func connectSSH(_ host: SSHHost) {
        showDrawer()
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
                rootView: TerminalAssistantView(viewModel: assistantViewModel) { [weak self] command in
                    self?.insertCommandToTerminal(command)
                    self?.assistantWindow?.orderOut(nil)
                }
            )
            ModuleSettingsShortcut.install(for: panel, moduleID: "terminal")
            // 关窗即停掉在途请求：面板平时是 orderOut 收起的，SwiftUI 的 onDisappear 靠不住
            assistantCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.assistantViewModel.cancel() }
            }
            assistantWindow = panel
        }
        if let screen = ScreenPicker.preferred() {
            let frame = screen.visibleFrame
            if let panel = assistantWindow {
                // 按面板实际宽度居中（面板可缩放，不能按初始宽度算）
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        assistantWindow?.makeKeyAndOrderFront(nil)
    }

    /// 把命令插入终端（回车由用户检查后自行按，避免误执行）
    func insertCommandToTerminal(_ command: String) {
        showDrawer()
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

    // MARK: - 自检（DEBUG）

    #if DEBUG
    /// 转窗口前的旧抽屉：在真实进程里确认它收场后确实被释放
    private weak var debugOldDrawer: BottomDrawerController?
    private weak var debugOldPanel: NSWindow?
    #endif

    private func debugToggleWindow() {
        if let last = normalWindows.last, last.isVisible {
            last.close()
        } else {
            openNormalWindow()
        }
    }

    /// 抽屉状态打一行日志。NSLog 在 log show 里不一定读得到，启动参数
    /// -terminal.debugStateLog <路径> 指定文件时同时追加到文件
    private func debugLogState() {
        #if DEBUG
        let panel = drawer?.panel
        let frame = panel.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "-"
        let responder = panel?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
        let focused = drawerSessions.focusedPaneIndex(in: panel).map(String.init) ?? "nil"
        var searching = ""
        if drawerSessions.isSearching {
            let selection = drawerSessions.currentView?.getSelection() ?? "nil"
            searching = " term=\(drawerSessions.searchText) summary=\(drawerSessions.searchIndex)/\(drawerSessions.searchTotal) selection=\(selection)"
        }
        let line = "[terminal-debug] drawerVisible=\((panel?.isVisible ?? false) ? 1 : 0) frame=\(frame) isKey=\((panel?.isKeyWindow ?? false) ? 1 : 0) keyWindowIsDrawer=\(panel != nil && NSApp.keyWindow === panel ? 1 : 0) appActive=\(NSApp.isActive ? 1 : 0) firstResponder=\(responder) focusedPane=\(focused) startedPanes=\(drawerSessions.startedPaneIDs.count) oldDrawerAlive=\(debugOldDrawer != nil ? 1 : 0) oldPanelAlive=\(debugOldPanel != nil ? 1 : 0) windowCount=\(NSApp.windows.count) searching=\(drawerSessions.isSearching ? 1 : 0)\(searching)"
        NSLog("[iMac]%@", line)
        if let path = UserDefaults.standard.string(forKey: "terminal.debugStateLog"),
           let data = (Date().formatted(date: .omitted, time: .standard) + " " + line + "\n").data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
        #endif
    }

    /// 让抽屉里的 shell 打几行带关键词的输出，开查找条搜到第二处，落一张抽屉内容快照。
    /// 启动参数：-terminal.debugFindTerm 关键词、-terminal.debugSnapshotPath 输出路径
    private func debugExerciseFind() {
        #if DEBUG
        showDrawer()
        let term = UserDefaults.standard.string(forKey: "terminal.debugFindTerm") ?? "error"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, let view = self.drawerSessions.currentView else { return }
            view.send(txt: "printf '\\033[2J\\033[H'; printf '%s\\n' 'alpha line' 'beta line' '\(term) one' 'gamma line' 'delta line' '\(term) two' 'epsilon line'\n")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.drawerSessions.beginSearch()
                self.drawerSessions.searchText = term
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.drawerSessions.findNext()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        self.debugLogState()
                        self.debugSnapshot()
                    }
                }
            }
        }
        #endif
    }

    /// 写抽屉窗口的真实画面。cacheDisplay 画得出 SwiftUI 和选区，却画不出终端文字
    /// （实测，原因没深究），所以走 ScreenCaptureKit 截自己的窗口（需要本 app 已有录屏权限）
    private func debugSnapshot() {
        #if DEBUG
        guard let path = UserDefaults.standard.string(forKey: "terminal.debugSnapshotPath"),
              let panel = drawer?.panel, panel.isVisible
        else { return }
        let windowID = CGWindowID(panel.windowNumber)
        let size = panel.frame.size
        let scale = panel.backingScaleFactor
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                  let window = content.windows.first(where: { $0.windowID == windowID })
            else { return }
            let configuration = SCStreamConfiguration()
            configuration.width = Int(size.width * scale)
            configuration.height = Int(size.height * scale)
            guard let image = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
            ) else { return }
            let rep = NSBitmapImageRep(cgImage: image)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        #endif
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
