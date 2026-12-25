import AppIntents
import Combine
import Defaults
import Foundation
import SwiftUI

extension Defaults.Keys {
    /// 实时活动开放接口（`imac://live/start|update|end` 与快捷指令动作）的总开关
    static let islandLiveActivityEnabled = Key<Bool>("islandLiveActivityEnabled", default: true)
}

// MARK: - 颜色

/// 开放接口能选的颜色（和 NookX 的 8 种一样：粉 / 蓝 / 薄荷 / 琥珀 / 紫 / 红 / 绿 / 白）。
/// 同时当快捷指令动作的参数枚举用（`AppEnum`）
enum IslandLiveActivityColor: String, CaseIterable, Codable, Equatable, Sendable, AppEnum {
    case pink
    case blue
    case mint
    case amber
    case purple
    case red
    case green
    case white

    var title: String {
        switch self {
        case .pink: return "粉"
        case .blue: return "蓝"
        case .mint: return "薄荷"
        case .amber: return "琥珀"
        case .purple: return "紫"
        case .red: return "红"
        case .green: return "绿"
        case .white: return "白"
        }
    }

    /// 岛是纯黑的底，用饱和度不高的亮色
    var tint: Color {
        switch self {
        case .pink: return Color(red: 1.0, green: 0.48, blue: 0.65)
        case .blue: return Color(red: 0.42, green: 0.68, blue: 1.0)
        case .mint: return Color(red: 0.38, green: 0.86, blue: 0.70)
        case .amber: return Color(red: 1.0, green: 0.76, blue: 0.30)
        case .purple: return Color(red: 0.72, green: 0.60, blue: 1.0)
        case .red: return Color(red: 1.0, green: 0.42, blue: 0.42)
        case .green: return Color(red: 0.42, green: 0.85, blue: 0.50)
        case .white: return Color(white: 0.92)
        }
    }

    /// 链接里的颜色名：英文键（pink…）和中文（粉…）都认，不分大小写；认不出是 nil
    static func named(_ raw: String) -> IslandLiveActivityColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = IslandLiveActivityColor(rawValue: trimmed) { return exact }
        return allCases.first { $0.title.lowercased() == trimmed }
    }

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "实时活动颜色"

    static var caseDisplayRepresentations: [IslandLiveActivityColor: DisplayRepresentation] = [
        .pink: DisplayRepresentation(title: "粉"),
        .blue: DisplayRepresentation(title: "蓝"),
        .mint: DisplayRepresentation(title: "薄荷"),
        .amber: DisplayRepresentation(title: "琥珀"),
        .purple: DisplayRepresentation(title: "紫"),
        .red: DisplayRepresentation(title: "红"),
        .green: DisplayRepresentation(title: "绿"),
        .white: DisplayRepresentation(title: "白"),
    ]
}

// MARK: - 一条实时活动

/// 外面传进来的一条实时活动（标题、说明、进度、倒计时、右侧文字、颜色）。
/// 只显示传进来的文字和数字，不执行任何东西；只在内存里，重启 / 关掉灵动岛就没了
struct IslandLiveActivity: Equatable, Identifiable {
    /// 标识（链接参数 `identifier`，默认 `default`）：同一个标识再开始一次会替换原来那条
    let identifier: String
    var title: String
    /// 说明：悬停时显示的那一行（没有进度 / 倒计时 / 右侧文字时也顶到右侧显示）
    var detail: String
    /// 进度 0…1；nil 是不显示进度
    var progress: Double?
    /// 右侧文字：给了就优先放右侧
    var value: String
    var color: IslandLiveActivityColor
    /// 倒计时的结束时刻（开始 / 更新时给了 `seconds` 就按当时往后算）
    var deadline: Date?
    /// 这次倒计时一开始给了多少秒（钳到上限之后的值）。右侧占位字按它定，不按剩余时间——
    /// 倒计时越过一小时那一刻不会换占位字、翅膀不抖
    var countdownTotal: TimeInterval?
    var startedAt: Date
    var updatedAt: Date

