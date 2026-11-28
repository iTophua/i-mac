import AppKit
import CoreGraphics
import ScreenCaptureKit

extension CGRect {
    var area: CGFloat { width * height }
}

/// dlsym 动态取 CGDisplayCreateImage：SDK 自 macOS 15 起标 unavailable
/// 编译期拒绝，但 CoreGraphics 运行时符号仍在（微信/企微 Mac 截图正是
/// 这条同步老 API：一次调用直接取 WindowServer 当前合成帧，10~30ms，
/// 远快于 SCK 异步建流）。符号消失/调用失败返回 nil，调用方回落 SCK
private let legacyDisplaySnapshot: ((CGDirectDisplayID) -> CGImage?)? = {
    guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
          let symbol = dlsym(handle, "CGDisplayCreateImage")
    else { return nil }
    let function = unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?).self)
    return { displayID in function(displayID)?.takeRetainedValue() }
}()

/// 截图像素管线（流程步骤1"冻结屏幕"与步骤2"按区域取图"的底层）：
/// - 冻结帧：进入截图瞬间用 ScreenCaptureKit 给每屏抓一帧垫在遮罩下，
///   选区期间画面定格（视频/监控数值不再变动），确认时直接从冻结帧裁剪；
/// - 抓取：冻结帧优先（所见即所得、确认零延迟），失败退 SCK 实时抓，
///   再退 screencapture CLI 兜底；统一做色彩空间匹配与刘海填充。
enum CaptureEngine {
    // MARK: - SCK 显示器枚举（预热）

    /// 预热的可录制 display（SCK 枚举有异步开销，选区开始时预热）
    private static var sharedDisplays: [SCDisplay] = []
    /// 本进程的 SCRunningApplication：冻结帧排除自身——遮罩压暗/检测框
    /// 即时亮起后，抓到的帧才不会把自己的 UI 烧进去（双重压暗）
    private static var ownSCApp: SCRunningApplication?

    /// 预热 SCK 显示器枚举（避免首次截图多等一轮异步枚举）
    static func warmUp() {
        guard sharedDisplays.isEmpty else { return }
        Task {
            await loadDisplays()
        }
    }

    /// 预热抓帧管线：丢弃式抓主屏角落 8×8——SCK 首次抓帧有冷启动
    /// 开销，启动时焐热后首次热键的冻结帧与稳态同速；同时补齐本进程
    /// 的 SCRunningApplication（冻结帧自排除用，此时菜单栏项在屏上
    /// 多半能查到，查不到则首次热键时再补）
    static func primePipeline() async {
        await loadDisplays()
        await refreshOwnAppIfNeeded()
        guard let mainScreen = NSScreen.screens.first,
              let (filter, config) = streamSetup(
                  for: CGRect(x: mainScreen.frame.minX, y: mainScreen.frame.minY, width: 8, height: 8)
              ) else { return }
        _ = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// 枚举 SCK 显示器（幂等；冻结帧等依赖完整列表的调用方 await 它）
    static func loadDisplays() async {
        guard sharedDisplays.isEmpty else { return }
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
            sharedDisplays = content.displays
            rememberOwnApp(content.applications)
        }
    }

    /// 补齐本进程的 SCRunningApplication（warmUp 时本 app 可能无屏上窗口
    /// 查不到；遮罩上屏后重查一次，成功即缓存复用，不占稳态热路径）
    static func refreshOwnAppIfNeeded() async {
        guard ownSCApp == nil,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        else { return }
        rememberOwnApp(content.applications)
    }

    private static func rememberOwnApp(_ applications: [SCRunningApplication]) {
        guard ownSCApp == nil,
              let bid = Bundle.main.bundleIdentifier else { return }
        ownSCApp = applications.first { $0.bundleIdentifier == bid }
    }

