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
        var stitchedSignature: Signature?
        var stitchedFrame: CGImage?
        var previousCapture: Signature?
        var lastUnmatched: Signature?
        var sameStreak = 0 // 连续几轮抓取与上一轮相同（≥ 2 = 画面停稳）
        var failures = 0
        let started = Date()

        while !stopFlag.isSet,
              frames.count < config.maxFrames,
              Date().timeIntervalSince(started) < config.maxDuration {
            if let frame = await captureFrame(rect),
               let signature = rowSignatures(of: frame),
               stitchedSignature == nil || signature.height == stitchedSignature?.height {
                failures = 0
                let sameAsPrevious = sameSignature(previous: previousCapture, next: signature)
                sameStreak = sameAsPrevious ? sameStreak + 1 : 1

                if let stitched = stitchedSignature {
                    if isNearlySameFrame(previous: stitched, next: signature) {
                        // 回到了已拼接的位置（差几个像素也算）：清掉「对不上」提示
                        if lastUnmatched != nil {
                            lastUnmatched = nil
                            report(status, .scrolling)
                        }
                    } else if !sameSignature(previous: lastUnmatched, next: signature) {
                        if let offset = matchOffset(previous: stitched, next: signature, minOverlap: config.minOverlapPx) {
                            frames.append(frame)
                            offsets.append(offsets[offsets.count - 1] + offset)
                            stitchedSignature = signature
                            stitchedFrame = frame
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
                            let above = matchOffset(previous: signature, next: stitched, minOverlap: config.minOverlapPx) != nil
                            lastUnmatched = signature
                            #if DEBUG
                            // 现场留底：用户再报「对不上」时直接看真实帧
                            Self.dumpDebugFrames(stitched: stitchedFrame, unmatched: frame, above: above)
                            #endif
                            report(status, above ? .backAbove : .misaligned)
                        }
                    }
                } else {
                    frames.append(frame)
                    offsets.append(0)
                    stitchedSignature = signature
                    stitchedFrame = frame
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
    private static func sameSignature(previous a: Signature?, next b: Signature) -> Bool {
        guard let a, a.height == b.height else { return false }
        return isSameFrame(previous: a, next: b)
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

    /// 一帧的行签名：每像素行一行、每行 16 段灰度和（横向压到 64 列），按行平铺
    struct Signature {
        static let bands = 16
        let height: Int
        let data: [UInt32]

        /// 整行一个颜色（留白 / 纯色底）——对判断「滚了多少」没有信息量
        func isUniform(row: Int) -> Bool {
            let base = row * Self.bands
            var lowest = UInt32.max
            var highest: UInt32 = 0
            for i in 0..<Self.bands {
                lowest = min(lowest, data[base + i])
                highest = max(highest, data[base + i])
            }
            return highest - lowest <= 30
        }
    }

    /// 行签名的位图宽度（64 列 → 每段 4 列）
    private static let signatureWidth = 64
    /// 比对时忽略最靠右的一段：滚动条在这一段里（滚动时浮现/滑动的浮层滚动条，
    /// 或常驻的经典滚动条），它是唯一会随滚动变化、又不随内容走的东西
    private static let comparedBands = Signature.bands - 1
    /// 重叠区分成几段分别看命中率
    private static let chunkCount = 8
    /// 一段里至少这么高的行命中率才算「这段对上了」
    private static let chunkGoodRatio = 0.6
    /// 至少几段对上才认这个偏移。不靠「忽略顶部 N 行」硬扛吸顶表头——表头多高
    /// 都只砸坏它盖住的那一两段
    private static let minGoodChunks = 4
    /// 小于这个距离的「匹配」当成同一位置（页面滚回来时停在差一两像素的地方）
    private static let minOffsetPx = 6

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

    /// 已拼接帧的比对辅助：整行纯色标记，以及与上一行取平均的行——页面停在
    /// 亚像素位置时，一行内容是上下两行的混合，直接比原行会对不上
    private struct AlignedPrevious {
        let plain: [Bool]
        let averaged: [UInt32]   // averaged[r] = (rows[r-1] + rows[r]) / 2

        init(_ signature: Signature) {
            plain = (0..<signature.height).map(signature.isUniform)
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

    /// 两行是否「同一行内容」：参与比对的每一段灰度和都在容差内
    private static func bandsClose(_ a: [UInt32], _ aBase: Int, _ b: [UInt32], _ bBase: Int) -> Bool {
        for i in 0..<comparedBands {
            let lhs = Int(a[aBase + i]), rhs = Int(b[bBase + i])
            if abs(lhs - rhs) > max(24, max(lhs, rhs) / 16) {
                return false
            }
        }
        return true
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
            if bandsClose(next.data, row * Signature.bands, previous.data, row * Signature.bands) { same += 1 }
            row += step
        }
        return Double(same) / Double(max(compared, 1)) >= 0.98
    }

    /// 两张是不是「同一位置」：允许整体差几个像素（页面滚回原处时多半停在
    /// 差一两像素的地方，严格比对会判成「不一样」）
    private static func isNearlySameFrame(previous: Signature, next: Signature) -> Bool {
        let height = min(previous.height, next.height)
        guard height > 12 else { return isSameFrame(previous: previous, next: next) }
        let b = Signature.bands
        for shift in -5...5 {
            var same = 0, compared = 0
            var row = max(0, shift)
            while row < min(height, height + shift) {
                compared += 1
                if bandsClose(next.data, row * b, previous.data, (row - shift) * b) { same += 1 }
                row += max(1, height / 256)
            }
            if Double(same) / Double(max(compared, 1)) >= 0.9 { return true }
        }
        return false
    }

    /// 返回 next 相对 previous「向下滚动的距离」（帧像素行）；对不上返回 nil。
    ///
    /// 向下滚 d 行（行号自顶向下数）后，previous 的第 k 行出现在 next 的第
    /// k − d 行，所以比的是 next[k] ↔ prev[k + d]，k 取整段重叠 [0, height − d)。
    /// 重叠区分 8 段各算命中率，≥4 段对上、且对上的行里有实际内容才算数——
    /// 吸顶的表头/工具栏、悬停高亮、懒加载的图只砸坏它们盖住的那几段，不再把
    /// 正确答案整个拖到阈值以下（首版按全重叠区算总命中率，用户实测一滚就报
    /// 「滚太快」）。滚动条所在的最后一段不参与比对；行比对容忍半像素的停顿位置。
    private static func matchOffset(previous: Signature, next: Signature, minOverlap: Int) -> Int? {
        let height = min(previous.height, next.height)
        let maxOffset = height - minOverlap
        guard maxOffset >= minOffsetPx else { return nil }
        let aligned = AlignedPrevious(previous)
        let nextPlain = (0..<next.height).map(next.isUniform)

        var bestOffset = 0
        var bestGood = 0
        var bestContent = 0
        var bestWeighted = 0.0
        var offset = minOffsetPx
        while offset <= maxOffset {
            let overlap = height - offset
            // 段数固定（最后一段可能短一点）：段数随偏移变多会让某些偏移凭空多一段
            let chunkLength = max(1, (overlap + chunkCount - 1) / chunkCount)
            var goodChunks = 0, matchedContent = 0
            var weighted = 0.0
            var chunkStart = 0
            while chunkStart < overlap {
                let chunkEnd = min(overlap, chunkStart + chunkLength)
                let step = max(1, (chunkEnd - chunkStart) / 10)
                var matched = 0, compared = 0
                var chunkWeighted = 0.0
                var row = chunkStart
                while row < chunkEnd {
                    compared += 1
                    // 精确对上记满分，靠「半像素混合行」对上记 0.6：相邻偏移靠混合行
                    // 也能凑出不少命中，精确命中的多才是真位置
                    if bandsClose(next.data, row * Signature.bands, previous.data, (row + offset) * Signature.bands) {
                        matched += 1
                        chunkWeighted += 1
                        if !(nextPlain[row] || aligned.plain[row + offset]) { matchedContent += 1 }
                    } else if bandsClose(next.data, row * Signature.bands, aligned.averaged, (row + offset) * Signature.bands) {
                        matched += 1
                        chunkWeighted += 0.6
                        if !(nextPlain[row] || aligned.plain[row + offset]) { matchedContent += 1 }
                    }
                    row += step
                }
                let ratio = Double(matched) / Double(max(compared, 1))
                weighted += chunkWeighted / Double(max(compared, 1))
                if ratio >= chunkGoodRatio { goodChunks += 1 }
                chunkStart = chunkEnd
            }
            let better = goodChunks > bestGood
                || (goodChunks == bestGood && weighted > bestWeighted + 0.001)
                || (goodChunks == bestGood && abs(weighted - bestWeighted) <= 0.001 && matchedContent > bestContent)
            if better {
                bestGood = goodChunks
                bestContent = matchedContent
                bestWeighted = weighted
                bestOffset = offset
            }
            offset += 1
        }

        guard bestGood >= minGoodChunks, bestContent >= 4 else { return nil }
        return bestOffset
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
