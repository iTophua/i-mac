import AppKit
import CoreGraphics
import Foundation

/// 滚动长截图引擎：抓取选区 → 与已拼接的内容做行签名重叠匹配 → 追加。
///
/// 滚动方式两种：
/// - 自动（默认，需要「辅助功能」授权）：把光标挪到选区中间发合成滚轮事件，
///   每滚一步等画面停稳再抓；连续两步画面没变 = 到底，自动收尾
/// - 手动（未授权 / 自动滚动在这个页面上不生效 / 用户自己动了鼠标）：
///   用户滚动，引擎只管拼
///
/// 页面里的固定区域（侧栏、吸顶表头、底部输入框）不随内容滚动：比对时跳过
/// 这些行列，成图也只拼真正滚动的部分。不这么做的话，带侧栏的页面（聊天/
/// 文档类应用）每一行里有侧栏文字就对不上，一滚就报「滚太快」（用户实测）
enum ScrollCaptureEngine {
    struct Config {
        /// 轮询间隔（µs）。越短越不容易在两次抓取之间滚过头（留不下足够的重叠）；
        /// 连续两轮相同即视为「画面停稳」
        var pollInterval: UInt32 = 100_000
        /// 最多拼接的帧数（安全上限）
        var maxFrames = 60
        /// 两帧之间的最小重叠（**帧像素行**）。低于它说明滚过头，对不上
        var minOverlapPx = 160
        /// 单次长截图的时长上限（安全阀，用户忘了点完成）
        var maxDuration: TimeInterval = 600
        /// 自动滚动：首步（探测步）滚过的距离（选区高度的比例）。用来量页面实际
        /// 的滚动比例；之后每步按实际滚动区高度的 60% 折算
        var autoStepRatio: CGFloat = 0.2
        /// 自动滚动：一步之后等画面停稳的上限（平滑滚动/懒加载）
        var settleTimeout: TimeInterval = 1.5
        /// 自动滚动：发完滚动事件后至少观察多久再判「画面没动」（页面起滚有延迟）
        var settleMinimum: TimeInterval = 0.35
        /// 成图高度上限（像素）。再长的话预览、编辑器、贴图都吃力
        var maxHeightPx = 30000
        /// 预览图的像素宽度上限（整幅长图每接一步就重拼一遍，按原尺寸拼太重）
        var previewWidthPx: CGFloat = 480
    }

    enum CaptureError: LocalizedError {
        case noFrames

        var errorDescription: String? {
            switch self {
            case .noFrames: return "未能抓取到选区画面"
            }
        }
    }

    /// 拼接状态（控制浮窗的提示用）
    enum Status: Equatable {
        /// 等待/正在滚动
        case scrolling
        /// 停稳的这一帧与已拼接的内容对不上（滚太快、中间断了，或页面内容变了）
        case misaligned
        /// 停稳的这一帧在已拼接内容的**上方**（滚回去了），往下滚即可继续
        case backAbove
        /// 自动滚动在这个页面上一步都没滚动起来：转手动
        case autoInactive
        /// 自动滚动中途停了（用户挪走鼠标 / 连续接不上 / 画面停不下来）：转手动
        case autoStopped
    }

    /// 滚动一步（点，正值 = 内容往上走，即往下翻）。返回 false = 用户把鼠标
    /// 挪走了（要自己操作），调用方据此转手动
    typealias Scroller = (_ points: CGFloat) async -> Bool

    /// 停止标记：引擎跑在后台，控制器的 stop/cancel 在主线程——不读 MainActor 状态，
    /// 用一把锁
    final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func set() {
            lock.lock()
            stopped = true
            lock.unlock()
        }

