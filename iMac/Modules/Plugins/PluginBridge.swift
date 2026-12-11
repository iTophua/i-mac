import AppKit
import Combine
import CoreImage
import Foundation
import UserNotifications
import WebKit

// MARK: - 运行时中枢

/// 插件运行时中枢：面板内激活会话的登记、事件推送（回车/查询/生命周期）
/// 与插件态的可观测状态（subInput / 加载错误 / 开发日志）。
/// 面板内会话由 PluginRunnerView 的 WebView 生命周期创建/销毁；
/// 独立窗口（pop-out）的会话不登记在这里，自成一体。
@MainActor
final class PluginRuntime: ObservableObject {
    static let shared = PluginRuntime()

    /// 当前激活的插件会话（启动台插件态；nil = 无）
    private(set) var session: PluginSession?
    /// 开发中的插件文件已变更 → 头部亮"检测到改动 · 重载"
    @Published private(set) var updateAvailable = false
    /// 插件请求的二级输入框占位文案（nil = 不显示）
    @Published private(set) var subInputPlaceholder: String?
    /// 页面加载失败信息（nil = 正常；runner 内联错误卡）
    @Published private(set) var pageError: String?
    /// 插件页 console/错误日志（设置页开发者控制台展示）
    @Published private(set) var logs: [PluginLogEntry] = []

    struct PluginLogEntry: Identifiable, Equatable {
        let id = UUID()
        let time: Date
        let level: String   // log / warn / error / host
        let message: String
    }

    private var watchTimer: Timer?
    private var lastFingerprint: String?
    private var watchedDirectory: URL?

    private static let watchInterval: TimeInterval = 1.5
    private static let logCap = 500

    private init() {}

    func register(_ session: PluginSession) {
        self.session = session
        startWatching(directory: session.plugin.isDev ? session.plugin.directory : nil)
    }

