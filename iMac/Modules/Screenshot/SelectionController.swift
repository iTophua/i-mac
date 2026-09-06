import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

extension CGRect {
    var area: CGFloat { width * height }
}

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
    /// 当前选区会话状态（冻结帧挂在上面；begin 设置 / cancel 清除）
    private(set) var selectionState: SelectionState?
    /// 悬停窗口检测用的窗口列表（frame 为全局 AppKit 坐标）
    private(set) var windowHits: [WindowHit] = []

    /// 开始选区；结果回调主线程
    func begin(completion: @escaping (Result<CapturedShot, SelectionError>) -> Void) {
        cancel()
        warmUpScreenCaptureKit()
        gatherWindowHits()

        let selectionState = SelectionState()
        self.selectionState = selectionState

        // 画面冻结：抓各屏一帧垫在遮罩下（Snipaste 行为）——选区阶段
        // 内容不再变化（视频/监控数值定格），确认时直接从冻结帧裁剪
        Task { [weak self] in
            await self?.freezeScreens()
        }

        // 统一的完成语义（视图手势与键盘 monitor 两条确认路径共用）：
        // success → 锁遮罩保持（编辑期）；failure → 取消收尾
        let wrappedCompletion: (Result<CapturedShot, SelectionError>) -> Void = { [weak self] result in
            switch result {
            case .success:
                // 编辑阶段遮罩保持（Snipaste 行为）：锁交互，
                // 等编辑器关闭时 finishSession 收尾
                self?.suspendInteraction()
            case .failure:
                self?.cancel()
            }
            completion(result)
        }

        for screen in NSScreen.screens ?? [] {
            let window = SelectionOverlayWindow(screen: screen)
            let hosting = NSHostingView(
                rootView: SelectionOverlayView(
                    screen: screen,
                    state: selectionState,
                    controller: self,
                    completion: wrappedCompletion
                )
            )
            window.contentView = hosting
            window.makeKeyAndOrderFront(nil)
            overlayWindows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)

        // 键盘（覆盖层是 key window，本地监控即可；比 SwiftUI onKeyPress
        // 焦点链可靠——空格曾收不到）：
        // Esc 取消 / 空格全屏截 / 方向键像素级微调选区（⇧ 10px）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.selectionState?.locked != true else { return event }
            switch event.keyCode {
            case 53: // VK.escape
                self.cancel()
                completion(.failure(.cancelled))
                return nil
            case 49: // VK.space → 全屏截取（鼠标所在屏）
                let mouse = NSEvent.mouseLocation
                let screen = (NSScreen.screens ?? []).first { $0.frame.contains(mouse) }
                    ?? NSScreen.main
                if let screen {
                    Task { @MainActor in
                        if let state = self.selectionState, !state.completing {
                            state.completing = true
                            let result = await self.capture(rect: screen.frame)
                            wrappedCompletion(result)
                        }
                    }
                }
                return nil
            case 123, 124, 125, 126: // 方向键
                guard var rect = self.selectionState?.selectionRect else { return event }
                let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
                switch event.keyCode {
                case 123: rect.origin.x -= step
                case 124: rect.origin.x += step
                case 126: rect.origin.y += step // AppKit y 向上
                default: rect.origin.y -= step
                }
                self.selectionState?.selectionRect = rect
                return nil
            default:
                return event
            }
        }
    }

    func cancel() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        selectionState = nil
    }

    /// 进入编辑阶段：遮罩保持显示但停止交互（Esc 归编辑器、遮罩视图
    /// 不响应手势——防止编辑期间拖出新选区/重复确认；窗口仍拦截点击，
    /// 不穿透到下层应用）。Esc monitor 保留（locked 放行策略）
    private func suspendInteraction() {
        // 清残留悬停高亮 + 锁定（边框/手柄随 locked 隐藏）
        selectionState?.hoveredWindow = nil
        selectionState?.locked = true
    }

    /// 编辑器关闭后收尾遮罩（编辑期遮罩保持，见 begin 的 success 分支）
    func finishSession() {
        selectionState?.locked = false
        overlayWindows.forEach { $0.orderOut(nil) }
        overlayWindows.removeAll()
        selectionState = nil
    }

    /// 抓取各屏冻结帧（SCK 每屏一帧；失败静默——遮罩保持实时透出）
    private func freezeScreens() async {
        // 枚举与抓帧的竞态：begin 里 warmUp 是 fire-and-forget，首次截图
        // 时 Task 跑到这里列表仍为空（实测 displays=0）——先等枚举完成
        await loadSharedDisplays()
        guard let state = selectionState else { return }
        for display in Self.sharedDisplays {
            guard let screen = (NSScreen.screens ?? []).first(where: {
                // NSNumber 只能桥接 Int 等；as? UInt32 恒 nil
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int).map(CGDirectDisplayID.init) == display.displayID
            }) else { continue }
            guard let (filter, config) = Self.streamSetup(for: screen.frame) else { continue }
            do {
                let raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let cg = Self.colorMatched(raw, rect: screen.frame)
                state.frozenFrames[display.displayID] = NSImage(cgImage: cg, size: screen.frame.size)
            } catch {
                // 单屏失败静默：该屏遮罩保持实时透出，不影响其他屏
                continue
            }
        }
    }

    /// 从冻结帧裁剪选区（选区完全在某屏内时可用；否则回退实时抓取）
    private func frozenCGImage(for rect: CGRect) -> CGImage? {
        guard let state = selectionState, !state.frozenFrames.isEmpty else { return nil }
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        for screen in NSScreen.screens ?? [] {
            guard screen.frame.contains(rect),
                  let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int).map(CGDirectDisplayID.init),
                  let nsImage = state.frozenFrames[displayID],
                  let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let scaleX = CGFloat(cg.width) / screen.frame.width
            let scaleY = CGFloat(cg.height) / screen.frame.height
            // AppKit rect（左下原点）→ 冻结帧图像坐标（CG 左上原点、屏内）
            let crop = CGRect(
                x: (rect.minX - screen.frame.minX) * scaleX,
                y: (mainMaxY - rect.maxY - screen.frame.minY) * scaleY,
                width: rect.width * scaleX,
                height: rect.height * scaleY
            ).integral
            return cg.cropping(to: crop)
        }
        return nil
    }

    /// 主路径 ScreenCaptureKit（进程零启动、零磁盘 IO，~100ms），
    /// 失败兜底 screencapture CLI（~1s）。
    func capture(rect: CGRect) async -> Result<CapturedShot, SelectionError> {
        guard PermissionManager.checkScreenRecording() else {
            return .failure(.noPermission)
        }

        // 覆盖了某屏 ≥90% 面积视为整屏（输出以屏 frame 为坐标基准）
        var effectiveRect = rect
        if let (_, screen) = Self.dominantScreen(for: rect) {
            effectiveRect = screen.frame
        }

        var cgImage: CGImage?
        // 冻结帧优先：所见（遮罩下定格画面）即所得，确认零延迟
        // 用 effectiveRect：与实时路径一致的整屏判定语义
        if let frozen = frozenCGImage(for: effectiveRect) {
            cgImage = frozen
        } else if let (filter, config) = Self.streamSetup(for: effectiveRect),
                  let captured = try? await SCScreenshotManager.captureImage(
                      contentFilter: filter,
                      configuration: config
                  ) {
            cgImage = Self.colorMatched(captured, rect: effectiveRect)
        }
        if cgImage == nil {
            cgImage = Self.captureFallback(rect: effectiveRect)
        }
        guard var image = cgImage else { return .failure(.captureFailed) }

        // 统一刘海后处理：只要覆盖了主屏刘海区域就用菜单栏邻近像素填平
        // （系统整屏输出在刘海处是黑块）
        if let mainScreen = NSScreen.screens.first,
           let filled = Self.fillNotchIfNeeded(image, captureRect: effectiveRect, mainScreen: mainScreen) {
            image = filled
        }
        let nsImage = NSImage(cgImage: image, size: NSSize(width: effectiveRect.width, height: effectiveRect.height))
        return .success(CapturedShot(image: nsImage, rect: effectiveRect))
    }

    /// ScreenCaptureKit 抓帧配置（filter + 输出配置）
    /// 抓帧色彩空间按屏幕标记：SCK 输出的 CGImage 若与屏幕色彩
    /// 特性不匹配（如 P3 屏按 sRGB 解释），显示/导出都会偏色
    private static func colorMatched(_ image: CGImage, rect: CGRect) -> CGImage {
        let screen = (NSScreen.screens ?? []).first { $0.frame.intersects(rect) }
        guard let cs = screen?.colorSpace?.cgColorSpace else { return image }
        return image.copy(colorSpace: cs) ?? image
    }

    private static func streamSetup(
        for rect: CGRect
    ) -> (SCContentFilter, SCStreamConfiguration)? {
        // 预热的 shareable content 里找覆盖选区的 display
        guard let display = Self.sharedDisplays.first(where: { $0.frame.intersects(rect) }) else {
            return nil
        }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: [],
            exceptingWindows: []
        )
        // AppKit rect（左下原点）→ CG 全局 rect（左上原点）
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? rect.maxY
        let cgRect = CGRect(
            x: rect.minX,
            y: mainMaxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
        let scale = CGFloat(display.width) / display.frame.width
        let config = SCStreamConfiguration()
        config.width = Int(rect.width * scale)
        config.height = Int(rect.height * scale)
        config.sourceRect = CGRect(
            x: cgRect.minX - display.frame.minX,
            y: cgRect.minY - display.frame.minY,
            width: rect.width,
            height: rect.height
        )
        config.showsCursor = false
        config.captureResolution = .best
        return (filter, config)
    }

    /// 预热的可录制 display（SCK 枚举有异步开销，选区开始时预热）
    private static var sharedDisplays: [SCDisplay] = []

    /// 预热 SCK 内容枚举（避免首次截图多等一轮异步枚举）
    func warmUpScreenCaptureKit() {
        guard Self.sharedDisplays.isEmpty else { return }
        Task {
            await loadSharedDisplays()
        }
    }

    /// 枚举 SCK 显示器（幂等；冻结帧等依赖完整列表的调用方 await 它）
    private func loadSharedDisplays() async {
        guard Self.sharedDisplays.isEmpty else { return }
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
            Self.sharedDisplays = content.displays
        }
    }

    /// screencapture CLI 兜底（SCK 失败时）
    private static func captureFallback(rect: CGRect) -> CGImage? {
        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("imac-shot-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")

        var arguments: [String]
        if let (_, screen) = dominantScreen(for: rect) {
            let displayIndex = (NSScreen.screens ?? []).firstIndex(of: screen).map { $0 + 1 } ?? 1
            arguments = ["-x", "-D\(displayIndex)", "-t", "png", tmpURL.path]
        } else {
            guard let mainFrame = NSScreen.screens.first?.frame else { return nil }
            let topY = mainFrame.maxY - (rect.origin.y + rect.height)
            arguments = ["-x", "-R\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))", "-t", "png", tmpURL.path]
        }
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return nil
        }
        guard process.terminationStatus == 0,
              let image = NSImage(contentsOf: tmpURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        try? FileManager.default.removeItem(at: tmpURL)
        return image
    }

    /// 选区覆盖 ≥90% 面积的屏（用于整屏按显示器截取）
    private static func dominantScreen(for rect: CGRect) -> (CGFloat, NSScreen)? {
        var best: (CGFloat, NSScreen)?
        for screen in NSScreen.screens ?? [] {
            let intersection = rect.intersection(screen.frame)
            guard !intersection.isNull else { continue }
            let coverage = intersection.area / screen.frame.area
            if coverage > 0.9, coverage > (best?.0 ?? 0) {
                best = (coverage, screen)
            }
        }
        return best
    }

    /// 刘海填充：captureRect 覆盖主屏刘海区域时，把对应像素块用
    /// 左侧菜单栏像素条拉伸填平。非刘海屏 / 无交集返回 nil。
    private static func fillNotchIfNeeded(
        _ image: CGImage,
        captureRect: CGRect,
        mainScreen: NSScreen
    ) -> CGImage? {
        guard let leftArea = mainScreen.auxiliaryTopLeftArea,
              let rightArea = mainScreen.auxiliaryTopRightArea,
              rightArea.minX - leftArea.maxX > 1
        else { return nil }

        // 刘海全局矩形（主屏 AppKit 坐标；主屏 origin 为 (0,0)）
        let notchGlobal = CGRect(
            x: leftArea.maxX,
            y: leftArea.minY,
            width: rightArea.minX - leftArea.maxX,
            height: leftArea.height
        )
        let intersection = notchGlobal.intersection(captureRect)
        guard !intersection.isNull, intersection.area > 0 else { return nil }

        // 逻辑坐标 → 截图像素。注意两套原点：cropping(to:) 用图像坐标（左上），
        // CGContext.draw 的目标 rect 用 context 坐标（左下）——
        // 刘海在图像顶部，画到 context 必须换算到 y = height - 顶偏移 - 高
        let scaleX = CGFloat(image.width) / captureRect.width
        let scaleY = CGFloat(image.height) / captureRect.height
        let topOffsetPx = (captureRect.maxY - intersection.maxY) * scaleY
        let fillWidthPx = intersection.width * scaleX
        let fillHeightPx = intersection.height * scaleY
        let fillX = (intersection.minX - captureRect.minX) * scaleX
        let fillRect = CGRect(
            x: fillX,
            y: CGFloat(image.height) - topOffsetPx - fillHeightPx,
            width: fillWidthPx,
            height: fillHeightPx
        )
        // 边界守卫：允许贴边（刘海贴图像顶部，maxY == height 合法），
        // 只排除真正越界；用 < 会把贴边填充整个拦掉
        guard fillRect.minX > 4, fillRect.width > 1,
              image.width > Int(fillRect.maxX), fillRect.maxY <= CGFloat(image.height)
        else { return nil }

        // 刘海左侧的窄像素条（菜单栏色）水平拉伸填充（图像坐标：左上原点）
        let stripRect = CGRect(x: fillX - 4, y: topOffsetPx, width: 2, height: fillHeightPx)

        let output = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let output,
              let strip = image.cropping(to: stripRect.integral)
        else { return nil }
        output.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        output.interpolationQuality = .medium
        output.draw(strip, in: fillRect)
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
            // 应用窗口层：normal(0) + floating(3)——含监控面板等浮层
            // NSPanel；菜单栏(24)/Dock(25)/更高置顶层仍排除
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 || layer == 3,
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
    /// 空格全屏模式已移除（空格/双击直接截全屏进编辑），此状态废弃
    /// 各屏冻结帧（开始截图时抓取；遮罩下显示定格画面）
    @Published var frozenFrames: [CGDirectDisplayID: NSImage] = [:]
    /// 编辑阶段锁定（遮罩保持显示但手势/悬停/光标全部停用）
    @Published var locked = false
    /// 确认防重入（松手自动确认后、capture 完成前的窗口期，
    /// 单击/回车可能再次触发确认 → 重复截图/双编辑器）
    var completing = false


    func frozenImage(for screen: NSScreen) -> NSImage? {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int).map(CGDirectDisplayID.init) else {
            return nil
        }
        return frozenFrames[id]
    }

    var hoveredWindowFrame: CGRect? { hoveredWindow?.frame }

    var effectiveRect: CGRect? {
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
