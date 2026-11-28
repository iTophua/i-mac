import AppKit
import CoreGraphics
import Foundation

/// 滚动长截图引擎（手动滚动、自动拼接）：
/// 轮询抓取选区 → 画面停稳后与上一张已拼接的帧做逐行签名重叠匹配 → 追加。
///
/// 此前是「合成滚轮事件自己滚」：注入的滚动在目标页面上没生效时，第二帧与
/// 第一帧相同，被当成「已到页底」在一秒内收场（用户实测）。而且这本来就不是
/// 用户预期的用法——长截图工具的惯例是用户自己滚动，工具负责拼。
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
    enum Status {
        /// 等待/正在滚动
        case scrolling
        /// 停稳的这一帧与已拼接的内容对不上（滚太快、中间断了，或页面内容变了）
        case misaligned
        /// 停稳的这一帧在已拼接内容的**上方**（滚回去了），往下滚即可继续
        case backAbove
    }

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

    /// 执行长截图，直到 stopFlag 置位、帧数/时长到上限。只要抓到过一帧就交付
    /// 已拼内容。progress / status 回调在主线程。
    ///
    /// 每一轮抓取，只要和已拼接的最后一帧不同就试配一次：滚动途中抓到的帧
    /// 如果对得上就直接接上（慢速滚动不用停顿也能拼上）；对不上先不管，
    /// 等画面停稳（连续几轮抓取相同）还没对上才提示用户滚回一点。
    /// - capture: 抓帧来源，默认实时抓屏；测试时注入合成帧序列
    static func run(
        rect: CGRect,
        config: Config = Config(),
        stopFlag: StopFlag,
        capture: ((CGRect) async -> CGImage?)? = nil,
        progress: @escaping (NSImage, Int) -> Void,
        status: @escaping (Status) -> Void
    ) async throws -> NSImage {
        let captureFrame: (CGRect) async -> CGImage? = capture ?? Self.captureFrame
        var frames: [CGImage] = []
        var offsets: [Int] = [] // 每帧在长图中的 y 位置（帧像素行）
        // 最后一张已拼接的帧 / 上一轮抓取 / 最近一张对不上的停稳帧 的行签名
        var stitchedSignature: [[UInt32]]?
        var previousCapture: [[UInt32]]?
        var lastUnmatched: [[UInt32]]?
        var sameStreak = 0 // 连续几轮抓取与上一轮相同（≥ 2 = 画面停稳）
        var failures = 0
        let started = Date()

        while !stopFlag.isSet,
              frames.count < config.maxFrames,
              Date().timeIntervalSince(started) < config.maxDuration {
            if let frame = await captureFrame(rect),
               let signature = rowSignatures(of: frame),
               stitchedSignature == nil || signature.count == stitchedSignature?.count {
                failures = 0
                let sameAsPrevious = sameSignature(previous: previousCapture, next: signature)
                sameStreak = sameAsPrevious ? sameStreak + 1 : 1

                if let stitched = stitchedSignature {
                    if isSameFrame(previous: stitched, next: signature) {
                        // 回到了已拼接的位置：清掉「对不上」提示
                        if lastUnmatched != nil {
                            lastUnmatched = nil
                            report(status, .scrolling)
                        }
                    } else if !sameSignature(previous: lastUnmatched, next: signature) {
                        if let offset = matchOffset(
                            previous: stitched, next: signature,
                            minOverlap: config.minOverlapPx, expected: nil
                        ) {
                            frames.append(frame)
                            offsets.append(offsets[offsets.count - 1] + offset)
                            stitchedSignature = signature
                            lastUnmatched = nil
                            report(status, .scrolling)
                            let snapshotFrames = frames
                            let snapshotOffsets = offsets
                            let preview = compose(frames: snapshotFrames, offsets: snapshotOffsets)
                            let count = snapshotFrames.count
                            await MainActor.run { progress(preview, count) }
                        } else if sameStreak >= 2 {
                            // 画面停稳了还对不上才提示：是滚到了已拼内容的上方（往回滚了），
                            // 还是滚过头中间断了一段
                            let above = matchOffset(
                                previous: signature, next: stitched,
                                minOverlap: config.minOverlapPx, expected: nil
                            ) != nil
                            lastUnmatched = signature
                            report(status, above ? .backAbove : .misaligned)
                        }
                    }
                } else {
                    frames.append(frame)
                    offsets.append(0)
                    stitchedSignature = signature
                    let snapshotFrames = frames
                    let snapshotOffsets = offsets
                    let preview = compose(frames: snapshotFrames, offsets: snapshotOffsets)
                    let count = snapshotFrames.count
                    await MainActor.run { progress(preview, count) }
                }
                previousCapture = signature
            } else {
                // 抓取失败 / 选区尺寸变了：稍后重试；一直抓不到再放弃
                failures += 1
                if failures > 50 {
                    if frames.isEmpty { throw CaptureError.noFrames }
                    break
                }
            }

            try? await Task.sleep(nanoseconds: UInt64(config.pollInterval) * 1000)
        }

        guard !frames.isEmpty else { throw CaptureError.noFrames }
        return compose(frames: frames, offsets: offsets)
    }

    private static func report(_ status: @escaping (Status) -> Void, _ value: Status) {
        DispatchQueue.main.async { status(value) }
    }

    /// 两份行签名是否表示同一画面（nil = 没有）
    private static func sameSignature(previous a: [[UInt32]]?, next b: [[UInt32]]) -> Bool {
        guard let a, a.count == b.count else { return false }
        return isSameFrame(previous: a, next: b)
    }

    // MARK: - 抓帧

    /// 选区实时单帧（原生像素）。首选 ScreenCaptureKit 一次性抓取（异步、几十毫秒，
    /// 且不包含本 app 的窗口——控制浮窗不会被拍进去），抓不到退 screencapture CLI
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

    /// 行签名的位图宽度（横向压到 64 列，纵向 1:1——每行对应帧的一个像素行）
    private static let signatureWidth = 64
    /// 每行横向分 8 段各求灰度和
    private static let signatureBands = 8
    /// 比对时忽略的顶部行数（吸顶表头/工具栏的高度量级）
    private static let stickyHeaderRows = 120

    /// 每行 → 各段灰度和。只看整行均值不够：「整行都偏白」的两行，文字落点
    /// 不同也会被判成同一行。
    /// 行下标 0 = 图像**最顶**行（实测：CGContext 位图内存首行是图顶行，不是
    /// 上下文坐标的 y=0），前后两帧口径一致
    private static func rowSignatures(of image: CGImage) -> [[UInt32]]? {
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
        let bandWidth = width / signatureBands
        var rows: [[UInt32]] = []
        rows.reserveCapacity(image.height)
        for row in 0..<image.height {
            var bands = [UInt32](repeating: 0, count: signatureBands)
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let gray = UInt32(pixels[offset]) + UInt32(pixels[offset + 1]) + UInt32(pixels[offset + 2])
                bands[column / bandWidth] += gray
            }
            rows.append(bands)
        }
        return rows
    }

    /// 两行是否「同一行内容」：每段灰度和都在容差内
    private static func rowsSimilar(_ a: [UInt32], _ b: [UInt32]) -> Bool {
        for index in 0..<signatureBands where index < a.count && index < b.count {
            let lhs = Int(a[index]), rhs = Int(b[index])
            if abs(lhs - rhs) > max(24, max(lhs, rhs) / 25) {
                return false
            }
        }
        return true
    }

    /// 整行一个颜色（留白 / 纯色底）——对判断「滚了多少」没有信息量
    private static func isUniform(_ row: [UInt32]) -> Bool {
        guard let lowest = row.min(), let highest = row.max() else { return true }
        return highest - lowest <= 30
    }

    /// 画面没动（两张的采样行几乎全部相同）
    private static func isSameFrame(previous: [[UInt32]], next: [[UInt32]]) -> Bool {
        let height = min(previous.count, next.count)
        guard height > 0 else { return false }
        let step = max(1, height / 256)
        var same = 0, compared = 0
        var row = 0
        while row < height {
            compared += 1
            if rowsSimilar(previous[row], next[row]) { same += 1 }
            row += step
        }
        return Double(same) / Double(max(compared, 1)) >= 0.98
    }

    /// 返回 next 相对 previous「向下滚动的距离」（帧像素行）；对不上返回 nil。
    ///
    /// 向下滚 d 行（行号自顶向下数）后，previous 的第 k 行出现在 next 的第
    /// k − d 行，所以比的是 next[k] ↔ prev[k + d]，k 取整段重叠 [0, height − d)。
    /// 此前的匹配两头都是错的：拿 previous 的**顶部**去比 next 的**底部**
    /// （位图行序取反了），而且把归一化到 240 宽的「缩略行」当成像素
    /// 偏移去拼接——真要匹配上，拼出来的图也会层层重叠
    private static func matchOffset(
        previous: [[UInt32]],
        next: [[UInt32]],
        minOverlap: Int,
        expected: Int?
    ) -> Int? {
        let height = min(previous.count, next.count)
        let maxOffset = height - minOverlap
        guard maxOffset >= 1 else { return nil }

        var bestOffset = 0
        var bestScore = 0.0
        var bestRank = -Double.infinity
        var bestMatched = 0   // 匹配上且有内容的行
        var expectedContent = -1, expectedCompared = 1   // 注入量那个偏移上的重叠区成分
        for offset in 1...maxOffset {
            let overlap = height - offset
            let step = max(1, overlap / 64)
            var matched = 0, compared = 0, matchedContent = 0, content = 0
            // 顶部一段不参与比对：吸顶的表头/工具栏在两帧里都不动，按滚动量对齐后
            // 必然对不上，算进去会把正确答案压到阈值以下（重叠很短时少忽略一些）
            var row = min(Self.stickyHeaderRows, overlap / 3)
            while row < overlap {
                let a = next[row], b = previous[row + offset]
                let aPlain = isUniform(a), bPlain = isUniform(b)
                compared += 1
                if !aPlain || !bPlain { content += 1 }
                if rowsSimilar(a, b) {
                    matched += 1
                    if !aPlain || !bPlain { matchedContent += 1 }
                }
                row += step
            }
            if offset == expected {
                expectedContent = content
                expectedCompared = compared
            }
            let score = Double(matched) / Double(max(compared, 1))
            // 对上了实际内容的候选优先于只对上纯色行的候选（重叠越短，纯色行靠
            // 概率也能凑出高分）
            let bonus = matchedContent >= 3 ? 0.5 : 0
            let penalty = expected.map { Double(abs(offset - $0)) * 0.001 } ?? 0
            let rank = score + bonus - penalty
            if rank > bestRank {
                bestRank = rank
                bestScore = score
                bestOffset = offset
                bestMatched = matchedContent
            }
        }

        guard bestScore >= 0.8 else { return nil }
        if bestMatched >= 3 { return bestOffset }
        // 没对上任何有内容的行：只有重叠区本来就几乎全是纯色（整段留白）时，
        // 才拿注入的滚动量当答案——别的偏移上碰巧全是纯色不算数；有内容却
        // 对不上 = 滚过头/换了页面，不硬拼
        guard let expected, expectedContent >= 0, expectedContent * 20 <= expectedCompared else { return nil }
        return expected
    }

    // MARK: - 合成

    private static func compose(frames: [CGImage], offsets: [Int]) -> NSImage {
        guard let first = frames.first else { return NSImage() }
        let pixelWidth = first.width
        let lastFrame = frames[frames.count - 1]
        let totalHeight = offsets[offsets.count - 1] + lastFrame.height

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage() }

        for (index, frame) in frames.enumerated() {
            // CGContext y 轴向上：长图坐标从底部量
            let drawY = totalHeight - offsets[index] - frame.height
            context.draw(frame, in: CGRect(x: 0, y: drawY, width: pixelWidth, height: frame.height))
        }

        guard let output = context.makeImage() else { return NSImage() }
        return NSImage(cgImage: output, size: NSSize(width: pixelWidth, height: totalHeight))
    }
}
