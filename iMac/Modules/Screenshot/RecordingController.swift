import AppKit
import AVFoundation
import SwiftUI

/// 录屏控制：录制悬浮指示器（计时+停止）+ 停止后保存/裁剪 sheet。
@MainActor
final class RecordingController: ObservableObject {
    static let shared = RecordingController()

    private var panel: NSPanel?
    /// 录制期间常驻在录区四周的边框
    private let regionBorder = RecordingRegionBorder()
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
                if let rect {
                    regionBorder.show(for: rect)
                }
                showIndicator(for: rect)
            } catch {
                let alert = NSAlert()
                alert.messageText = "无法开始录制"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    func stop() {
        finishRecording(interruption: nil)
    }

    /// 流被系统/用户提前结束（ScreenRecorder 的 delegate 转来）：计时器不会
    /// 自己停，这里按「停止」收尾，已录内容照常进处理窗并说明是中断
    func streamStopped(message: String?) {
        guard ScreenRecorder.shared.phase == .recording else { return }
        finishRecording(interruption: message)
    }

    private func finishRecording(interruption: String?) {
        hideIndicator()
        regionBorder.hide()
        // 手点「停止」与系统结束流可能前后脚各到一次：只收尾一次
        guard ScreenRecorder.shared.phase == .recording else { return }
        Task {
            do {
                let url = try await ScreenRecorder.shared.stop()
                pendingURL = url
                pendingDuration = 0
                trimStart = 0
                trimEnd = 0
                // 上一段的「已取消/裁剪失败」不带进下一段的处理窗
                savedMessage = interruption.map { "录制中断：\($0)。已录到的部分如下" }
                // 读取时长
                if let duration = try? await AVURLAsset(url: url).load(.duration).seconds {
                    pendingDuration = duration
                    trimEnd = duration
                }
                showSheet()
            } catch {
                pendingURL = nil
                let alert = NSAlert()
                alert.messageText = "录制结束出错"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    // MARK: - 录制指示器（小胶囊：红点+计时+停止，挂在录区正中间）

    /// 指示器挂在录区正中间，尽量小、不挡操作；真挡住了可以拖走
    /// （isMovableByWindowBackground）。整屏录制时挂在该屏正中间
    private func showIndicator(for rect: CGRect?) {
        if panel == nil {
            // 窗口 = 内容理想尺寸 + 四周各 DS.compactShadow.margin：内容的
            // panelChrome 自绘投影被无边框窗口按矩形裁剪，零余量时投影全被
            // 切成硬边（启动台同款做法）。尺寸在挂上内容后按 fittingSize 收齐
            let margin = DS.compactShadow.margin
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 120 + margin * 2, height: 40 + margin * 2),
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
            // 指示器不进画面（sharingType = .none）：录屏是抓显示器合成画面
            panel.sharingType = .none
            let hosting = NSHostingView(rootView: RecordingIndicatorView())
            panel.contentView = hosting
            panel.setContentSize(hosting.fittingSize)
            self.panel = panel
        }
        if let target = rect ?? ScreenPicker.preferred()?.frame, let panel {
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(
                x: target.midX - size.width / 2,
                y: target.midY - size.height / 2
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

    /// 「影片」目录（录像的落盘处，也是保存面板的起点）
    private static var moviesDirectory: URL? {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
    }

    func saveWithoutTrim() {
        guard let url = pendingURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = Self.moviesDirectory
        guard panel.runModal() == .OK, let destination = panel.url else {
            // 用户取消：保留在影片目录
            pendingURL = nil
            sheetWindow?.orderOut(nil)
            return
        }
        // 录像本来就写在「影片」目录、面板也开在同一个目录：接受默认位置时
        // 目标 === 源文件，什么都不能动。此前先删目标（=删掉录像本身）再拷贝，
        // 拷贝静默失败，却提示「已保存」——默认路径必丢录像
        if destination.standardizedFileURL != url.standardizedFileURL {
            do {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: url, to: destination)
            } catch {
                savedMessage = "保存失败：\(error.localizedDescription)"
                NSSound.beep()
                return // 处理窗留着，可重试或丢弃
            }
        }
        pendingURL = nil
        sheetWindow?.orderOut(nil)
    }

    func saveWithTrim() {
        guard let url = pendingURL else { return }
        processing = true
        let start = trimStart
        let end = trimEnd
        Task {
            defer { processing = false }
            // 原文件留到裁剪件落盘成功之后再删：此前先删原文件再弹保存面板，
            // 用户取消 = 原件没了、裁剪件留在临时目录，两头落空
            let trimmed = FileManager.default.temporaryDirectory
                .appendingPathComponent("imac-trim-\(UUID().uuidString).mp4")
            do {
                try await ScreenRecorder.trim(source: url, startSeconds: start, endSeconds: end, to: trimmed)
                let savePanel = NSSavePanel()
                savePanel.allowedContentTypes = [.mpeg4Movie]
                savePanel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + "（裁剪）.mp4"
                savePanel.directoryURL = Self.moviesDirectory
                guard savePanel.runModal() == .OK, let target = savePanel.url else {
                    // 取消保存：原文件保留在影片目录，裁剪临时件清掉
                    try? FileManager.default.removeItem(at: trimmed)
                    pendingURL = nil
                    sheetWindow?.orderOut(nil)
                    return
                }
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: trimmed, to: target)
                try? FileManager.default.removeItem(at: url)
                pendingURL = nil
                sheetWindow?.orderOut(nil)
            } catch {
                try? FileManager.default.removeItem(at: trimmed)
                savedMessage = "裁剪失败：\(error.localizedDescription)"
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

/// 录制区域边框：录制期间一直描在选区四周，标明正在录的范围。
/// 不响应鼠标（录区内的内容照常操作）、不抢 key、不进画面（sharingType = .none）
@MainActor
private final class RecordingRegionBorder {
    private var panel: NSPanel?

    func show(for rect: CGRect) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        // 窗口比录区各边宽 3pt：边线整条画在录区**外侧**，不压内容
        panel.setFrame(rect.insetBy(dx: -3, dy: -3), display: false)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.animationBehavior = .none
        panel.contentView = RecordingBorderView()
        return panel
    }
}

/// 边框自绘：外圈半透明深色晕 + 内圈红——深浅背景上都看得清
private final class RecordingBorderView: NSView {
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let halo = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 3, yRadius: 3
        )
        halo.lineWidth = 3
        NSColor.black.withAlphaComponent(0.35).setStroke()
        halo.stroke()

        let line = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 1.25, dy: 1.25), xRadius: 3, yRadius: 3
        )
        line.lineWidth = 2
        NSColor.systemRed.setStroke()
        line.stroke()
    }
}

/// 录制指示器（小胶囊：红点 + 计时 + 停止，约 78×22）
struct RecordingIndicatorView: View {
    @ObservedObject var recorder = ScreenRecorder.shared

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(.red)
                .frame(width: 6, height: 6)
                .opacity(0.5 + 0.5 * sin(Date().timeIntervalSince1970 * 3)) // 呼吸
            Text(timeString(recorder.elapsed))
                .font(.caption2.monospacedDigit())
            // 图标很小，命中区给到 20×18——胶囊再小也不能不好点停止
            Button {
                RecordingController.shared.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 18)
                    .background(Capsule().fill(.red))
            }
            .buttonStyle(.plain)
            .help("停止录制")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        // 投影余量：无边框窗口裁掉一切出界绘制，紧凑投影需要四周各
        // DS.compactShadow.margin 才不被切边（窗口尺寸按它收齐）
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
