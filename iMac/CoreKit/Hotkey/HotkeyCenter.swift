import AppKit
import Carbon.HIToolbox
import Carbon.HIToolbox.Events
import Foundation

/// Carbon 虚拟键码（镜像 kVK_ANSI_* 的稳定数值。
/// 新 SDK 的 Swift 接口不再导出 ANSI 别名，故此处自定义；数值与 Carbon Events.h 一致，不会变）。
enum VK {
    static let space: UInt32 = 0x31
    static let escape: UInt32 = 0x35
    static let `return`: UInt32 = 0x24
    static let tab: UInt32 = 0x30
    static let delete: UInt32 = 0x33
    static let a: UInt32 = 0x00
    static let s: UInt32 = 0x01
    static let d: UInt32 = 0x02
    static let f: UInt32 = 0x03
    static let h: UInt32 = 0x04
    static let g: UInt32 = 0x05
    static let z: UInt32 = 0x06
    static let x: UInt32 = 0x07
    static let c: UInt32 = 0x08
    static let v: UInt32 = 0x09
    static let b: UInt32 = 0x0B
    static let q: UInt32 = 0x0C
    static let w: UInt32 = 0x0D
    static let e: UInt32 = 0x0E
    static let r: UInt32 = 0x0F
    static let y: UInt32 = 0x10
    static let t: UInt32 = 0x11
    static let u: UInt32 = 0x20
    static let i: UInt32 = 0x22
    static let o: UInt32 = 0x1F
    static let p: UInt32 = 0x23
    static let j: UInt32 = 0x26
    static let k: UInt32 = 0x28
    static let l: UInt32 = 0x25
    static let n: UInt32 = 0x2D
    static let m: UInt32 = 0x2E
    static let zero: UInt32 = 0x1D
    static let one: UInt32 = 0x12
    static let two: UInt32 = 0x13
    static let three: UInt32 = 0x14
    static let four: UInt32 = 0x15
    static let five: UInt32 = 0x17
    static let six: UInt32 = 0x16
    static let seven: UInt32 = 0x1A
    static let eight: UInt32 = 0x1C
    static let nine: UInt32 = 0x19
}

/// 全局热键组合：虚拟键码 + 修饰键。
/// 修饰键以 Carbon 位标记存储（可持久化），展示时转换为 NSEvent 语义。
struct KeyCombo: Codable, Hashable {
    var keyCode: UInt32
    var carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.carbonModifiers = Self.carbonFlags(from: modifiers)
    }

    /// 至少需要一个修饰键，避免裸键全局热键劫持普通输入
    var isValid: Bool { carbonModifiers != 0 }

    var modifiers: NSEvent.ModifierFlags {
        Self.nsFlags(from: carbonModifiers)
    }

    /// 人类可读形式，如 "⌥Space"、"⌘⇧V"
    var displayString: String {
        var parts: [String] = []
        if carbonModifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        if carbonModifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if carbonModifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        parts.append(Self.keyName(for: keyCode))
        return parts.joined()
    }

    // MARK: - 转换

    static func carbonFlags(from modifiers: NSEvent.ModifierFlags) -> UInt32 {
        var flags: UInt32 = 0
        if modifiers.contains(.command) { flags |= UInt32(cmdKey) }
        if modifiers.contains(.option) { flags |= UInt32(optionKey) }
        if modifiers.contains(.control) { flags |= UInt32(controlKey) }
        if modifiers.contains(.shift) { flags |= UInt32(shiftKey) }
        return flags
    }

    static func nsFlags(from carbon: UInt32) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbon & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbon & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbon & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbon & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return flags
    }

    /// 常用键名（虚拟键码 → 显示名）
    static func keyName(for keyCode: UInt32) -> String {
        switch keyCode {
        case VK.space: return "Space"
        case VK.escape: return "Esc"
        case VK.return: return "↩"
        case VK.tab: return "⇥"
        case VK.delete: return "⌫"
        case VK.a: return "A"
        case VK.b: return "B"
        case VK.c: return "C"
        case VK.d: return "D"
        case VK.e: return "E"
        case VK.f: return "F"
        case VK.g: return "G"
        case VK.h: return "H"
        case VK.i: return "I"
        case VK.j: return "J"
        case VK.k: return "K"
        case VK.l: return "L"
        case VK.m: return "M"
        case VK.n: return "N"
        case VK.o: return "O"
        case VK.p: return "P"
        case VK.q: return "Q"
        case VK.r: return "R"
        case VK.s: return "S"
        case VK.t: return "T"
        case VK.u: return "U"
        case VK.v: return "V"
        case VK.w: return "W"
        case VK.x: return "X"
        case VK.y: return "Y"
        case VK.z: return "Z"
        case VK.one: return "1"
        case VK.two: return "2"
        case VK.three: return "3"
        case VK.four: return "4"
        case VK.five: return "5"
        case VK.six: return "6"
        case VK.seven: return "7"
        case VK.eight: return "8"
        case VK.nine: return "9"
        case VK.zero: return "0"
        default: return "Key(\(keyCode))"
        }
    }
}

