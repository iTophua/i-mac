import AppKit
import SwiftUI

/// 长截图控制浮窗 + 会话编排：自动滚动（默认）或手动滚动，引擎拼接；实时预览 +
/// 帧数 + 完成/取消。完成后把长图交给调用方（进编辑器）。
@MainActor
final class ScrollCaptureController: ObservableObject {
    static let shared = ScrollCaptureController()

    private var panel: NSPanel?
    /// 滚动期间常驻在选区四周的边框（录屏是红色，这里用截图模块的品红区分）
    private let regionBorder = CaptureRegionBorder(color: NSColor(red: 236 / 255, green: 72 / 255, blue: 153 / 255, alpha: 1))
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var frameCount = 0
    @Published private(set) var status: ScrollCaptureEngine.Status = .scrolling
    /// 自动滚动是否可用（往系统里发合成滚轮事件需要「辅助功能」授权）
    @Published private(set) var autoAvailable = false
    @Published private(set) var running = false

    /// 本轮的停止标记（每轮一个新对象：被顶掉的旧轮次拿着自己那个已置位的标记
    /// 自然退出，不会被新一轮的 reset 复活）
    private var stopFlag = ScrollCaptureEngine.StopFlag()
    /// 会话代次：被新一轮顶掉的旧轮次，收尾时结果作废
    private var generation = 0
    private var scroller: ScrollScroller?
    /// Esc = 完成（浮窗是不激活 app 的面板，拿不到键盘焦点，走事件监听）
    private var escMonitors: [Any] = []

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
        // 自动滚动要往系统里发合成滚轮事件，需要「辅助功能」授权；没有就申请一次，
        // 这次先走手动（用户自己滚）
        autoAvailable = PermissionManager.shared.ensure([.accessibility])
        let scroller = autoAvailable ? ScrollScroller(rect: rect) : nil
        self.scroller = scroller
        regionBorder.show(for: rect)
        showPanel(avoiding: rect)
        installEscMonitor()
        shotLog("长截图：开始 rect=\(Int(rect.width))×\(Int(rect.height)) 自动=\(autoAvailable)")

