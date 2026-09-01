import AppKit
import ApplicationServices
import Foundation

/// 取词：优先 AX API 读选中文字；失败回退模拟 ⌘C 读剪贴板（Bob 同款双路）。
/// 程序员细节：驼峰/蛇形变量名自动拆分。
enum TextFetcher {
    /// 获取当前前台 app 的选中文本
    static func selectedText() async -> String? {
        // 1) AX 直读
        if let text = axSelectedText(), !text.isEmpty {
            return preprocess(text)
        }
        // 2) 模拟 ⌘C（需要辅助功能权限）
        if let text = synthesizeCopyAndRead() {
            return preprocess(text)
        }
        return nil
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

    /// 模拟 ⌘C → 0.15s 后读剪贴板（旁路：不被剪贴板历史记录）
    private static func synthesizeCopyAndRead() -> String? {
        guard AXIsProcessTrusted() else { return nil }

        // 记录复制前的内容以便恢复（尽量不打扰用户剪贴板）
        let pasteboard = NSPasteboard.general
        let previousText = pasteboard.string(forType: .string)
        let previousChangeCount = pasteboard.changeCount

        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true) // C
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)

        // 等待目标 app 处理复制
        Thread.sleep(forTimeInterval: 0.18)

        guard pasteboard.changeCount != previousChangeCount,
              let copied = pasteboard.string(forType: .string),
              !copied.isEmpty
        else {
            return nil
        }

        // 恢复原剪贴板文本（若有）
        if let previousText, !previousText.isEmpty {
            ClipboardMonitor.shared.performProgrammaticWrite {
                pasteboard.clearContents()
                pasteboard.setString(previousText, forType: .string)
            }
        }
        return copied
    }

    /// 程序员友好：驼峰/蛇形拆分
    /// getUserInfoById → get user info by id；user_info → user info
    static func preprocess(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 含中文或空格的文本不需要拆分
        let hasIdeograph = trimmed.contains { character in
            character.unicodeScalars.first?.properties.isIdeographic == true
        }
        if hasIdeograph || trimmed.contains(where: { $0.isWhitespace }) {
            return trimmed
        }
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
}