    /// 显示器枚举缓存失效。此前进程存活期间只枚举一次：拔插/改排列后
    /// 新屏不在表里、旧屏 frame 过期，依赖它的实时抓取会取错屏
    static func invalidateDisplayCache() {
        sharedDisplays = []
        ownSCApp = nil
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        // NSNumber 只能桥接 Int 等；as? UInt32 恒 nil
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int)
            .map(CGDirectDisplayID.init)
    }

    // MARK: - 步骤1 冻结屏幕

    /// 实测本进程能否截屏。授权"已授予"≠"本进程已生效"——macOS 在系统设置
    /// 里打开开关后，部分版本要求重启才对运行中进程放行，部分版本立即生效。
    /// 用最小代价抓主屏角落 8×8 实测（无权限/未生效时 SCK 直接抛错），
    /// 供授权翻转后的免重启判定。只在 preflight 已通过时调用，不会触发弹窗。
    static func probeScreenCaptureEffective() async -> Bool {
        await loadDisplays()
        guard let mainScreen = NSScreen.screens.first ?? NSScreen.screens.first else { return false }
        guard let (filter, config) = streamSetup(for: CGRect(x: mainScreen.frame.minX, y: mainScreen.frame.minY, width: 8, height: 8)) else {
            return false
        }
        return (try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)) != nil
    }

    /// 抓取单屏冻结帧（失败返回 nil——该屏遮罩保持实时透出，不影响其他屏）。
    /// 首选**同步老 CG API**（微信/Snipaste 同路数）：一次调用直接取
    /// WindowServer 当前已合成的整屏画面，实测 10~30ms——比 SCK 的
    /// 异步建流等首帧（40~100ms）快数倍，定格更早、下拉收起动画更没
    /// 机会开始。CG 被系统废弃/拒绝时回落 SCK。
    /// 同步调用不会"迟到"：v3 冻结先行架构下，返回时遮罩必然还没上屏，
    /// 不存在把自己的 UI 烧进帧的时序
    static func freezeFrame(for screen: NSScreen) async -> NSImage? {
        if let capture = legacyDisplaySnapshot,
           let displayID = displayID(for: screen) {
            let t0 = CFAbsoluteTimeGetCurrent()
            if let cg = capture(displayID) {
                let elapsed = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                shotLog("冻结帧(CG)：\(String(format: "%.0f", elapsed))ms \(cg.width)×\(cg.height)")
                let matched = colorMatched(cg, rect: screen.frame)
                return NSImage(cgImage: matched, size: screen.frame.size)
            }
            shotLog("冻结帧(CG)：nil（符号失效/无授权？），回落 SCK")
        }
        guard let (filter, config) = streamSetup(for: screen.frame) else { return nil }
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            shotLog("冻结帧(SCK)：\(String(format: "%.0f", (CFAbsoluteTimeGetCurrent() - t0) * 1000))ms \(raw.width)×\(raw.height)")
            let cg = colorMatched(raw, rect: screen.frame)
            return NSImage(cgImage: cg, size: screen.frame.size)
        } catch {
            return nil
        }
    }

    // MARK: - 步骤2 按区域取图

    /// 抓取选区：冻结帧裁剪 → SCK 实时 → CLI 兜底，含刘海填充。
    /// frozenFrames 为当前会话的各屏冻结帧（可为空——冻结不可用时走实时抓）。
    static func captureImage(
        rect: CGRect,
        frozenFrames: [CGDirectDisplayID: NSImage]
    ) async -> CGImage? {
        var cgImage = frozenCrop(rect: rect, frozenFrames: frozenFrames)
        if cgImage == nil,
           let (filter, config) = streamSetup(for: rect),
           let captured = try? await SCScreenshotManager.captureImage(
               contentFilter: filter,
               configuration: config
           ) {
            cgImage = colorMatched(captured, rect: rect)
        }
        if cgImage == nil {
            cgImage = captureFallback(rect: rect)
        }
        guard var image = cgImage else { return nil }

        // 统一刘海后处理：只要覆盖了主屏刘海区域就用菜单栏邻近像素填平
        // （系统整屏输出在刘海处是黑块）
        if let mainScreen = NSScreen.screens.first,
           let filled = fillNotchIfNeeded(image, captureRect: rect, mainScreen: mainScreen) {
            image = filled
        }
        return image
    }

    /// 选区实时单帧：只走 ScreenCaptureKit 一次性抓取（不裁冻结帧、不走 CLI
    /// 兜底，也不做刘海填充），长截图轮询用——几十毫秒一帧，且不包含本 app
    /// 的窗口（控制浮窗不会被拍进去）。抓不到返回 nil，由调用方重试或兜底
    static func captureRegion(rect: CGRect) async -> CGImage? {
        guard let (filter, config) = streamSetup(for: rect),
              let captured = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return colorMatched(captured, rect: rect)
    }

    /// 从冻结帧裁剪选区（选区完全在某屏内时可用；否则返回 nil 走实时抓取）
    private static func frozenCrop(
        rect: CGRect,
        frozenFrames: [CGDirectDisplayID: NSImage]
    ) -> CGImage? {
        guard !frozenFrames.isEmpty else { return nil }
        for screen in NSScreen.screens ?? [] {
            guard screen.frame.contains(rect),
                  let displayID = displayID(for: screen),
                  let nsImage = frozenFrames[displayID],
                  let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let scaleX = CGFloat(cg.width) / screen.frame.width
            let scaleY = CGFloat(cg.height) / screen.frame.height
            // AppKit rect（左下原点）→ 冻结帧图像坐标（CG 左上原点、屏内）：
            // 距屏顶的距离 = 该屏 frame.maxY − rect.maxY。此前写成
            // mainMaxY − rect.maxY − screen.frame.minY，只在 minY = 0 的主屏上
            // 碰巧相等——副屏（与主屏不等高 / 上下摆放）上整体偏出一截
            let crop = CGRect(
                x: (rect.minX - screen.frame.minX) * scaleX,
                y: (screen.frame.maxY - rect.maxY) * scaleY,
                width: rect.width * scaleX,
                height: rect.height * scaleY
            ).integral
            return cg.cropping(to: crop)
        }
        return nil
    }

    /// SCK 抓帧配置（filter + 输出配置）
    private static func streamSetup(
        for rect: CGRect
    ) -> (SCContentFilter, SCStreamConfiguration)? {
        // 选区所在屏（AppKit 坐标）→ 同一块屏的 SCDisplay。此前直接拿 AppKit
        // 的 rect 去 intersects SCDisplay.frame（CG 全局坐标、左上原点）——两套
        // 坐标只在主屏上碰巧重合，上下摆放的副屏永远匹配不到，实时抓取直接
        // 退化到 screencapture CLI
        let screen = (NSScreen.screens ?? []).first { $0.frame.contains(rect) }
            ?? dominantScreen(for: rect)?.1
            ?? NSScreen.screens.first
        guard let screen, let displayID = displayID(for: screen),
              let display = sharedDisplays.first(where: { $0.displayID == displayID })
        else { return nil }
        // 排除本进程：遮罩压暗/检测框已即时亮起，不排除会把自己的 UI
        // 烧进冻结帧（双重压暗）。注意代价：本 app 自己的悬浮面板
        // （监控 HUD 等）也不会出现在截图里
        let filter = SCContentFilter(
            display: display,
            excludingApplications: ownSCApp != nil ? [ownSCApp!] : [],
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
        // 输出按选区所在屏的真实缩放（Retina=2）取原生像素：冻结帧按
        // 屏点铺满、导出按像素裁剪都依赖它。曾用 SCDisplay.width/frame.width
        // 计算——SCDisplay 宽高与 frame 同为逻辑单位（实测 1512/1512），
        // 在 @2x 屏上得到 1x 帧，整幅画面与全部导出发虚、分辨率减半。
        let scale = max(1, screen.backingScaleFactor)
        let config = SCStreamConfiguration()
        config.width = Int((rect.width * scale).rounded())
        config.height = Int((rect.height * scale).rounded())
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

    /// 抓帧色彩空间按屏幕标记：SCK 输出的 CGImage 若与屏幕色彩
    /// 特性不匹配（如 P3 屏按 sRGB 解释），显示/导出都会偏色
    private static func colorMatched(_ image: CGImage, rect: CGRect) -> CGImage {
        let screen = (NSScreen.screens ?? []).first { $0.frame.intersects(rect) }
        guard let cs = screen?.colorSpace?.cgColorSpace else { return image }
        // 已一致直接返回：copy(colorSpace:) 无条件整屏重拷（5K 屏 ~40MB，
        // 正卡在冻结热路径上）——CG 老接口抓出的帧通常本就是屏幕色域
        if image.colorSpace == cs { return image }
        return image.copy(colorSpace: cs) ?? image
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
}
