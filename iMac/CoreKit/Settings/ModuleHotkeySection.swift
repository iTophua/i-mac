import AppKit
import SwiftUI

/// 模块级热键设置区：供各模块设置页内嵌。
/// 每行 = 录制器 + 恢复默认；保存后全模块重注册（HotkeyStore → activate 重读）。
/// 组合键与其他模块冲突时红字提示并保留（Carbon 层后注册者生效，提示用户调整）。
struct ModuleHotkeySection: View {
    struct Entry: Identifiable {
        var id: String { key }
        let key: String
        let title: String
        let defaultCombo: KeyCombo

        var current: KeyCombo {
            ShortcutsSettingsPage.HotkeyStore.load(key: key) ?? defaultCombo
        }
    }

    /// 所属模块 id：改键后只重启该模块（全模块重启会连带灵动岛/Thaw
    /// 整个系统重启，抢焦点导致设置面板"消失"）
    let moduleID: String
    let entries: [Entry]
    @State private var conflictKey: String?

    var body: some View {
        Section {
            ForEach(entries) { entry in
                HotkeyRecorderView(
                    title: entry.title,
                    initialCombo: entry.current
                ) { newCombo in
                    apply(newCombo, to: entry)
                }
                if conflictKey == entry.key {
                    Label("与其他模块快捷键冲突，请更换组合", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Button("恢复本模块默认") {
                entries.forEach { ShortcutsSettingsPage.HotkeyStore.save(key: $0.key, combo: nil) }
                reapplyAll()
            }
        } header: {
            Text("全局快捷键")
        } footer: {
            Text("点击键位进入录制 → 按新组合键立即生效；Esc 取消。修改全局生效，无需重启。")
        }
    }

    private func apply(_ combo: KeyCombo?, to entry: Entry) {
        // 冲突检测：同一组合键出现在其他键位上
        if let combo {
            let conflict = entries.first { other in
                other.key != entry.key && other.current == combo
            }
            conflictKey = conflict.map(\.key)
        } else {
            conflictKey = nil
        }
        ShortcutsSettingsPage.HotkeyStore.save(key: entry.key, combo: combo)
        reapplyAll()
    }

    private func reapplyAll() {
        // 只重启所属模块（热键在其 activate 内注册）
        if let module = ModuleRegistry.shared.module(id: moduleID) {
            module.deactivate()
            module.activate()
        }
    }
}

// MARK: - 各模块热键表（单一事实来源，集中页与模块页共用）

enum ModuleHotkeys {
    static func entries(for moduleID: String) -> [ModuleHotkeySection.Entry] {
        switch moduleID {
        case "launcher":
            return [.init(key: "launcher.toggle", title: "呼出启动台", defaultCombo: KeyCombo(keyCode: VK.space, modifiers: [.option]))]
        case "terminal":
            return [.init(key: "terminal.toggle", title: "呼出终端", defaultCombo: KeyCombo(keyCode: VK.space, modifiers: [.option, .shift]))]
        case "clipboard":
            return [.init(key: "clipboard.openPanel", title: "打开剪贴板面板", defaultCombo: KeyCombo(keyCode: VK.v, modifiers: [.command, .shift]))]
        case "screenshot":
            return [
                .init(key: "screenshot.start", title: "开始截图", defaultCombo: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift])),
                .init(key: "screenshot.quickSave", title: "快速截图保存", defaultCombo: KeyCombo(keyCode: VK.s, modifiers: [.command, .shift])),
                .init(key: "screenshot.history", title: "呼出截图历史", defaultCombo: KeyCombo(keyCode: VK.l, modifiers: [.command, .shift])),
            ]
        case "translate":
            return [
                .init(key: "translate.selection", title: "划词翻译", defaultCombo: KeyCombo(keyCode: VK.d, modifiers: [.option])),
                .init(key: "translate.screenshot", title: "截图翻译", defaultCombo: KeyCombo(keyCode: VK.s, modifiers: [.option])),
                .init(key: "translate.input", title: "输入翻译", defaultCombo: KeyCombo(keyCode: VK.a, modifiers: [.option])),
            ]
        case "menubar":
            return [.init(key: "menubar.toggleHidden", title: "隐藏/显示菜单栏图标", defaultCombo: KeyCombo(keyCode: VK.h, modifiers: [.option]))]
        default:
            return []
        }
    }
}
