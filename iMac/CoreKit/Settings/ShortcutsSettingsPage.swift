import AppKit
import SwiftUI

/// 快捷键设置页：可视化改键（录制器）+ 恢复默认。
/// 当前热键注册在各模块 activate() 内，此处通过 HotkeyCenter 重注册实现改键。
struct ShortcutsSettingsPage: View {
    /// 热键项描述（id → 模块重新注册）
    struct HotkeyEntry: Identifiable {
        var id: String { key }
        let key: String
        let title: String
        let defaultCombo: KeyCombo

        func currentCombo() -> KeyCombo {
            HotkeyStore.load(key: key) ?? defaultCombo
        }
    }

    /// 热键持久化（UserDefaults JSON）
    enum HotkeyStore {
        private static let prefix = "hotkey.override."

        static func load(key: String) -> KeyCombo? {
            guard let raw = UserDefaults.standard.string(forKey: prefix + key),
                  let data = raw.data(using: .utf8),
                  let combo = try? JSONDecoder().decode(KeyCombo.self, from: data)
            else { return nil }
            return combo
        }

        static func save(key: String, combo: KeyCombo?) {
            if let combo,
               let data = try? JSONEncoder().encode(combo),
               let raw = String(data: data, encoding: .utf8) {
                UserDefaults.standard.set(raw, forKey: prefix + key)
            } else {
                UserDefaults.standard.removeObject(forKey: prefix + key)
            }
        }
    }

    /// 全部可改键位（与各模块注册一致）
    private var entries: [HotkeyEntry] {
        [
            HotkeyEntry(key: "launcher.toggle", title: "启动台", defaultCombo: KeyCombo(keyCode: VK.space, modifiers: [.option])),
            HotkeyEntry(key: "terminal.toggle", title: "终端热键窗", defaultCombo: KeyCombo(keyCode: VK.space, modifiers: [.option, .shift])),
            HotkeyEntry(key: "clipboard.openPanel", title: "剪贴板面板", defaultCombo: KeyCombo(keyCode: VK.v, modifiers: [.command, .shift])),
            HotkeyEntry(key: "screenshot.start", title: "截图", defaultCombo: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift])),
            HotkeyEntry(key: "screenshot.quickSave", title: "快速截图保存", defaultCombo: KeyCombo(keyCode: VK.s, modifiers: [.command, .shift])),
            HotkeyEntry(key: "screenshot.history", title: "截图历史", defaultCombo: KeyCombo(keyCode: VK.l, modifiers: [.command, .shift])),
            HotkeyEntry(key: "translate.selection", title: "划词翻译", defaultCombo: KeyCombo(keyCode: VK.d, modifiers: [.option])),
            HotkeyEntry(key: "translate.screenshot", title: "截图翻译", defaultCombo: KeyCombo(keyCode: VK.s, modifiers: [.option])),
            HotkeyEntry(key: "translate.input", title: "输入翻译", defaultCombo: KeyCombo(keyCode: VK.a, modifiers: [.option])),
            HotkeyEntry(key: "translate.history", title: "翻译历史", defaultCombo: KeyCombo(keyCode: VK.h, modifiers: [.option])),
        ]
    }

    var body: some View {
        Form {
            Section("全局快捷键") {
                ForEach(entries) { entry in
                    HotkeyRecorderView(
                        title: entry.title,
                        initialCombo: entry.currentCombo()
                    ) { newCombo in
                        apply(newCombo, to: entry)
                    }
                }
            }

            Section("操作") {
                Button("全部恢复默认") {
                    for entry in entries {
                        HotkeyStore.save(key: entry.key, combo: nil)
                    }
                    reapplyAll()
                }
            }

            Section("说明") {
                Text("点击右侧键位进入录制态 → 按下新组合键即生效；Esc 取消录制。修改立即应用，无需重启。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("快捷键")
    }

    private func apply(_ combo: KeyCombo?, to entry: HotkeyEntry) {
        HotkeyStore.save(key: entry.key, combo: combo)
        reapplyAll()
    }

    /// 重注册全部热键（模块读 HotkeyStore 覆盖默认值）
    private func reapplyAll() {
        ModuleRegistry.shared.modules.forEach { module in
            module.deactivate()
            module.activate()
        }
    }
}
