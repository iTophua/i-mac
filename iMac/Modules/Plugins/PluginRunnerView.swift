import AppKit
import SwiftUI
import WebKit

/// 插件运行视图（uTools 招牌交互）：接管启动台面板——输入条保留在顶
/// 部作为 query 来源，结果区换成插件页面；Esc 返回启动台列表。
/// 高度由插件通过 imac.setExpendHeight 自控（120–720pt），面板尺寸跟
/// 随走启动台既有的 fittingSize 动画链路
struct PluginRunnerView: View {
    @ObservedObject var viewModel: LauncherViewModel
    let plugin: InstalledPlugin
    /// 触发本插件的关键字（随 query 推给页面，多工具插件据此切 Tab）
    let keyword: String
    var onLayoutStateChanged: (() -> Void)?

    /// 插件请求的内容高度（manifest.window.height 起手，setExpendHeight /
    /// setWindowSize 后续调整）
    @State private var contentHeight: CGFloat = 320

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.35)
            PluginWebViewRep(
                plugin: plugin,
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
            .frame(height: contentHeight)
            .clipped()
        }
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

    /// 头部：插件标识 + 返回提示（与启动台底栏同视觉语言）
    private var header: some View {
        HStack(spacing: DS.Space.s2) {
            GradientTile(
                systemImage: plugin.manifest.resolvedSymbol,
                colors: GradientTile.gradient(.orange, .pink),
                size: 22
            )
            Text(plugin.name)
                .font(.callout.weight(.semibold))
            Text("v\(plugin.manifest.version)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
            if plugin.isDev {
                Text("开发")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.18)))
                Button("重载") {
                    PluginRuntime.shared.reloadActiveSession()
                }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "return")
                    .font(.system(size: 9, weight: .semibold))
                Text("发送")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Text("esc")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.08)))
                Text("返回")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s2)
    }
}

/// WKWebView 宿主：会话（桥/存储/推送）随视图创建，销毁即关闭
private struct PluginWebViewRep: NSViewRepresentable {
    let plugin: InstalledPlugin
    let onExpendHeight: (CGFloat) -> Void
    let onWindowSize: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> PluginSession {
        let session = PluginSession(plugin: plugin)
        session.onExpendHeight = onExpendHeight
        session.onWindowSize = onWindowSize
        PluginRuntime.shared.register(session)
        return session
    }

    func makeNSView(context: Context) -> WKWebView {
        // 配置先建、WebView 后建：脚本/消息 handler 必须进初始 configuration
        let config = context.coordinator.makeConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        context.coordinator.attach(to: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: PluginSession) {
        coordinator.close()
    }
}
