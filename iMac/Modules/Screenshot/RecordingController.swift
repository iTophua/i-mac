import AppKit
import AVFoundation
import SwiftUI

/// 录屏控制：录制悬浮指示器（计时+停止）+ 停止后保存/裁剪 sheet。
@MainActor
final class RecordingController: ObservableObject {
    static let shared = RecordingController()

    private var panel: NSPanel?
    @ObservedObject private var recorder = ScreenRecorder.shared

    /// 停止后的处理 sheet 状态
    @Published var pendingURL: URL?
    @Published var pendingDuration: Double = 0
    @Published var trimStart: Double = 0
    @Published var trimEnd: Double = 0
    @Published var processing = false
    @Published var savedMessage: String?

    private init() {}

    /// 从选区开始录屏
    func start(rect: CGRect?) {
        Task {
            do {
                try await ScreenRecorder.shared.start(rect: rect)
                showIndicator()
            } catch {
                let alert = NSAlert()
                alert.messageText = "无法开始录制"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    func stop() {
        hideIndicator()
        Task {
            do {
                let url = try await ScreenRecorder.shared.stop()
                pendingURL = url
                pendingDuration = 0
                trimStart = 0
                trimEnd = 0
                // 读取时长
                if let duration = try? await AVURLAsset(url: url).load(.duration).seconds {
                    pendingDuration = duration
                    trimEnd = duration
                }
                showSheet()
            } catch {
                let alert = NSAlert()
                alert.messageText = "录制结束出错"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    // MARK: - 录制指示器（悬浮小胶囊：红点+计时+停止）

    private func showIndicator() {
        if panel == nil {
            // 窗口 = 原 150×40 各向 +12（四周各留 margin）：内容的
            // panelChrome 自绘投影被无边框窗口按矩形裁剪，零余量时投影
            // 全被切成硬边，hasShadow 还额外补了一圈矩形系统阴影 ——
            // 改用 .compact 小投影并留余量（启动台同款做法）。
            // 内容是 intrinsic 宽度的胶囊（横向不铺满、居中），加窗口宽
            // 度不改视觉宽度；纵向本来就接近撑满，窗口必须整体长高一档
            let margin = DS.compactShadow.margin
            let panel = NSPanel(
                contentRect: NSRect(
                    x: 0,
                    y: 0,
                    width: 150 + margin * 2,
                    height: 40 + margin * 2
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
            panel.isMovableByWindowBackground = true
            panel.contentView = NSHostingView(rootView: RecordingIndicatorView())
            self.panel = panel
        }
        if let screen = ScreenPicker.preferred() {
            let visible = screen.visibleFrame
            // 内容在窗口里居中：窗口各向 +12 ⇒ origin 左/下各移 6 才保持
            // 内容视觉位置不变
            let inset = DS.compactShadow.margin
            panel?.setFrameOrigin(NSPoint(
                x: visible.minX + 20 - inset,
                y: visible.maxY - 60 - inset
            ))
        }
        panel?.orderFrontRegardless()
    }

    private func hideIndicator() {
        panel?.orderOut(nil)
    }

    // MARK: - 处理 sheet（保存/裁剪）

    private var sheetWindow: NSPanel?

    private func showSheet() {
        if sheetWindow == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            panel.title = "录屏完成"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: RecordingSheetView())
            sheetWindow = panel
        }
        if let screen = ScreenPicker.preferred() {
            let frame = screen.visibleFrame
            sheetWindow?.setFrameOrigin(NSPoint(x: frame.midX - 210, y: frame.midY - 150))
        }
        NSApp.activate(ignoringOtherApps: true)
        sheetWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: - sheet 动作

    func saveWithoutTrim() {
        guard let url = pendingURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let destination = panel.url else {
            // 用户取消：保留在影片目录
            sheetWindow?.orderOut(nil)
            savedMessage = nil
            return
        }
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.copyItem(at: url, to: destination)
        try? FileManager.default.removeItem(at: url)
        savedMessage = "已保存：\(destination.lastPathComponent)"
        sheetWindow?.orderOut(nil)
    }

    func saveWithTrim() {
        guard let url = pendingURL else { return }
        processing = true
        let start = trimStart
        let end = trimEnd
        Task {
            do {
                let destination = FileManager.default.temporaryDirectory
                    .appendingPathComponent("imac-trim-\(UUID().uuidString).mp4")
                try await ScreenRecorder.trim(source: url, startSeconds: start, endSeconds: end, to: destination)
                try? FileManager.default.removeItem(at: url)
                // 保存面板
                let savePanel = NSSavePanel()
                savePanel.allowedContentTypes = [.mpeg4Movie]
                savePanel.nameFieldStringValue = "iMac 录屏（裁剪）.mp4"
                savePanel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
                if savePanel.runModal() == .OK, let target = savePanel.url {
                    try? FileManager.default.removeItem(at: target)
                    try? FileManager.default.moveItem(at: destination, to: target)
                }
                await MainActor.run {
                    processing = false
                    sheetWindow?.orderOut(nil)
                }
            } catch {
                await MainActor.run {
                    processing = false
                    savedMessage = "裁剪失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func discard() {
        if let url = pendingURL {
            try? FileManager.default.removeItem(at: url)
        }
        pendingURL = nil
        sheetWindow?.orderOut(nil)
    }
}

/// 录制指示器（红点 + 计时 + 停止按钮）
struct RecordingIndicatorView: View {
    @ObservedObject var recorder = ScreenRecorder.shared

    var body: some View {
        HStack(spacing: DS.Space.s2) {
            Circle()
                .fill(.red)
                .frame(width: 9, height: 9)
                .opacity(0.5 + 0.5 * sin(Date().timeIntervalSince1970 * 3)) // 呼吸
            Text(timeString(recorder.elapsed))
                .font(.callout.monospacedDigit())
            Button {
                RecordingController.shared.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(.red))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
        // 投影余量：无边框窗口裁掉一切出界绘制，紧凑投影需要四周各
        // DS.compactShadow.margin 才不被切边（窗口 contentRect 已同步 +12）
        .padding(DS.compactShadow.margin)
        .panelChrome(.compact)
    }

    private func timeString(_ interval: TimeInterval) -> String {
        let minutes = Int(interval) / 60
        let seconds = Int(interval) % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

/// 完成处理 sheet（预览信息 + 掐头去尾 + 保存）
struct RecordingSheetView: View {
    @ObservedObject var controller = RecordingController.shared

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 36))
                .foregroundStyle(.green)

            Text("录制完成")
                .font(.title3.bold())
            if let url = controller.pendingURL {
                Text(url.lastPathComponent)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text(String(format: "时长 %.1f 秒", controller.pendingDuration))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Divider()

            // 掐头去尾
            HStack {
                Text("掐头")
                Slider(value: $controller.trimStart, in: 0...max(0.1, controller.pendingDuration - 0.5))
                    .frame(maxWidth: .infinity)
                Text(String(format: "%.1fs", controller.trimStart))
                    .font(.caption.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }
            HStack {
                Text("去尾")
                Slider(value: $controller.trimEnd, in: 0.5...max(0.6, controller.pendingDuration))
                    .frame(maxWidth: .infinity)
                Text(String(format: "%.1fs", controller.trimEnd))
                    .font(.caption.monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }
            Text(String(format: "裁剪后时长 %.1f 秒", max(0, controller.trimEnd - controller.trimStart)))
                .font(.caption)
                .foregroundStyle(.tertiary)

            if let message = controller.savedMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(role: .destructive) {
                    controller.discard()
                } label: {
                    Text("丢弃")
                }
                Spacer()
                Button {
                    controller.saveWithoutTrim()
                } label: {
                    Text("直接保存")
                }
                Button {
                    controller.saveWithTrim()
                } label: {
                    if controller.processing {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("裁剪并保存")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.processing || controller.trimEnd <= controller.trimStart)
            }
        }
        .padding(DS.Space.s4)
        .frame(width: 420)
    }
}
