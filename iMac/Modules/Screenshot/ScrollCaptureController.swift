import AppKit
import SwiftUI

/// 长截图控制浮窗：实时预览 + 停止按钮 + 完成后动作（进编辑器）。
@MainActor
final class ScrollCaptureController: ObservableObject {
    static let shared = ScrollCaptureController()

    private var panel: NSPanel?
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var frameCount = 0
    @Published private(set) var running = false

    private var stopRequested = false

    private init() {}

    /// 从选区开始长截图
    func start(rect: CGRect, onDone: @escaping (NSImage) -> Void) {
        guard !running else { return }
        guard PermissionManager.checkScreenRecording() else {
            PermissionManager.shared.requestScreenRecording()
            return
        }
        stopRequested = false
        running = true
        frameCount = 0
        showPanel()

        Task {
            // 注入的一步滚动量折成帧像素行（抓帧是原生像素，Retina = 点 × 2），
            // 引擎只在候选同分时用它取舍
            let screen = (NSScreen.screens ?? []).first { $0.frame.contains(rect) }
            let scale = max(1, screen?.backingScaleFactor ?? 2)
            let expectedStepPx = Int(CGFloat(ScrollCaptureEngine.Config().scrollPixels) * scale)
            do {
                let image = try await ScrollCaptureEngine.run(
                    rect: rect,
                    expectedStepPx: expectedStepPx,
                    stopRequested: { [weak self] in
                        guard let self else { return true }
                        return self.stopRequested || !self.running
                    },
                    progress: { [weak self] preview, count in
                        self?.previewImage = preview
                        self?.frameCount = count
                    }
                )
                hidePanel()
                running = false
                onDone(image)
            } catch {
                hidePanel()
                running = false
                // 已有预览但停止失败的情况：有内容就交付
                if let preview = previewImage, frameCount > 1 {
                    onDone(preview)
                } else {
                    let alert = NSAlert()
                    alert.messageText = "长截图失败"
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                }
            }
        }
    }

    func stop() {
        stopRequested = true
    }

    // MARK: - 控制浮窗

    private func showPanel() {
        if panel == nil {
            // 窗口 = 内容尺寸 + 四周投影余量（各 DS.compactShadow.margin）：
            // panelChrome 的自绘投影由窗口矩形裁剪，此前窗口跟内容完全
            // 等尺寸（零余量），.float 的 24/10 大投影被切成一圈硬边，
            // 同时 hasShadow 又按矩形补了一圈系统阴影——改 .compact 小
            // 投影 + 留余量（启动台 LauncherPanelView 同款做法）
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
            // 一圈矩形系统阴影
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            // 控制浮窗不进画面：长截图是抓屏幕合成画面，选区盖到屏幕右上角时
            // 它会被拍进每一帧
            panel.sharingType = .none
            panel.contentView = NSHostingView(rootView: ScrollCaptureControlView(controller: self))
            self.panel = panel
        }
        if let screen = ScreenPicker.preferred() {
            let visible = screen.visibleFrame
            // 窗口比内容四周各大 margin（里外对称），origin 左/下各移
            // margin —— 内容的屏幕位置与改前完全一致
            let inset = DS.compactShadow.margin
            panel?.setFrameOrigin(NSPoint(
                x: visible.maxX - 240 - inset,
                y: visible.maxY - 380 - inset
            ))
        }
        panel?.orderFrontRegardless()
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        previewImage = nil
        frameCount = 0
    }
}

/// 控制浮窗视图：预览 + 帧数 + 停止
private struct ScrollCaptureControlView: View {
    /// 内容尺寸（固定）。窗口 = 本尺寸 + 四周各 DS.compactShadow.margin
    /// 的投影余量，见 ScrollCaptureController.showPanel
    static let contentSize = CGSize(width: 220, height: 330)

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

            Group {
                if let image = controller.previewImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: DS.Radius.control)
                        .fill(Color.primary.opacity(0.05))
                        .overlay {
                            VStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("准备中…确保目标区域可滚动")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.control))
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .strokeBorder(DS.hairline)
            )

            Button(role: .destructive) {
                controller.stop()
            } label: {
                Label("完成并停止", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
        }
        .padding(DS.Space.s3)
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
        // 投影余量：无边框窗口裁掉一切出界绘制，紧凑投影需要四周各
        // DS.compactShadow.margin 才不被切边（窗口 contentRect 已同步 +12）
        .padding(DS.compactShadow.margin)
        .panelChrome(.compact)
    }
}
