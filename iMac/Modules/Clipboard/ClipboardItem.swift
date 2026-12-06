import AppKit
import CryptoKit
import Foundation

/// 剪贴板条目类型
enum iMacClipboardItemType: String, CaseIterable {
    case text
    case url
    case files
    case image
    case color

    var displayName: String {
        switch self {
        case .text: return "文本"
        case .url: return "链接"
        case .files: return "文件"
        case .image: return "图片"
        case .color: return "颜色"
        }
    }

    var symbolName: String {
        switch self {
        case .text: return "textformat"
        case .url: return "link"
        case .files: return "doc.on.doc"
        case .image: return "photo"
        case .color: return "paintpalette"
        }
    }
}

/// 剪贴板条目（数据库行模型）
struct iMacClipboardItem: Identifiable, Hashable {
    var id: Int64
    var type: iMacClipboardItemType
    /// 主文本：文本内容 / URL / 文件路径列表（换行分隔）/ 颜色 hex
    var text: String?
    /// 富文本数据在二进制仓中的相对路径（RTF）
    var richPath: String?
    /// 图片数据在二进制仓中的相对路径（PNG）
    var imagePath: String?
    /// 内容 hash（SHA256，去重用）
    var contentHash: String
    /// 来源 app bundleID
    var sourceApp: String?
    var copiedAt: Date
    var copyCount: Int
    var pinned: Bool
    /// 图片 OCR 识别文本（WP6 填充）
    var ocrText: String?
    /// 这张图是否识别过（没文字的图识别完 ocr_text 为空串）。没有它，
    /// 同一张图每被重新复制一次都会白跑一遍 OCR
    var ocrAttempted = false
    var sizeBytes: Int64

    /// 搜索用的合并文本
    var searchableText: String {
        [text ?? "", ocrText ?? ""].joined(separator: "\n")
    }
}

/// 卡片预览的纯计算（不依赖视图，便于单测）
enum ClipPreview {
    /// 正文预览最多取这么多字符：卡片 6 行、每行二三十个字，再多也显示不到。
    /// 不截断的话，复制过一段 1MB 的代码/日志，卡片每次重绘（悬停进出、
    /// 选中切换）都要把全文逐字符插一遍零宽空格，单次约 30ms
    static let maxPreviewCharacters = 1000
    /// 悬停提示最多显示这么多字符（其余靠回贴取全文）
    static let maxTooltipCharacters = 500
    /// 缩略图最长边的上限：极端长宽比（长截图）按「铺满卡片」算出来的
    /// 目标边长可以到几千像素，解码后几十 MB，钉死在这个量级
    static let thumbnailCeiling: CGFloat = 2048

    static func preview(of text: String) -> String {
        String(text.prefix(maxPreviewCharacters))
    }

    static func tooltip(of text: String) -> String {
        // 先用字节数粗筛（原生字符串 O(1)）：500 个字符至多 2000 字节，
        // 没超过就不用为了数字符把全文走一遍
        guard text.utf8.count > maxTooltipCharacters * 4 else { return text }
        return String(text.prefix(maxTooltipCharacters)) + "…"
    }

    /// 缩略图最长边取多大，铺满卡片（aspect-fill）时才不用放大：缩略图的
    /// 两条边都得不小于卡片的像素边。只按「卡面长边 × 倍率」出图的话，
    /// 16:9 的截图是 552×310，铺进 552×392 的卡面要放大 1.26 倍，发糊。
    /// 结果不超过原图边长（小图不放大）与 `thumbnailCeiling`。
    static func thumbnailMaxPixelSize(imageWidth w: CGFloat, imageHeight h: CGFloat,
                                      card: CGSize, scale: CGFloat) -> CGFloat {
        // 倍率拿不到时按 Retina 算
        let scale = scale > 0 ? scale : 2
        guard w > 0, h > 0 else { return max(card.width, card.height) * scale }
        let aspect = w / h
        let needWidth = card.width * scale
        let needHeight = card.height * scale
        let needed = aspect >= 1 ? max(needWidth, needHeight * aspect) : max(needHeight, needWidth / aspect)
        // 向上取整：缩略图边长是整数像素，696×391 这种差一像素的还得再放大
        return min(needed.rounded(.up), max(w, h), thumbnailCeiling)
    }
}

/// 采集草稿（读取剪贴板后、入库前的中间形态）
struct ClipboardDraft {
    var type: iMacClipboardItemType
    var text: String
    var imageData: Data?
    var rtfData: Data?
    var contentHash: String
    var sizeBytes: Int64

    static func == (lhs: ClipboardDraft, rhs: ClipboardDraft) -> Bool {
        lhs.contentHash == rhs.contentHash
    }
}

/// 内容 hash（SHA256 hex）
enum ContentHasher {
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func hash(string: String) -> String {
        hash(Data(string.utf8))
    }
}


import SwiftUI

/// 来源 app 图标（从 ClipboardPanelView 移来）
struct ClipboardSourceIcon: View {
    let bundleID: String?
    @State private var icon: NSImage?

    /// bundleID → 图标。卡片带里同一来源的卡片很多，懒加载的卡片滚出
    /// 视野再滚回来 @State 就重置了，不缓存就反复去 LaunchServices 取。
    /// 进缓存前先缩到 40px：NSWorkspace 的图标带着全套表示（最大 1024px），
    /// 原样缓存等于每个来源 app 都常驻一份完整图标（画出来后被 AppKit 解码，
    /// 每个几百 KB），而图标在卡面上只有 13pt——缩完每个 ≈6KB
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app")
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: bundleID) {
            guard let bundleID, !bundleID.isEmpty else { return }
            if let cached = Self.cache.object(forKey: bundleID as NSString) {
                icon = cached
                return
            }
            let loaded = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
                return Self.rasterize(NSWorkspace.shared.icon(forFile: url.path), pixels: 40)
            }.value
            if let loaded {
                Self.cache.setObject(loaded, forKey: bundleID as NSString)
            }
            icon = loaded
        }
    }

    /// 画进固定像素位图再包回 NSImage：缓存不再引用原图全套表示
    nonisolated private static func rasterize(_ image: NSImage, pixels: Int) -> NSImage {
        let size = NSSize(width: pixels, height: pixels)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: size)
        small.addRepresentation(rep)
        return small
    }
}
