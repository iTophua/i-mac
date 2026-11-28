import AppKit
import ApplicationServices
import CoreGraphics

/// 回贴服务：把历史条目写回剪贴板（走程序化旁路，不入历史），并合成 ⌘V 粘贴到前台 app。
/// 面板是非激活窗口（nonactivating panel），唤起时不抢焦点——粘贴目标就是当时的前台 app。
enum PasteService {
    /// 合成 ⌘V 的虚拟键码（Carbon/CG 体系一致：V = 0x09）
    private static let vKeyCode: CGKeyCode = 0x09
    /// 回贴请求标记：粘贴（写入+合成）时置位；面板完全关闭后由关闭回调消费。
    /// 不能用固定延迟：面板收起动画期间仍是 key 窗口，合成事件会落进搜索框。
    private static var pendingSynthesis = false

    /// 能否合成 ⌘V（需要辅助功能权限）。回贴前先问：没有权限时不关面板，
    /// 提示才看得见
    static var canSynthesizePaste: Bool { AXIsProcessTrusted() }

    /// 登记一次回贴请求（内容已写进剪贴板之后调用），面板完全关闭后合成 ⌘V
    static func requestSynthesizedPaste() {
        pendingSynthesis = true
    }

    /// 仅复制（不合成粘贴）。返回 false = 条目的数据已不在，剪贴板没动
    @discardableResult
    static func copy(_ item: iMacClipboardItem, plainTextOnly: Bool, blobStore: ClipboardBlobStore) -> Bool {
        write(item, plainTextOnly: plainTextOnly, blobStore: blobStore)
    }

    /// 批量拼接：多条文本按选择顺序换行拼接写进剪贴板。
    /// 返回 false = 选中的条目里没有可拼接的文本（全是图片），剪贴板没动
    @discardableResult
    static func writeJoined(_ items: [iMacClipboardItem]) -> Bool {
        let joined = items
            .compactMap(\.text)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !joined.isEmpty else { return false }
        performWrite { pasteboard in
            pasteboard.setString(joined, forType: .string)
        }
        return true
    }

    /// 面板 orderOut 后由关闭回调调用：有回贴请求才合成 ⌘V。
    /// 先还原原 app 前台焦点，再把 ⌘V 定向投递到该进程——
    /// postToPid 不依赖全局焦点归属，面板焦点污染不影响送达。
    static func synthesizeCommandVIfPending(restoringFocusTo app: NSRunningApplication?) {
        guard pendingSynthesis else { return }
        pendingSynthesis = false
        if let app {
            app.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                synthesizeCommandV(to: app)
            }
        } else {
            synthesizeCommandV(to: nil)
        }
    }

    // MARK: - 写入

    /// 程序化写入：先清空再写。每个分支都先把要写的数据备齐、确认拿得到，
    /// 才动剪贴板——条目的图片文件丢了之类的情况不清空用户当前复制的内容
    private static func performWrite(_ body: (NSPasteboard) -> Void) {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            body(pasteboard)
        }
    }

    /// 把条目写回剪贴板。返回 false = 没有可写的内容，剪贴板保持原样
    @discardableResult
    private static func write(_ item: iMacClipboardItem, plainTextOnly: Bool, blobStore: ClipboardBlobStore) -> Bool {
        switch item.type {
        case .text:
            // 富文本优先（接收方自选类型），纯文本模式只给 string
            guard let text = item.text, !text.isEmpty else { return false }
            let rtfData = plainTextOnly ? nil : item.richPath.flatMap { blobStore.load($0) }
            performWrite { pasteboard in
                if let rtfData {
                    pasteboard.setData(rtfData, forType: .rtf)
                }
                pasteboard.setString(text, forType: .string)
            }
        case .url:
            guard let text = item.text else { return false }
            let url = URL(string: text)
            performWrite { pasteboard in
                pasteboard.setString(text, forType: .string)
                if let url {
                    pasteboard.writeObjects([url as NSURL])
                }
            }
        case .color:
            guard let hex = item.text else { return false }
            let color = color(fromHex: hex)
            performWrite { pasteboard in
                if let color {
                    pasteboard.writeObjects([color])
                } else {
                    pasteboard.setString(hex, forType: .string)
                }
            }
        case .image:
            guard let imagePath = item.imagePath,
                  let data = blobStore.load(imagePath),
                  let image = NSImage(data: data)
            else { return false }
            performWrite { pasteboard in
                pasteboard.writeObjects([image])
            }
        case .files:
            let urls = (item.text ?? "")
                .split(separator: "\n")
                .compactMap { URL(fileURLWithPath: String($0)) as NSURL }
            guard !urls.isEmpty else { return false }
            performWrite { pasteboard in
                pasteboard.writeObjects(urls)
            }
        }
        return true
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

    private static func synthesizeCommandV(to app: NSRunningApplication?) -> Bool {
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
        if let app {
            // 定向投递目标进程：事件直达其 key window 的光标处，绕过全局焦点路由
            keyDown.postToPid(app.processIdentifier)
            keyUp.postToPid(app.processIdentifier)
        } else {
            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }
        return true
    }
}
