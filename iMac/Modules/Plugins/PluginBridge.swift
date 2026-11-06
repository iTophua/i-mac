import AppKit
import Combine
import Foundation
import UserNotifications
import WebKit

/// 插件运行时中枢：当前激活会话的登记与事件推送（回车/查询）。
/// 会话由 PluginRunnerView 的 WebView 生命周期创建/销毁。
/// 开发目录插件在会话期间监听文件改动（1.5s 轻量指纹比对，仅面板打开时
/// 有开销），检出后置 updateAvailable，启动台内提示点击重载
@MainActor
final class PluginRuntime: ObservableObject {
    static let shared = PluginRuntime()

    /// 当前激活的插件会话（启动台插件态；nil = 无）
    private(set) var session: PluginSession?
    /// 开发中的插件文件已变更 → 头部亮"检测到改动 · 重载"
    @Published private(set) var updateAvailable = false

    private var watchTimer: Timer?
    private var lastFingerprint: String?
    private var watchedDirectory: URL?

    private static let watchInterval: TimeInterval = 1.5

    private init() {}

    func register(_ session: PluginSession) {
        self.session = session
        startWatching(directory: session.plugin.isDev ? session.plugin.directory : nil)
    }

    /// 退出插件态（Esc / outPlugin / 总开关关闭 / 卸载共用）
    func closeActiveSession() {
        stopWatching()
        guard session != nil else { return }
        session = nil
        LauncherModule.shared.exitPluginMode()
    }

    /// 会话自行关闭时清登记（WebView 销毁路径；不回调退出插件态——
    /// 视图销毁即插件态已退出）
    func sessionClosed(_ session: PluginSession) {
        if self.session === session {
            self.session = nil
        }
        stopWatching()
    }

    func isActive(plugin: InstalledPlugin) -> Bool {
        session?.plugin.id == plugin.id
    }

    /// 启动台输入框回车 → 推给插件页面（imac.onEnter 回调）
    func pushEnterToActive() {
        session?.pushEnter()
    }

    /// 重载当前插件页面（开发态改完代码点一下即生效）
    func reloadActiveSession() {
        session?.reload()
        updateAvailable = false
        lastFingerprint = watchedDirectory.map(Self.fingerprint)
    }

    /// 面板显示/隐藏：隐藏只是收面板（会话与页面状态保留，下次呼出原样
    /// 恢复），但开发态文件监听暂停——隐藏期间不空转；呼出即恢复
    func setPanelVisible(_ visible: Bool) {
        guard visible else {
            watchTimer?.invalidate()
            watchTimer = nil
            return
        }
        guard watchTimer == nil, watchedDirectory != nil else { return }
        scheduleWatcher()
    }

    // MARK: - 开发插件文件监听（仅会话期间 + 面板可见时）

    private func startWatching(directory: URL?) {
        watchTimer?.invalidate()
        watchTimer = nil
        watchedDirectory = directory
        updateAvailable = false
        guard let directory else { return }
        lastFingerprint = Self.fingerprint(directory)
        scheduleWatcher()
    }

    private func scheduleWatcher() {
        let timer = Timer(timeInterval: Self.watchInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollForChanges() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        watchedDirectory = nil
        lastFingerprint = nil
        updateAvailable = false
    }

    private func pollForChanges() {
        guard let directory = watchedDirectory, !updateAvailable else { return }
        let now = Self.fingerprint(directory)
        guard now != lastFingerprint else { return }
        lastFingerprint = now
        updateAvailable = true
    }

    /// 内容指纹：目录内（跳过点文件）最大修改时间 + 总字节 + 文件数。
    /// 插件目录只有几个文件，一次枚举足够轻；改任意文件都会变
    private static func fingerprint(_ directory: URL) -> String {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey]
        guard let en = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: Array(keys)
        ) else { return "" }
        var maxTime: TimeInterval = 0
        var bytes = 0
        var count = 0
        for case let url as URL in en {
            if url.lastPathComponent.hasPrefix(".") { continue }
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true { continue }
            if let date = values.contentModificationDate {
                maxTime = max(maxTime, date.timeIntervalSince1970)
            }
            bytes += values.fileSize ?? 0
            count += 1
        }
        return "\(maxTime)-\(bytes)-\(count)"
    }
}

