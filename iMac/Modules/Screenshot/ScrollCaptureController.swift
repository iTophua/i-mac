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
            do {
                let image = try await ScrollCaptureEngine.run(
                    rect: rect,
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
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 220, height: 330),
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
            panel.contentView = NSHostingView(rootView: ScrollCaptureControlView(controller: self))
            self.panel = panel
        }
        if let screen = ScreenPicker.preferred() {
            let visible = screen.visibleFrame
            panel?.setFrameOrigin(NSPoint(x: visible.maxX - 240, y: visible.maxY - 380))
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
    @ObservedObject var controller: ScrollCaptureController

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            HStack {
                Label("长截图", systemImage: "arrow.down.doc")
                    .font(.caption.bold())
                Spacer()
                Text("\\(controller.frameCount) 帧")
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
        .frame(width: 220, height: 330)
        .panelChrome()
    }
}
