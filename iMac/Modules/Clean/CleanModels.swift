import Foundation

/// 清洁类别
enum CleanCategory: String, CaseIterable, Identifiable, Codable {
    case systemJunk = "系统垃圾"
    case sandboxCaches = "沙盒缓存"
    case devJunk = "开发垃圾"
    case trash = "废纸篓"
    case largeFiles = "大文件"
    case leftovers = "应用残留"
    case unusedApps = "未用应用"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .systemJunk: return "folder.badge.gearshape"
        case .sandboxCaches: return "shippingbox"
        case .devJunk: return "hammer"
        case .trash: return "trash"
        case .largeFiles: return "internaldrive"
        case .leftovers: return "archivebox"
        case .unusedApps: return "clock.arrow.circlepath"
        }
    }

    var summary: String {
        switch self {
        case .systemJunk: return "应用缓存与日志"
        case .sandboxCaches: return "App Store 应用的沙盒缓存"
        case .devJunk: return "Xcode、Homebrew、npm 等开发缓存"
        case .trash: return "废纸篓当前占用"
        case .largeFiles: return "超过 100MB 的文件"
        case .leftovers: return "已卸载应用留在本机的数据"
        case .unusedApps: return "长期未使用的应用（跳转卸载）"
        }
    }

    /// 该类别是否允许直接清理（未用应用只能跳转卸载页处理）
    var isCleanable: Bool { self != .unusedApps }
}

/// 清理风险分级：safe = 可自动重建的缓存/日志，默认勾选；
/// caution = 涉及用户数据或不可自动重建，默认不勾选
enum CleanRisk: Int, Comparable, Codable {
    case safe = 0
    case caution = 1

    static func < (lhs: CleanRisk, rhs: CleanRisk) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String { self == .safe ? "安全" : "谨慎" }
}

/// 单条扫描结果
struct CleanFinding: Identifiable, Hashable, Codable {
    let id = UUID()
    let category: CleanCategory
    /// 显示名称（目录/文件名）
    let title: String
    let path: String
    let sizeBytes: Int64
    var risk: CleanRisk = .safe
    /// 所属应用正在运行（缓存清理建议延后；不进入默认勾选）
    var isRunningApp: Bool = false
    /// 文件/目录的修改或最近使用时间（大文件、未用应用展示用）
    var modifiedAt: Date?
    /// 聚合条目的实际删除目标（如旧运行时模拟器：按设备目录逐个删，而非整个 Devices 目录）
    var extraPaths: [String] = []

    var isTrashItem: Bool { category == .trash }

    /// id 运行时生成，不参与序列化（缓存恢复时新生成）
    private enum CodingKeys: String, CodingKey {
        case category, title, path, sizeBytes, risk, isRunningApp, modifiedAt, extraPaths
    }
}

/// 清理执行结果
struct CleanResult {
    var deletedCount = 0
    var failedCount = 0
    var freedBytes: Int64 = 0
}

// MARK: - 清理历史（累计统计与信任感）

struct CleanHistoryRecord: Codable, Identifiable, Equatable {
    var id: Date { date }
    let date: Date
    let freedBytes: Int64
    let deletedCount: Int
    let failedCount: Int
    /// true = 每周自动清理产生
    let isAuto: Bool
    /// 类别 → 释放字节（展示分布用）
    let breakdown: [String: Int64]
}

@MainActor
final class CleanHistoryStore: ObservableObject {
    static let shared = CleanHistoryStore()

    private static let storageKey = "clean.history"
    private static let maxRecords = 100

    @Published private(set) var records: [CleanHistoryRecord] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([CleanHistoryRecord].self, from: data) {
            records = decoded
        }
    }

    func record(_ entry: CleanHistoryRecord) {
        records.insert(entry, at: 0)
        if records.count > Self.maxRecords {
            records.removeLast(records.count - Self.maxRecords)
        }
        persist()
    }

    var totalFreedBytes: Int64 { records.reduce(0) { $0 + $1.freedBytes } }
    var totalCount: Int { records.count }
    var lastRecord: CleanHistoryRecord? { records.first }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - 用户排除清单（扫描时跳过匹配的目录/文件）

@MainActor
final class CleanExclusionsStore: ObservableObject {
    static let shared = CleanExclusionsStore()

    private static let storageKey = "clean.exclusions"

    /// 内置排除：自身数据目录（历史遗留，不可删）。按 bundleID 再加一条——
    /// 容器 / 缓存 / 脚本目录是按 bundleID 命名的，光有名字那一条罩不住
    static let defaults: [String] = ["iMac", (Bundle.main.bundleIdentifier ?? "").lowercased()]

    func isBuiltIn(_ entry: String) -> Bool {
        Self.defaults.contains(entry)
    }

    @Published private(set) var items: [String] = CleanExclusionsStore.defaults

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.storageKey)
        if let saved { items = saved }
    }

    func add(_ entry: String) {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !items.contains(trimmed) else { return }
        items.append(trimmed)
        persist()
    }

    func remove(_ entry: String) {
        guard !isBuiltIn(entry) else { return }
        items.removeAll { $0 == entry }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(items, forKey: Self.storageKey)
    }
}