    var id: String { identifier }

    /// 还剩几秒；没有倒计时是 nil
    func remaining(at now: Date) -> TimeInterval? {
        guard let deadline else { return nil }
        return max(0, deadline.timeIntervalSince(now))
    }

    /// 倒计时到点了（到点自动收起，不留一条 0:00 常驻）
    func isExpired(at now: Date) -> Bool {
        guard let deadline else { return false }
        return deadline <= now
    }

    var hasCountdown: Bool { deadline != nil }

    /// 左侧翅膀的图标：倒计时用计时器、进度用柱状图、只有一行字用闪电
    var symbolName: String {
        if hasCountdown { return "timer" }
        if progress != nil { return "chart.bar.fill" }
        return "bolt.fill"
    }

    /// 右侧翅膀显示什么（nil = 右侧不长）。优先级：右侧文字 > 倒计时 > 进度 > 说明
    func trailing(at now: Date) -> (text: String, symbolName: String, reserveText: String?)? {
        if !value.isEmpty {
            return (value, "info.circle", nil)
        }
        if let remaining = remaining(at: now) {
            // 会变的数字按最宽的样子垫着，翅膀不抖；按开始给定的总时长选宽度，不随剩余时间变
            return (IslandLiveActivityFormat.countdown(remaining), "clock", countdownReserve)
        }
        if let progress {
            return (IslandLiveActivityFormat.percent(progress), "chart.bar.fill", "100%")
        }
        if !detail.isEmpty {
            return (detail, "info.circle", nil)
        }
        return nil
    }

    /// 悬停时两边翅膀显示的那一行：说明、进度、还剩多久，以及后面还排着几条
    func hoverDetail(at now: Date, others: Int) -> String {
        var parts: [String] = []
        if !detail.isEmpty { parts.append(detail) }
        if let progress { parts.append("进度 \(IslandLiveActivityFormat.percent(progress))") }
        if let remaining = remaining(at: now) {
            parts.append("还剩 \(IslandLiveActivityFormat.countdown(remaining))")
        }
        if others > 0 { parts.append("另有 \(others) 个进行中") }
        return parts.isEmpty ? title : parts.joined(separator: " · ")
    }

    /// 倒计时右侧的占位字：不到 1 小时 `88:88`，1–10 小时 `8:88:88`，10 小时以上 `888:88:88`（最长 7 天）
    var countdownReserve: String? {
        guard let total = countdownTotal else { return nil }
        if total >= 10 * 3600 { return "888:88:88" }
        if total >= 3600 { return "8:88:88" }
        return "88:88"
    }
}

/// 翅膀上用的数字写法
enum IslandLiveActivityFormat {
    /// 0.4 → 40%（用整数拼，不经过 locale：小数逗号的语言里也不会变成 0,4）
    static func percent(_ progress: Double) -> String {
        guard progress.isFinite else { return "0%" }
        let value = Int((min(max(progress, 0), 1) * 100).rounded())
        return "\(value)%"
    }

