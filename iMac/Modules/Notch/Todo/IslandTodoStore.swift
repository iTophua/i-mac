import Defaults
import Foundation

extension Defaults.Keys {
    /// 待办列表的排序方式（对标 NookX「…」菜单里的「排序方式」）
    static let islandTodoSort = Key<IslandTodoSort>("islandTodoSort", default: .smart)
    /// 主页的待办组件里也列出已完成的项目（划掉留着）
    static let islandTodoShowsCompleted = Key<Bool>("islandTodoShowsCompleted", default: true)
}

/// 待办的排序方式（对标 NookX 待办组件「…」菜单里的六种）。「手动排序」就是录入的先后，
/// 现在没有拖动重排
enum IslandTodoSort: String, CaseIterable, Identifiable, Defaults.Serializable {
    case smart
    case created
    case due
    case importance
    case title
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: "智能排序"
        case .created: "创建日期"
        case .due: "截止日期"
        case .importance: "重要程度"
        case .title: "标题"
        case .manual: "手动排序"
        }
    }
}

/// 一条待办。`dueDate` 是哪一天的待办（本地日历的当天零点）；`isImportant` 是重要标记
struct IslandTodoItem: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var title: String
    var dueDate: Date
    var isDone: Bool = false
    var isImportant: Bool = false
    var createdAt: Date = Date()
    var completedAt: Date?
}

extension IslandTodoItem {
    enum CodingKeys: String, CodingKey {
        case id, title, dueDate, isDone, isImportant, createdAt, completedAt
    }

    /// 读的时候缺了哪个字段就用默认值补上：以后给待办加字段，老数据不会整张读不出来
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        dueDate = try container.decodeIfPresent(Date.self, forKey: .dueDate) ?? Date()
        isDone = try container.decodeIfPresent(Bool.self, forKey: .isDone) ?? false
        isImportant = try container.decodeIfPresent(Bool.self, forKey: .isImportant) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        completedAt = try container.decodeIfPresent(Date.self, forKey: .completedAt)
    }
}

// MARK: - 完整页的看板 / 筛选规则

/// 待办完整页的看板分栏（按截止日分，已完成的统一进最后一栏）
enum IslandTodoBoardColumn: String, CaseIterable, Identifiable {
    case overdue, today, tomorrow, thisWeek, later, done

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overdue: "过期"
        case .today: "今天"
        case .tomorrow: "明天"
        case .thisWeek: "本周"
        case .later: "以后"
        case .done: "已完成"
        }
    }
}

/// 待办完整页的筛选条
enum IslandTodoBoardFilter: String, CaseIterable, Identifiable {
    case all, open, done, important, today, thisWeek, overdue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .open: "未完成"
        case .done: "已完成"
        case .important: "重要"
        case .today: "今天"
        case .thisWeek: "本周"
        case .overdue: "过期"
        }
    }
}

/// 待办完整页（看板 / 日历 / 筛选）共用的纯规则：按本地日历日算，自测直接调
enum IslandTodoBoard {
    static func startOfDay(_ date: Date, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: date)
    }

    /// 标签日相对今天的天数：昨天 -1、今天 0、明天 1
    static func dayOffset(of date: Date, from now: Date, calendar: Calendar = .current) -> Int {
        let a = startOfDay(date, calendar: calendar)
        let b = startOfDay(now, calendar: calendar)
        return calendar.dateComponents([.day], from: b, to: a).day ?? 0
    }

    /// 看板分栏：已完成一律进「已完成」，其余按截止日；「本周」是明天之后到第 7 天
    static func column(for item: IslandTodoItem, now: Date = Date(), calendar: Calendar = .current) -> IslandTodoBoardColumn {
        if item.isDone { return .done }
        let offset = dayOffset(of: item.dueDate, from: now, calendar: calendar)
        if offset < 0 { return .overdue }
        if offset == 0 { return .today }
        if offset == 1 { return .tomorrow }
        if offset <= 7 { return .thisWeek }
        return .later
    }

    /// 筛选条：看的是每条待办自己的日期 / 标记
    static func matches(
        _ item: IslandTodoItem,
        filter: IslandTodoBoardFilter,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Bool {
        let offset = dayOffset(of: item.dueDate, from: now, calendar: calendar)
        switch filter {
        case .all:
            return true
        case .open:
            return !item.isDone
        case .done:
            return item.isDone
        case .important:
            return item.isImportant
        case .today:
            return offset == 0
        case .thisWeek:
            return offset >= 0 && offset <= 7
        case .overdue:
            return !item.isDone && offset < 0
        }
    }

    /// 日历格里某一天有几条（含已完成）
    static func items(on day: Date, in items: [IslandTodoItem], calendar: Calendar = .current) -> [IslandTodoItem] {
        let target = startOfDay(day, calendar: calendar)
        return items.filter { startOfDay($0.dueDate, calendar: calendar) == target }
    }
}

