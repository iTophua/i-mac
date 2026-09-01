import AppKit
import CoreGraphics
import Foundation

/// 滚动长截图引擎：
/// 合成滚轮事件 → screencapture 抓帧 → 行哈希重叠匹配拼接。
/// 比手动匀速滚动稳定（iShot/Xnip 的痛点）：滚动速度由我们自己控制。
enum ScrollCaptureEngine {
    struct Config {
        /// 每步滚动像素（约 8 行）
        var scrollPixels: Int32 = 120
        /// 滚动后等待渲染时间
        var settleInterval: UInt32 = 300_000 // µs
        /// 最大帧数（安全上限）
        var maxFrames = 40
        /// 最小重叠行（防误匹配）
        var minOverlap = 30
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

    /// 执行长截图：滚一步抓一帧直到 stopRequested 为真或到上限。
    /// progress 回调（主线程）：拼接中的预览图 + 帧序号。
    static func run(
        rect: CGRect,
        config: Config = Config(),
        stopRequested: @escaping () -> Bool,
        progress: @escaping (NSImage, Int) -> Void
    ) async throws -> NSImage {
        var frames: [CGImage] = []
        var offsets: [Int] = [] // 每帧在长图中的 y 位置

        while frames.count < config.maxFrames && !stopRequested() {
            guard let frame = captureFrame(rect: rect) else {
                if frames.isEmpty { throw CaptureError.noFrames }
                break
            }

            if frames.isEmpty {
                frames.append(frame)
                offsets.append(0)
            } else {
                guard let offset = matchOffset(previous: frames[frames.count - 1], next: frame, minOverlap: config.minOverlap) else {
                    // 无法匹配：停止（可能已到底部）
                    if frames.count == 1 { throw CaptureError.notEnoughOverlap }
                    break
                }
                frames.append(frame)
                offsets.append(offsets.last! + offset)
            }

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
            usleep(config.settleInterval)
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

    // MARK: - 重叠匹配（行哈希）

    /// 返回 next 相对 previous 底部的新增行数（即 previous 底部在 next 中的行号）
    private static func matchOffset(previous: CGImage, next: CGImage, minOverlap: Int) -> Int? {
        let prevRows = rowHashes(of: previous)
        let nextRows = rowHashes(of: next)
        guard !prevRows.isEmpty, !nextRows.isEmpty else { return nil }

        let maxOverlap = min(prevRows.count, nextRows.count) - 1
        guard maxOverlap >= minOverlap else { return nil }

        var bestOffset: Int?
        var bestScore = 0.0

        // 候选：next 的第 offset 行对应 previous 的最后一行
        for offset in stride(from: minOverlap, through: maxOverlap, by: 4) {
            // 比较 previous 尾部 window 行 与 next 头部 offset 行
            let window = min(offset, 60)
            var matched = 0
            var compared = 0
            for index in 0..<window {
                let prevValue = prevRows[prevRows.count - window + index]
                let nextValue = nextRows[index]
                compared += 1
                if rowSimilar(prevValue, nextValue) {
                    matched += 1
                }
            }
            guard compared > 0 else { continue }
            let score = Double(matched) / Double(compared)
            if score > bestScore, score > 0.85 {
                bestScore = score
                bestOffset = offset
            }
        }
        return bestOffset
    }

    /// 行哈希：下采样列的灰度和（快速、容错）
    private static func rowHashes(of image: CGImage) -> [UInt64] {
        let width = 240 // 归一化宽度（加速）
        let height = image.height * width / max(1, image.width)
        guard height > 0,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return [] }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return [] }

        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var hashes: [UInt64] = []
        hashes.reserveCapacity(height)
        // CGContext 原点在左下：逐行取（行序翻转不影响匹配，两图一致处理）
        for row in 0..<height {
            var total: UInt64 = 0
            for column in stride(from: 0, to: width, by: 4) {
                let offset = (row * width + column) * 4
                let gray = (UInt64(pixels[offset]) + UInt64(pixels[offset + 1]) + UInt64(pixels[offset + 2])) / 3
                total += gray
            }
            hashes.append(total)
        }
        return hashes
    }

    private static func rowSimilar(_ a: UInt64, _ b: UInt64) -> Bool {
        let difference = a > b ? a - b : b - a
        // 相对容差 ~2%
        return difference * 50 < max(a, 1)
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
