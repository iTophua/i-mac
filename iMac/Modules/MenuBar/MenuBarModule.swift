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

/// 菜单栏管理模块（macOS 27+ 内嵌引擎，不依赖外部 app）：
/// - 引擎 = MenuBarClientCore 评估模式断言（MenuBarEngine）
/// - 一键隐藏全部第三方菜单栏图标，白名单 app 保留（设置页管理）
/// - ⌥H 全局热键 / 托盘菜单 / 启动台命令三个入口
/// - 断言进程持有：app 退出/崩溃系统自动复原（无残留风险）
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
            self?.toggleHidden()
        }

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "menubar.toggleHidden",
                title: "隐藏/显示菜单栏图标",
                subtitle: "菜单栏管理模块 · ⌥H",
                symbolName: "sidebar.leading",
                keywords: ["menubar", "菜单栏", "hide", "隐藏", "图标"]
            ) { [weak self] in
                self?.toggleHidden()
            }
        )

        // 恢复上次隐藏态（跨启动一致；引擎不可用则跳过）
        if engine.isAvailable, engine.persistedHidden {
            engine.setHidden(true)
        }
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        CommandRegistry.shared.unregister(id: "menubar.toggleHidden")
        // 停用模块 = 图标全部复原（偏好保留：再次启用可恢复隐藏态）
        engine.release()
    }

    // MARK: - 动作

    @objc private func toggleHidden() {
        guard engine.isAvailable else {
            NSSound.beep()
            return
        }
        let result = engine.toggle()
        mbLog("toggleHidden：→ hidden=\(result)（断言=\(MenuBarEngine.shared.isHidden)）")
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
        let toggle = NSMenuItem(
            title: engine.isHidden ? "显示菜单栏图标" : "隐藏菜单栏图标",
            action: #selector(toggleHidden),
            keyEquivalent: ""
        )
        toggle.target = self
        toggle.keyEquivalentModifierMask = [.option]
        toggle.keyEquivalent = "h"
        let settings = NSMenuItem(
            title: "菜单栏设置…",
            action: #selector(openSettings),
            keyEquivalent: ""
        )
        settings.target = self
        return [toggle, NSMenuItem.separator(), settings]
    }

    var settingsView: AnyView? {
        AnyView(MenuBarEngineSettingsView(engine: engine))
    }
}

// MARK: - 设置页：隐藏开关 + 白名单管理 + 说明

private struct MenuBarEngineSettingsView: View {
    let engine: MenuBarEngine

    @State private var apps: [(bundleID: String, name: String)] = []
    @State private var hidden = false
    @State private var whitelist: Set<String> = []
    @State private var refreshTick = 0

    var body: some View {
        Form {
            if !engine.isAvailable {
                Section {
                    Label("此功能需要 macOS 27（当前系统无菜单栏管理引擎）", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            } else {
                Section("一键隐藏") {
                    Toggle("隐藏第三方菜单栏图标", isOn: Binding(
                        get: { hidden },
                        set: { hidden = engine.setHidden($0) }
                    ))
                    Text("开启后除白名单外的图标全部隐藏（时钟/控制中心/WiFi 等系统项不受影响）。再次点击或 ⌥H 恢复。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    if apps.isEmpty {
                        Text("未发现带菜单栏图标的应用")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(apps, id: \.bundleID) { app in
                            Toggle(app.name, isOn: Binding(
                                get: { whitelist.contains(app.bundleID) },
                                set: { on in
                                    if on {
                                        whitelist.insert(app.bundleID)
                                    } else {
                                        whitelist.remove(app.bundleID)
                                    }
                                    engine.whitelist = Array(whitelist)
                                    engine.reassertIfHidden()
                                }
                            ))
                        }
                    }
                    Button("刷新列表") {
                        reload()
                    }
                } header: {
                    Text("隐藏时保留（白名单）")
                } footer: {
                    Text("白名单外的应用图标在隐藏期间不可见；系统项恒保留。")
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
        .onAppear {
            reload()
            hidden = engine.isHidden
            whitelist = Set(engine.whitelist)
        }
        .onChange(of: refreshTick) { _, _ in
            // 菜单项等外部入口切换后，页面重新打开时刷新（简单触发器）
            hidden = engine.isHidden
        }
    }

    private func reload() {
        apps = MenuBarEngine.menuBarApps()
        whitelist = Set(engine.whitelist)
        refreshTick &+= 1
    }
}