/// 岛内待办的数据（对标 NookX 的待办）：本机自己记，不和系统「提醒事项」同步。
/// 是用户的数据不是设置：直接走 UserDefaults 的裸键（不带点），设置页的「重置」不碰它。
/// 只在主线程上改（`@MainActor`），每次改动立刻写盘
@MainActor
final class IslandTodoStore: ObservableObject {
    static let shared = IslandTodoStore()
    /// 存储键（裸键，不带点）
    nonisolated static let storageKey = "islandTodoItems"

    @Published private(set) var items: [IslandTodoItem] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = Self.load(from: defaults)
    }

    // MARK: 读

    /// 某一天的待办：`includesDone` 为假时只留没打勾的；`sort` 是排序方式
    func items(on day: Date, sort: IslandTodoSort, includesDone: Bool) -> [IslandTodoItem] {
        let calendar = Calendar.current
        let target = calendar.startOfDay(for: day)
        let matching = items.filter { item in
            calendar.startOfDay(for: item.dueDate) == target && (includesDone || !item.isDone)
        }
        return sorted(matching, by: sort)
    }

    /// 某一天一共有几项、完成了几项
    func counts(on day: Date) -> (total: Int, done: Int) {
        let calendar = Calendar.current
        let target = calendar.startOfDay(for: day)
        let matching = items.filter { calendar.startOfDay(for: $0.dueDate) == target }
        return (matching.count, matching.filter(\.isDone).count)
    }

    /// 所有已完成的项目数
    var completedCount: Int { items.filter(\.isDone).count }

    /// 按所选排序方式排。打勾的一律排在没打勾的后面（「手动排序」除外——那是录入的先后，不动）
    func sorted(_ list: [IslandTodoItem], by sort: IslandTodoSort) -> [IslandTodoItem] {
        guard sort != .manual else { return list }
        let ordered: [IslandTodoItem]
        switch sort {
        case .smart:
            ordered = list.sorted { lhs, rhs in
                if lhs.isImportant != rhs.isImportant { return lhs.isImportant }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .created:
            ordered = list.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .due:
            ordered = list.sorted { lhs, rhs in
                if lhs.dueDate != rhs.dueDate { return lhs.dueDate < rhs.dueDate }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .importance:
            ordered = list.sorted { lhs, rhs in
                if lhs.isImportant != rhs.isImportant { return lhs.isImportant }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .title:
            ordered = list.sorted { lhs, rhs in
                switch lhs.title.localizedStandardCompare(rhs.title) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame:
                    if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            }
        case .manual:
            ordered = list
        }
        return ordered.filter { !$0.isDone } + ordered.filter(\.isDone)
    }

    // MARK: 改

    /// 加一条：标题去掉首尾空白后是空的就不加。`dueDate` 记成那天零点
    @discardableResult
    func add(title: String, dueDate: Date = Date(), important: Bool = false) -> IslandTodoItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let item = IslandTodoItem(
            title: trimmed,
            dueDate: Calendar.current.startOfDay(for: dueDate),
            isImportant: important
        )
        items.append(item)
        persist()
        return item
    }

    func toggleDone(_ id: UUID, now: Date = Date()) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isDone.toggle()
        items[index].completedAt = items[index].isDone ? now : nil
        persist()
    }

    func setImportant(_ id: UUID, _ important: Bool) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isImportant = important
        persist()
    }

    func remove(_ id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        persist()
    }

    /// 清掉所有已完成的
    func clearCompleted() {
        guard items.contains(where: \.isDone) else { return }
        items.removeAll(where: \.isDone)
        persist()
    }

    // MARK: 存

    private static func load(from defaults: UserDefaults) -> [IslandTodoItem] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([IslandTodoItem].self, from: data) else { return [] }
        return decoded
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

#if DEBUG
extension IslandTodoStore {
    /// 自测：拿一份独立偏好里的空库，走一遍加 / 打勾 / 排序 / 清空 / 重开读回。返回没通过的项（空 = 全过）
    static func debugSelfTest(defaults: UserDefaults) -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        defaults.removeObject(forKey: storageKey)
        let store = IslandTodoStore(defaults: defaults)
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let t0 = Date(timeIntervalSince1970: 1_000)

        // 空白标题不加
        check(store.add(title: "   \n") == nil, "空白标题不该加进去")
        check(store.items.isEmpty, "空白标题加完应该还是空的")

        // 加两条到同一天，一条到明天
        let first = store.add(title: "写周报", dueDate: day)
        let second = store.add(title: "买咖啡豆", dueDate: day, important: true)
        let other = store.add(title: "明天的", dueDate: tomorrow)
        check(first != nil && second != nil && other != nil, "三条正常的待办应该都加得进去")
        check(store.items.count == 3, "加完应该有三条")
        check(store.items(on: day, sort: .smart, includesDone: true).count == 2, "今天应该两条")
        check(store.items(on: day, sort: .manual, includesDone: true).map(\.title).first == "写周报",
              "手动排序应该是录入的先后")
        check(store.items(on: day, sort: .importance, includesDone: true).first?.title == "买咖啡豆",
              "重要程度排序应该把重要的排前面")