    /// 秒数 → 倒计时：59 → 0:59，90 → 1:30，3661 → 1:01:01。
    /// 非有限数按 0 算、超大的数钳在 99 天以内（`Int(Double)` 超出范围会崩）
    static func countdown(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(min(max(seconds, 0), 99 * 24 * 3600).rounded(.up))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - 中心

/// 倒计时的拍子单独一个对象：设置页只关心「有没有 / 是哪几条」，不该每 0.5 秒跟着重画；
/// 只有 `IslandWings` 订阅它刷新两侧的文字
@MainActor
final class IslandLiveActivityTicker: ObservableObject {
    @Published var tick = Date()
}

/// 实时活动开放接口的中心（对标 NookX 的 `nookx://live/start|update|end` + 同名快捷指令动作）：
/// 收外面传进来的实时活动，交给 `IslandWings` 画在收起态的两侧（优先级在番茄钟之后、歌词 / 常驻图标之前）。
/// 同一时刻只显示最近开始的一条；别的还在后面排着（悬停的详情里写「另有 N 个进行中」），前一条结束就轮到它。
/// 倒计时在中心里按 0.5 秒一拍走，到点自动收起；在内存里，不写偏好
@MainActor
final class IslandLiveActivityCenter: ObservableObject {
    static let shared = IslandLiveActivityCenter()

    /// 倒计时最长认 7 天：再大的秒数钳到这里（也免得 `Int(Double)` 溢出）
    static let maximumCountdown: TimeInterval = 7 * 24 * 3600

    /// 这个链接是不是实时活动开放接口（`imac://live/...`，也认没有主机名的 `imac:///live/...`）
    nonisolated static func isLiveActivityURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "imac" else { return false }
        if let host = url.host?.lowercased(), !host.isEmpty { return host == "live" }
        let path = url.pathComponents.filter { $0 != "/" }
        return path.first?.lowercased() == "live"
    }

    /// 进行中的实时活动（先开始的在前；显示最后一条）
    @Published private(set) var activities: [IslandLiveActivity] = []
    /// 有倒计时在走时每 0.5 秒跳一下（`IslandWings` 订阅它刷新两侧的文字）
    let ticker = IslandLiveActivityTicker()

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    /// 读开关 / 模块状态的地方（自测用一份隔开的偏好和「不看模块」）
    private let defaults: UserDefaults
    private let checksModule: Bool
    private let drivesTimer: Bool

    init(defaults: UserDefaults = .standard, checksModule: Bool = true, drivesTimer: Bool = true) {
        self.defaults = defaults
        self.checksModule = checksModule
        self.drivesTimer = drivesTimer
        guard drivesTimer else { return }
        // 关掉「快捷指令与链接」时把正在显示的一并收走、停表；再打开时如果还有带倒计时的接着走
        Defaults.publisher(.islandLiveActivityEnabled, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if change.newValue {
                        self.syncTimer()
                    } else {
                        self.endAll()
                    }
                }
            }
            .store(in: &cancellables)
    }

    deinit {
        timer?.invalidate()
    }

    // MARK: 读

    private var settingEnabled: Bool {
        defaults.object(forKey: Defaults.Keys.islandLiveActivityEnabled.name) as? Bool
            ?? Defaults.Keys.islandLiveActivityEnabled.defaultValue
    }

    private var moduleEnabled: Bool {
        checksModule ? ModuleRegistry.shared.isEnabled(NotchModule.shared.id) : true
    }

    /// 开关开着、灵动岛模块也开着
    var isEnabled: Bool { settingEnabled && moduleEnabled }

    /// 开关关着（单独拎出来：快捷指令报错时说清是没开开关还是没开模块）
    var isSettingEnabled: Bool { settingEnabled }
    var isModuleEnabled: Bool { moduleEnabled }

    /// 最近开始的那一条（收起态两侧显示它）；没有就是 nil
    var displayActivity: IslandLiveActivity? { activities.last }

    /// 收起态的窗口要不要为它留宽：开着且有一条在显示
    var hasVisibleActivity: Bool { isEnabled && !activities.isEmpty }

    // MARK: 开始 / 更新 / 结束

    /// 开始一条。同一个标识再开始一次会替换原来那条（挪到最新，颜色 / 进度 / 倒计时都按这次传入的算）。
    /// 标题空白、总开关关着、灵动岛模块没开时不收，返回 false
    @discardableResult
    func start(
        identifier: String = "default",
        title: String,
        detail: String? = nil,
        progress: Double? = nil,
        seconds: TimeInterval? = nil,
        value: String? = nil,
        color: IslandLiveActivityColor? = nil,
        now: Date = Date()
    ) -> Bool {
        guard isEnabled else { return false }
        let key = Self.normalizedIdentifier(identifier)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        let countdown = Self.clampedCountdown(seconds)
        let activity = IslandLiveActivity(
            identifier: key,
            title: trimmedTitle,
            detail: detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            progress: Self.clampedProgress(progress),
            value: value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            color: color ?? .pink,
            deadline: countdown.map { now.addingTimeInterval($0) },
            countdownTotal: countdown,
            startedAt: now,
            updatedAt: now
        )
        var updated = activities.filter { $0.identifier != key }
        updated.append(activity)
        activities = updated
        syncTimer()
        return true
    }

