import Defaults
import SwiftUI

/// 灵动岛上的统一通知。岛上所有提醒——日程、提醒事项、关怀（喝水 / 久坐 / 入睡 / 下班）、天气、
/// 设备、下载、系统、计时——都发这一个模型给 `IslandNotificationCenter`，呈现方式、提示音、
/// 免打扰、重复提醒在一处定，不再各做各的
struct IslandNotification: Identifiable {
    /// 通知的一个动作。主动作：点胶囊 / 卡片本体等于点它（没有标主动作、且 autoPromotesFirstAction 没关时，
    /// 第一个动作就是主动作）
    struct Action: Identifiable {
        let id: String
        let title: String
        var isPrimary = false
        let handler: () -> Void
    }

    enum Category: String, CaseIterable, Identifiable {
        case schedule
        case reminder
        case care
        case weather
        case device
        case download
        case system
        case timer
        case agent

        var id: String { rawValue }

        var title: String {
            switch self {
            case .schedule: return "日程"
            case .reminder: return "提醒"
            case .care: return "关怀"
            case .weather: return "天气"
            case .device: return "设备"
            case .download: return "下载"
            case .system: return "系统"
            case .timer: return "计时"
            case .agent: return "Agent"
            }
        }

        /// 图标的颜色。岛是纯黑的底，用饱和度不高的亮色
        var tint: Color {
            switch self {
            case .schedule: return Color(red: 0.36, green: 0.58, blue: 1.0)
            case .reminder: return Color(red: 0.55, green: 0.78, blue: 1.0)
            case .care: return Color(red: 0.45, green: 0.85, blue: 0.65)
            case .weather: return Color(red: 1.0, green: 0.76, blue: 0.30)
            case .device: return Color(red: 0.72, green: 0.62, blue: 1.0)
            case .download: return Color(red: 0.40, green: 0.82, blue: 0.92)
            case .system: return Color(white: 0.75)
            case .timer: return Color(red: 1.0, green: 0.56, blue: 0.46)
            case .agent: return Color(red: 0.72, green: 0.62, blue: 1.0)
            }
        }

        var symbolName: String {
            switch self {
            case .schedule: return "calendar"
            case .reminder: return "checklist"
            case .care: return "heart"
            case .weather: return "cloud.rain"
            case .device: return "headphones"
            case .download: return "arrow.down.circle"
            case .system: return "bell"
            case .timer: return "timer"
            case .agent: return "cpu"
            }
        }
    }

    /// 怎么呈现：胶囊（图标 + 一句话）、卡片（带正文和动作按钮）、翅膀（收起时贴在刘海两侧的一条，
    /// 见 `IslandWings`；一次一条，两侧都放不下时按胶囊出，见 `IslandNotificationCenter`）
    enum Presentation: String, CaseIterable, Defaults.Serializable {
        case capsule
        case card
        case wings
    }

    enum Sound: Equatable {
        case none
        /// 系统提示音的名字（/System/Library/Sounds 里的那些）
        case system(String)
    }

    let id: String
    var category: Category
    var title: String
    var body: String
    var symbolName: String
    var presentation: Presentation
    /// 自动收起的秒数；0 表示一直留着
    var duration: TimeInterval
    var sound: Sound
    /// 到点没被理会时，隔多久再提醒一次
    var repeatInterval: TimeInterval?
    /// 最多重复几次（不含第一次）
    var repeatCount: Int
    /// 免打扰期间照常打断（计时器、闹钟这类）
    var breaksThroughDoNotDisturb: Bool
    var actions: [Action]
    /// 发的时候没指定呈现方式：按设置里选的来（见 `IslandNotificationCenter.post`）
    var usesDefaultPresentation: Bool

    init(
        id: String = UUID().uuidString,
        category: Category,
        title: String,
        body: String = "",
        symbolName: String? = nil,
        /// 不传 = 跟设置里选的走
        presentation: Presentation? = nil,
        duration: TimeInterval = 6,
        sound: Sound? = nil,
        repeatInterval: TimeInterval? = nil,
        repeatCount: Int = 0,
        breaksThroughDoNotDisturb: Bool = false,
        /// 没有动作标了主动作时，把第一个动作当主动作（点卡片本体 = 点它）。
        /// 传 false 是给「完成 / 推迟」这类有副作用的卡片：点卡片本体只收起，别误写数据
        autoPromotesFirstAction: Bool = true,
        actions: [Action] = []
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.body = body
        self.symbolName = symbolName ?? category.symbolName
        // 先按胶囊放着，发的时候再按设置换
        self.presentation = presentation ?? .capsule
        self.usesDefaultPresentation = presentation == nil
        self.duration = duration
        self.sound = sound ?? .system("Glass")
        self.repeatInterval = repeatInterval
        self.repeatCount = repeatCount
        self.breaksThroughDoNotDisturb = breaksThroughDoNotDisturb
        // 没有标主动作时，第一个动作就是主动作（autoPromotesFirstAction 关着的「完成 / 推迟」卡片除外）
        var actions = actions
        if autoPromotesFirstAction, !actions.isEmpty, !actions.contains(where: \.isPrimary) {
            actions[0].isPrimary = true
        }
        self.actions = actions
    }

    var primaryAction: Action? {
        actions.first { $0.isPrimary }
    }
}
