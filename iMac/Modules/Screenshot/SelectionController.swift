import AppKit
import CoreGraphics
import SwiftUI

/// 可截取窗口（正常图层、有归属与标题）
struct WindowHit {
    let frame: CGRect
    let ownerName: String
    let title: String?

    /// 悬停提示文案：App 名 · 窗口标题
    var label: String {
        if let title, !title.isEmpty { return "\(ownerName) · \(title)" }
        return ownerName
    }
}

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
    private(set) var windowHits: [WindowHit] = []

    /// 开始选区；结果回调主线程
    func begin(completion: @escaping (Result<CapturedShot, SelectionError>) -> Void) {
        cancel()
        gatherWindowHits()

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

        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("imac-shot-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")

        // 整屏截取走按显示器模式：screencapture 全屏输出自动避开刘海区域，
        // 而 -R 指定矩形会把刘海一起截出来（主屏中央黑块）
        var arguments: [String]
        if let displayIndex = (NSScreen.screens ?? []).firstIndex(where: {
            abs($0.frame.width - rect.width) < 1 && abs($0.frame.height - rect.height) < 1
        }) {
            arguments = ["-x", "-D\(displayIndex + 1)", "-t", "png", tmpURL.path]
        } else {
            // AppKit 坐标 → screencapture -R 的主屏左上原点坐标
            guard let mainFrame = NSScreen.screens.first?.frame else { return .failure(.captureFailed) }
            let topY = mainFrame.maxY - (rect.origin.y + rect.height)
            let rectText = "\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))"
            arguments = ["-x", "-R\(rectText)", "-t", "png", tmpURL.path]
        }

        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return .failure(.captureFailed)
        }
        guard process.terminationStatus == 0 else { return .failure(.captureFailed) }
        guard let image = NSImage(contentsOf: tmpURL) else { return .failure(.captureFailed) }

        // 主屏整屏：填充刘海（screencapture 输出在刘海处是黑块，
        // 用菜单栏刘海左侧的邻近像素条拉伸填平，视觉上与菜单栏连续）
        if let mainScreen = NSScreen.screens.first,
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let filled = Self.fillNotchIfNeeded(cgImage, screen: mainScreen) {
            let size = NSSize(width: filled.width, height: filled.height)
            return .success(CapturedShot(image: NSImage(cgImage: filled, size: size), rect: rect))
        }
        return .success(CapturedShot(image: image, rect: rect))
    }

    /// 刘海屏整屏截图后处理：把刘海黑块用菜单栏邻近像素填平。
    /// 无刘海屏（左右辅助区不存在或无缝衔接）原样返回。
    private static func fillNotchIfNeeded(_ image: CGImage, screen: NSScreen) -> CGImage? {
        guard let leftArea = screen.auxiliaryTopLeftArea,
              let rightArea = screen.auxiliaryTopRightArea,
              rightArea.minX - leftArea.maxX > 1
        else { return nil }

        let scale = CGFloat(image.width) / screen.frame.width
        // 刘海矩形（CGImage 顶左原点，菜单栏位于图像顶部）
        let notchRect = CGRect(
            x: leftArea.maxX * scale,
            y: 0,
            width: (rightArea.minX - leftArea.maxX) * scale,
            height: leftArea.height * scale
        )
        guard notchRect.minX > 4, notchRect.width > 1,
              image.width > Int(notchRect.maxX)
        else { return nil }

        // 刘海左侧的 1px 像素条（菜单栏色）水平拉伸填充
        let stripRect = CGRect(
            x: notchRect.minX - 4,
            y: 0,
            width: 2,
            height: notchRect.height
        )

        let output = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let output else { return nil }
        output.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        output.interpolationQuality = .medium
        output.draw(image.cropping(to: stripRect.integral) ?? image, in: notchRect)
        return output.makeImage()
    }

    /// 供覆盖层命中检测：屏幕上可见的他人应用窗口（只取正常图层，
    /// 排除自身/桌面/菜单栏/Dock 等系统层）
    private func gatherWindowHits() {
        windowHits = []
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for info in infos {
            // 只截取正常应用窗口层，菜单栏(24)/Dock(4)/置顶浮层等一律排除
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let x = bounds["X"] as? Double,
                  let y = bounds["Y"] as? Double,
                  let w = bounds["Width"] as? Double,
                  let h = bounds["Height"] as? Double
            else { continue }
            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? "未知应用"
            let title = info[kCGWindowName as String] as? String
            // CGWindow 坐标（左上原点）→ AppKit（左下原点），相对主屏
            let appKitY = (NSScreen.screens.first?.frame.maxY ?? 0) - y - h
            let frame = CGRect(x: x, y: appKitY, width: w, height: h)
            if frame.width > 60, frame.height > 40 {
                windowHits.append(WindowHit(frame: frame, ownerName: ownerName, title: title))
            }
        }

        // 整屏兜底：鼠标不在任何应用窗口（桌面/菜单栏/Dock）时，
        // 像 macOS 原生截图一样把整块屏幕作为可截对象高亮。
        // 追加在列表末尾：命中检测取第一个，真实窗口（更上层）优先。
        for screen in NSScreen.screens ?? [] {
            windowHits.append(WindowHit(frame: screen.frame, ownerName: "整个屏幕", title: nil))
        }
    }

    /// 命中检测：包含点的最上层窗口
    func windowHit(at point: NSPoint) -> WindowHit? {
        windowHits.first { $0.frame.insetBy(dx: 4, dy: 4).contains(point) }
    }

    /// 选区边缘磁吸：把接近窗口边缘（≤ 阈值）的选区边吸到窗口边上
    static func magnetized(_ rect: CGRect, to target: CGRect, threshold: CGFloat = 8) -> CGRect {
        var result = rect
        if abs(result.minX - target.minX) <= threshold { result.origin.x = target.minX }
        if abs(result.maxX - target.maxX) <= threshold {
            result.size.width = target.maxX - result.origin.x
        }
        if abs(result.minY - target.minY) <= threshold { result.origin.y = target.minY }
        if abs(result.maxY - target.maxY) <= threshold {
            result.size.height = target.maxY - result.origin.y
        }
        return result
    }
}

/// 选区共享状态（跨多屏窗口共享）
@MainActor
final class SelectionState: ObservableObject {
    /// 当前拖拽/确认的选区（全局坐标）
    @Published var selectionRect: CGRect?
    @Published var dragStart: NSPoint?
    /// 悬停命中的窗口
    @Published var hoveredWindow: WindowHit?
    /// 空格切换的全屏模式（当前鼠标所在屏）
    @Published var fullScreenFrame: CGRect?

    var hoveredWindowFrame: CGRect? { hoveredWindow?.frame }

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