        // 打勾：completedAt 记上，且不再出现在「不含已完成」的列表里
        if let first {
            store.toggleDone(first.id, now: t0)
            check(store.items.first(where: { $0.id == first.id })?.isDone == true, "打勾后 isDone 应该是真")
            check(store.items.first(where: { $0.id == first.id })?.completedAt == t0, "打勾后 completedAt 应该记下时刻")
            check(store.items(on: day, sort: .smart, includesDone: false).map(\.id) == [second?.id].compactMap { $0 },
                  "不含已完成时打勾的那条不该出现")
            check(store.items(on: day, sort: .smart, includesDone: true).last?.id == first.id,
                  "智能排序里完成的排最后")
            check(store.counts(on: day).total == 2 && store.counts(on: day).done == 1, "计数应该是 2 条里完成 1 条")
        }

        // 重要标记 / 删除
        if let second {
            store.setImportant(second.id, false)
            check(store.items.first(where: { $0.id == second.id })?.isImportant == false, "重要标记应该能取消")
            store.setImportant(second.id, true)
        }

        // 重开读回
        let reloaded = IslandTodoStore(defaults: defaults)
        check(reloaded.items.count == 3, "重开应该读回三条")
        check(reloaded.items.first(where: { $0.id == first?.id })?.isDone == true, "重开后打勾状态应该还在")

        // 清空已完成
        reloaded.clearCompleted()
        check(reloaded.items.count == 2 && reloaded.completedCount == 0, "清空已完成后应该只剩没打勾的")
        check(reloaded.items(on: day, sort: .smart, includesDone: true).count == 1, "今天应该只剩一条")

        // 删掉一条
        if let other {
            reloaded.remove(other.id)
            check(reloaded.items(on: tomorrow, sort: .smart, includesDone: true).isEmpty, "删掉后明天应该没有待办")
        }
        check(reloaded.items.count == 1, "删完应该只剩一条")

        // 完整页的看板分栏 / 筛选规则
        let boardNow = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func dayItem(_ offset: Int, done: Bool = false, important: Bool = false) -> IslandTodoItem {
            let due = calendar.date(byAdding: .day, value: offset, to: boardNow) ?? boardNow
            return IslandTodoItem(title: "t\(offset)", dueDate: due, isDone: done, isImportant: important)
        }
        check(IslandTodoBoard.column(for: dayItem(-1), now: boardNow) == .overdue, "过期的应该进过期栏")
        check(IslandTodoBoard.column(for: dayItem(0), now: boardNow) == .today, "今天的应该进今天栏")
        check(IslandTodoBoard.column(for: dayItem(1), now: boardNow) == .tomorrow, "明天的应该进明天栏")
        check(IslandTodoBoard.column(for: dayItem(2), now: boardNow) == .thisWeek, "后天应该进本周栏")
        check(IslandTodoBoard.column(for: dayItem(7), now: boardNow) == .thisWeek, "第 7 天应该还在本周栏")
        check(IslandTodoBoard.column(for: dayItem(8), now: boardNow) == .later, "第 8 天应该进以后栏")
        check(IslandTodoBoard.column(for: dayItem(0, done: true), now: boardNow) == .done, "已完成的应统一进已完成栏")
        check(IslandTodoBoard.matches(dayItem(0), filter: .open, now: boardNow), "未完成的应命中未完成筛选")
        check(!IslandTodoBoard.matches(dayItem(0, done: true), filter: .open, now: boardNow), "已完成的不要命中未完成筛选")
        check(IslandTodoBoard.matches(dayItem(0, done: true), filter: .done, now: boardNow), "已完成的应命中已完成筛选")
        check(IslandTodoBoard.matches(dayItem(4, important: true), filter: .important, now: boardNow), "重要的应命中重要筛选")
        check(IslandTodoBoard.matches(dayItem(0), filter: .today, now: boardNow), "今天的应命中今天筛选")
        check(IslandTodoBoard.matches(dayItem(7), filter: .thisWeek, now: boardNow), "第 7 天应命中本周筛选")
        check(!IslandTodoBoard.matches(dayItem(8), filter: .thisWeek, now: boardNow), "第 8 天不应命中本周筛选")
        check(IslandTodoBoard.matches(dayItem(-2, done: false), filter: .overdue, now: boardNow), "过期未完成应命中过期筛选")
        check(!IslandTodoBoard.matches(dayItem(-2, done: true), filter: .overdue, now: boardNow), "过期已完成不应命中过期筛选")
        check(IslandTodoBoard.items(on: boardNow, in: [dayItem(0), dayItem(1), dayItem(0, done: true)], calendar: calendar).count == 2,
              "日历格应按日期取当天所有待办")

        defaults.removeObject(forKey: storageKey)
        return failures
    }
}
#endif
