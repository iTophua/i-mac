import AppKit
import SwiftUI

/// 长截图控制浮窗：用户自己滚动页面，引擎自动拼接；实时预览 + 帧数 + 完成/取消。
/// 完成后把长图交给调用方（进编辑器）。
@MainActor
final class ScrollCaptureController: ObservableObject {
    static let shared = ScrollCaptureController()

    private var panel: NSPanel?
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var frameCount = 0
    @Published private(set) var status: ScrollCaptureEngine.Status = .scrolling
    @Published private(set) var running = false

    /// 本轮的停止标记（每轮一个新对象：被顶掉的旧轮次拿着自己那个已置位的标记
    /// 自然退出，不会被新一轮的 reset 复活）
    private var stopFlag = ScrollCaptureEngine.StopFlag()
    /// 会话代次：被新一轮顶掉的旧轮次，收尾时结果作废
    private var generation = 0

    private init() {}

    /// 对选区做滚动长截图。onDone 在主线程回调拼好的长图；被取消/顶掉时不回调
    func start(rect: CGRect, onDone: @escaping (NSImage) -> Void) {
        // 还在收尾的上一轮直接顶掉（它最多再跑一个轮询周期就退出）
        cancel()
        guard PermissionManager.checkScreenRecording() else {
            PermissionManager.shared.requestScreenRecording()
            return
        }
        generation += 1
        let sessionGeneration = generation
        let stopFlag = ScrollCaptureEngine.StopFlag()
        self.stopFlag = stopFlag
        running = true
        frameCount = 0
        previewImage = nil
        status = .scrolling
        showPanel(avoiding: rect)

        Task {
            let outcome: Result<NSImage, Error>
            do {
                let image = try await ScrollCaptureEngine.run(
                    rect: rect,
                    stopFlag: stopFlag,
                    progress: { [weak self] preview, count in
                        self?.previewImage = preview
                        self?.frameCount = count
                    },
                    status: { [weak self] value in
                        self?.status = value
                    }
                )
                outcome = .success(image)
            } catch {
                outcome = .failure(error)
            }
            // 期间被取消/顶掉：这一轮的结果作废（浮窗和 running 已由 cancel 处理）
            guard sessionGeneration == generation else { return }
            finish()
            switch outcome {
            case .success(let image):
                onDone(image)
            case .failure(let error):
                let alert = NSAlert()
                alert.messageText = "长截图失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// 完成：停止拼接，交付已有内容
    func stop() {
        stopFlag.set()
    }

    /// 取消 / 被新的发起顶掉：不交付
    func cancel() {
        guard running else { return }
        generation += 1
        running = false
        stopFlag.set()
        hidePanel()
    }

    private func finish() {
        hidePanel()
        running = false
    }

    // MARK: - 控制浮窗

    private func showPanel(avoiding rect: CGRect) {
        if panel == nil {
            // 窗口 = 内容尺寸 + 四周投影余量（各 DS.compactShadow.margin）：
            // panelChrome 的自绘投影由窗口矩形裁剪，窗口紧贴内容时投影被切成
            // 一圈硬边（启动台 LauncherPanelView 同款做法）
            let margin = DS.compactShadow.margin
            let content = ScrollCaptureControlView.contentSize
            let panel = NSPanel(
                contentRect: NSRect(
                    x: 0,
                    y: 0,
                    width: content.width + margin * 2,
                    height: content.height + margin * 2
                ),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            // 投影交给 panelChrome(.compact) 自绘，窗口阴影关闭避免叠加
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            // 控制浮窗不进画面：SCK 抓帧本来就排除本 app 的窗口，这里兜住 CLI 抓帧
            panel.sharingType = .none
            // EditorHostingView：首击不被「激活 app」吞掉（完成/取消点一下就得响应）
            panel.contentView = EditorHostingView(rootView: ScrollCaptureControlView(controller: self))
            self.panel = panel
        }
        // 放到不压住选区的角上——用户要把鼠标放在选区内容上滚动。四个角依次试，
        // 都压住（选区几乎占满屏）就放右上
        if let screen = (NSScreen.screens ?? []).first(where: { $0.frame.contains(rect) }) ?? ScreenPicker.preferred() {
            let visible = screen.visibleFrame
            let size = panel?.frame.size ?? .zero
            let gap: CGFloat = 12
            let corners = [
                NSPoint(x: visible.maxX - size.width - gap, y: visible.maxY - size.height - gap),
                NSPoint(x: visible.minX + gap, y: visible.maxY - size.height - gap),
                NSPoint(x: visible.maxX - size.width - gap, y: visible.minY + gap),
                NSPoint(x: visible.minX + gap, y: visible.minY + gap),
            ]
            let origin = corners.first { !NSRect(origin: $0, size: size).intersects(rect) } ?? corners[0]
            panel?.setFrameOrigin(origin)
        }
        panel?.orderFrontRegardless()
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        previewImage = nil
        frameCount = 0
    }
}

/// 控制浮窗视图：预览 + 帧数 + 状态提示 + 完成/取消
private struct ScrollCaptureControlView: View {
    /// 内容尺寸（固定）。窗口 = 本尺寸 + 四周各 DS.compactShadow.margin
    /// 的投影余量，见 ScrollCaptureController.showPanel
    static let contentSize = CGSize(width: 220, height: 356)

    @ObservedObject var controller: ScrollCaptureController

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            HStack {
                Label("长截图", systemImage: "arrow.down.doc")
                    .font(.caption.bold())
                Spacer()
                Text("\(controller.frameCount) 帧")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ZStack {
                if let image = controller.previewImage {
                    // 卡片 = 图片本身：按图片纵横比适配、描边贴着图，四角跟着图裁圆。
                    // 此前是「固定纵横比的卡片 + 图在里面等比适配」——首帧多是横图，
                    // 上下留出两条空白，图自己的四角就是直角（用户报「预览区卡片四角直角」）
                    RoundedPreviewImageView(image: image)
                        .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                        .overlay(
                            RoundedRectangle(cornerRadius: DS.Radius.control)
                                .strokeBorder(DS.hairline)
                        )
                } else {
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .fill(Color.primary.opacity(0.05))
                        .overlay {
                            ProgressView()
                                .controlSize(.small)
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text(hint)
                .font(.caption2)
                .foregroundStyle(controller.status == .misaligned ? Color.orange : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack {
                Button("取消") {
                    controller.cancel()
                }
                Spacer()
                Button {
                    controller.stop()
                } label: {
                    Label("完成", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(controller.frameCount == 0)
            }
        }
        .padding(DS.Space.s3)
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        // 投影余量：无边框窗口裁掉一切出界绘制，紧凑投影需要四周各
        // DS.compactShadow.margin 才不被切边（窗口 contentRect 已同步）
        .padding(DS.compactShadow.margin)
        .panelChrome(.compact)
    }

    private var hint: String {
        switch controller.status {
        case .scrolling:
            controller.frameCount <= 1 ? "滚动选区里的页面，自动拼接" : "继续滚动，拼完点「完成」"
        case .misaligned:
            "内容接不上：滚太快了，往回滚一点再慢慢往下"
        case .backAbove:
            "滚到已拼接内容的上方了，往下滚动即可"
        }
    }
}

/// 预览图：等比适配居中，圆角裁剪。不靠 SwiftUI 的 clipShape（本宿主环境裁不住
/// 图片），也不靠 CALayer 的 cornerRadius（SwiftUI 代管图层，属性落了也不生效）
/// ——直接走 CoreGraphics：CGContext.clip() + CGContext.draw，探针实测才裁得住
private struct RoundedPreviewImageView: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> RoundedPreviewCanvas {
        RoundedPreviewCanvas()
    }

    func updateNSView(_ view: RoundedPreviewCanvas, context: Context) {
        if view.image !== image {
            view.image = image
        }
    }
}

private final class RoundedPreviewCanvas: NSView {
    var image: NSImage? {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, bounds.width > 0, bounds.height > 0,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = NSGraphicsContext.current?.cgContext
        else { return }
        let scale = min(bounds.width / CGFloat(cg.width), bounds.height / CGFloat(cg.height))
        let fitted = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
        let rect = NSRect(
            x: (bounds.width - fitted.width) / 2,
            y: (bounds.height - fitted.height) / 2,
            width: fitted.width,
            height: fitted.height
        )
        context.saveGState()
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: DS.Radius.control, cornerHeight: DS.Radius.control, transform: nil))
        context.clip()
        context.interpolationQuality = .high
        context.draw(cg, in: rect)
        context.restoreGState()
    }
}
