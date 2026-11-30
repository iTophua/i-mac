import AppKit
import SwiftUI
import WebKit

/// 插件独立窗口（pop-out）：把插件从启动台面板拎到浮层小窗继续用。
/// 独立会话（新 WebView，不经 PluginRuntime 登记）——页面状态由插件自己
/// 通过 db 恢复（工具箱会记住上次工具）；面板内会话同时收掉，避免双开
@MainActor
final class PluginPopoutController: NSObject, NSWindowDelegate {
    static let shared = PluginPopoutController()

    /// 每插件一窗（重复弹出 = 前窗置前）
    private var windows: [String: NSPanel] = [:]
    /// Esc 关窗监控（随窗口生命周期装卸；只拦本控制器的窗口）
    private var escMonitor: Any?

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
        installEscMonitor()
    }

    /// 关闭某插件的全部独立窗（升级/卸载/停用时调用，防旧 WebView 挂死）
    func closeWindows(for pluginID: String) {
        guard let panel = windows.removeValue(forKey: pluginID) else { return }
        panel.contentView = nil
        panel.orderOut(nil)
        if windows.isEmpty {
            removeEscMonitor()
        }
    }

    /// 关掉全部独立窗（插件模块总开关关闭时）——它们不随面板会话走，
    /// 不收的话 WebView 会一直挂在后台
    func closeAll() {
        let remaining = windows
        windows.removeAll()
        for panel in remaining.values {
            panel.contentView = nil
            panel.orderOut(nil)
        }
        removeEscMonitor()
    }

    /// Safari 调试开关切换：对所有存活独立窗 WebView 即时生效
    func setAllInspectable(_ on: Bool) {
        for panel in windows.values {
            Self.findAllWebViews(panel.contentView).forEach { $0.isInspectable = on }
        }
    }

    private static func findAllWebViews(_ view: NSView?) -> [WKWebView] {
        guard let view else { return [] }
        var found: [WKWebView] = view is WKWebView ? [view as! WKWebView] : []
        for sub in view.subviews {
            found.append(contentsOf: findAllWebViews(sub))
        }
        return found
    }

    // MARK: - Esc 关窗（与面板语义一致：esc = 关掉这扇窗）

    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53,
                  let self,
                  let window = event.window,
                  self.windows.values.contains(where: { $0 === window }) else {
                return event
            }
            window.performClose(nil)
            return nil
        }
    }

    private func removeEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
        }
        escMonitor = nil
    }

    /// 关窗即拆内容视图：SwiftUI dismantle → 会话 close（WebView/桥释放）
    func windowWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPanel else { return }
        let id = windows.first { $0.value === panel }?.key
        panel.contentView = nil
        if let id {
            windows.removeValue(forKey: id)
        }
        if windows.isEmpty {
            removeEscMonitor()
        }
    }
}

/// 独立窗口内容：插件页面（独立会话，进入上下文 = 弹出时的关键字与参数）。
/// 开发插件带迷你工具条（重载）；页面加载失败显示错误卡（与面板同款语义）
private struct PluginStandaloneView: View {
    let plugin: InstalledPlugin
    let keyword: String
    let payload: String

    @State private var pageError: String?

    var body: some View {
        VStack(spacing: 0) {
            if plugin.isDev {
                HStack(spacing: 8) {
                    Text("开发")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.18)))
                    Text(plugin.name)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重载") { NotificationCenter.default.post(name: .pluginStandaloneReload, object: plugin.id) }
                        .font(.caption)
                        .buttonStyle(.bordered)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                Divider()
            }
            if let pageError {
                errorCard(pageError)
            } else {
                PluginWebViewRep(
                    plugin: plugin,
                    registersInRuntime: false,
                    enterContext: (keyword, payload),
                    onExpendHeight: { _ in },
                    onPageError: { pageError = $0 }
                )
            }
        }
        .background(.ultraThinMaterial)
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24))
                .foregroundStyle(.orange)
            Text("插件页面加载失败")
                .font(.callout.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.center)
            HStack {
                Button("重试") { pageError = nil }
                Button("打开插件目录") {
                    NSWorkspace.shared.activateFileViewerSelecting([plugin.directory])
                }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Notification.Name {
    /// 独立窗口「重载」：webview 不在视图层持有，经通知转给 Representable
    static let pluginStandaloneReload = Notification.Name("pluginStandaloneReload")
}