    /// 更新一条已经开始的：只改传了的那几项（nil = 不动）。标识不存在、总开关关着时不做什么，返回 false。
    /// `seconds` 传 0 或负数 = 取消倒计时
    @discardableResult
    func update(
        identifier: String = "default",
        title: String? = nil,
        detail: String? = nil,
        progress: Double? = nil,
        seconds: TimeInterval? = nil,
        value: String? = nil,
        now: Date = Date()
    ) -> Bool {
        guard isEnabled else { return false }
        let key = Self.normalizedIdentifier(identifier)
        guard let index = activities.firstIndex(where: { $0.identifier == key }) else { return false }
        var activity = activities[index]
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { activity.title = trimmed }
        }
        if let detail {
            activity.detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let progress, let clamped = Self.clampedProgress(progress) {
            activity.progress = clamped
        }
        if let seconds {
            let countdown = Self.clampedCountdown(seconds)
            activity.countdownTotal = countdown
            activity.deadline = countdown.map { now.addingTimeInterval($0) }
        }
        if let value {
            activity.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        activity.updatedAt = now
        var updated = activities
        updated[index] = activity
        activities = updated
        syncTimer()
        return true
    }

    /// 结束一条。没有这个标识时返回 false
    @discardableResult
    func end(identifier: String = "default") -> Bool {
        let key = Self.normalizedIdentifier(identifier)
        guard activities.contains(where: { $0.identifier == key }) else { return false }
        activities.removeAll { $0.identifier == key }
        syncTimer()
        return true
    }

    /// 全部收起（关掉灵动岛 / 关掉开关 / 自测清场）
    func endAll() {
        stopTimer()
        if !activities.isEmpty { activities.removeAll() }
    }

    private static func normalizedIdentifier(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "default" : trimmed
    }

    private static func clampedProgress(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite else { return nil }
        return min(max(raw, 0), 1)
    }

    /// `seconds` 是 nil / 0 / 负数 / 非有限数 → 没有倒计时；正数钳到 7 天以内
    private static func clampedCountdown(_ seconds: TimeInterval?) -> TimeInterval? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        return min(seconds, maximumCountdown)
    }

    // MARK: 倒计时