// MARK: - 每插件 KV 存储（JSON 文件，整读整写；P1 量级够用）

/// 数据目录：Application Support/iMac/PluginDB/<id>.json
@MainActor
final class PluginDB {
    private let fileURL: URL
    private var cache: [String: Any]

    init(pluginID: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent("iMac/PluginDB", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("\(pluginID).json")
        if let data = try? Data(contentsOf: fileURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            cache = dict
        } else {
            cache = [:]
        }
    }

    func get(_ key: String) -> Any? { cache[key] }

    func set(_ key: String, _ value: Any) {
        // 只收 JSON 可表达类型（JS 桥传来的本就是 plist 桥接类型）
        guard JSONSerialization.isValidJSONObject(["k": value]) else { return }
        cache[key] = value
        persist()
    }

    func remove(_ key: String) {
        cache.removeValue(forKey: key)
        persist()
    }

    private func persist() {
        guard let data = try? JSONSerialization.data(withJSONObject: cache, options: [.sortedKeys]) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - JS 桥（window.imac.*）

/// 注入 API 脚本：documentStart 起可用。异步调用走 seq/Promise 配对，
/// 原生通过 __imacResolve(seq, ok, payload) 回填；查询/回车走原生主动推
///（__imacQuery / __imacEnter），页面用 imac.onQuery / imac.onEnter 订阅
enum PluginBridge {
    static let apiScript = #"""
(function() {
    window.__imacSeq = 0;
    window.__imacPending = {};
    window.__imacQueryCB = null;
    window.__imacEnterCB = null;
    window.__imacResolve = function(seq, ok, payload) {
        const p = window.__imacPending[seq];
        if (!p) return;
        delete window.__imacPending[seq];
        if (ok) { p.resolve(payload); }
        else { p.reject(new Error((payload && payload.error) || 'imac API 调用失败')); }
    };
    function __imacCall(method, args) {
        return new Promise(function(resolve, reject) {
            const seq = ++window.__imacSeq;
            window.__imacPending[seq] = { resolve: resolve, reject: reject };
            window.webkit.messageHandlers.imac.postMessage({ method: method, args: args, seq: seq });
        });
    }
    window.__imacQuery = function(q, kw) {
        try { window.__imacQueryCB && window.__imacQueryCB(q, kw || ''); } catch (e) {}
    };
    window.__imacEnter = function() {
        try { window.__imacEnterCB && window.__imacEnterCB(); } catch (e) {}
    };
    window.imac = {
        // 订阅启动台输入：回调 (query, keyword)。keyword = 触发本插件的
        // 关键字（如 "json"），用于多工具插件直达对应 Tab；空 = 无序
        onQuery: function(cb) { window.__imacQueryCB = cb; },
        onEnter: function(cb) { window.__imacEnterCB = cb; },
        // 面板尺寸自控（pt）：只定内容区高度 / 同时定宽高
        setExpendHeight: function(h) { return __imacCall('setExpendHeight', [h]); },
        setWindowSize: function(w, h) { return __imacCall('setWindowSize', [w, h]); },
        // 退出插件态回到启动台 / 整个面板隐藏
        outPlugin: function() { return __imacCall('outPlugin', []); },
        hide: function() { return __imacCall('hide', []); },
        // 剪贴板（需 permissions: ["clipboard"]）
        copyText: function(text) { return __imacCall('copyText', [text]); },
        readClipboard: function() { return __imacCall('readClipboard', []); },
        // 每插件 KV 存储（需 permissions: ["storage"]）
        dbGet: function(key) { return __imacCall('dbGet', [key]); },
        dbSet: function(key, value) { return __imacCall('dbSet', [key, value]); },
        dbRemove: function(key) { return __imacCall('dbRemove', [key]); },
        // 系统通知（需 permissions: ["notify"]）
        notify: function(title, body) { return __imacCall('notify', [title, body]); },
        // 打开 URL（仅 http/https，系统默认浏览器）
        shellOpen: function(url) { return __imacCall('shellOpen', [url]); },
    };
})();
"""#

    /// 方法 → 所需 permissions 声明（nil = 无需声明）
    static let requiredPermissions: [String: String] = [
        "copyText": "clipboard",
        "readClipboard": "clipboard",
        "dbGet": "storage",
        "dbSet": "storage",
        "dbRemove": "storage",
        "notify": "notify",
    ]
}

/// 单次插件会话：一个 WKWebView + 消息处理 + 事件推送。
/// 由 PluginRunnerView 的生命周期创建，随其销毁关闭
final class PluginSession: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let plugin: InstalledPlugin
    private let db: PluginDB
    private weak var webView: WKWebView?
    /// 消息处理器容器（弱引用防环：配置被 WebView 持有，
    /// contentController 又强持有本 session 作为 handler）
    private weak var contentController: WKUserContentController?
    /// 高度回调（setExpendHeight → SwiftUI frame → 面板尺寸动画）
    var onExpendHeight: ((CGFloat) -> Void)?
    /// 尺寸回调（setWindowSize → 宽高同时生效）
    var onWindowSize: ((CGFloat, CGFloat) -> Void)?

    init(plugin: InstalledPlugin) {
        self.plugin = plugin
        self.db = MainActor.assumeIsolated { PluginDB(pluginID: plugin.id) }
        super.init()
    }

    // MARK: - WebView 装配（PluginRunnerView 的 Representable 调用）

    /// 构建配置：user script 与消息 handler 必须在 WKWebView 初始化**之前**
    /// 加进 configuration——`WKWebView.configuration` 返回的是副本，创建后
    /// 再改不生效（JS 桥会整体失效）
    @MainActor
    func makeConfiguration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "imac")
        config.userContentController.addUserScript(WKUserScript(
            source: PluginBridge.apiScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        contentController = config.userContentController
        return config
    }

    @MainActor
    func attach(to webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = self
        // 透明背景：页面透出面板材质（插件卡片自绘底色）
        webView.underPageBackgroundColor = .clear
        // 文件读取权限限定在插件目录内
        webView.loadFileURL(plugin.entryURL, allowingReadAccessTo: plugin.directory)
    }

    /// 会话收尾（WebView 销毁时）：撤消息 handler 防 webview 泄漏持有
    @MainActor
    func close() {
        contentController?.removeScriptMessageHandler(forName: "imac")
        contentController = nil
        webView?.navigationDelegate = nil
        webView = nil
        PluginRuntime.shared.sessionClosed(self)
    }

    // MARK: - 事件推送（输入变化 / 回车 / 首帧补推）

    @MainActor
    func pushQuery(_ query: String, keyword: String) {
        evaluateJS("window.__imacQuery(\(jsValue(query)), \(jsValue(keyword)))")
    }

    @MainActor
    func pushEnter() {
        evaluateJS("window.__imacEnter()")
    }

    /// 重新加载入口页（会话与存储保持，页面全刷新）
    @MainActor
    func reload() {
        webView?.loadFileURL(plugin.entryURL, allowingReadAccessTo: plugin.directory)
    }

    /// 页面加载完成：补推当前查询（onQuery 注册可能晚于首次推送）
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if let context = LauncherModule.shared.currentPluginContext() {
                self.pushQuery(context.query, keyword: context.keyword)
            }
        }
    }

    @MainActor
    private func evaluateJS(_ script: String) {
        webView?.evaluateJavaScript(script, completionHandler: nil)
    }

    /// 字符串 → JS 字面量（JSON 序列化转义）
    private func jsValue(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              var json = String(data: data, encoding: .utf8) else { return "\"\"" }
        json.removeFirst() // [
        json.removeLast() // ]
        return json
    }

    // MARK: - 消息处理（window.imac.* 的原生实现）

    /// WKScriptMessageHandler 非隔离回调：立即转主线程（UIPasteboard/
    /// 通知/面板操作全部主线程；WKWebView 默认就在主线程派发，这里显式隔离）
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        Task { @MainActor in
            self.handle(message)
        }
    }

    @MainActor
    private func handle(_ message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let method = body["method"] as? String,
              let seq = body["seq"] as? Int
        else { return }
        let args = body["args"] as? [Any] ?? []

        // 权限校验：未声明的能力直接拒绝（manifest.permissions）
        if let required = PluginBridge.requiredPermissions[method],
           !plugin.manifest.permissions.contains(required) {
            resolve(seq, ok: false, payload: ["error": "未声明权限：\(required)（请在 plugin.json 的 permissions 中加入）"])
            return
        }

        switch method {
        case "setExpendHeight":
            if let h = args.first as? Double {
                onExpendHeight?(CGFloat(min(max(h, 120), 900)))
            }
            resolve(seq, ok: true, payload: nil)

        case "setWindowSize":
            // 宽高同时生效（宿主按屏幕可视区 clamp）
            if args.count >= 2,
               let w = args[0] as? Double,
               let h = args[1] as? Double {
                onWindowSize?(CGFloat(min(max(w, 480), 1600)), CGFloat(min(max(h, 120), 900)))
            }
            resolve(seq, ok: true, payload: nil)

        case "outPlugin":
            resolve(seq, ok: true, payload: nil)
            PluginRuntime.shared.closeActiveSession()

        case "hide":
            resolve(seq, ok: true, payload: nil)
            PluginRuntime.shared.closeActiveSession()
            LauncherModule.shared.hide()

        case "copyText":
            let text = args.first as? String ?? ""
            ClipboardMonitor.shared.performProgrammaticWrite {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            resolve(seq, ok: true, payload: nil)

        case "readClipboard":
            let text = NSPasteboard.general.string(forType: .string)
            resolve(seq, ok: true, payload: ["value": text ?? ""])

        case "dbGet":
            let key = args.first as? String ?? ""
            resolve(seq, ok: true, payload: ["value": db.get(key) ?? NSNull()])

        case "dbSet":
            if args.count >= 2 {
                db.set(args[0] as? String ?? "", args[1])
            }
            resolve(seq, ok: true, payload: nil)

        case "dbRemove":
            db.remove(args.first as? String ?? "")
            resolve(seq, ok: true, payload: nil)

        case "notify":
            let title = args.first as? String ?? plugin.name
            let body = args.count > 1 ? args[1] as? String ?? "" : ""
            postNotification(title: title, body: body)
            resolve(seq, ok: true, payload: nil)

        case "shellOpen":
            let raw = args.first as? String ?? ""
            if let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                resolve(seq, ok: true, payload: nil)
            } else {
                resolve(seq, ok: false, payload: ["error": "仅支持 http/https 链接"])
            }

        default:
            resolve(seq, ok: false, payload: ["error": "未知方法：\(method)"])
        }
    }

    /// 回填 JS Promise：window.__imacResolve(seq, ok, payload)
    @MainActor
    private func resolve(_ seq: Int, ok: Bool, payload: [String: Any]?) {
        let payloadJSON: String
        if let payload,
           let data = try? JSONSerialization.data(withJSONObject: payload),
           let json = String(data: data, encoding: .utf8) {
            payloadJSON = json
        } else {
            payloadJSON = "null"
        }
        evaluateJS("window.__imacResolve(\(seq), \(ok), \(payloadJSON))")
    }

    /// 系统通知（与清洁模块自动清理通知同款通道）
    @MainActor
    private func postNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "plugin.\(plugin.id).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }
}
