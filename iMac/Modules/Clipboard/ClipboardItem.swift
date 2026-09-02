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
    var sizeBytes: Int64

    /// 搜索用的合并文本
    var searchableText: String {
        [text ?? "", ocrText ?? ""].joined(separator: "\n")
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
            let loaded = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
                return NSWorkspace.shared.icon(forFile: url.path)
            }.value
            icon = loaded
        }
    }

    private var bundleId: String { bundleID ?? "" }
}