    private func syncTimer() {
        let needsTimer = drivesTimer && isEnabled && activities.contains { $0.hasCountdown }
        if needsTimer {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tickFired() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            stopTimer()
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tickFired() {
        let now = Date()
        removeExpired(at: now)
        ticker.tick = now
        syncTimer()
    }

    /// 把到点的倒计时收走（自测直接拿时刻喂它）
    func removeExpired(at now: Date) {
        let expired = activities.filter { $0.isExpired(at: now) }.map(\.identifier)
        if !expired.isEmpty {
            activities.removeAll { expired.contains($0.identifier) }
        }
        syncTimer()
    }

    // MARK: 链接

    /// `imac://live/start|update|end?…`（没有主机名的 `imac:///live/start` 也认）。
    /// 参数名同时认英文（NookX 的写法）和中文；认不出 / 缺标题 / 开关关着时返回 false，静默不做
    @discardableResult
    func handle(url: URL, now: Date = Date()) -> Bool {
        guard Self.isLiveActivityURL(url) else { return false }
        let path = url.pathComponents.filter { $0 != "/" }
        let action: String
        if let host = url.host?.lowercased(), !host.isEmpty {
            action = path.first?.lowercased() ?? ""
        } else {
            action = path.dropFirst().first?.lowercased() ?? ""
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let raw = components?.percentEncodedQuery {
            // 手写的 `title=Hello+World` 里 `+` 当空格；`%2B` 仍是加号
            components?.percentEncodedQuery = raw.replacingOccurrences(of: "+", with: "%20")
        }
        let items = components?.queryItems ?? []
        func query(_ names: String...) -> String? {
            for name in names {
                if let item = items.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    return item.value
                }
            }
            return nil
        }
        func number(_ names: String...) -> Double? {
            for name in names {
                if let raw = query(name)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let value = Double(raw), value.isFinite {
                    return value
                }
            }
            return nil
        }

        let identifier = query("identifier", "id", "标识") ?? "default"
        let title = query("title", "标题")
        let detail = query("detail", "说明", "详情")
        let progress = number("progress", "进度")
        let seconds = number("seconds", "countdown", "倒计时", "倒计时秒数")
        let value = query("value", "右侧文字")
        let color = query("color", "颜色").flatMap(IslandLiveActivityColor.named)

        switch action {
        case "start":
            guard let title else { return false }
            return start(identifier: identifier, title: title, detail: detail, progress: progress,
                         seconds: seconds, value: value, color: color, now: now)
        case "update":
            return update(identifier: identifier, title: title, detail: detail, progress: progress,
                          seconds: seconds, value: value, now: now)
        case "end":
            if let all = query("all", "全部"), all == "1" || all.lowercased() == "true" {
                endAll()
                return true
            }
            return end(identifier: identifier)
        default:
            return false
        }
    }

    // MARK: 快捷指令动作用

    /// 快捷指令「开始实时活动」：标题空着 / 开关或模块关着时抛给快捷指令看（那边会显示这句）
    func startFromIntent(
        identifier: String,
        title: String,
        detail: String?,
        progress: Double?,
        seconds: Int?,
        value: String?,
        color: IslandLiveActivityColor
    ) throws {
        try checkEnabledForIntent()
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IslandLiveActivityIntentError.emptyTitle
        }
        start(identifier: identifier, title: title, detail: detail, progress: progress,
              seconds: seconds.map { TimeInterval($0) }, value: value, color: color)
    }

    /// 快捷指令「更新实时活动」：标识不存在时抛错（不然快捷指令以为改成了）
    func updateFromIntent(
        identifier: String,
        progress: Double?,
        seconds: Int?,
        title: String?,
        detail: String?,
        value: String?
    ) throws {
        try checkEnabledForIntent()
        let updated = update(identifier: identifier, title: title, detail: detail, progress: progress,
                             seconds: seconds.map { TimeInterval($0) }, value: value)
        guard updated else { throw IslandLiveActivityIntentError.notFound }
    }

    /// 快捷指令「结束实时活动」：没有这个标识时不报错（可能已经倒计时结束自动收走了）
    func endFromIntent(identifier: String) throws {
        try checkEnabledForIntent()
        end(identifier: identifier)
    }

    private func checkEnabledForIntent() throws {
        guard settingEnabled else { throw IslandLiveActivityIntentError.disabled }
        guard moduleEnabled else { throw IslandLiveActivityIntentError.moduleDisabled }
    }
}

/// 快捷指令动作会显示的错误（`LocalizedError` 给普通调用看，`CustomLocalizedStringResourceConvertible`
/// 给快捷指令 App 显示）
enum IslandLiveActivityIntentError: LocalizedError, CustomLocalizedStringResourceConvertible, Equatable {
    case disabled
    case moduleDisabled
    case emptyTitle
    case notFound

    var errorDescription: String? {
        switch self {
        case .disabled: return "请先在 iMac「灵动岛 › 实时活动」里打开「快捷指令与链接」"
        case .moduleDisabled: return "请先在 iMac 设置里打开「灵动岛」模块"
        case .emptyTitle: return "标题不能为空"
        case .notFound: return "没有找到这个标识的实时活动"
        }
    }

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .disabled: return "请先在 iMac「灵动岛 › 实时活动」里打开「快捷指令与链接」"
        case .moduleDisabled: return "请先在 iMac 设置里打开「灵动岛」模块"
        case .emptyTitle: return "标题不能为空"
        case .notFound: return "没有找到这个标识的实时活动"
        }
    }
}

