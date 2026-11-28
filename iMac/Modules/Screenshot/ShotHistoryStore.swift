import AppKit
import Foundation

/// 截图历史：图片存本地目录 + 索引 JSON，自动缩略图，超上限清理最旧。
@MainActor
final class ShotHistoryStore: ObservableObject {
    static let shared = ShotHistoryStore()

    struct Item: Identifiable, Codable, Equatable {
        let id: UUID
        let date: Date
        let pixelWidth: Int
        let pixelHeight: Int

        var fileURL: URL { ShotHistoryStore.directory.appendingPathComponent("\(id.uuidString).png") }
        var thumbURL: URL { ShotHistoryStore.directory.appendingPathComponent("thumb-\(id.uuidString).png") }
    }

    static let limit = 60

    @Published private(set) var items: [Item] = []

    nonisolated static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("iMac/ShotHistory", isDirectory: true)
    }

    private let indexURL = directory.appendingPathComponent("index.json")

    private init() {
        load()
    }

    /// 异步入库：PNG 编码（全尺寸原图最重，大屏 Retina 可达几百 ms）
    /// 与缩略图生成全在后台队列，完成后主线程更新 items/持久化——
    /// 此前复制/保存/贴图在**主线程**同步编码写盘，点击后 UI 冻结
    /// 0.5~1s（"复制按钮点击有延时"的根因）。
    /// completion 在**主线程**回调（携带原图 PNG 数据），调用方可直接用
    /// 这份字节写文件/进剪贴板历史，不再重复编码。
    @discardableResult
    func recordAsync(_ image: NSImage, completion: ((Data?) -> Void)? = nil) -> UUID? {
        // 像素优先取自身 rep（编辑器导出图 rep 即原生像素）；
        // cgImage(forProposedRect:) 在编辑器进程会被在屏 2x 窗口重栅格化放大
        let rep: NSBitmapImageRep
        if let own = image.representations.first as? NSBitmapImageRep {
            rep = own
        } else if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            rep = NSBitmapImageRep(cgImage: cg)
        } else {
            completion?(nil)
            return nil
        }
        let id = UUID()
        let directory = Self.directory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                NSLog("[ShotHistory] 创建目录失败: \(error.localizedDescription)")
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            // 原图 PNG（后台编码；rep 像素数据不可变，跨线程安全）
            guard let png = rep.representation(using: .png, properties: [:]) else {
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            do {
                try png.write(to: Self.itemURL(id: id, directory: directory))
            } catch {
                NSLog("[ShotHistory] 写入原图失败: \(error.localizedDescription)")
                DispatchQueue.main.async { completion?(nil) }
                return
            }
            // 缩略图（后台 CGContext，线程安全；从 rep 像素取 CGImage）
            if let cgThumb = rep.cgImage {
                Self.writeThumb(cgImage: cgThumb, id: id, directory: directory)
            }

            let item = Item(
                id: id,
                date: Date(),
                pixelWidth: rep.pixelsWide,
                pixelHeight: rep.pixelsHigh
            )
            DispatchQueue.main.async {
                self?.items.insert(item, at: 0)
                self?.trim()
                self?.persist()
                completion?(png)
            }
        }
        return id
    }

    private static func itemURL(id: UUID, directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).png")
    }

    private func itemURL(id: UUID) -> URL {
        Self.itemURL(id: id, directory: Self.directory)
    }

    /// 生成并写入缩略图（等比，长边 420px）。static：后台队列直接调用
    /// （CGContext/CGImage 线程安全），不触碰 @MainActor 实例状态
    private static func writeThumb(cgImage: CGImage, id: UUID, directory: URL) {
        let maxSide: CGFloat = 420
        let scale = min(1, maxSide / CGFloat(max(cgImage.width, cgImage.height)))
        let thumbSize = CGSize(
            width: CGFloat(cgImage.width) * scale,
            height: CGFloat(cgImage.height) * scale
        )
        guard let context = CGContext(
            data: nil,
            width: Int(thumbSize.width),
            height: Int(thumbSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(origin: .zero, size: thumbSize))
        guard let thumb = context.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: thumb)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: directory.appendingPathComponent("thumb-\(id.uuidString).png"))
        }
    }

    private func thumbURL(id: UUID) -> URL {
        Self.directory.appendingPathComponent("thumb-\(id.uuidString).png")
    }

    /// 读取原图（历史面板查看大图/导出用）
    func image(for item: Item) -> NSImage? {
        NSImage(contentsOf: itemURL(id: item.id))
    }

    /// 读取缩略图（列表用，读不到回退原图）
    func thumbnail(for item: Item) -> NSImage? {
        NSImage(contentsOf: thumbURL(id: item.id)) ?? image(for: item)
    }

    /// 卡片格缩略图缓存（数据层裁剪结果）
    /// 裁剪后的位图已经很小（440×310），但 NSCache 默认不封顶，
    /// 数百条历史来回滚动会一直堆着；按条目数封顶 + cost 兜底
    private let cellCache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 240
        cache.totalCostLimit = 128 * 1024 * 1024 // 128MB 兜底
        return cache
    }()

    /// 卡片格缩略图：中心裁剪到与卡片图区**完全一致的纵横比**
    /// （图区 220×155pt → 位图 440×310px @2x）。在数据层裁剪而不是
    /// 靠视图层 clip：本 app 宿主环境（NSVisualEffectView 包
    /// NSHostingView）下 SwiftUI 的 frame/clip 对超尺寸图片绘制不可靠
    /// ——高瘦缩略图按 fill 比例绘制可溢出数百像素压到相邻卡片上。
    /// 裁剪后内容纵横比 == 显示纵横比，fill 绘制天然无溢出。
    func cellThumbnail(for item: Item) -> NSImage? {
        if let cached = cellCache.object(forKey: item.thumbURL as NSURL) { return cached }
        guard
            let source = thumbnail(for: item),
            let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        let targetW = 440, targetH = 310
        let srcAR = CGFloat(cg.width) / CGFloat(cg.height)
        let dstAR = CGFloat(targetW) / CGFloat(targetH)
        var cropW = cg.width, cropH = cg.height
        if srcAR > dstAR {
            cropW = max(1, Int((CGFloat(cg.height) * dstAR).rounded()))
        } else {
            cropH = max(1, Int((CGFloat(cg.width) / dstAR).rounded()))
        }
        let cropRect = CGRect(
            x: (cg.width - cropW) / 2,
            y: (cg.height - cropH) / 2,
            width: cropW,
            height: cropH
        )
        guard let cropped = cg.cropping(to: cropRect) else { return nil }
        let result = NSImage(cgImage: cropped, size: NSSize(width: 220, height: 155))
        cellCache.setObject(result, forKey: item.thumbURL as NSURL, cost: targetW * targetH * 4)
        return result
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: itemURL(id: item.id))
        try? FileManager.default.removeItem(at: thumbURL(id: item.id))
        persist()
    }

    func clearAll() {
        items.removeAll()
        try? FileManager.default.removeItem(at: Self.directory)
        persist()
    }

    /// 超上限时删最旧（文件 + 缩略图）
    private func trim() {
        guard items.count > Self.limit else { return }
        let overflow = items.suffix(from: Self.limit)
        for item in overflow {
            try? FileManager.default.removeItem(at: itemURL(id: item.id))
            try? FileManager.default.removeItem(at: thumbURL(id: item.id))
        }
        items = Array(items.prefix(Self.limit))
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([Item].self, from: data)
        else { return }
        // 只保留文件仍存在的条目
        items = decoded.filter {
            FileManager.default.fileExists(atPath: itemURL(id: $0.id).path)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexURL)
        }
    }
}
