import AppKit
import CoreGraphics
import SwiftUI

/// 截图选区控制器：每屏一个覆盖层窗口，拖拽选区/悬停窗口高亮/空格全屏，
/// 确认后经 screencapture CLI 抓取（MVP 路线，后续可换 ScreenCaptureKit）。
@MainActor
final class SelectionController {
    struct CapturedShot {
        let image: NSImage
        /// 全局选区（AppKit 坐标）
        let rect: CGRect
    }

    enum SelectionError: LocalizedError {
        case cancelled
        case captureFailed
        case noPermission

        var errorDescription: String? {
            switch self {
            case .cancelled: return "已取消"
            case .captureFailed: return "截图失败"
            case .noPermission: return "缺少屏幕录制权限"
            }
        }
    }

    private var overlayWindows: [NSWindow] = []
    private var keyMonitor: Any?
    /// 悬停窗口检测用的窗口列表（frame 为全局 AppKit 坐标）
    private(set) var windowFrames: [CGRect] = []

    /// 开始选区；结果回调主线程
    func begin(completion: @escaping (Result<CapturedShot, SelectionError>) -> Void) {
        cancel()
        gatherWindowFrames()

        let selectionState = SelectionState()

        for screen in NSScreen.screens ?? [] {
            let window = SelectionOverlayWindow(screen: screen)
            let hosting = NSHostingView(
                rootView: SelectionOverlayView(
                    screen: screen,
                    state: selectionState,
                    controller: self,
                    completion: { [weak self] result in
                        self?.cancel()
                        completion(result)
                    }
                )
            )
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil)
            overlayWindows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)

        // Esc 取消（覆盖层是 key window，本地监控即可）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // VK.escape
                self?.cancel()
                completion(.failure(.cancelled))
                return nil
            }
            return event
        }
    }

    func cancel() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
    }

    /// 确认选区 → 抓取
    func capture(rect: CGRect) async -> Result<CapturedShot, SelectionError> {
        guard PermissionManager.checkScreenRecording() else {
            return .failure(.noPermission)
        }
        // AppKit 坐标 → screencapture -R 的主屏左上原点坐标
        guard let mainFrame = NSScreen.screens.first?.frame else { return .failure(.captureFailed) }
        let topY = mainFrame.maxY - (rect.origin.y + rect.height)
        let rectText = "\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))"

        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("imac-shot-\(UUID().uuidString).png")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-R\(rectText)", "-t", "png", tmpURL.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failure(.captureFailed)
        }
        guard process.terminationStatus == 0 else { return .failure(.captureFailed) }
        guard let image = NSImage(contentsOf: tmpURL) else { return .failure(.captureFailed) }
        return .success(CapturedShot(image: image, rect: rect))
    }

    /// 供覆盖层命中检测：屏幕上可见的他人窗口 frame（排除自身/桌面/菜单栏）
    private func gatherWindowFrames() {
        windowFrames = []
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in infos {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double
            else { continue }
            // CGWindow 坐标（左上原点）→ AppKit（左下原点），相对主屏
            let appKitY = (NSScreen.screens.first?.frame.maxY ?? 0) - y - h
            let frame = CGRect(x: x, y: appKitY, width: w, height: h)
            if frame.width > 60, frame.height > 40 {
                windowFrames.append(frame)
            }
        }
    }

    /// 命中检测：包含点的最上层窗口 frame
    func windowFrame(at point: NSPoint) -> CGRect? {
        windowFrames.first { $0.insetBy(dx: 4, dy: 4).contains(point) }
    }
}

/// 选区共享状态（跨多屏窗口共享）
@MainActor
final class SelectionState: ObservableObject {
    /// 当前拖拽/确认的选区（全局坐标）
    @Published var selectionRect: CGRect?
    @Published var dragStart: NSPoint?
    /// 悬停命中的窗口
    @Published var hoveredWindowFrame: CGRect?
    /// 空格切换的全屏模式（当前鼠标所在屏）
    @Published var fullScreenFrame: CGRect?

    var effectiveRect: CGRect? {
        if let fullScreenFrame { return fullScreenFrame }
        if let selectionRect, selectionRect.width > 8, selectionRect.height > 8 { return selectionRect }
        return nil
    }
}

/// 选区覆盖层窗口：透明、置顶、全屏铺满单屏
final class SelectionOverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        backgroundColor = .clear
        isOpaque = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
}
