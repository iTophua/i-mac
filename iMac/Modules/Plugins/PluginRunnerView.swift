import AppKit
import SwiftUI
import WebKit

/// 插件运行视图（uTools 招牌交互）：接管启动台面板——输入条保留在顶
/// 部作为 query 来源，结果区换成插件页面；Esc 返回启动台列表。
/// 插件可通过 imac.subInput 请求二级输入框（搜索条与页面之间），
/// imac.setExpendHeight/setWindowSize 自控尺寸
struct PluginRunnerView: View {
    @ObservedObject var viewModel: LauncherViewModel
    let plugin: InstalledPlugin
    /// 触发本插件的关键字（随 query 推给页面，多工具插件据此切 Tab）
    let keyword: String
    var onLayoutStateChanged: (() -> Void)?
    /// 弹出独立窗口（pop-out）：面板内会话结束，插件在浮层小窗继续
    var onPopOut: (() -> Void)?

    /// 开发态文件改动提示 / subInput / 页面错误（PluginRuntime 可观测状态）
    @ObservedObject private var runtime = PluginRuntime.shared

    /// 插件请求的内容高度（manifest.window.height 起手，setExpendHeight /
    /// setWindowSize 后续调整）
    @State private var contentHeight: CGFloat = 320
    /// 二级输入框文本（输入实时推给插件 imac.subInput 的回调）
    @State private var subQuery = ""
    @FocusState private var subInputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.35)
            if runtime.subInputPlaceholder != nil {
                subInputBar
                Divider().opacity(0.35)
            }
            if let error = runtime.pageError {
                pageErrorCard(error)
            } else {
                PluginWebViewRep(
                    plugin: plugin,
                    registersInRuntime: true,
                    onExpendHeight: { [self] height in
                        contentHeight = height
                        onLayoutStateChanged?()
                    },
                    onWindowSize: { [self] width, height in
                        contentHeight = height
                        viewModel.updatePluginPanelWidth(width)
                        onLayoutStateChanged?()
                    }
                )
                // 换插件 = 换页面：不加 identity 的话 SwiftUI 会复用同一个 WebView，
                // B 的标题下还开着 A 的页面
                .id(plugin.id)
                .frame(height: contentHeight)
                .clipped()
            }
        }
        .animation(.easeOut(duration: 0.18), value: runtime.subInputPlaceholder == nil)
        // 输入条文本变化 → 推给插件（imac.onQuery，带触发关键字）
        .onChange(of: viewModel.query) { _, newQuery in
            PluginRuntime.shared.session?.pushQuery(newQuery, keyword: keyword)
        }
        // 进入插件态即按插件声明尺寸铺开（宽度由 manifest 决定，面板自适应），
        // 并补推一次 query/keyword 兜住"页面已在、输入未变"的情况
        .onAppear {
            contentHeight = plugin.manifest.window?.height ?? 320
            if let width = plugin.manifest.window?.width {
                viewModel.updatePluginPanelWidth(width)
            }
            onLayoutStateChanged?()
        }
    }

    /// 头部（瘦身版）：图标 + 名称 + 开发标记 | 检测到改动 · 重载 | 独立窗口。
    /// 快捷键提示统一在底栏，不再挤头部
    private var header: some View {
        HStack(spacing: DS.Space.s2) {
            GradientTile(
                systemImage: plugin.manifest.resolvedSymbol,
                colors: GradientTile.gradient(.orange, .pink),
                size: 22
            )
            Text(plugin.name)
                .font(.callout.weight(.semibold))
            if plugin.isDev {
                Text("开发")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.18)))
            }
            // 开发态检测到文件改动：醒目提示，点击即重载（同时重读
            // manifest——窗口尺寸/命令等声明也一并生效）
            if runtime.updateAvailable {
                Button {
                    reloadPlugin()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9, weight: .semibold))
                        Text("检测到改动 · 点击重载")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            Spacer()
            Button {
                onPopOut?()
            } label: {
                Image(systemName: "rectangle.inset.inset.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            .help("弹出为独立窗口")
            // 重载对所有插件可见（不只开发态）：手动同步文件/升级后无需
            // 重进；开发态另有文件监听的「检测到改动」提示
            Button {
                reloadPlugin()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            .help("重载插件")
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s2)
    }

    /// 二级输入框（imac.subInput 请求）：占位文案由插件指定，
    /// 输入实时推送；回车走 onEnter（与主输入框同语义）
    private var subInputBar: some View {
        DSSearchField(
            text: $subQuery,
            placeholder: runtime.subInputPlaceholder ?? "",
            scale: .compact,
            focus: $subInputFocused
        ) { press in
            if press.key == .return {
                PluginRuntime.shared.pushEnterToActive()
                return .handled
            }
            return .ignored
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s2)
        .onChange(of: subQuery) { _, text in
            PluginRuntime.shared.pushSubInputToActive(text)
        }
        .onAppear { subInputFocused = true }
    }

    /// 页面加载失败内联卡：错误信息 + 重试 + 打开插件目录（不再白屏）
    private func pageErrorCard(_ message: String) -> some View {
        VStack(spacing: DS.Space.s3) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26))
                .foregroundStyle(.orange)
            Text("插件页面加载失败")
                .font(.callout.weight(.semibold))
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.center)
            HStack(spacing: DS.Space.s2) {
                Button("重试") { PluginRuntime.shared.reloadActiveSession() }
                Button("打开插件目录") {
                    NSWorkspace.shared.activateFileViewerSelecting([plugin.directory])
                }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 40)
    }

    /// 重载：先重扫（plugin.json 的窗口尺寸/命令声明等改动一并生效），
    /// 再刷新页面；查询与关键字由 didFinish 补推，无状态丢失
    private func reloadPlugin() {
        PluginStore.shared.rescan()
        if let fresh = PluginStore.shared.plugins.first(where: { $0.id == plugin.id }) {
            if let height = fresh.manifest.window?.height { contentHeight = height }
            if let width = fresh.manifest.window?.width {
                viewModel.updatePluginPanelWidth(width)
            }
        }
        PluginRuntime.shared.reloadActiveSession()
        onLayoutStateChanged?()
    }
}

