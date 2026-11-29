import AppKit
import ApplicationServices
import Foundation

/// 取词：优先 AX API 读选中文字；失败回退模拟 ⌘C 读剪贴板（Bob 同款双路）。
/// 程序员细节：驼峰/蛇形变量名自动拆分。
enum TextFetcher {
    /// 获取当前前台 app 的选中文本。
    /// 本函数不在主线程上跑（非隔离的 async 函数落在协作线程池）：AX 是同步
    /// IPC，前台 app 卡住时会被一起拖住，不能让主线程（菜单栏 / 刘海 / 各面板
    /// 共用）等它
    static func selectedText() async -> String? {
        // 1) AX 直读
        if let text = axSelectedText(), !text.isEmpty {
            return preprocess(text)
        }
        // 2) 模拟 ⌘C（需要辅助功能权限）
        guard let text = await synthesizeCopyAndRead() else { return nil }
        return preprocess(text)
    }

    /// AX API 读取系统焦点元素的 kAXSelectedTextAttribute
    private static func axSelectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused
        else { return nil }

        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String
        else { return nil }
        return text
    }

    /// 模拟 ⌘C → 等前台 app 写入剪贴板 → 读出 → 原样恢复剪贴板。
    /// - 取词内容不入剪贴板历史：发键前登记 changeCount+1 旁路（前台 app 的复制
    ///   一定先 clearContents）。app 没有选区就不会写，登记要撤回，否则会吞掉
    ///   用户之后的一次真实复制
    /// - 等待改成轮询（上限 0.4s），不再固定睡 0.18s：响应快的 app 几十毫秒就
    ///   返回，慢的也不会因为睡不够被误报成「没有选中文本」
    /// - 恢复的是剪贴板的全部条目与全部类型（富文本 / 图片 / 文件）。此前只存了
    ///   纯文本——剪贴板里原来是图片或文件时，取一次词就被冲掉了
    private static func synthesizeCopyAndRead() async -> String? {
        guard AXIsProcessTrusted() else { return nil }

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard)
        let previousChangeCount = pasteboard.changeCount

        let bypassCount = await MainActor.run { ClipboardMonitor.shared.bypassFutureChange() }
        postCopyKeys()

        guard await waitForChange(pasteboard, after: previousChangeCount),
              let copied = await readString(pasteboard), !copied.isEmpty
        else {
            await MainActor.run { ClipboardMonitor.shared.releaseBypass(bypassCount) }
            return nil
        }

        // 原样恢复（取词前就是空的 → 清空）；恢复同样走旁路，不进历史
        await MainActor.run {
            ClipboardMonitor.shared.performProgrammaticWrite {
                snapshot.restore(to: NSPasteboard.general)
            }
        }
        return copied
    }

    private static func postCopyKeys() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true) // C
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    /// 等前台 app 的复制落到剪贴板
    private static func waitForChange(_ pasteboard: NSPasteboard, after count: Int) async -> Bool {
        let deadline = Date().addingTimeInterval(0.4)
        while pasteboard.changeCount == count, Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return pasteboard.changeCount != count
    }

    /// changeCount 变了不代表数据已经写完（clearContents 与写入之间有个极短的
    /// 窗口），最多再等 50ms
    private static func readString(_ pasteboard: NSPasteboard) async -> String? {
        let deadline = Date().addingTimeInterval(0.05)
        while true {
            if let string = pasteboard.string(forType: .string) {
                return string
            }
            guard Date() < deadline else { return nil }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// 程序员友好：驼峰/蛇形拆分
    /// getUserInfoById → get User Info By Id；user_info → user info
    /// 只拆「像标识符」的词（带下划线，或有 ≥2 处大写驼峰）。此前只要不含空格
    /// 和汉字的单个词都拆：JavaScript / GitHub / YouTube 这类名字，以及网址、
    /// 路径、邮箱全被拆得面目全非
    static func preprocess(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 含中文或空格的文本不需要拆分
        let hasIdeograph = trimmed.contains { character in
            character.unicodeScalars.first?.properties.isIdeographic == true
        }
        if hasIdeograph || trimmed.contains(where: { $0.isWhitespace }) {
            return trimmed
        }
        guard looksLikeIdentifier(trimmed) else { return trimmed }
        // 蛇形
        var result = trimmed.replacingOccurrences(of: "_", with: " ")
        // 小驼峰 / 大驼峰
        result = result.replacingOccurrences(
            of: "([a-z0-9])([A-Z])",
            with: "$1 $2",
            options: .regularExpression
        )
        return result
    }

    private static func looksLikeIdentifier(_ token: String) -> Bool {
        // 网址 / 路径 / 邮箱 / 带扩展名的文件名：保留原样
        if token.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:@")) != nil {
            return false
        }
        if token.range(of: #"\.[A-Za-z0-9]{1,8}$"#, options: .regularExpression) != nil {
            return false
        }
        if token.contains("_") {
            return true
        }
        // 首字母之后的大写数：getUserInfoById 有 3 处，JavaScript / GitHub 只有 1 处
        return token.dropFirst().filter(\.isUppercase).count >= 2
    }
}

/// 剪贴板快照：每个条目的每个类型的原始数据，用于模拟 ⌘C 之后原样恢复
private struct PasteboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data?)]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.map { ($0, item.data(forType: $0)) }
        }
    }

    /// 写回快照；快照为空（取词前剪贴板就是空的）则清空
    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        pasteboard.writeObjects(items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries {
                if let data {
                    item.setData(data, forType: type)
                }
            }
            return item
        })
    }
}
