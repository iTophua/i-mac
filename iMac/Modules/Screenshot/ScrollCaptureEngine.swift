import AppKit
import CoreGraphics
import Foundation

/// 滚动长截图引擎：
/// 合成滚轮事件 → screencapture 抓帧 → 逐行签名重叠匹配拼接。
/// 比手动匀速滚动稳定（iShot/Xnip 的痛点）：滚动速度由我们自己控制。
enum ScrollCaptureEngine {
    struct Config {
        /// 每步滚动像素（点；约 8 行）
        var scrollPixels: Int32 = 120
        /// 滚动后等待渲染时间
        var settleInterval: UInt32 = 300_000 // µs
        /// 最大帧数（安全上限）
        var maxFrames = 40
        /// 两帧之间的最小重叠（**帧像素行**）。低于它视为已到页面底部
        var minOverlapPx = 160
    }

    enum CaptureError: LocalizedError {
        case noFrames
        case notEnoughOverlap

        var errorDescription: String? {
            switch self {
            case .noFrames: return "未捕获到任何帧"
            case .notEnoughOverlap: return "帧间无法匹配（内容滚动过快或无滚动效果）"
            }
        }
    }

    // MARK: - 主流程

    /// 执行长截图：滚一步抓一帧直到 stopRequested 为真、到页底或到上限。
    /// 只要拼出过 ≥2 帧就一直交付已有内容（中途抓不到/对不上 = 到底了）。
    /// - expectedStepPx: 我们注入的那一步滚动量折成的帧像素行（点 × 屏幕缩放），
    ///   只用于同分候选间的取舍
    /// progress 回调（主线程）：拼接中的预览图 + 帧序号。
    static func run(
        rect: CGRect,
        expectedStepPx: Int?,
        config: Config = Config(),
        stopRequested: @escaping () -> Bool,
        progress: @escaping (NSImage, Int) -> Void
    ) async throws -> NSImage {
        var frames: [CGImage] = []
        var offsets: [Int] = [] // 每帧在长图中的 y 位置（帧像素行）
        var lastSignature: [[UInt32]]?

        while frames.count < config.maxFrames && !stopRequested() {
            guard let frame = captureFrame(rect: rect) else {
                if frames.isEmpty { throw CaptureError.noFrames }
                break
            }
            guard let signature = rowSignatures(of: frame) else {
                if frames.isEmpty { throw CaptureError.noFrames }
                break
            }
            if let previous = lastSignature {
                // 帧尺寸变了（窗口被改大小）= 没法再拼
                guard signature.count == previous.count else { break }
                // 画面没动 = 已到页底
                guard !isSameFrame(previous: previous, next: signature),
                      let offset = matchOffset(
                        previous: previous, next: signature,
                        minOverlap: config.minOverlapPx, expected: expectedStepPx
                      )
                else {
                    if frames.isEmpty { throw CaptureError.notEnoughOverlap }
                    break
                }
                frames.append(frame)
                offsets.append(offsets[offsets.count - 1] + offset)
            } else {
                frames.append(frame)
                offsets.append(0)
            }
            lastSignature = signature

            // 进度回调（主线程，预览；捕获不可变副本）
            let snapshotFrames = frames
            let snapshotOffsets = offsets
            let preview = compose(frames: snapshotFrames, offsets: snapshotOffsets)
            let count = snapshotFrames.count
            await MainActor.run {
                progress(preview, count)
            }

            // 注入滚动
            scroll(pixels: config.scrollPixels)
            try? await Task.sleep(nanoseconds: UInt64(config.settleInterval) * 1000)
        }

        guard !frames.isEmpty else { throw CaptureError.noFrames }
        return compose(frames: frames, offsets: offsets)
    }

    // MARK: - 滚动注入

    private static func scroll(pixels: Int32) {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .pixel,
            wheelCount: 1,
            wheel1: -pixels, // 负 = 向下
            wheel2: 0,
            wheel3: 0
        ) else { return }
        event.post(tap: .cghidEventTap)
    }

    // MARK: - 抓帧（screencapture CLI，区域）

    private static func captureFrame(rect: CGRect) -> CGImage? {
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

    /// 画面没动（已到页底时注入滚动无效，下一帧与上一帧相同）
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
            // 同分时偏向「我们注入的那一步滚动量」：整段留白处哪个偏移都像匹配上；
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
        // 没对上任何有内容的行：只有「注入量那个偏移上」重叠区本来就几乎全是纯色
        //（整段留白）时，才拿注入的滚动量当答案——别的偏移上碰巧全是纯色不算数
        //（重叠一短，靠概率也能凑出来）；有内容却对不上 = 滚过头/换了页面，不硬拼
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
