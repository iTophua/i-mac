import AppKit
import SwiftUI

/// 截图模块：⌘⇧A 选区截图 → 编辑器（标注工具条）→ 复制/保存/贴图/OCR。
@MainActor
final class ScreenshotModule: AppModule {
    static let shared = ScreenshotModule()

    let id = "screenshot"
    let displayName = "截图"
    let symbolName = "camera.viewfinder"
    var requiresScreenRecording: Bool { true }

    private var hotkeyID: UInt32?
    private let selectionController = SelectionController()
    private var editorWindow: NSWindow?

    private init() {}

    func activate() {
        hotkeyID = HotkeyCenter.shared.register(
            HotkeyCenter.resolveCombo(key: "screenshot.start", default: KeyCombo(keyCode: VK.a, modifiers: [.command, .shift]))
        ) { [weak self] in
            self?.startCapture()
        }
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.record",
                title: "录屏",
                subtitle: "截图模块 · 区域录制 + 系统音频/麦克风 + 裁剪",
                symbolName: "record.circle",
                keywords: ["record", "lp", "录屏", "screen recording", "video"]
            ) { [weak self] in
                self?.startRecording()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.scroll",
                title: "滚动长截图",
                subtitle: "截图模块 · 选区后自动滚动拼接",
                symbolName: "arrow.down.doc",
                keywords: ["scroll", "changjt", "长截图", "scrolling"]
            ) { [weak self] in
                self?.startScrollCapture()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.start",
                title: "截图",
                subtitle: "截图模块 · ⌘⇧A",
                symbolName: "camera.viewfinder",
                keywords: ["screenshot", "jt", "截图", "capture", "shot"]
            ) { [weak self] in
                self?.startCapture()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "screenshot.closePins",
                title: "关闭全部贴图",
                subtitle: "截图模块 · 当前 \(PinWindowManager.shared.count) 张",
                symbolName: "pin.slash",
                keywords: ["pin", "tie tu", "贴图", "关闭"]
            ) {
                PinWindowManager.shared.closeAll()
            }
        )
    }

    func deactivate() {
        if let hotkeyID {
            HotkeyCenter.shared.unregister(hotkeyID)
        }
        hotkeyID = nil
        selectionController.cancel()
        editorWindow?.close()
        CommandRegistry.shared.unregister(id: "screenshot.start")
        CommandRegistry.shared.unregister(id: "screenshot.closePins")
    }

    var settingsView: AnyView? {
        AnyView(
            Form {
                ModuleHotkeySection(moduleID: "screenshot", entries: ModuleHotkeys.entries(for: "screenshot"))
                Section("保存") {
                    LabeledContent("截图目录") {
                        Button("在 Finder 中打开") {
                            NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/Pictures/iMac"))
                        }
                    }
                }
                Section("能力") {
                    Text("区域截图（标注/马赛克/文字）、窗口截图、录屏（含系统音频）、滚动截屏、OCR 取词。工具条支持尺寸读数与像素级微调。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("截图")
        )
    }

    func menuItems() -> [NSMenuItem] {
        let captureItem = NSMenuItem(
            title: "截图  ⌘⇧A",
            action: #selector(startCaptureFromMenu),
            keyEquivalent: ""
        )
        captureItem.target = self

        let scrollItem = NSMenuItem(
            title: "滚动长截图…",
            action: #selector(startScrollCaptureFromMenu),
            keyEquivalent: ""
        )
        scrollItem.target = self

        let recordItem = NSMenuItem(
            title: "录屏…",
            action: #selector(startRecordingFromMenu),
            keyEquivalent: ""
        )
        recordItem.target = self

        let pinItem = NSMenuItem(
            title: "关闭全部贴图（\(PinWindowManager.shared.count)）",
            action: #selector(closePins),
            keyEquivalent: ""
        )
        pinItem.target = self
        return [captureItem, pinItem]
    }

    // MARK: - 截图流程

    func startCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        selectionController.begin { [weak self] result in
            switch result {
            case .success(let shot):
                self?.openEditor(shot: shot)
            case .failure(let error):
                if case .cancelled = error { return }
                let alert = NSAlert()
                alert.messageText = "截图失败"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func openEditor(shot: SelectionController.CapturedShot) {
        editorWindow?.close()

        let window = NSWindow(
            contentRect: shot.rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false

        let contentView = ScreenshotEditorView(
            shot: shot,
            onDismiss: { [weak window] in
                window?.orderOut(nil)
                self.editorWindow = nil
            },
            onPin: { image in
                PinWindowManager.shared.pin(image: image, at: shot.rect.shotCenter)
            }
        )
        window.contentView = NSHostingView(rootView: contentView)
        window.makeKeyAndOrderFront(nil)
        editorWindow = window
    }

    @objc private func startCaptureFromMenu() {
        startCapture()
    }

    // MARK: - 滚动长截图

    func startScrollCapture() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        selectionController.begin { [weak self] result in
            guard case .success(let shot) = result else { return }
            ScrollCaptureController.shared.start(rect: shot.rect) { finalImage in
                self?.openEditor(
                    shot: SelectionController.CapturedShot(image: finalImage, rect: shot.rect)
                )
            }
        }
    }

    @objc private func startScrollCaptureFromMenu() {
        startScrollCapture()
    }

    // MARK: - 录屏（区域选择 → 录制）

    func startRecording() {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        selectionController.begin { result in
            guard case .success(let shot) = result else { return }
            RecordingController.shared.start(rect: shot.rect)
        }
    }

    @objc private func startRecordingFromMenu() {
        startRecording()
    }

    @objc private func closePins() {
        PinWindowManager.shared.closeAll()
    }
}

private extension CGRect {
    var shotCenter: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}
