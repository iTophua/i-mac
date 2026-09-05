import AppKit
import ApplicationServices
import CoreGraphics

/// 回贴服务：把历史条目写回剪贴板（走程序化旁路，不入历史），并合成 ⌘V 粘贴到前台 app。
/// 面板是非激活窗口（nonactivating panel），唤起时不抢焦点——粘贴目标就是当时的前台 app。
enum PasteService {
    /// 合成 ⌘V 的虚拟键码（Carbon/CG 体系一致：V = 0x09）
    private static let vKeyCode: CGKeyCode = 0x09

    /// 回贴：写剪贴板 + 合成 ⌘V。返回是否成功（无辅助功能权限时仅写剪贴板并提示）。
    /// 合成延迟默认 60ms：调用方先收起面板，等面板退出 key 窗口后再发 ⌘V，
    /// 避免事件落在面板搜索框（⌘V=粘贴到搜索框）而非目标 app。
    @discardableResult
    static func paste(_ item: iMacClipboardItem, plainTextOnly: Bool, blobStore: ClipboardBlobStore,
                      synthesisDelay: TimeInterval = 0.06) -> Bool {
        write(item, plainTextOnly: plainTextOnly, blobStore: blobStore)
        synthesizeCommandV(after: synthesisDelay)
        return true
    }

    /// 仅复制（不合成粘贴）
    static func copy(_ item: iMacClipboardItem, plainTextOnly: Bool, blobStore: ClipboardBlobStore) {
        write(item, plainTextOnly: plainTextOnly, blobStore: blobStore)
    }

    /// 批量拼接回贴：多条文本按选择顺序换行拼接
    @discardableResult
    static func pasteJoined(_ items: [iMacClipboardItem], synthesisDelay: TimeInterval = 0.06) -> Bool {
        let joined = items
            .compactMap(\.text)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !joined.isEmpty else { return false }
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(joined, forType: .string)
        }
        synthesizeCommandV(after: synthesisDelay)
        return true
    }

    // MARK: - 写入

    private static func write(_ item: iMacClipboardItem, plainTextOnly: Bool, blobStore: ClipboardBlobStore) {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            switch item.type {
            case .text:
                // 富文本优先（接收方自选类型），纯文本模式只给 string
                if !plainTextOnly,
                   let richPath = item.richPath,
                   let rtfData = blobStore.load(richPath) {
                    pasteboard.setData(rtfData, forType: .rtf)
                }
                pasteboard.setString(item.text ?? "", forType: .string)
            case .url:
                pasteboard.setString(item.text ?? "", forType: .string)
                if let url = URL(string: item.text ?? "") {
                    pasteboard.writeObjects([url as NSURL])
                }
            case .color:
                if let hex = item.text, let color = color(fromHex: hex) {
                    pasteboard.writeObjects([color])
                } else {
                    pasteboard.setString(item.text ?? "", forType: .string)
                }
            case .image:
                if let imagePath = item.imagePath,
                   let data = blobStore.load(imagePath),
                   let image = NSImage(data: data) {
                    pasteboard.writeObjects([image])
                }
            case .files:
                let urls = (item.text ?? "")
                    .split(separator: "\n")
                    .compactMap { URL(fileURLWithPath: String($0)) as NSURL }
                if !urls.isEmpty {
                    pasteboard.writeObjects(urls)
                }
            }
        }
    }

    private static func color(fromHex hex: String) -> NSColor? {
        var value: UInt64 = 0
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 else { return nil }
        return NSColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    // MARK: - ⌘V 合成（需要辅助功能权限）

    /// 延迟合成 ⌘V：等面板收起、原 app 焦点收束后再发，粘贴落在光标所在位置
    private static func synthesizeCommandV(after delay: TimeInterval) {
        if delay <= 0 {
            synthesizeCommandV()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                synthesizeCommandV()
            }
        }
    }

    private static func synthesizeCommandV() -> Bool {
        guard AXIsProcessTrusted() else {
            NSLog("[iMac] 缺少辅助功能权限，无法合成 ⌘V（内容已写入剪贴板）")
            return false
        }
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        guard let keyDown, let keyUp else { return false }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}
