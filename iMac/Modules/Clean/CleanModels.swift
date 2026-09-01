import Foundation

/// 清洁类别
enum CleanCategory: String, CaseIterable, Identifiable {
    case systemJunk = "系统垃圾"
    case devJunk = "开发垃圾"
    case trash = "废纸篓"
    case largeFiles = "大文件"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .systemJunk: return "folder.badge.gearshape"
        case .devJunk: return "hammer"
        case .trash: return "trash"
        case .largeFiles: return "internaldrive"
        }
    }

    var summary: String {
        switch self {
        case .systemJunk: return "应用缓存与日志"
        case .devJunk: return "Xcode、Homebrew、npm 等开发缓存"
        case .trash: return "废纸篓当前占用"
        case .largeFiles: return "超过 100MB 的文件"
        }
    }
}

/// 单条扫描结果
struct CleanFinding: Identifiable, Hashable {
    let id = UUID()
    let category: CleanCategory
    /// 显示名称（目录/文件名）
    let title: String
    let path: String
    let sizeBytes: Int64

    var isTrashItem: Bool { category == .trash }
}

/// 清理执行结果
struct CleanResult {
    var deletedCount = 0
    var failedCount = 0
    var freedBytes: Int64 = 0
}