    /// 退出插件态（Esc / outPlugin / 总开关关闭 / 卸载共用）
    func closeActiveSession() {
        stopWatching()
        subInputPlaceholder = nil
        pageError = nil
        guard session != nil else { return }
        session?.pushPluginOut()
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
        subInputPlaceholder = nil
        pageError = nil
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

    // MARK: - subInput（二级输入框）

    func requestSubInput(placeholder: String?) {
        subInputPlaceholder = placeholder
    }

    func pushSubInputToActive(_ text: String) {
        session?.pushSubInput(text)
    }

    // MARK: - 日志与页面状态

    func appendLog(level: String, message: String) {
        logs.append(PluginLogEntry(time: Date(), level: level, message: message))
        if logs.count > Self.logCap {
            logs.removeFirst(logs.count - Self.logCap)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func reportPageError(_ message: String?) {
        pageError = message
        if let message {
            appendLog(level: "error", message: "页面加载失败：\(message)")
        }
    }

    // MARK: - 面板显隐生命周期

    /// 面板显示/隐藏：隐藏只是收面板（会话与页面状态保留，下次呼出原样
    /// 恢复），但开发态文件监听暂停——隐藏期间不空转；呼出即恢复
    func setPanelVisible(_ visible: Bool) {
        if visible {
            if let session { session.pushShow() }
            guard watchTimer == nil, watchedDirectory != nil else { return }
            scheduleWatcher()
        } else {
            session?.pushHide()
            watchTimer?.invalidate()
            watchTimer = nil
        }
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

// MARK: - 每插件 KV 存储（JSON 文件，整读整写）

/// 数据目录：Application Support/iMac/PluginDB/<id>.json
@MainActor
final class PluginDB {
    /// 数据文件；标识不合法时为 nil——只留内存，不落盘（文件名里不能带路径）
    private let fileURL: URL?
    private var cache: [String: Any]

    #if DEBUG
    /// 离线测试的注入点：把数据目录指到临时目录，不碰用户真实的数据
    nonisolated(unsafe) static var directoryOverride: URL?
    #endif

    static var directory: URL {
        #if DEBUG
        if let directoryOverride { return directoryOverride }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("iMac/PluginDB", isDirectory: true)
    }

    init(pluginID: String) {
        // 标识来自插件清单，正常都是合法的；万一不是，也不能让它变成数据目录之外的路径
        guard PluginManifest.isSafeID(pluginID) else {
            fileURL = nil
            cache = [:]
            return
        }
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let file = Self.directory.appendingPathComponent("\(pluginID).json")
        fileURL = file
        if let data = try? Data(contentsOf: file),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            cache = dict
        } else {
            cache = [:]
        }
    }

    func get(_ key: String) -> Any? { cache[key] }
    func keys() -> [String] { cache.keys.sorted() }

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

    func clear() {
        cache.removeAll()
        persist()
    }

    /// 数据文件占用字节数（详情页展示）
    var fileSizeBytes: Int64 {
        (try? fileURL?.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0
    }

    private func persist() {
        guard let fileURL,
              let data = try? JSONSerialization.data(withJSONObject: cache, options: [.sortedKeys])
        else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - JS 桥（window.imac.*，API v2）

/// 注入脚本：documentStart 起可用。异步调用走 seq/Promise 配对，原生
/// 通过 __imacResolve(seq, ok, payload) 回填；事件由原生主动推
/// （__imacQuery/__imacEnter/__imacPluginEnter/…），页面用 imac.onXxx 订阅。
/// console.log/warn/error 与未捕获异常转发原生（设置页控制台展示）
enum PluginBridge {
    /// 宿主实现的 API 大版本（与 PluginAPI.current 一致，注入给页面探测）
    static let apiVersion = PluginAPI.current

    static let apiScript = #"""
(function() {
    window.__imacSeq = 0;
    window.__imacPending = {};
    window.__imacQueryCB = null;
    window.__imacEnterCB = null;
    window.__imacPluginEnterCB = null;
    window.__imacPluginOutCB = null;
    window.__imacShowCB = null;
    window.__imacHideCB = null;
    window.__imacSubInputCB = null;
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
    function __imacEmit(cbName) {
        try { window[cbName] && window[cbName](); } catch (e) {}
    }
    window.__imacQuery = function(q, kw) {
        try { window.__imacQueryCB && window.__imacQueryCB(q, kw || ''); } catch (e) {}
    };
    window.__imacEnter = function() { __imacEmit('__imacEnterCB'); };
    window.__imacPluginEnter = function(ctxJson) {
        var ctx = {};
        try { ctx = JSON.parse(ctxJson); } catch (e) {}
        try { window.__imacPluginEnterCB && window.__imacPluginEnterCB(ctx); } catch (e) {}
    };
    window.__imacPluginOut = function() { __imacEmit('__imacPluginOutCB'); };
    window.__imacShow = function() { __imacEmit('__imacShowCB'); };
    window.__imacHide = function() { __imacEmit('__imacHideCB'); };
    window.__imacSubInput = function(q) {
        try { window.__imacSubInputCB && window.__imacSubInputCB(q); } catch (e) {}
    };
    // console / 未捕获异常 → 原生控制台（开发期排错不再靠猜）
    function __imacLog(level, args) {
        try {
            var parts = [];
            for (var i = 0; i < args.length; i++) {
                var a = args[i];
                parts.push(typeof a === 'object' ? JSON.stringify(a) : String(a));
            }
            window.webkit.messageHandlers.imac.postMessage({
                method: '__log', args: [level, parts.join(' ')], seq: -1
            });
        } catch (e) {}
    }
    ['log', 'warn', 'error'].forEach(function(level) {
        var original = console[level] ? console[level].bind(console) : function() {};
        console[level] = function() { __imacLog(level, arguments); original.apply(null, arguments); };
    });
    window.addEventListener('error', function(ev) {
        __imacLog('error', [(ev.message || '异常') + ' @' + (ev.lineno || '?')]);
    });
    window.imac = {
        meta: { apiVersion: 2 },

        // ── v1 ──
        onQuery: function(cb) { window.__imacQueryCB = cb; },
        onEnter: function(cb) { window.__imacEnterCB = cb; },
        setExpendHeight: function(h) { return __imacCall('setExpendHeight', [h]); },
        setWindowSize: function(w, h) { return __imacCall('setWindowSize', [w, h]); },
        outPlugin: function() { return __imacCall('outPlugin', []); },
        hide: function() { return __imacCall('hide', []); },
        copyText: function(text) { return __imacCall('copyText', [text]); },
        readClipboard: function() { return __imacCall('readClipboard', []); },
        dbGet: function(key) { return __imacCall('dbGet', [key]); },
        dbSet: function(key, value) { return __imacCall('dbSet', [key, value]); },
        dbRemove: function(key) { return __imacCall('dbRemove', [key]); },
        notify: function(title, body) { return __imacCall('notify', [title, body]); },
        shellOpen: function(url) { return __imacCall('shellOpen', [url]); },

        // ── v2：生命周期 ──
        onPluginEnter: function(cb) { window.__imacPluginEnterCB = cb; },
        onPluginOut: function(cb) { window.__imacPluginOutCB = cb; },
        onShow: function(cb) { window.__imacShowCB = cb; },
        onHide: function(cb) { window.__imacHideCB = cb; },

        // ── v2：二级输入框 ──
        subInput: function(cb, placeholder) {
            window.__imacSubInputCB = cb;
            return __imacCall('subInput', [placeholder || '']);
        },
        setSubInput: function(placeholder) { return __imacCall('subInput', [placeholder || '']); },
        removeSubInput: function() { return __imacCall('subInput', [null]); },

        // ── v2：网络（需 permissions:["network"] + manifest allowNetwork 白名单）──
        fetch: function(url, opts) {
            return __imacCall('fetch', [url, opts || {}]);
        },

        // ── v2：系统能力 ──
        ocr: function(base64) { return __imacCall('ocr', [base64]); },          // permissions:["ocr"]
        llmChat: function(prompt, system) { return __imacCall('llmChat', [prompt, system || null]); }, // permissions:["llm"]
        readImage: function() { return __imacCall('readImage', []); },          // permissions:["clipboard"]
        copyImage: function(base64) { return __imacCall('copyImage', [base64]); }, // permissions:["clipboard"]
        pickColor: function() { return __imacCall('pickColor', []); },        // 屏幕取色（放大镜取色器）
        localIPs: function() { return __imacCall('localIPs', []); },       // 本机网卡地址（getifaddrs）
        // 二维码（CoreImage 原生，无需权限）：生成 PNG / 识别图中内容
        qrGenerate: function(text, opts) { return __imacCall('qrGenerate', [text, opts || {}]); },
        qrDetect: function(base64) { return __imacCall('qrDetect', [base64]); },
        captureSelection: function() { return __imacCall('captureSelection', []); }, // permissions:["screen"] 截图选区交给插件
        dbList: function() { return __imacCall('dbList', []); },                // permissions:["storage"]
        dbClear: function() { return __imacCall('dbClear', []); },              // permissions:["storage"]

        // ── v2：系统 hosts（需 permissions:["hosts"]）──
        // 读取 → { value: { content, digest, modifiedAt, size } }，不弹窗
        hostsRead: function() { return __imacCall('hostsRead', []); },
        // 写入：系统管理员授权（macOS 强制）过了才写；写前自动备份、
        // 写后刷新 DNS。opts.expected 传读取时拿到的 digest，文件在这期间被别的程序
        // 动过就作废（code = stale）
        hostsWrite: function(content, opts) { return __imacCall('hostsWrite', [content, opts || {}]); },
        // 备份列表（最新在前）→ { value: [ { name, content, digest, modifiedAt, size } ] }，不弹窗
        hostsBackups: function() { return __imacCall('hostsBackups', []); },
    };
})();
"""#

    /// 方法 → 所需 permissions 声明（nil = 无需声明；"__log" 为内部日志通道）
    static let requiredPermissions: [String: String] = [
        "copyText": "clipboard",
        "readClipboard": "clipboard",
        "readImage": "clipboard",
        "copyImage": "clipboard",
        "dbGet": "storage",
        "dbSet": "storage",
        "dbRemove": "storage",
        "dbList": "storage",
        "dbClear": "storage",
        "notify": "notify",
        "fetch": "network",
        "captureSelection": "screen",
        "ocr": "ocr",
        "llmChat": "llm",
        "hostsRead": "hosts",
        "hostsWrite": "hosts",
        "hostsBackups": "hosts",
    ]
}

// MARK: - 插件会话（一个 WKWebView 的完整生命周期）

/// 单次插件会话：WKWebView + 消息处理 + 事件推送。
/// 由 PluginWebViewRep 的生命周期创建，随其销毁关闭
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
    /// 页面加载失败回调（nil = 恢复正常）；面板会话转发给 runtime，
    /// 独立窗口会话本地渲染错误卡
    var onPageError: ((String?) -> Void)?
    /// 是否登记进 PluginRuntime（面板内会话 true；独立窗口会话 false，
    /// 独立窗口自己管理生命周期）
    var registersInRuntime = true
    /// 独立窗口「重载」通知订阅（面板会话不订阅）
    private var reloadCancellable: AnyCancellable?
    /// 独立窗口会话的进入上下文（面板内会话从启动台取，不需要）
    var standaloneContext: (keyword: String, payload: String)?

    #if DEBUG
    /// 离线测试的注入点：截获「交给默认浏览器打开」的外部链接——测试不去真的开浏览器
    nonisolated(unsafe) static var openExternalOverride: ((URL) -> Void)?
    #endif

    init(plugin: InstalledPlugin) {
        self.plugin = plugin
        self.db = MainActor.assumeIsolated { PluginDB(pluginID: plugin.id) }
        super.init()
    }

    // MARK: - WebView 装配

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
        // underPageBackgroundColor 只清页面下方那层，WKWebView 自己还会画白底：
        // 浅色面板上看不出来，深色下整块插件页发白。关掉自绘背景，让透明 body
        // 透出面板的墨纸底（drawsBackground 是 WebKit 的 KVC 属性，macOS 一直有效）
        webView.setValue(false, forKey: "drawsBackground")
        // 开发者可在 Safari「开发」菜单直接调试本 WebView（设置页开关）
        webView.isInspectable = UserDefaults.standard.bool(forKey: "plugin.devTools")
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
        if registersInRuntime {
            PluginRuntime.shared.sessionClosed(self)
        }
    }

    // MARK: - 事件推送

    @MainActor
    func pushQuery(_ query: String, keyword: String) {
        evaluateJS("window.__imacQuery(\(jsValue(query)), \(jsValue(keyword)))")
    }

    @MainActor
    func pushEnter() {
        evaluateJS("window.__imacEnter()")
    }

    /// 进入插件（v2 生命周期；query 即启动台传参）
    @MainActor
    func pushPluginEnter(keyword: String, payload: String) {
        let ctx = ["keyword": keyword, "payload": payload]
        guard let data = try? JSONSerialization.data(withJSONObject: ctx),
              let json = String(data: data, encoding: .utf8) else { return }
        evaluateJS("window.__imacPluginEnter(\(jsValue(json)))")
    }

    @MainActor
    func pushPluginOut() {
        evaluateJS("window.__imacPluginOut()")
    }

    @MainActor
    func pushShow() {
        evaluateJS("window.__imacShow()")
    }

    @MainActor
    func pushHide() {
        evaluateJS("window.__imacHide()")
    }

    @MainActor
    func pushSubInput(_ text: String) {
        evaluateJS("window.__imacSubInput(\(jsValue(text)))")
    }

    /// 重新加载入口页（会话与存储保持，页面全刷新）
    @MainActor
    func reload() {
        PluginRuntime.shared.reportPageError(nil)
        webView?.loadFileURL(plugin.entryURL, allowingReadAccessTo: plugin.directory)
    }

    /// 订阅独立窗口迷你工具条的「重载」通知（object = 插件 id）
    @MainActor
    func observeReload(pluginID: String) {
        reloadCancellable = NotificationCenter.default
            .publisher(for: .pluginStandaloneReload)
            .compactMap { $0.object as? String }
            .filter { $0 == pluginID }
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
    }

    /// Safari 调试开关切换时对存活 WebView 即时生效
    @MainActor
    func setInspectable(_ on: Bool) {
        webView?.isInspectable = on
    }

    /// 页面加载完成：进入生命周期 + 补推当前查询（订阅可能晚于首推）。
    /// 面板内会话取启动台上下文；独立窗口会话取弹窗时快照的上下文
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if self.registersInRuntime {
                PluginRuntime.shared.reportPageError(nil)
                guard let context = LauncherModule.shared.currentPluginContext() else { return }
                self.pushPluginEnter(keyword: context.keyword, payload: context.query)
                self.pushShow()
                self.pushQuery(context.query, keyword: context.keyword)
            } else if let ctx = self.standaloneContext {
                self.pushPluginEnter(keyword: ctx.keyword, payload: ctx.payload)
                self.pushQuery(ctx.payload, keyword: ctx.keyword)
            }
        }
    }

    /// 加载失败（入口不存在/目录被移走等）→ runner 内联错误卡
    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        Task { @MainActor in
            self.onPageError?(error.localizedDescription)
            if self.registersInRuntime {
                PluginRuntime.shared.reportPageError(error.localizedDescription)
            }
        }
    }

    /// WebContent 进程崩溃（内存压力等）：自愈重载，用户无感
    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            PluginRuntime.shared.appendLog(level: "host", message: "WebContent 进程终止，自动重载")
            self.reload()
        }
    }

    /// 主框架只许待在插件目录里：跳到外部网站的页面不该带着 imac.* 桥——
    /// 权限是按清单授给这个插件的，不是授给任意网页的。插件页里的 http(s)
    /// 链接交给默认浏览器；子框架（页面里嵌的远程 iframe）照常放行，
    /// 桥脚本只注入主框架，它们拿不到 window.imac
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        // 新开窗口的导航（target=_blank）没有 targetFrame，按主框架处理
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        if url.isFileURL {
            decisionHandler(PluginManifest.isInsideDirectory(url, plugin.directory) ? .allow : .cancel)
            return
        }
        guard isMainFrame else {
            decisionHandler(.allow)
            return
        }
        // 子框架想把顶层页面带走的（frame-busting）：只拦，不替它开浏览器
        if !navigationAction.sourceFrame.isMainFrame {
            decisionHandler(.cancel)
            return
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            openExternally(url)
        }
        decisionHandler(.cancel)
    }

    private func openExternally(_ url: URL) {
        #if DEBUG
        if let openExternalOverride = Self.openExternalOverride {
            openExternalOverride(url)
            return
        }
        #endif
        NSWorkspace.shared.open(url)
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
        // 桥只服务于插件目录里的页面。导航策略已经拦了主框架跳走，这里是
        // 第二道：不经 decidePolicy 的路径（历史记录跳转之类）也拿不到能力
        guard message.frameInfo.isMainFrame,
              let url = message.frameInfo.request.url,
              PluginManifest.isInsideDirectory(url, plugin.directory)
        else { return }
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

        // 内部日志通道（console/异常转发，不走 Promise）
        if method == "__log" {
            let level = args.first as? String ?? "log"
            let text = args.count > 1 ? args[1] as? String ?? "" : ""
            PluginRuntime.shared.appendLog(level: level, message: "[\(plugin.name)] \(text)")
            return
        }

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

        case "subInput":
            // placeholder 为 null/空 = 移除二级输入框
            let placeholder = args.first.flatMap { $0 as? String }
            if registersInRuntime {
                PluginRuntime.shared.requestSubInput(
                    placeholder: (placeholder?.isEmpty == false) ? placeholder : nil
                )
            }
            resolve(seq, ok: true, payload: nil)

        case "outPlugin":
            resolve(seq, ok: true, payload: nil)
            guard registersInRuntime else { return }
            PluginRuntime.shared.closeActiveSession()

        case "hide":
            resolve(seq, ok: true, payload: nil)
            guard registersInRuntime else { return }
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

        case "copyImage":
            // base64 PNG → 剪贴板（截图/拼图类插件回写）
            if let b64 = args.first as? String,
               let data = Data(base64Encoded: b64),
               let image = NSImage(data: data) {
                ClipboardMonitor.shared.performProgrammaticWrite {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
                resolve(seq, ok: true, payload: nil)
            } else {
                resolve(seq, ok: false, payload: ["error": "无效的图片 base64"])
            }

        case "readImage":
            // 剪贴板图片 → {base64(PNG), width, height}；无图片 value=null
            if let image = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage {
                resolve(seq, ok: true, payload: ["value": Self.pngPayload(image)])
            } else {
                resolve(seq, ok: true, payload: ["value": NSNull()])
            }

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

        case "dbList":
            resolve(seq, ok: true, payload: ["keys": db.keys()])

        case "dbClear":
            db.clear()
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

        case "qrGenerate":
            // CoreImage CIQRCodeGenerator：黑白 PNG（scale=每模块像素，margin=白边模块数）
            let text = args.first as? String ?? ""
            let opts = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            if let payload = Self.qrPayload(
                text,
                scale: (opts["scale"] as? Int) ?? 8,
                margin: (opts["margin"] as? Int) ?? 2,
                correction: (opts["correction"] as? String) ?? "M"
            ) {
                resolve(seq, ok: true, payload: payload)
            } else {
                resolve(seq, ok: false, payload: ["error": "生成失败（内容过长或参数无效）"])
            }

        case "qrDetect":
            // CIDetector QRCode：识别图中二维码 → { text } 或 value=null
            if let b64 = args.first as? String,
               let data = Data(base64Encoded: b64),
               let cg = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let text = Self.detectQR(in: cg) {
                resolve(seq, ok: true, payload: ["value": text])
            } else {
                resolve(seq, ok: true, payload: ["value": NSNull()])
            }

        case "localIPs":
            resolve(seq, ok: true, payload: ["interfaces": Self.localInterfaces()])

        case "pickColor":
            // 系统放大镜取色器：点击取色 / Esc 取消；无需屏幕录制权限
            let sampler = NSColorSampler()
            sampler.show { [weak self] color in
                Task { @MainActor in
                    guard let self else { return }
                    if let color {
                        let rgb = color.usingColorSpace(.deviceRGB)
                        let r = Int((rgb?.redComponent ?? 0) * 255)
                        let g = Int((rgb?.greenComponent ?? 0) * 255)
                        let b = Int((rgb?.blueComponent ?? 0) * 255)
                        let hex = String(format: "#%02X%02X%02X", r, g, b)
                        self.resolve(seq, ok: true, payload: ["value": ["hex": hex, "r": r, "g": g, "b": b]])
                    } else {
                        self.resolve(seq, ok: true, payload: ["value": NSNull()])
                    }
                }
            }

        case "captureSelection":
            // 复用截图模块选区管线：选完把 PNG 交给插件（不经编辑器）
            ScreenshotModule.shared.captureForPlugin { [weak self] image in
                Task { @MainActor in
                    guard let self else { return }
                    if let image {
                        self.resolve(seq, ok: true, payload: ["value": Self.pngPayload(image)])
                    } else {
                        self.resolve(seq, ok: true, payload: ["value": NSNull()])
                    }
                }
            }

        case "fetch":
            fetchProxy(
                seq: seq,
                url: args.first as? String ?? "",
                opts: (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            )

        case "ocr":
            ocrProxy(seq: seq, base64: args.first as? String ?? "")

        case "llmChat":
            llmProxy(seq: seq, prompt: args.first as? String ?? "", system: args.count > 1 ? args[1] as? String : nil)

        case "hostsRead":
            // /etc/hosts 全员可读，读取不需要确认
            let result = PluginHostsAccess.read()
            resolve(seq, ok: result["error"] == nil, payload: result)

        case "hostsBackups":
            // 备份目录在 Application Support 里，插件沙箱读不到，由宿主代读；不弹窗
            let result = PluginHostsAccess.backups()
            resolve(seq, ok: result["error"] == nil, payload: result)

        case "hostsWrite":
            // 要等用户过系统授权，走完再回填
            let content = args.first as? String ?? ""
            let options = (args.count > 1 ? args[1] as? [String: Any] : nil) ?? [:]
            Task { [weak self] in
                guard let self else { return }
                let result = await PluginHostsAccess.write(
                    content,
                    expectedDigest: options["expected"] as? String,
                    pluginName: plugin.name,
                    returnWindow: webView?.window
                )
                resolve(seq, ok: true, payload: result)
            }

        default:
            resolve(seq, ok: false, payload: ["error": "未知方法：\(method)"])
        }
    }

    // MARK: - fetch 白名单代理（绕 CORS：原生 URLSession 执行）

    @MainActor
    private func fetchProxy(seq: Int, url rawURL: String, opts: [String: Any]) {
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host else {
            resolve(seq, ok: false, payload: ["error": "仅支持 http/https"])
            return
        }
        let allowlist = plugin.manifest.allowNetwork
        guard Self.hostAllowed(host, allowlist: allowlist) else {
            resolve(seq, ok: false, payload: ["error": "域名不在 allowNetwork 白名单：\(host)"])
            return
        }
        let method = (opts["method"] as? String ?? "GET").uppercased()
        let headers = (opts["headers"] as? [String: String]) ?? [:]
        let body = opts["body"] as? String

        Task { [weak self] in
            let result = await Self.performFetch(
                url: url, method: method, headers: headers, body: body, allowlist: allowlist
            )
            self?.resolve(seq, ok: result["error"] == nil, payload: result)
        }
    }

    /// 单次 fetch 的响应上限：再大的响应整段读进内存再转 base64，会把常驻的 app 撑爆
    private nonisolated static let maxResponseBytes = 64 * 1024 * 1024

    /// 白名单也管重定向：不复查的话，白名单内的主机一个 302 就能把请求带到
    /// 任何别的域名（内网地址也不例外），白名单形同虚设
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        private let allowlist: [String]
        /// 被拦下的重定向目标；委托回调先于任务的完成回调，读完即弃
        nonisolated(unsafe) private(set) var blockedHost: String?

        init(allowlist: [String]) {
            self.allowlist = allowlist
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let host = request.url?.host, PluginSession.hostAllowed(host, allowlist: allowlist) else {
                blockedHost = request.url?.host ?? "（无主机名）"
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    nonisolated private static func performFetch(
        url: URL,
        method: String,
        headers: [String: String],
        body: String?,
        allowlist: [String]
    ) async -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body { request.httpBody = Data(body.utf8) }

        let redirectGuard = RedirectGuard(allowlist: allowlist)
        let session = URLSession(configuration: .default, delegate: redirectGuard, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let outcome: Result<(Data, URLResponse), Error>
        do {
            outcome = .success(try await session.data(for: request))
        } catch {
            outcome = .failure(error)
        }
        if let blocked = redirectGuard.blockedHost {
            return ["error": "域名不在 allowNetwork 白名单：\(blocked)"]
        }
        switch outcome {
        case .failure(let error):
            return ["error": error.localizedDescription]
        case .success(let (data, response)):
            guard let http = response as? HTTPURLResponse else {
                return ["error": "非 HTTP 响应"]
            }
            guard data.count <= maxResponseBytes else {
                let limit = ByteCountFormatter.string(fromByteCount: Int64(maxResponseBytes), countStyle: .file)
                return ["error": "响应过大（上限 \(limit)）"]
            }
            var payload: [String: Any] = [
                "status": http.statusCode,
                "headers": http.allHeaderFields.mapValues { "\($0)" },
            ]
            if let text = String(data: data, encoding: .utf8) {
                payload["body"] = text
            } else {
                payload["body"] = data.base64EncodedString()
                payload["isBase64"] = true
            }
            return payload
        }
    }

    /// 白名单匹配：精确命中或 "*.example.com" 子域通配
    nonisolated static func hostAllowed(_ host: String, allowlist: [String]) -> Bool {
        let lowered = host.lowercased()
        for rule in allowlist {
            let r = rule.lowercased()
            if r == lowered { return true }
            if r.hasPrefix("*.") {
                let suffix = r.dropFirst(1) // ".example.com"
                if lowered.hasSuffix(suffix) && lowered.count > suffix.count { return true }
            }
        }
        return false
    }

    // MARK: - OCR / LLM

    @MainActor
    private func ocrProxy(seq: Int, base64: String) {
        guard let data = Data(base64Encoded: base64) else {
            resolve(seq, ok: false, payload: ["error": "无效的 base64"])
            return
        }
        Task { [weak self] in
            let text = await OCRService.recognizeText(in: data) ?? ""
            await MainActor.run {
                self?.resolve(seq, ok: true, payload: ["text": text])
            }
        }
    }

    @MainActor
    private func llmProxy(seq: Int, prompt: String, system: String?) {
        let client = LLMClient()
        guard client.isConfigured else {
            resolve(seq, ok: false, payload: ["error": "LLM 未配置 API Key（系统维护 → AI 设置）"])
            return
        }
        Task { [weak self] in
            do {
                let reply = try await client.chat(
                    messages: [.init(role: "user", content: prompt)],
                    system: system,
                    timeout: 60
                )
                await MainActor.run {
                    self?.resolve(seq, ok: true, payload: ["text": reply])
                }
            } catch {
                await MainActor.run {
                    self?.resolve(seq, ok: false, payload: ["error": error.localizedDescription])
                }
            }
        }
    }

    /// 枚举本机网卡（去噪 + 主网卡标记），无需权限——读的是自身接口
    /// 噪音过滤：lo0 回环、IPv6 fe80 链路本地与 fc/fd ULA、IPv4 169.254
    /// 链路本地（awdl0 等）——这些不是可用的内网地址，混进来只会误导
    @MainActor
    static func localInterfaces() -> [[String: Any]] {
        let primary = primaryIPv4()
        var interfaces: [[String: Any]] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return [] }
        defer { freeifaddrs(ifaddr) }

        var cursor = ifaddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let info = current.pointee
            guard let sa = info.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let name = String(cString: info.ifa_name)
            guard name != "lo0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(NI_MAXHOST), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let addr = String(cString: host)
            if family == AF_INET {
                if addr.hasPrefix("169.254.") { continue }
            } else {
                // IPv6 只保留全局单播 2000::/3（首段 0x2000-0x3fff）
                if let first = Int(addr.split(separator: ":").first ?? "", radix: 16),
                   (0x2000...0x3fff).contains(first) {
                    // 保留
                } else {
                    continue
                }
            }
            interfaces.append([
                "name": name,
                "addr": addr,
                "v6": family == AF_INET6,
                "primary": addr == primary,
            ])
        }
        // 主网卡最前，其余保持系统顺序
        interfaces.sort { (lhs: [String: Any], rhs: [String: Any]) in
            let lp = lhs["primary"] as? Bool ?? false
            let rp = rhs["primary"] as? Bool ?? false
            return lp && !rp
        }
        return interfaces
    }

    /// 主网卡 IPv4：UDP connect 外网地址（不发包）后读本地套接字地址——
    /// 走默认路由的出口 IP，VPN 启用时返回的是 VPN 出口（与系统行为一致）
    static func primaryIPv4() -> String? {
        let sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else { return nil }
        defer { Darwin.close(sock) }
        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = in_port_t(53).bigEndian
        guard inet_pton(AF_INET, "8.8.8.8", &remote.sin_addr) == 1 else { return nil }
        let connected = withUnsafePointer(to: &remote) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(sock, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var localLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(sock, sa, &localLen)
            }
        }
        guard named == 0, local.sin_family == sa_family_t(AF_INET) else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &local.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
            return nil
        }
        return String(cString: buffer)
    }

    /// CoreImage 生成二维码 → PNG base64 + 尺寸
    @MainActor
    static func qrPayload(
        _ text: String,
        scale: Int,
        margin: Int,
        correction: String
    ) -> [String: Any]? {
        guard !text.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        let level: String
        switch correction.uppercased() {
        case "L", "M", "Q", "H": level = correction.uppercased()
        default: level = "M"
        }
        filter.setValue(text.data(using: .utf8), forKey: "inputMessage")
        filter.setValue(level, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        // 放大到目标像素 + 白底留边（QR 需要静区，默认 2 模块）
        let moduleScale = max(1, min(32, scale))
        let quiet = max(0, min(16, margin))
        let scaled = output.transformed(
            by: CGAffineTransform(scaleX: CGFloat(moduleScale), y: CGFloat(moduleScale))
        )
        let extent = scaled.extent
        let side = Int(extent.width) + quiet * 2 * moduleScale
        guard let qrCG = CIContext().createCGImage(scaled, from: extent) else { return nil }
        // 白底 + 居中（QR 需要静区）
        // RGB + alpha（samples 4 配 hasAlpha:false 是无效组合，rep 会返回 nil）
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: side, height: side)).fill()
        NSImage(cgImage: qrCG, size: extent.size).draw(
            in: NSRect(
                x: (CGFloat(side) - extent.width) / 2,
                y: (CGFloat(side) - extent.height) / 2,
                width: extent.width,
                height: extent.height
            )
        )
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return [
            "base64": png.base64EncodedString(),
            "width": side,
            "height": side,
        ]
    }

    /// CIDetector 识别图中二维码
    @MainActor
    static func detectQR(in cgImage: CGImage) -> String? {
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: CIImage(cgImage: cgImage)) as? [CIQRCodeFeature]
        return features?.compactMap(\.messageString).first
    }

    /// NSImage → PNG base64 + 尺寸（栅格化保证可编码；剪贴板/截图共用）
    @MainActor
    static func pngPayload(_ image: NSImage) -> [String: Any] {
        let size = image.size
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(size.width)),
            pixelsHigh: max(1, Int(size.height)),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return [:] }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return [:] }
        return [
            "base64": png.base64EncodedString(),
            "width": Int(size.width),
            "height": Int(size.height),
        ]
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

    /// 系统通知。授权「未决定」时先申请再投递：授权是异步的，不等它就发，
    /// 第一条通知会在授权完成前被系统丢掉（开发者还以为桥坏了）
    @MainActor
    private func postNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "plugin.\(plugin.id).\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        // 用完成回调而不是 Task：授权结果回来之后再投递，两条路径都不跨执行器传非 Sendable 对象
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                center.add(request)
                return
            }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in
                center.add(request)
            }
        }
    }
}