        Task {
            let outcome: Result<NSImage, Error>
            do {
                let image = try await ScrollCaptureEngine.run(
                    rect: rect,
                    stopFlag: stopFlag,
                    scroll: scroller.map { scroller in { points in await scroller.scroll(by: points) } },
                    progress: { preview, count in
                        // 单例，常驻：这里直接持强引用（外面 Task 里的 self 也是强引用）
                        self.previewImage = preview
                        self.frameCount = count
                    },
                    status: { value in
                        self.status = value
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
                shotLog("长截图：完成 \(Int(image.size.width))×\(Int(image.size.height))px \(frameCount) 帧")
                onDone(image)
            case .failure(let error):
                shotLog("长截图：失败 \(error.localizedDescription)")
                let alert = NSAlert()
                alert.messageText = "长截图失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// 完成：停止拼接，交付已有内容（到底自动收尾 / 用户点完成 / Esc）
    func stop() {
        stopFlag.set()
    }

    /// 取消 / 被新的发起顶掉：不交付
    func cancel() {
        guard running else { return }
        generation += 1
        running = false
        stopFlag.set()
        finish()
    }

    private func finish() {
        hidePanel()
        regionBorder.hide()
        removeEscMonitor()
        scroller?.restoreCursor()
        scroller = nil
        running = false
    }

    // MARK: - 键盘

    private func installEscMonitor() {
        removeEscMonitor()
        let handler: (NSEvent) -> NSEvent? = { event in
            guard event.keyCode == 53 else { return event }
            shotLog("长截图：Esc 完成")
            ScrollCaptureController.shared.stop()
            return nil
        }
        escMonitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler),
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                if event.keyCode == 53 {
                    shotLog("长截图：Esc 完成")
                    Task { @MainActor in ScrollCaptureController.shared.stop() }
                }
            },
        ].compactMap { $0 }
    }

    private func removeEscMonitor() {
        for monitor in escMonitors {
            NSEvent.removeMonitor(monitor)
        }
        escMonitors = []
    }

    // MARK: - 控制浮窗

    private func showPanel(avoiding rect: CGRect) {
        if panel == nil {
            // 窗口 = 内容尺寸，不留透明余量；投影交给系统窗口阴影（按窗口形状
            // 画在窗口外）。此前留 margin 余量 + 视图自绘投影：自绘投影被窗口
            // 矩形裁剪，四个圆角外填满被切的投影，看上去就是四个直角（用户报
            // 「预览浮窗直角」）
            let content = ScrollCaptureControlView.contentSize
            let panel = NSPanel(
                contentRect: NSRect(origin: .zero, size: content),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            // 控制浮窗不进画面：SCK 抓帧本来就排除本 app 的窗口，这里兜住 CLI 抓帧
            panel.sharingType = .none
            // EditorHostingView：首击不被「激活 app」吞掉（完成/取消点一下就得响应）
            panel.contentView = EditorHostingView(rootView: ScrollCaptureControlView(controller: self))
            self.panel = panel
        }
        // 放到不压住选区的角上（选区里的页面要留给光标去滚）。四个角依次试，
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

/// 自动滚动的执行器：把光标挪到选区中间，发合成滚轮事件——目标窗口 = 光标下的
/// 那个，和真人滚动同一条路（直接发给进程的话，各家应用对「滚给谁」的处理
/// 不一样）。每一步都先确认光标还在原处：被用户挪走了就交还控制权（返回 false）
@MainActor
final class ScrollScroller {
    /// 选区正中（AppKit 全局坐标）
    private let anchor: CGPoint
    /// 开始时光标所在的位置，结束后放回去
    private let originalLocation: CGPoint
    private var warped = false
    private let source = CGEventSource(stateID: .combinedSessionState)

    init(rect: CGRect) {
        anchor = CGPoint(x: rect.midX, y: rect.midY)
        originalLocation = NSEvent.mouseLocation
    }

    /// 滚一步（点，正值 = 往下翻）。返回 false = 鼠标被用户挪走了
    func scroll(by points: CGFloat) async -> Bool {
        // 光标不在我们放的位置 = 用户在用鼠标，不再跟用户抢
        if warped, hypot(NSEvent.mouseLocation.x - anchor.x, NSEvent.mouseLocation.y - anchor.y) > 12 { return false }
        warped = true
        warp(to: anchor)
        // 一串小步滚动更像真人：平滑滚动、懒加载都跟得上，也不容易一步滚过头
        let chunks = max(1, Int((abs(points) / 160).rounded(.up)))
        let each = points / CGFloat(chunks)
        for _ in 0..<chunks {
            guard let event = CGEvent(
                scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                wheel1: Int32((-each).rounded()), wheel2: 0, wheel3: 0
            ) else { return true }
            event.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 12_000_000)
        }
        return true
    }

    /// 把光标放回原处（没接管过就不动）
    func restoreCursor() {
        guard warped else { return }
        warp(to: originalLocation)
    }

    private func warp(to appKitPoint: CGPoint) {
        // CoreGraphics 的全局坐标原点在主屏左上、y 向下
        let mainMaxY = (NSScreen.screens ?? []).first?.frame.maxY ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: appKitPoint.x, y: mainMaxY - appKitPoint.y))
    }
}

/// 控制浮窗视图：预览 + 帧数 + 状态提示 + 完成/取消
private struct ScrollCaptureControlView: View {
    /// 内容尺寸（固定），也是窗口尺寸，见 ScrollCaptureController.showPanel
    static let contentSize = CGSize(width: 220, height: 356)

    @ObservedObject var controller: ScrollCaptureController

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            HStack {
                HStack(spacing: 4) {
                    // 与编辑器工具栏同一个图标（见 LongScreenshotIcon）
                    LongScreenshotIcon(side: 13)
                    Text("长截图")
                }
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
        // 投影走宿主窗口的系统阴影：视图自绘的投影会被无边框窗口裁成直角
        .panelChrome(.host)
    }

    private var hint: String {
        switch controller.status {
        case .misaligned:
            "内容接不上了：往回滚一点再慢慢往下，或点「完成」"
        case .backAbove:
            "滚到已拼接内容的上方了，往下滚动即可"
        case .autoInactive:
            "这个页面没响应自动滚动：手动往下滚，拼完点「完成」"
        case .autoStopped:
            "已停止自动滚动：可以手动往下滚，拼完点「完成」"
        case .scrolling:
            controller.autoAvailable
                ? "自动滚动中 · 到底自动结束，可随时点「完成」"
                : "自动滚动需要「辅助功能」权限，可先手动滚动；拼完点「完成」"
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
