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

    func record(_ image: NSImage) {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let id = UUID()

        do {
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        } catch {
            NSLog("[ShotHistory] 创建目录失败: \(error.localizedDescription)")
            return
        }

        // 原图 PNG
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try png.write(to: itemURL(id: id))
        } catch {
            NSLog("[ShotHistory] 写入原图失败: \(error.localizedDescription)")
            return
        }

        // 缩略图（最长边 420）
        writeThumb(cgImage: cgImage, id: id)

        let item = Item(
            id: id,
            date: Date(),
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
        items.insert(item, at: 0)
        trim()
        persist()
    }

    private func itemURL(id: UUID) -> URL {
        Self.directory.appendingPathComponent("\(id.uuidString).png")
    }

    /// 生成并写入缩略图（等比，长边 420px）
    private func writeThumb(cgImage: CGImage, id: UUID) {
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
            try? png.write(to: thumbURL(id: id))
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
