import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 引擎诊断日志（/tmp/imac_menubar_dbg.log）
func mbLog(_ message: String) {
    let line = "\(Date().timeIntervalSince1970)] \(message)\n"
    let url = URL(fileURLWithPath: "/tmp/imac_menubar_dbg.log")
    if let handle = try? FileHandle(forWritingTo: url) {
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        if let data = line.data(using: .utf8) { try? handle.write(contentsOf: data) }
    } else {
        try? line.data(using: .utf8)?.write(to: url)
    }
}

/// 菜单栏管理模块（macOS 27+ 内嵌引擎）：
/// 原分区模型语义——设置页逐个应用开关图标显示/隐藏，持久生效；
/// ⌥H 临时显示全部 ↔ 恢复布局；断言进程持有（退出/崩溃自动复原）。
@MainActor
final class MenuBarModule: NSObject, AppModule {
    static let shared = MenuBarModule()

    let id = "menubar"
    let displayName = "菜单栏管理"
    let symbolName = "sidebar.leading"

    private var hotkeyID: UInt32?

    private override init() {
        super.init()
    }

    private var engine: MenuBarEngine { MenuBarEngine.shared }

    // MARK: - 生命周期

    func activate() {
        // 全局热键 ⌥H（可在设置改键）
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "menubar.toggleHidden", default: KeyCombo(keyCode: VK.h, modifiers: [.option]))
        ) { [weak self] in
            self?.toggleReveal()
        }

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "临时显示全部/恢复菜单栏图标",
                subtitle: "菜单栏管理模块 · ⌥H",
                symbolName: "sidebar.leading",
                keywords: ["menubar", "菜单栏", "hide", "隐藏", "图标"]
            ) { [weak self] in
                self?.toggleReveal()
            }
        )

        engine.start()
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
        // 停用模块 = 图标全部复原（隐藏配置保留，再启用恢复）
        engine.stop()
    }

    // MARK: - 动作

    @objc private func toggleReveal() {
        guard engine.isAvailable, !engine.hiddenBundles.isEmpty else {
            NSSound.beep()
            return
        }
        engine.toggleReveal()
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showWindow()
        NotificationCenter.default.post(name: .iMacOpenModuleSettings, object: id)
    }

    // MARK: - 菜单与设置

    func menuItems() -> [NSMenuItem] {
        guard engine.isAvailable else {
            return [
                NSMenuItem(
                    title: "菜单栏隐藏需要 macOS 27",
                    action: nil,
                    keyEquivalent: ""
                )
            ]
        }
        var items: [NSMenuItem] = []
        if !engine.hiddenBundles.isEmpty {
            let reveal = NSMenuItem(
                title: engine.isRevealed ? "恢复隐藏的图标" : "临时显示全部图标",
                action: #selector(toggleReveal),
                keyEquivalent: "h"
            )
            reveal.target = self
            reveal.keyEquivalentModifierMask = [.option]
            items.append(reveal)
        }
        let settings = NSMenuItem(
            title: "菜单栏设置…",
            action: #selector(openSettings),
            keyEquivalent: ""
        )
        settings.target = self
        if !items.isEmpty {
            items.append(NSMenuItem.separator())
        }
        items.append(settings)
        return items
    }

    var settingsView: AnyView? {
        AnyView(MenuBarEngineSettingsView(engine: engine))
    }
}

// MARK: - 设置页：逐应用显示/隐藏（原分区模型的等价表达）

private struct MenuBarEngineSettingsView: View {
    let engine: MenuBarEngine

    @State private var apps: [(bundleID: String, name: String)] = []
    @State private var hidden: Set<String> = []
    @State private var revealed = false

    var body: some View {
        Form {
            if !engine.isAvailable {
                Section {
                    Label("此功能需要 macOS 27（当前系统无菜单栏管理引擎）", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else {
                Section {
                    if apps.isEmpty {
                        Text("未发现带菜单栏图标的应用")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(apps, id: \.bundleID) { app in
                            Toggle(app.name, isOn: Binding(
                                get: { !hidden.contains(app.bundleID) },
                                set: { show in
                                    engine.setApp(app.bundleID, hidden: !show)
                                    hidden = engine.hiddenBundles
                                    revealed = engine.isRevealed
                                }
                            ))
                        }
                    }
                    Button("刷新列表") {
                        Task {
                            await engine.refreshFromSettings()
                            reload()
                        }
                    }
                } header: {
                    Text("图标显示")
                } footer: {
                    Text("关闭的应用图标从菜单栏移除并持续生效；新出现的应用默认显示。⌥H 临时显示全部，再按恢复。时钟、控制中心、WiFi 等系统项不受影响。")
                        .font(.caption)
                }
            }

            Section("说明") {
                Text("引擎直调 macOS 27 系统框架（评估模式断言），无外部依赖；断言随进程持有，iMac 退出或崩溃时菜单栏自动复原。\n\n已知边界：不支持拖拽重排图标（系统布局表协议不开放）；时钟、控制中心、Siri 为系统钉死项。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("菜单栏管理")
        .onAppear { reload() }
    }

    private func reload() {
        apps = MenuBarEngine.menuBarApps()
        hidden = engine.hiddenBundles
        revealed = engine.isRevealed
    }
}