#if DEBUG
extension IslandLiveActivityCenter {
    /// 自测：拿隔开的空偏好走一遍开始 / 替换 / 更新 / 链接 / 倒计时到点 / 结束（不启动定时器）。
    /// 返回没通过的项，空数组是全过。入口见 DebugCommandBridge 的 notch.live name=selftest
    static func debugSelfTest(defaults: UserDefaults) -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        defaults.removeObject(forKey: Defaults.Keys.islandLiveActivityEnabled.name)
        let center = IslandLiveActivityCenter(defaults: defaults, checksModule: false, drivesTimer: false)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // 开始、进度钳制、默认标识 / 默认颜色
        check(center.start(title: "构建", progress: 0.4, now: t0), "正常的开始应该收下")
        check(center.activities.count == 1, "开始后应该有一条")
        check(center.displayActivity?.identifier == "default", "没给标识时应该叫 default")
        check(center.displayActivity?.title == "构建", "标题应该是「构建」")
        check(center.displayActivity?.progress == 0.4, "进度应该是 0.4")
        check(center.displayActivity?.color == .pink, "没给颜色时默认是粉")
        check(center.displayActivity?.symbolName == "chart.bar.fill", "带进度时左侧图标是柱状图")
        check(center.displayActivity?.trailing(at: t0)?.text == "40%", "进度 0.4 右侧应该写 40%")

        // 空白标题不收
        check(!center.start(title: "  \n", now: t0), "空白标题不该收")
        check(center.activities.count == 1, "空白标题之后条数不变")

        // 同一标识再开始即替换
        check(center.start(title: "部署", detail: "正在上传", now: t0), "替换同标识应该收下")
        check(center.activities.count == 1, "同一标识再开始应该只有一条")
        check(center.displayActivity?.title == "部署", "替换后标题应该是新的")
        check(center.displayActivity?.progress == nil, "替换后没传的进度不该留着")
        check(center.displayActivity?.trailing(at: t0)?.text == "正在上传", "只有说明时右侧放说明")

        // 倒计时 + 右侧文字 + 颜色
        let t1 = t0.addingTimeInterval(10)
        check(center.start(identifier: "deploy", title: "下载", detail: "安装包", progress: 0.2,
                           seconds: 90, value: "进行中", color: .mint, now: t1),
              "带倒计时的一条应该收下")
        check(center.activities.count == 2, "第二个标识应该排在后面")
        let second = center.displayActivity
        check(second?.deadline == t1.addingTimeInterval(90), "倒计时的结束时刻应该是开始加 90 秒")
        check(second?.color == .mint, "颜色应该是薄荷")
        check(second?.trailing(at: t1)?.text == "进行中", "给了右侧文字时优先放右侧文字")
        check(second?.trailing(at: t1)?.symbolName == "info.circle", "右侧文字配 info 图标")
        check(second?.hoverDetail(at: t1, others: 1) == "安装包 · 进度 20% · 还剩 1:30 · 另有 1 个进行中",
              "悬停详情应该把说明、进度、倒计时和另外几条都写上")
        check(second?.hoverDetail(at: t1, others: 0) == "安装包 · 进度 20% · 还剩 1:30",
              "只有一条时不该提「另有」")