        func reset() {
            lock.lock()
            stopped = false
            lock.unlock()
        }
    }

    // MARK: - 主流程

    /// 执行长截图，直到 stopFlag 置位、（自动滚动时）滚到底、帧数/时长/长度
    /// 到上限。只要抓到过一帧就交付已拼内容。progress / status 回调在主线程。
    ///
    /// 每一轮抓取，只要和已拼接的最后一帧不同就试配一次：滚动途中抓到的帧
    /// 如果对得上就直接接上；对不上先不管，等画面停稳（连续几轮抓取相同）
    /// 还没对上才提示。
    /// - scroll: 自动滚动的执行器；nil = 手动模式（用户自己滚）
    /// - capture: 抓帧来源，默认实时抓屏；测试时注入合成帧序列
    static func run(
        rect: CGRect,
        config: Config = Config(),
        stopFlag: StopFlag,
        scroll: Scroller? = nil,
        capture: ((CGRect) async -> CGImage?)? = nil,
        progress: @escaping (NSImage, Int) -> Void,
        status: @escaping (Status) -> Void
    ) async throws -> NSImage {
        let captureFrame: (CGRect) async -> CGImage? = capture ?? Self.captureFrame
        var stitcher = Stitcher()
        var failures = 0
        var autoActive = scroll != nil
        // 第一步先小步探一下：页面实际滚多远和发出去的距离不一定一致（缩放的
        // 页面、自带滚动加速的应用），量出比例再定步距——一上来就大步滚过了头，
        // 重叠太少只能靠往回滚补救
        var stepPoints = rect.height * config.autoStepRatio
        var lastScrollPoints: CGFloat = 0
        var effectiveness: Double = 1
        var stillSteps = 0 // 自动滚动：连续几步画面没动
        var unmatchedSteps = 0 // 自动滚动：连续几步停稳了却接不上
        let started = Date()
        // 自动滚动时的最小重叠要更大（画面的 35%）：步距是自己定的，正常每步都
        // 留着足够重叠，重叠更少的「匹配」只可能是凑出来的——重叠整个落在一块
        // 纯色大图里时行行相同，哪个偏移都「对得上」（实测合成滚动一步滚过头时
        // 在重叠最少的地方凑出过假答案）。抓到第一帧后才知道画面多高
        var autoMinOverlap = 0

        func report(_ value: Status) {
            DispatchQueue.main.async { status(value) }
        }

        /// 抓一帧喂给拼接状态机；抓取失败返回 nil
        func ingestOnce() async -> Stitcher.Outcome? {
            guard let frame = await captureFrame(rect),
                  let signature = rowSignatures(of: frame)
            else { return nil }
            var effective = config
            if autoMinOverlap > 0 { effective.minOverlapPx = autoMinOverlap }
            return stitcher.ingest(frame: frame, signature: signature, config: effective)
        }

        /// 把状态机的结论落到进度/提示上；返回这一帧是否接上了
        func absorb(_ outcome: Stitcher.Outcome) async -> Bool {
            let frame = stitcher.frames[stitcher.frames.count - 1]
            switch outcome {
            case .started, .appended:
                let preview = compose(
                    frames: stitcher.frames,
                    offsets: stitcher.offsets,
                    crop: stitcher.crop,
                    scale: min(1, config.previewWidthPx / CGFloat(max(frame.width, 1)))
                )
                let count = stitcher.frames.count
                await MainActor.run { progress(preview, count) }
                report(.scrolling)
                return true
            case .unchanged(let wasUnmatched):
                if wasUnmatched { report(.scrolling) }
                return false
            case .unmatched(let above):
                shotLog("长截图：停稳后接不上 above=\(above) 已拼=\(stitcher.frames.count)帧")
                #if DEBUG
                // 现场留底：用户再报「对不上」时直接看真实帧
                Self.dumpDebugFrames(stitched: stitcher.stitchedFrame, unmatched: frame, above: above)
                #endif
                report(above ? .backAbove : .misaligned)
                return false
            case .moving, .rejected:
                return false
            }
        }

        enum StepResult { case appended, still, refused }

        /// 自动滚动：滚一步后等画面停稳（接上了且连续两轮相同 / 超时）。
        /// 页面起滚有延迟：发完事件先观察 settleMinimum，期间的「没变」不算数
        func autoStep(points: CGFloat) async -> StepResult {
            guard let scroll, await scroll(points) else { return .refused }
            lastScrollPoints = points
            let framesBefore = stitcher.frames.count
            let stepStarted = Date()
            var sawChange = false
            var elapsed: TimeInterval = 0
            repeat {
                let streakBefore = stitcher.sameStreak
                if let outcome = await ingestOnce() {
                    _ = await absorb(outcome)
                }
                if stopFlag.isSet { break }
                if streakBefore >= 2, stitcher.sameStreak == 1 { sawChange = true }
                elapsed = Date().timeIntervalSince(stepStarted)
                // 接上了、画面也停稳了 → 这一步完成
                if stitcher.frames.count > framesBefore, stitcher.sameStreak >= 2 { break }
                // 没接上但已经停稳 → 交给调用方判断（到底 / 接不上）
                if stitcher.sameStreak >= 2, sawChange || elapsed >= config.settleMinimum { break }
                try? await Task.sleep(nanoseconds: UInt64(config.pollInterval) * 1000)
            } while elapsed < config.settleTimeout
            return stitcher.frames.count > framesBefore ? .appended : .still
        }

        var timeouts = 0 // 自动滚动：连续几步等不到画面停稳
        var stepFromContent = false // 步距是否已按实际滚动区高度定过
        // 第一帧是滚动之前的画面（长图从这儿起）。自动模式下它得在发第一个
        // 滚动事件之前抓，否则页面开头那一段就没了
        if scroll != nil {
            var attempts = 0
            while stitcher.frames.isEmpty, !stopFlag.isSet, attempts < 50 {
                if let outcome = await ingestOnce() {
                    _ = await absorb(outcome)
                } else {
                    attempts += 1
                    try? await Task.sleep(nanoseconds: UInt64(config.pollInterval) * 1000)
                }
            }
            guard !stitcher.frames.isEmpty else { throw CaptureError.noFrames }
            autoMinOverlap = Int(stitcher.frameSize.height * 0.35)
        }

        while !stopFlag.isSet,
              stitcher.frames.count < config.maxFrames,
              Date().timeIntervalSince(started) < config.maxDuration {
            if autoActive, scroll != nil {
                let result = await autoStep(points: stepPoints)
                if result == .refused {
                    autoActive = false
                    report(.autoStopped)
                    shotLog("长截图：用户接管鼠标，转手动")
                    break
                }
                if result == .appended {
                    stillSteps = 0
                    unmatchedSteps = 0
                    timeouts = 0
                    // 页面实际滚动的距离 / 发出去的距离。量到了就按它折算后面的步距
                    // （限制在 0.5~3 倍：单次的误差不该把步距带飞）
                    if lastScrollPoints > 1, let offset = stitcher.offsets.last, stitcher.offsets.count >= 2 {
                        let requested = Double(lastScrollPoints) * Double(stitcher.frameSize.height) / Double(max(rect.height, 1))
                        let measured = Double(offset - stitcher.offsets[stitcher.offsets.count - 2]) / requested
                        effectiveness = min(3, max(0.5, measured))
                        shotLog("长截图：滚动比例 \(String(format: "%.2f", effectiveness))")
                    }
                    // 步距 = 实际滚动区高度的 60% ÷ 滚动比例（重叠足够、步数少）。
                    // 之后只减不增：接不上之后收小的步距要一直沿用
                    let contentHeight = CGFloat(stitcher.crop?.height ?? stitcher.frameSize.height)
                    let contentStep = contentHeight * rect.height / CGFloat(max(stitcher.frameSize.height, 1)) * 0.6 / effectiveness
                    stepPoints = stepFromContent ? min(stepPoints, contentStep) : contentStep
                    stepFromContent = true
                    // 长度到顶就收
                    if let lastOffset = stitcher.offsets.last, lastOffset + Int(stitcher.frameSize.height) >= config.maxHeightPx {
                        shotLog("长截图：成图到长度上限 \(config.maxHeightPx)px，收尾")
                        break
                    }
                } else if stitcher.sameStreak >= 2 {
                    if stitcher.lastUnmatched != nil {
                        // 停稳了却接不上：多半一步滚过了头（固定的表头/底栏占掉
                        // 不少高度）。往回滚半步再试一次，接上了就把步距收小
                        unmatchedSteps += 1
                        if unmatchedSteps == 1 {
                            shotLog("长截图：接不上，往回滚半步重试")
                            if await autoStep(points: -stepPoints / 2) == .appended {
                                stepPoints = max(40, stepPoints * 0.6)
                                unmatchedSteps = 0
                                stillSteps = 0
                            }
                        } else {
                            autoActive = false
                            report(.autoStopped)
                            shotLog("长截图：连续接不上，转手动")
                            break
                        }
                    } else {
                        // 画面没动：到底，或者这个页面不吃合成滚动
                        stillSteps += 1
                        if stitcher.frames.count == 1 {
                            // 一帧都没滚起来，不能当成「到底」——那是把一次普通
                            // 截图当长截图交出去（首版 1 秒收场的根因）
                            autoActive = false
                            report(.autoInactive)
                            shotLog("长截图：自动滚动没有生效（首步画面未变），转手动")
                        } else if stillSteps >= 2 {
                            shotLog("长截图：连续 \(stillSteps) 步画面未变，到底（已拼 \(stitcher.frames.count) 帧）")
                            break
                        } else {
                            stepPoints *= 2 // 有的页面小步不触发，再推一把
                        }
                    }
                } else {
                    // 等不到停稳（超时）：先再等一步，连续三次就这样就转手动
                    timeouts += 1
                    if timeouts >= 3 {
                        autoActive = false
                        report(.autoStopped)
                        shotLog("长截图：画面一直停不下来，转手动")
                    }
                }
                continue
            }

            // —— 手动：轮询 ——
            if let outcome = await ingestOnce() {
                failures = 0
                _ = await absorb(outcome)
            } else {
                // 抓取失败 / 选区尺寸变了：稍后重试；一直抓不到再放弃
                failures += 1
                if failures > 50 {
                    if stitcher.frames.isEmpty { throw CaptureError.noFrames }
                    break
                }
            }
            try? await Task.sleep(nanoseconds: UInt64(config.pollInterval) * 1000)
        }

        guard !stitcher.frames.isEmpty else { throw CaptureError.noFrames }
        let frames = stitcher.frames
        let offsets = stitcher.offsets
        let crop = stitcher.crop
        let cropText = crop.map { "\(Int($0.width))×\(Int($0.height)) @ \(Int($0.minX)),\(Int($0.minY))" } ?? "无"
        shotLog("长截图：收尾 \(frames.count) 帧 裁剪=\(cropText)")
        // 整幅原图可能几十 MB，拼装放后台
        return await Task.detached(priority: .userInitiated) {
            compose(frames: frames, offsets: offsets, crop: crop, scale: 1)
        }.value
    }

    #if DEBUG
    /// 对不上时把「最后一张已拼接的帧」和「对不上的那张帧」写到固定目录（每次覆盖）
    private static func dumpDebugFrames(stitched: CGImage?, unmatched: CGImage, above: Bool) {
        let directory = URL(fileURLWithPath: "/tmp/imac-scroll-debug", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? "above=\(above)\noffsets-unix=\(Date().timeIntervalSince1970)".write(to: directory.appendingPathComponent("info.txt"), atomically: true, encoding: .utf8)
        for (name, image) in [("stitched", stitched), ("unmatched", unmatched)] {
            guard let image else { continue }
            let rep = NSBitmapImageRep(cgImage: image)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: directory.appendingPathComponent("\(name).png"), options: .atomic)
            }
        }
    }
    #endif

    // MARK: - 拼接状态机（两种模式共用）

    private struct Stitcher {
        var frames: [CGImage] = []
        /// 每帧在长图中的 y 位置（帧像素行）
        var offsets: [Int] = []
        var signatures: [Signature] = []
        private(set) var frameSize: CGSize = .zero
        /// 已接上的帧里认出来的固定区域（见 contentCrop）；接上新的帧后重算
        private(set) var crop: CGRect?
        private(set) var stitchedSignature: Signature?
        private(set) var stitchedFrame: CGImage?
        private var previousCapture: Signature?
        /// 最近一张停稳后对不上的帧；nil = 没有挂着「对不上」的提示
        private(set) var lastUnmatched: Signature?
        /// 连续几轮抓取与上一轮相同（≥ 2 = 画面停稳）
        private(set) var sameStreak = 0

        enum Outcome {
            case started
            /// 接上了
            case appended
            /// 和已拼接位置一样（没滚动 / 到底 / 滚回了原处）；wasUnmatched = 顺带撤掉了「对不上」提示
            case unchanged(wasUnmatched: Bool)
            /// 停稳了但接不上
            case unmatched(backAbove: Bool)
            /// 画面还在动
            case moving
            /// 选区尺寸变了，这一帧作废
            case rejected
        }

        mutating func ingest(frame: CGImage, signature: Signature, config: Config) -> Outcome {
            guard let stitched = stitchedSignature else {
                frames.append(frame)
                offsets.append(0)
                signatures.append(signature)
                frameSize = CGSize(width: frame.width, height: frame.height)
                stitchedSignature = signature
                stitchedFrame = frame
                previousCapture = signature
                sameStreak = 1
                return .started
            }
            // 选区尺寸变了（换屏/分辨率切换）：之前的拼接作不得数，这一帧不要
            guard signature.height == stitched.height else { return .rejected }
            let sameAsPrevious = previousCapture.map { isSameFrame(previous: $0, next: signature) } ?? false
            sameStreak = sameAsPrevious ? sameStreak + 1 : 1

            if isNearlySameFrame(previous: stitched, next: signature) {
                // 回到了已拼接的位置（差几个像素也算）：撤掉「对不上」提示
                let wasUnmatched = lastUnmatched != nil
                lastUnmatched = nil
                previousCapture = signature
                return .unchanged(wasUnmatched: wasUnmatched)
            }
            if let lastUnmatched, isSameFrame(previous: lastUnmatched, next: signature) {
                previousCapture = signature
                return .moving
            }
            if let offset = matchOffset(previous: stitched, next: signature, minOverlap: config.minOverlapPx, fixedRows: crop) {
                frames.append(frame)
                offsets.append(offsets[offsets.count - 1] + offset)
                signatures.append(signature)
                stitchedSignature = signature
                stitchedFrame = frame
                lastUnmatched = nil
                previousCapture = signature
                crop = contentCrop(signatures: signatures, offsets: offsets, frameWidth: frameSize.width)
                return .appended
            }
            previousCapture = signature
            guard sameStreak >= 2 else { return .moving }
            // 画面停稳了还对不上：是滚到了已拼内容的上方（往回滚了），
            // 还是滚过头中间断了一段
            let above = matchOffset(previous: signature, next: stitched, minOverlap: config.minOverlapPx, fixedRows: crop) != nil
            lastUnmatched = signature
            return .unmatched(backAbove: above)
        }
    }

    // MARK: - 抓帧

    /// 选区实时单帧（原生像素）。首选 ScreenCaptureKit 一次性抓取（异步、几十毫秒，
    /// 且不包含本 app 的窗口——控制浮窗、边框不会被拍进去），抓不到退 screencapture CLI
    private static func captureFrame(rect: CGRect) async -> CGImage? {
        if let image = await CaptureEngine.captureRegion(rect: rect) {
            return image
        }
        return captureFrameCLI(rect: rect)
    }

    private static func captureFrameCLI(rect: CGRect) -> CGImage? {
        guard let mainFrame = NSScreen.screens.first?.frame else { return nil }
        let topY = mainFrame.maxY - (rect.origin.y + rect.height)
        let rectText = "\(Int(rect.minX)),\(Int(topY)),\(Int(rect.width)),\(Int(rect.height))"

        let tmpURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("imac-scroll-\(UUID().uuidString).png")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-R\(rectText)", "-t", "png", tmpURL.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch { return nil }
        guard process.terminationStatus == 0 else { return nil }
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        guard let data = try? Data(contentsOf: tmpURL),
              let provider = CGDataProvider(data: data as CFData)
        else { return nil }
        return CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - 重叠匹配（行签名）

    /// 一帧的行签名：每像素行一行、每行 16 段灰度和（横向压到 64 列），按行平铺
    struct Signature {
        static let bands = 16
        let height: Int
        let data: [UInt32]

        /// 这一行在给定各段上是一个颜色（留白 / 纯色底）——对判断「滚了多少」
        /// 没有信息量
        func isUniform(row: Int, bands: [Int]) -> Bool {
            var lowest = UInt32.max
            var highest: UInt32 = 0
            let base = row * Self.bands
            for band in bands {
                lowest = min(lowest, data[base + band])
                highest = max(highest, data[base + band])
            }
            return highest - lowest <= 30
        }

        /// 这一行有没有「实打实的内容」：给定各段里最暗的一段比纸面暗 150 以上
        /// （约 5%）。比对时只有这样的行才算证据——带一个小点、一条细线的行
        /// 按亮度差几乎和留白一样，在哪个偏移上都能「对上」，会把假答案喂肥
        func hasStrongInk(row: Int, bands: [Int], paper: UInt32) -> Bool {
            var lowest = UInt32.max
            let base = row * Self.bands
            for band in bands {
                lowest = min(lowest, data[base + band])
            }
            return lowest <= paper && paper - lowest >= 150
        }

        /// 这一行能不能当「对上了」的证据：有实打实的墨，而且横向有变化。整行
        /// 一个颜色的色块不行；带一个小点、一条细线的行按亮度差几乎和留白一样，
        /// 在哪个偏移上都能「对上」，会把假答案喂肥
        func isEvidence(row: Int, bands: [Int], paper: UInt32) -> Bool {
            guard hasStrongInk(row: row, bands: bands, paper: paper) else { return false }
            return !isUniform(row: row, bands: bands)
        }

        /// 某一段的「纸面」亮度（这一列里最亮的行）：留白/边距就是这个值
        func paperLevel(band: Int, rowStep: Int) -> UInt32 {
            var highest: UInt32 = 0
            var row = 0
            while row < height {
                highest = max(highest, data[row * Self.bands + band])
                row += rowStep
            }
            return highest
        }

    }

    /// 行签名的位图宽度（64 列 → 每段 4 列）
    private static let signatureWidth = 64
    /// 比对时忽略最靠右的一段：滚动条在这一段里（滚动时浮现/滑动的浮层滚动条，
    /// 或常驻的经典滚动条），它是唯一会随滚动变化、又不随内容走的东西
    private static let comparedBands = Signature.bands - 1
    private static let everyBand = Array(0..<comparedBands)
    private static let allBands = Array(0..<Signature.bands)
    /// 重叠区分成几段分别看命中率
    private static let chunkCount = 8
    /// 一段里至少这么高的行命中率才算「这段对上了」
    private static let chunkGoodRatio = 0.6
    /// 至少几段对上才认这个偏移。不靠「忽略顶部 N 行」硬扛吸顶表头——表头多高
    /// 都只砸坏它盖住的那一两段
    private static let minGoodChunks = 4
    /// 小于这个距离的「匹配」当成同一位置（页面滚回来时停在差一两像素的地方）
    private static let minOffsetPx = 6
    /// 一列/一行里这么多比例的位置前后帧「原地没变」就当成固定区域
    private static let staticRatio = 0.93
    /// 一个偏移对上的行里，至少这么多比例得是真有内容的行（见 matchOffset）
    private static let minContentShare = 0.12

    /// 每行 → 各段灰度和。只看整行均值不够：「整行都偏白」的两行，文字落点
    /// 不同也会被判成同一行。
    /// 行下标 0 = 图像**最顶**行（实测：CGContext 位图内存首行是图顶行，不是
    /// 上下文坐标的 y=0），前后两帧口径一致
    private static func rowSignatures(of image: CGImage) -> Signature? {
        let width = signatureWidth
        guard image.width > 0, image.height > 0,
              let context = CGContext(
                data: nil,
                width: width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(image.height)))
        guard let data = context.data else { return nil }

        let pixels = data.bindMemory(to: UInt8.self, capacity: width * image.height * 4)
        let bandWidth = width / Signature.bands
        var rows = [UInt32](repeating: 0, count: image.height * Signature.bands)
        for row in 0..<image.height {
            let base = row * Signature.bands
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let gray = UInt32(pixels[offset]) + UInt32(pixels[offset + 1]) + UInt32(pixels[offset + 2])
                rows[base + column / bandWidth] += gray
            }
        }
        return Signature(height: image.height, data: rows)
    }

    /// 两帧同一行同一段的灰度和是否在容差内（相对 1/16，至少 24）
    private static func bandClose(_ a: [UInt32], _ aRow: Int, _ band: Int, _ b: [UInt32], _ bRow: Int) -> Bool {
        let lhs = Int(a[aRow * Signature.bands + band]), rhs = Int(b[bRow * Signature.bands + band])
        return abs(lhs - rhs) <= max(24, max(lhs, rhs) / 16)
    }

    /// 两行「对得多准」：0 = 不在容差内（不是同一行）；越接近 1 越严丝合缝。
    /// 只看「在不在容差内」的话，差 1 像素的两行和完全对上的两行都得满分，
    /// 相邻偏移靠采样凑数就能赢（实测拼出 1~2 像素的错位）
    private static func rowCloseness(_ a: [UInt32], _ aRow: Int, _ b: [UInt32], _ bRow: Int, bands: [Int]) -> Double {
        let aBase = aRow * Signature.bands, bBase = bRow * Signature.bands
        var worst = 0.0
        for band in bands {
            let lhs = Int(a[aBase + band]), rhs = Int(b[bBase + band])
            let tolerance = max(24, max(lhs, rhs) / 16)
            let ratio = Double(abs(lhs - rhs)) / Double(tolerance)
            if ratio >= 1 { return 0 }
            worst = max(worst, ratio)
        }
        return 1 - worst
    }

    /// 两行是否「同一行内容」：给定各段的灰度和都在容差内
    private static func bandsClose(_ a: [UInt32], _ aRow: Int, _ b: [UInt32], _ bRow: Int, bands: [Int]) -> Bool {
        for band in bands {
            if !bandClose(a, aRow, band, b, bRow) { return false }
        }
        return true
    }

    /// 一列在某个采样行上有没有「墨」（比纸面暗 40 以上）
    private static func hasInk(_ signature: Signature, row: Int, band: Int, paper: UInt32) -> Bool {
        paper - signature.data[row * Signature.bands + band] > 40
    }

    /// 两帧之间不随内容滚动的列（固定侧栏、空白边距）：**有墨/没墨的分布**
    /// 在两帧里逐行一样，而且有墨的行在同一个屏幕位置上前后相等。
    ///
    /// 不能只看「有墨的行里相等的比例」：比滚动步长还高的大色块，滚完之后
    /// 上下两帧在同样的行里都是它自己、颜色也相等——会被当成没动。看分布就
    /// 不会：色块的上下沿挪了，有墨/没墨的边界就对不上。返回 (是否没动,
    /// 有墨的行数)。纸面亮度没被采样到的行可能比纸面还亮，墨的判定会下溢，
    /// 所以纸面取整列的最大值
    static func staticBand(previous: Signature, next: Signature, band: Int, rowStep: Int) -> (isStatic: Bool, inkRows: Int) {
        let height = min(previous.height, next.height)
        let paper = max(previous.paperLevel(band: band, rowStep: 1), next.paperLevel(band: band, rowStep: 1))
        var inkRows = 0, mismatch = 0
        var row = 0
        while row < height {
            let inkA = hasInk(previous, row: row, band: band, paper: paper)
            let inkB = hasInk(next, row: row, band: band, paper: paper)
            if inkA || inkB {
                inkRows += 1
                if inkA != inkB || !bandClose(previous.data, row, band, next.data, row) { mismatch += 1 }
            }
            row += rowStep
        }
        return (inkRows == 0 || Double(mismatch) <= Double(inkRows) * (1 - staticRatio), inkRows)
    }

    /// 两帧之间不随内容滚动的列。只剩不到 3 列可比时退回全部列（画面本来
    /// 就没动等情形）
    private static func scrollingBands(previous: Signature, next: Signature) -> [Int] {
        let rowStep = max(1, min(previous.height, next.height) / 256)
        let scrolling = everyBand.filter { !staticBand(previous: previous, next: next, band: $0, rowStep: rowStep).isStatic }
        return scrolling.count >= 3 ? scrolling : everyBand
    }

    /// 画面没动（两张的采样行几乎全部相同）
    private static func isSameFrame(previous: Signature, next: Signature) -> Bool {
        let height = min(previous.height, next.height)
        guard height > 0 else { return false }
        let step = max(1, height / 256)
        var same = 0, compared = 0
        var row = 0
        while row < height {
            compared += 1
            if bandsClose(next.data, row, previous.data, row, bands: everyBand) { same += 1 }
            row += step
        }
        return Double(same) / Double(max(compared, 1)) >= 0.98
    }

    /// 两张是不是「同一位置」：允许整体差几个像素（页面滚回原处时多半停在
    /// 差一两像素的地方，严格比对会判成「不一样」）
    private static func isNearlySameFrame(previous: Signature, next: Signature) -> Bool {
        let height = min(previous.height, next.height)
        guard height > 12 else { return isSameFrame(previous: previous, next: next) }
        for shift in -5...5 {
            var same = 0, compared = 0
            var row = max(0, shift)
            while row < min(height, height + shift) {
                compared += 1
                if bandsClose(next.data, row, previous.data, row - shift, bands: everyBand) { same += 1 }
                row += max(1, height / 256)
            }
            if Double(same) / Double(max(compared, 1)) >= 0.9 { return true }
        }
        return false
    }

    /// 已拼接帧的比对辅助：整行纯色标记，以及与上一行取平均的行——页面停在
    /// 亚像素位置时，一行内容是上下两行的混合，直接比原行会对不上
    private struct AlignedPrevious {
        /// 这一行没有实打实的内容（见 Signature.hasStrongInk）
        let plain: [Bool]
        let averaged: [UInt32]   // averaged[r] = (rows[r-1] + rows[r]) / 2

        init(_ signature: Signature, bands: [Int]) {
            let papers = bands.map { signature.paperLevel(band: $0, rowStep: 1) }
            let paper = papers.min() ?? 0
            plain = (0..<signature.height).map { !signature.isEvidence(row: $0, bands: bands, paper: paper) }
            let b = Signature.bands
            var averaged = [UInt32](repeating: 0, count: signature.height * b)
            if signature.height > 1 {
                for r in 1..<signature.height {
                    for i in 0..<b {
                        averaged[r * b + i] = (signature.data[(r - 1) * b + i] + signature.data[r * b + i]) / 2
                    }
                }
            }
            self.averaged = averaged
        }
    }

    /// 返回 next 相对 previous「向下滚动的距离」（帧像素行）；对不上返回 nil。
    ///
    /// 向下滚 d 行（行号自顶向下数）后，previous 的第 k 行出现在 next 的第
    /// k − d 行，所以比的是 next[k] ↔ prev[k + d]。
    ///
    /// 只比会滚动的列（scrollingBands）：带固定侧栏的页面，一行里有侧栏文字
    /// 就永远对不上，正确偏移的命中率被压到两成以下（用户实测的「滚太快」）。
    /// 先按会滚动的列找，找不到再按全部列找一遍（侧栏里有动画时可能误判成
    /// 「会滚动」，不能因此把对的答案漏掉）。fixedRows = 之前认出来的固定
    /// 表头/底栏（帧行范围），有的话只在两张都还是滚动内容的行里比。
    ///
    /// 重叠区分 8 段各算命中率，≥4 段对上、且对上的行里有实际内容才算数——
    /// 悬停高亮、懒加载的图只砸坏它们盖住的那一两段，不再把正确答案整个拖到
    /// 阈值以下。滚动条所在的最后一段不参与比对；行比对容忍半像素的停顿位置。
    static func matchOffset(
        previous: Signature,
        next: Signature,
        minOverlap: Int,
        fixedRows: CGRect? = nil
    ) -> Int? {
        if let offset = matchOffset(previous: previous, next: next, minOverlap: minOverlap, fixedRows: fixedRows, bands: scrollingBands(previous: previous, next: next)) {
            return offset
        }
        return matchOffset(previous: previous, next: next, minOverlap: minOverlap, fixedRows: fixedRows, bands: everyBand)
    }

    private static func matchOffset(
        previous: Signature,
        next: Signature,
        minOverlap: Int,
        fixedRows: CGRect?,
        bands: [Int]
    ) -> Int? {
        let height = min(previous.height, next.height)
        // 只在「next 的第 r 行 ↔ previous 的第 r+d 行都是滚动内容」的行里比：
        // r 不在表头里，r + d 和 r 都不在底栏里
        let top = max(0, Int((fixedRows?.minY ?? 0).rounded()))
        let bottom = min(height, Int((fixedRows?.maxY ?? CGFloat(height)).rounded()))
        // 重叠至少占三成画面。再少的话证据太薄：重叠整个落在一块纯色大图里时，
        // 行行相同，哪个偏移都「对得上」（实测合成滚动一步滚过头时在重叠最少的
        // 地方凑出过一个假答案，接缝处丢了几十行）
        let overlapNeeded = max(minOverlap, (bottom - top) * 3 / 10)
        let maxOffset = min(height, bottom) - top - overlapNeeded
        guard maxOffset >= minOffsetPx, bottom - top >= overlapNeeded else { return nil }
        let aligned = AlignedPrevious(previous, bands: bands)
        var nextPlain = [Bool](repeating: true, count: next.height)
        let nextPaper = bands.map { next.paperLevel(band: $0, rowStep: 1) }.min() ?? 0
        for row in top..<min(bottom, next.height) {
            nextPlain[row] = !next.isEvidence(row: row, bands: bands, paper: nextPaper)
        }

        struct Candidate {
            let offset: Int
            let good: Int
            let weighted: Double
            let content: Int
        }
        var candidates: [Candidate] = []
        var offset = minOffsetPx
        while offset <= maxOffset {
            // 这一偏移下可比的行：[top, min(整段重叠, bottom, bottom − d))
            let overlap = min(height - offset, bottom, bottom - offset)
            guard overlap - top >= overlapNeeded else { break }
            // 段数固定（最后一段可能短一点）：段数随偏移变多会让某些偏移凭空多一段
            let chunkLength = max(1, (overlap - top + chunkCount - 1) / chunkCount)
            var goodChunks = 0, matchedContent = 0, comparedTotal = 0
            var weighted = 0.0
            var chunkStart = top
            while chunkStart < overlap {
                let chunkEnd = min(overlap, chunkStart + chunkLength)
                let step = max(1, (chunkEnd - chunkStart) / 10)
                var matched = 0, compared = 0
                var chunkWeighted = 0.0
                var row = chunkStart
                while row < chunkEnd {
                    compared += 1
                    // 严丝合缝记满分、在容差内但没对准的少记；靠「半像素混合行」对上的
                    // 再打六折：相邻偏移靠混合行也能凑出不少命中，对得准的才是真位置
                    var closeness = rowCloseness(next.data, row, previous.data, row + offset, bands: bands)
                    if closeness == 0 {
                        closeness = 0.6 * rowCloseness(next.data, row, aligned.averaged, row + offset, bands: bands)
                    }
                    if closeness > 0 {
                        matched += 1
                        chunkWeighted += closeness
                        if !(nextPlain[row] || aligned.plain[row + offset]) { matchedContent += 1 }
                    }
                    row += step
                }
                comparedTotal += compared
                weighted += chunkWeighted / Double(max(compared, 1))
                if Double(matched) / Double(max(compared, 1)) >= chunkGoodRatio { goodChunks += 1 }
                chunkStart = chunkEnd
            }
            // 这个偏移得「对上了足够多的真内容」才有资格参选。只有「好段数」不够：
            // 留白对留白、固定的表头对上固定的底栏都能凑出好段，重叠很少的时候
            // 靠几行碰巧对上的字也能凑齐（实测合成滚动一步滚过头时在重叠最少的
            // 地方凑出过一个假答案，接缝处丢了几十行）。留白对留白的行不算数
            if goodChunks >= minGoodChunks,
               matchedContent >= max(4, Int(Double(comparedTotal) * minContentShare)) {
                candidates.append(Candidate(offset: offset, good: goodChunks, weighted: weighted, content: matchedContent))
            }
            offset += 1
        }
        guard !candidates.isEmpty else { return nil }

        // 按老规矩比：好段数多的优先，一样多比谁对得准，再比谁对上的内容多
        let best = candidates.max(by: { ($0.good, $0.weighted, $0.content) < ($1.good, $1.weighted, $1.content) })!
        return best.offset
    }

    // MARK: - 固定区域（不随内容滚动的行列）

    /// 成图里真正滚动的矩形（帧像素坐标）；nil = 整帧都在滚动，不用裁。
    ///
    /// 判定：相邻两帧在**同一个屏幕位置**上相等 → 这一行/列没动。从四边往里
    /// 连续「没动」的行列就是固定区域——侧栏、吸顶表头、底部输入框。
    /// - 先看行（全宽），再看列（只在会滚动的行里看：固定的表头横贯整幅，
    ///   连页边距的留白列在那些行里也「有内容」，会把边距当成固定侧栏裁掉），
    ///   最后用会滚动的列把行再看一遍（侧栏里有动画时不至于打断表头的识别）
    /// - 顶上/底下「没动」的一串行还得验明正身：比滚动步长还高的大图、色块，
    ///   滚完之后两帧在同样的行里都是它自己，看上去和固定区域一模一样。按
    ///   滚动量把两帧错开再对一遍——错开后还对得上，它就是跟着内容走的
    /// - 一串固定列里得有内容才裁（纯色留白的边距照留，成图不至于比选区窄
    ///   一圈）；固定区域超过一半时不可信（等距重复的列表恰好对齐等），不裁
    static func contentCrop(signatures: [Signature], offsets: [Int], frameWidth: CGFloat) -> CGRect? {
        let count = signatures.count
        guard count >= 2, offsets.count == count, frameWidth >= 1 else { return nil }
        let bands = Signature.bands
        let height = signatures[0].height
        let rowStep = max(1, height / 512)
        let rows = (height + rowStep - 1) / rowStep

        /// 行：rowBands 之外不管。返回 (顶上连续没动的采样行数, 底下连续没动的
        /// 采样行数, 这两串里各有没有带内容的行)
        func rowRuns(rowBands: [Int]) -> (top: Int, bottom: Int, topInked: Bool, bottomInked: Bool) {
            var staticRows = [Bool](repeating: true, count: rows)
            var inkedRows = [Bool](repeating: false, count: rows)
            for index in 0..<count {
                let signature = signatures[index]
                for row in 0..<rows where !inkedRows[row] {
                    if !signature.isUniform(row: row * rowStep, bands: rowBands) { inkedRows[row] = true }
                }
                guard index < count - 1 else { continue }
                let next = signatures[index + 1]
                for row in 0..<rows where staticRows[row] {
                    if !bandsClose(signature.data, row * rowStep, next.data, row * rowStep, bands: rowBands) {
                        staticRows[row] = false
                    }
                }
            }
            var top = 0
            while top < rows, staticRows[top] { top += 1 }
            var bottom = rows
            while bottom > 0, staticRows[bottom - 1] { bottom -= 1 }
            return (top, rows - bottom, inkedRows[0..<top].contains(true), inkedRows[bottom..<rows].contains(true))
        }

        // 1) 行（第一遍）：除滚动条那一列以外全看
        let wideBands = allBands.filter { $0 != bands - 1 }
        let runs = rowRuns(rowBands: wideBands)
        // 2) 验明正身：顶上/底下这两串「没动」的行，按滚动量错开后还对得上吗
        var topFixed = runs.topInked, bottomFixed = runs.bottomInked
        for index in 0..<(count - 1) {
            let older = signatures[index], newer = signatures[index + 1]
            let d = offsets[index + 1] - offsets[index]
            guard d >= minOffsetPx else { continue }
            for fromTop in [true, false] where (fromTop ? runs.top : runs.bottom) > 0 {
                var equal = 0, total = 0
                var row = 0
                let length = fromTop ? runs.top : runs.bottom
                while row < length {
                    let r = fromTop ? row : rows - 1 - row
                    // 新帧的第 r 行 ↔ 旧帧的第 r + d 行（顶部）；底部反过来比
                    let shifted = fromTop ? r + d : r - d
                    // 错开后的那一行得还在另一帧的滚动区里（没落进它的固定区域）
                    let otherLow = fromTop ? rows - runs.bottom : runs.top
                    let otherHigh = fromTop ? rows : rows - runs.bottom
                    if shifted >= otherLow, shifted < otherHigh {
                        total += 1
                        let aRow = (fromTop ? shifted : r) * rowStep, bRow = (fromTop ? r : shifted) * rowStep
                        if bandsClose(older.data, aRow, newer.data, bRow, bands: wideBands) { equal += 1 }
                    }
                    row += 1
                }
                guard total >= 16 else { continue }
                let followsContent = Double(equal) >= Double(total) * 0.8
                if fromTop {
                    if followsContent { topFixed = false }
                } else {
                    if followsContent { bottomFixed = false }
                }
            }
        }
        func cutRows(_ length: Int, fixed: Bool) -> Int { fixed ? length * rowStep : 0 }
        var topCut = cutRows(runs.top, fixed: topFixed)
        var bottomCut = height - cutRows(runs.bottom, fixed: bottomFixed)
        let rowRange = (topCut / rowStep)..<((bottomCut + rowStep - 1) / rowStep)
        guard rowRange.upperBound - rowRange.lowerBound >= 16 else { return nil }

        // 3) 列：只在会滚动的行里看。每一对相邻帧都没动、且其中有足够的墨
        //    （一两行不算：表头底下压着的一条 1px 分隔线横贯整幅）
        var staticBands = [Bool](repeating: true, count: bands)
        var inkedBands = [Bool](repeating: false, count: bands)
        let inkedMinimum = max(4, (rowRange.upperBound - rowRange.lowerBound) / 50)
        func bandStatic(_ a: Signature, _ b: Signature, _ band: Int) -> (isStatic: Bool, inkRows: Int) {
            var inkRows = 0, mismatch = 0
            for row in rowRange {
                let r = row * rowStep
                let inkA = hasInk(a, row: r, band: band, paper: a.paperLevel(band: band, rowStep: 1))
                let inkB = hasInk(b, row: r, band: band, paper: b.paperLevel(band: band, rowStep: 1))
                if inkA || inkB {
                    inkRows += 1
                    if inkA != inkB || !bandClose(a.data, r, band, b.data, r) { mismatch += 1 }
                }
            }
            return (inkRows == 0 || Double(mismatch) <= Double(inkRows) * (1 - staticRatio), inkRows)
        }
        for index in 0..<(count - 1) {
            for band in allBands where staticBands[band] {
                let result = bandStatic(signatures[index], signatures[index + 1], band)
                staticBands[band] = result.isStatic
                inkedBands[band] = inkedBands[band] || result.inkRows >= inkedMinimum
            }
        }
        var leftBand = 0
        while leftBand < bands, staticBands[leftBand] { leftBand += 1 }
        if !inkedBands[0..<leftBand].contains(true) { leftBand = 0 }
        var rightBand = bands
        while rightBand > 0, staticBands[rightBand - 1] { rightBand -= 1 }
        if !inkedBands[rightBand..<bands].contains(true) { rightBand = bands }
        if (leftBand + (bands - rightBand)) * 2 > bands {
            leftBand = 0
            rightBand = bands
        }

        // 4) 行（第二遍）：只看会滚动的列（结论以这一遍为准：侧栏里的动画不会
        //    把表头/底栏打断）
        let scrollingColumns = Array(leftBand..<rightBand).filter { $0 != bands - 1 }
        if !scrollingColumns.isEmpty, scrollingColumns != wideBands {
            let narrow = rowRuns(rowBands: scrollingColumns)
            topCut = topFixed ? narrow.top * rowStep : 0
            bottomCut = bottomFixed ? height - narrow.bottom * rowStep : height
        }
        guard topCut + (height - bottomCut) <= height / 2 else { return nil }

        // 左边界向下取整、右边界向上取整：宁可多留半像素固定区域的边，不切内容
        let left = Int(floor(CGFloat(leftBand) * frameWidth / CGFloat(bands)))
        let right = Int(ceil(CGFloat(rightBand) * frameWidth / CGFloat(bands)))
        let rect = CGRect(x: left, y: topCut, width: right - left, height: bottomCut - topCut)
        // 整帧都是滚动区 = 不用裁
        if left == 0, topCut == 0, rect.width >= frameWidth, rect.height >= CGFloat(height) { return nil }
        return rect.width >= 16 && rect.height >= 16 ? rect : nil
    }

    // MARK: - 合成

    /// 拼接。crop = 每帧里真正滚动的矩形（见 contentCrop）；scale = 输出缩放
    /// （预览图缩小，成图 1）。第 i 帧第 y 行落在长图第 offsets[i] + y 行
    private static func compose(frames: [CGImage], offsets: [Int], crop: CGRect?, scale: CGFloat) -> NSImage {
        guard let first = frames.first, !offsets.isEmpty else { return NSImage() }
        let full = CGRect(x: 0, y: 0, width: first.width, height: first.height)
        let content = (crop ?? full).intersection(full)
        guard content.width >= 1, content.height >= 1, scale > 0 else { return NSImage() }
        let totalRows = offsets[offsets.count - 1] + Int(content.height.rounded())
        let width = max(1, Int((content.width * scale).rounded()))
        let height = max(1, Int((CGFloat(totalRows) * scale).rounded()))

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage() }

        let pieceHeight = content.height * scale
        for (index, frame) in frames.enumerated() {
            // 只取滚动区：固定的表头/侧栏/底栏不进长图（否则每接一帧重复一次）
            guard let piece = frame.cropping(to: content) else { continue }
            // CGContext y 轴向上：长图坐标从底部量
            let drawY = CGFloat(height) - CGFloat(offsets[index]) * scale - pieceHeight
            context.draw(piece, in: CGRect(x: 0, y: drawY, width: content.width * scale, height: pieceHeight))
        }

        guard let output = context.makeImage() else { return NSImage() }
        return NSImage(cgImage: output, size: NSSize(width: width, height: height))
    }
}