/// WKWebView 宿主：会话（桥/存储/推送）随视图创建，销毁即关闭。
/// registersInRuntime = false 用于独立窗口会话（不经 PluginRuntime 登记），
/// 此时用 enterContext 提供进入上下文（面板内会话从启动台实时取）
struct PluginWebViewRep: NSViewRepresentable {
    let plugin: InstalledPlugin
    var registersInRuntime = true
    /// 独立窗口会话的进入上下文（makeCoordinator 先于 WebView 创建生效）
    var enterContext: (keyword: String, payload: String)?
    let onExpendHeight: (CGFloat) -> Void
    let onWindowSize: ((CGFloat, CGFloat) -> Void)?
    let onPageError: ((String?) -> Void)?

    init(
        plugin: InstalledPlugin,
        registersInRuntime: Bool = true,
        enterContext: (keyword: String, payload: String)? = nil,
        onExpendHeight: @escaping (CGFloat) -> Void,
        onWindowSize: ((CGFloat, CGFloat) -> Void)? = nil,
        onPageError: ((String?) -> Void)? = nil
    ) {
        self.plugin = plugin
        self.registersInRuntime = registersInRuntime
        self.enterContext = enterContext
        self.onExpendHeight = onExpendHeight
        self.onWindowSize = onWindowSize
        self.onPageError = onPageError
    }

    func makeCoordinator() -> PluginSession {
        let session = PluginSession(plugin: plugin)
        session.onExpendHeight = onExpendHeight
        session.onWindowSize = onWindowSize
        session.onPageError = onPageError
        session.registersInRuntime = registersInRuntime
        session.standaloneContext = enterContext
        if registersInRuntime {
            PluginRuntime.shared.register(session)
        }
        return session
    }

    func makeNSView(context: Context) -> WKWebView {
        // 配置先建、WebView 后建：脚本/消息 handler 必须进初始 configuration
        let config = context.coordinator.makeConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        context.coordinator.attach(to: webView)
        // 独立窗口迷你工具条的「重载」经通知进来（面板会话不走这里）
        context.coordinator.observeReload(pluginID: plugin.id)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: PluginSession) {
        coordinator.close()
    }
}