        // 只给秒数时右侧是倒计时，按最宽的占位字垫着
        check(center.start(identifier: "timer", title: "煮面", seconds: 60, now: t1), "只有倒计时的一条应该收下")
        check(center.displayActivity?.trailing(at: t1)?.text == "1:00", "60 秒应该是 1:00")
        check(center.displayActivity?.trailing(at: t1)?.reserveText == "88:88", "一小时以内的倒计时按 88:88 垫宽")
        check(IslandLiveActivityFormat.countdown(3661) == "1:01:01", "超过一小时应该写成 1:01:01")
        check(IslandLiveActivityFormat.countdown(0) == "0:00", "零秒应该是 0:00")
        check(IslandLiveActivityFormat.countdown(.infinity) == "0:00", "非有限秒数不该崩")
        check(IslandLiveActivityFormat.percent(1.7) == "100%", "超过 1 的进度按 100% 算")
        check(IslandLiveActivityFormat.percent(.nan) == "0%", "非有限进度不该崩")
        check(center.start(identifier: "hour", title: "炖汤", seconds: 7200, now: t1), "两小时倒计时应该收下")
        check(center.displayActivity?.trailing(at: t1)?.reserveText == "8:88:88", "一小时以上的倒计时按 8:88:88 垫宽")
        // 越过一小时那一刻占位字不换（按开始给的总时长定，不按剩余时间）
        check(center.displayActivity?.trailing(at: t1.addingTimeInterval(4000))?.reserveText == "8:88:88",
              "倒计时剩不到一小时时占位字不该换")
        check(center.displayActivity?.trailing(at: t1.addingTimeInterval(4000))?.text == "53:20",
              "两小时倒计时走了 4000 秒还剩 53:20")
        // 巨量秒数钳到 7 天，不崩
        check(center.start(identifier: "huge", title: "超长", seconds: 1e20, now: t1), "超大秒数应该收下")
        check(center.displayActivity?.deadline == t1.addingTimeInterval(IslandLiveActivityCenter.maximumCountdown),
              "超大秒数应该钳到上限")
        check(center.displayActivity?.trailing(at: t1)?.text == "168:00:00", "七天应该写成 168:00:00")
        check(center.displayActivity?.trailing(at: t1)?.reserveText == "888:88:88", "十天以上的倒计时按 888:88:88 垫宽")

        // 更新：只改传了的那几项
        check(center.update(identifier: "deploy", progress: 0.75, value: "75%", now: t1.addingTimeInterval(5)),
              "更新存在的标识应该成功")
        let updated = center.activities.first { $0.identifier == "deploy" }
        check(updated?.title == "下载" && updated?.detail == "安装包", "更新没传的标题和说明不该变")
        check(updated?.progress == 0.75 && updated?.value == "75%", "更新应该改掉进度和右侧文字")
        check(updated?.deadline == t1.addingTimeInterval(90), "更新没传秒数时倒计时不该变")
        check(!center.update(identifier: "nope", progress: 0.5), "更新不存在的标识应该返回 false")
        check(center.update(identifier: "deploy", progress: 0.5, now: t1.addingTimeInterval(6))
                && center.activities.first { $0.identifier == "deploy" }?.progress == 0.5,
              "只改进度应该生效")

        // 链接：开始 / 更新 / 结束 + 中文参数名
        let startURL = URL(string: "imac://live/start?title=%E6%9E%84%E5%BB%BA&progress=0.4&detail=%E6%AD%A3%E5%9C%A8%E6%89%93%E5%8C%85&color=blue&identifier=build")!
        check(center.handle(url: startURL, now: t1), "链接开始应该收下")
        let built = center.activities.first { $0.identifier == "build" }
        check(built?.title == "构建" && built?.progress == 0.4 && built?.detail == "正在打包" && built?.color == .blue,
              "链接参数应该解对")
        let updateURL = URL(string: "imac://live/update?identifier=build&progress=0.8&value=%E5%BF%AB%E5%AE%8C%E4%BA%86")!
        check(center.handle(url: updateURL, now: t1.addingTimeInterval(7)), "链接更新应该成功")
        check(center.activities.first { $0.identifier == "build" }?.progress == 0.8, "链接更新应该改进度")
        check(center.activities.first { $0.identifier == "build" }?.value == "快完了", "链接更新应该改右侧文字")
        let chineseURL = URL(string: "imac://live/start?%E6%A0%87%E9%A2%98=%E4%B8%AD%E6%96%87&%E8%BF%9B%E5%BA%A6=0.5&%E8%AF%B4%E6%98%8E=%E8%AF%B4%E6%98%8E%E6%96%87%E5%AD%97&%E9%A2%9C%E8%89%B2=%E7%BB%BF&%E6%A0%87%E8%AF%86=cn")!
        check(center.handle(url: chineseURL, now: t1), "中文参数名的链接应该收下")
        let cn = center.activities.first { $0.identifier == "cn" }
        check(cn?.title == "中文" && cn?.progress == 0.5 && cn?.detail == "说明文字" && cn?.color == .green,
              "中文参数名应该解对")
        let endURL = URL(string: "imac://live/end?identifier=cn")!
        check(center.handle(url: endURL, now: t1), "链接结束应该成功")
        check(!center.activities.contains { $0.identifier == "cn" }, "链接结束之后不该还在")
        check(center.handle(url: URL(string: "imac:///live/start?identifier=hostless&title=hostless")!, now: t1),
              "没有主机名的链接也该认")
        check(center.activities.contains { $0.identifier == "hostless" }, "没有主机名的开始应该收下")
        check(center.handle(url: URL(string: "imac://live/start?identifier=plus&title=Hello+World")!, now: t1),
              "带加号的链接应该收下")
        check(center.activities.first { $0.identifier == "plus" }?.title == "Hello World",
              "查询里的加号应该当空格")
        check(!center.handle(url: URL(string: "imac://live/start?progress=0.3")!, now: t1), "缺标题的链接不该收")
        check(!center.handle(url: URL(string: "imac://other/start?title=x")!, now: t1), "别的主机不该管")
        check(IslandLiveActivityCenter.isLiveActivityURL(URL(string: "imac://live/end")!), "live 链接认得出")
        check(!IslandLiveActivityCenter.isLiveActivityURL(URL(string: "imac://settings-open?module=notch")!),
              "别的深链不该当实时活动")