/// 全局热键中心：基于 Carbon RegisterEventHotKey（macOS 上唯一可靠的全局热键注册方式）。
/// 线程安全：注册表用锁保护，回调统一派发到主线程。
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private var registeredCombos: [UInt32: KeyCombo] = [:]
    /// 组合键 → 热键 id，用于同组合键去重（后注册替换先注册）
    private var comboIndex: [KeyCombo: UInt32] = [:]
    private var nextID: UInt32 = 1
    private var eventHandlerRef: EventHandlerRef?
    private let lock = NSLock()

    private static let signature: OSType = 0x69_4D_61_63 // 'iMac'

    private init() {}

    deinit {
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    /// 注册全局热键；同一组合键重复注册时替换旧的。返回热键 id（注销用），失败返回 nil。
    @discardableResult
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> UInt32? {
        guard combo.isValid else { return nil }
        installEventHandlerIfNeeded()

        // 同组合键已存在则先注销，保持"后注册者生效"语义
        if let existingID = comboIndex[combo] {
            unregister(existingID)
        }

        lock.lock()
        let id = nextID
        nextID += 1
        lock.unlock()

        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref else { return nil }

        lock.lock()
        handlers[id] = handler
        hotKeyRefs[id] = ref
        registeredCombos[id] = combo
        comboIndex[combo] = id
        lock.unlock()
        return id
    }

    /// 注销热键
    func unregister(_ id: UInt32) {
        lock.lock()
        let ref = hotKeyRefs.removeValue(forKey: id)
        let combo = registeredCombos.removeValue(forKey: id)
        handlers.removeValue(forKey: id)
        if let combo, comboIndex[combo] == id {
            comboIndex.removeValue(forKey: combo)
        }
        lock.unlock()
        if let ref {
            UnregisterEventHotKey(ref)
        }
    }

    /// 覆盖值查询：模块注册热键时传 key，HotkeyCenter 优先读用户自定义组合
    static func resolveCombo(key: String, default combo: KeyCombo) -> KeyCombo {
        ShortcutsSettingsPage.HotkeyStore.load(key: key) ?? combo
    }

    /// 当前已注册的组合（调试/设置界面展示用）
    var registeredKeyCombos: [KeyCombo] {
        lock.lock()
        defer { lock.unlock() }
        return Array(registeredCombos.values)
    }

    // MARK: - 事件处理

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData in
                HotkeyCenter.handleHotkeyEvent(event, userData: userData)
            },
            1,
            &eventType,
            selfPointer,
            &handlerRef
        )
        if status == noErr {
            eventHandlerRef = handlerRef
        }
    }

    /// Carbon C 回调：读取 EventHotKeyID，派发到主线程
    private static func handleHotkeyEvent(
        _ event: EventRef?,
        userData: UnsafeMutableRawPointer?
    ) -> OSStatus {
        guard let event, let userData else { return noErr }
        let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            OSType(kEventParamDirectObject),
            OSType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr else { return noErr }

        let id = hotKeyID.id
        DispatchQueue.main.async {
            center.fire(id: id)
        }
        return noErr
    }

    /// 必须在主线程调用
    @MainActor
    private func fire(id: UInt32) {
        lock.lock()
        let handler = handlers[id]
        lock.unlock()
        handler?()
    }
}
