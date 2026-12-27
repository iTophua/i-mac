import AppKit
import Defaults

extension Defaults.Keys {
    /// 数字键切页签的修饰键（Carbon 位标记：⌘ 256、⌥ 2048、⌃ 4096；0 是关）。默认 ⌘，同 NookX
    static let islandTabNumberShortcutModifiers = Key<Int>("islandTabNumberShortcutModifiers", default: 256)
}

/// 「修饰键 + 数字」直达页签（默认 ⌘，对标 NookX 2026-12-25 实拍：指针停在展开的岛上时，在任何 app 前台下按都切；
/// 按住修饰键时页签右上角出数字提示）。数字 1–9 是主键盘一排的，小键盘的不认。
///
/// 指针在岛上期间挂一个全局键监听，离开 / 收起就摘。全局监听拦不住事件，所以前台 app 也会收到这个组合键
///（NookX 也一样）；iMac 自己是前台时走本地监听，事件被吞掉，不会再去触发 app 菜单里的同名项。
/// iMac 别的模块要是把同一个组合键注册成了全局热键（比如截图），两边会一起触发——这里不查重，
/// 由用户在设置里把修饰键错开
///
/// 不跟 Atoll 的 `enableShortcuts` 总闸走：iMac 启动时为了关停 Atoll 自带的 KeyboardShortcuts 热键
/// 会把那个键写成 false（见 iMacApp），数字键切页签是 iMac 自己的全局监听，只认「修饰键」是不是设成「关」
@MainActor
enum IslandTabShortcuts {
    /// 可选的修饰键：关放在最后
    static let choices: [Int] = [256, 2048, 4096, 256 + 2048, 256 + 4096, 2048 + 4096, 256 + 2048 + 4096, 0]

    static var carbonModifiers: Int { Defaults[.islandTabNumberShortcutModifiers] }

    /// 此刻生效没有：修饰键没设成「关」（0）就生效
    static var isEnabled: Bool { carbonModifiers != 0 }

    /// 所选修饰键此刻按着没有（大写锁定、功能键这类系统总会带上的位不算）。
    /// 设成「关」时永远是假——不然不按任何键数字提示也会出来
    static var isModifierHeld: Bool {
        guard isEnabled else { return false }
        return NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]) == eventModifiers(carbonModifiers)
    }

    static func title(_ carbon: Int) -> String {
        if carbon == 0 { return "关" }
        var parts: [String] = []
        if carbon & 256 != 0 { parts.append("⌘") }
        if carbon & 2048 != 0 { parts.append("⌥") }
        if carbon & 4096 != 0 { parts.append("⌃") }
        return parts.joined()
    }

    // MARK: 监听

    /// 哪几块屏的岛正被指针停着。一个进程共用一份监听，最后一块屏走了才摘
    private static var activeOwners: Set<UUID> = []
    private static var globalMonitor: Any?
    private static var localMonitor: Any?

    /// 某块屏的岛要不要接数字键
    static func setActive(_ active: Bool, owner: UUID) {
        if active {
            activeOwners.insert(owner)
        } else {
            activeOwners.remove(owner)
        }
        let wanted = !activeOwners.isEmpty && isEnabled
        if wanted, globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                // 先把要用的读出来再回主线程（NSEvent 不能跨线程传）
                let keyCode = event.keyCode
                let modifierFlags = event.modifierFlags
                Task { @MainActor in
                    selectTab(keyCode: keyCode, modifierFlags: modifierFlags)
                }
            }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                selectTab(for: event) ? nil : event
            }
        } else if !wanted, globalMonitor != nil {
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            globalMonitor = nil
            localMonitor = nil
        }
    }

    /// 这个键事件是不是「修饰键 + 数字」，是就切页签并返回真。修饰键必须恰好是设的那几个
    ///（多按一个 ⇧ 之类的都不算，那是别的组合）；越界（只有 3 个页签却按了 5）不处理
    static func selectTab(for event: NSEvent) -> Bool {
        selectTab(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
    }

    private static func selectTab(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        guard isEnabled, modifierFlags.intersection([.command, .option, .control, .shift]) == eventModifiers(carbonModifiers),
              let digit = digits[keyCode] else { return false }
        let tabs = TabSelectionView.orderedTabs()
        guard tabs.indices.contains(digit - 1) else { return false }
        TabSelectionView.select(tabs[digit - 1])
        return true
    }

    private static let digits: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
    ]

    private static func eventModifiers(_ carbon: Int) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & 256 != 0 { flags.insert(.command) }
        if carbon & 2048 != 0 { flags.insert(.option) }
        if carbon & 4096 != 0 { flags.insert(.control) }
        return flags
    }
}