        // 快捷指令动作的报错
        do {
            try center.updateFromIntent(identifier: "nope", progress: 0.5, seconds: nil,
                                        title: nil, detail: nil, value: nil)
            check(false, "更新不存在的标识应该抛错")
        } catch {
            check((error as? IslandLiveActivityIntentError) == .notFound, "更新不存在的标识应该抛 notFound")
        }
        do {
            try center.startFromIntent(identifier: "intent", title: "从快捷指令来", detail: nil,
                                       progress: 0.3, seconds: 30, value: nil, color: .mint)
            check(center.activities.contains { $0.identifier == "intent" }, "快捷指令开始应该收下")
        } catch {
            check(false, "快捷指令开始不该抛错：\(error)")
        }
        // 它是按真实钟起的倒计时，跟后面的假钟 t1 不是一条时间线：测完就收掉，别影响后面的断言
        check(center.end(identifier: "intent"), "快捷指令开的应该能结束")

        // 倒计时到点自动收起
        let beforeExpiry = t1.addingTimeInterval(59.9)
        center.removeExpired(at: beforeExpiry)
        check(center.activities.contains { $0.identifier == "timer" }, "没到点不该收")
        center.removeExpired(at: t1.addingTimeInterval(60.1))
        check(!center.activities.contains { $0.identifier == "timer" }, "倒计时到点应该自动收起")
        check(center.activities.contains { $0.identifier == "hour" }, "没到点的两小时倒计时不该受影响")

        // 结束 / 清场
        check(center.end(identifier: "build"), "结束存在的标识应该成功")
        check(!center.end(identifier: "build"), "再结束一次应该失败")
        center.endAll()
        check(center.activities.isEmpty, "清场之后应该一条不剩")

        // 开关关着时什么都不收，快捷指令动作抛 disabled
        defaults.set(false, forKey: Defaults.Keys.islandLiveActivityEnabled.name)
        check(!center.start(title: "不该出现", now: t1), "开关关着时不该收")
        check(center.activities.isEmpty, "开关关着时应该还是空的")
        check(!center.handle(url: startURL, now: t1), "开关关着时链接也不该收")
        do {
            try center.startFromIntent(identifier: "off", title: "关着", detail: nil, progress: nil,
                                       seconds: nil, value: nil, color: .pink)
            check(false, "开关关着时快捷指令开始应该抛错")
        } catch {
            check((error as? IslandLiveActivityIntentError) == .disabled, "开关关着时应该抛 disabled")
        }
        defaults.removeObject(forKey: Defaults.Keys.islandLiveActivityEnabled.name)

        return failures
    }
}
#endif
