import AppKit
import SwiftUI

/// 插件独立窗口（pop-out）：把插件从启动台面板拎到浮层小窗继续用。
/// 独立会话（新 WebView，不经 PluginRuntime 登记）——页面状态由插件自己
/// 通过 db 恢复（工具箱会记住上次工具）；面板内会话同时收掉，避免双开
@MainActor
final class PluginPopoutController: NSObject, NSWindowDelegate {
    static let shared = PluginPopoutController()

    /// 每插件一窗（重复弹出 = 前窗置前）
    private var windows: [String: NSPanel] = [:]

    private override init() {
        super.init()
    }

    func popOut(
        plugin: InstalledPlugin,
        keyword: String,
        payload: String,
        from frameAnchor: CGRect?
    ) {
        if let existing = windows[plugin.id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = plugin.name
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false   // 不和前台 app 打焦点战
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let hosting = NSHostingView(
            rootView: PluginStandaloneView(plugin: plugin, keyword: keyword, payload: payload)
        )
        panel.contentView = hosting
        panel.center()
        if let anchor = frameAnchor, let screen = NSScreen.main {
            // 出现在启动台面板附近而非屏幕正中（弹出语义：从这里拎出去），
            // 并 clamp 在屏幕内
            let screenFrame = screen.frame
            let x = min(
                max(anchor.midX - 360, screenFrame.minX + 20),
                max(screenFrame.maxX - 740, screenFrame.minX + 20)
            )
            let y = min(
                max(anchor.minY - 520, screenFrame.minY + 40),
                max(anchor.minY - 40, screenFrame.minY + 40)
            )
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.makeKeyAndOrderFront(nil)
        windows[plugin.id] = panel
    }

    /// 关窗即拆内容视图：SwiftUI dismantle → 会话 close（WebView/桥释放）
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        let id = windows.first { $0.value === panel }?.key
        panel.contentView = nil
        if let id {
            windows.removeValue(forKey: id)
        }
    }
}

/// 独立窗口内容：插件页面（独立会话，进入上下文 = 弹出时的关键字与参数）
private struct PluginStandaloneView: View {
    let plugin: InstalledPlugin
    let keyword: String
    let payload: String

    var body: some View {
        PluginWebViewRep(
            plugin: plugin,
            registersInRuntime: false,
            enterContext: (keyword, payload),
            onExpendHeight: { _ in }
        )
        .ignoresSafeArea()
        .background(.ultraThinMaterial)
    }
}
