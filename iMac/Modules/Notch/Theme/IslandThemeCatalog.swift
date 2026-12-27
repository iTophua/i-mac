import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

// 岛体主题的偏好键（键名一律不带点，见需求文档 §3.8.14）
extension Defaults.Keys {
    /// 灵动岛主题：展开灵动岛时显示主题背景；收起时仍是纯黑
    static let islandThemeEnabled = Key<Bool>("islandThemeEnabled", default: true)
    /// 手动选的主题（随时令开着时被当令主题盖过；手动选主题会关掉随时令）
    static let islandThemeID = Key<String>("islandThemeID", default: IslandThemeCatalog.defaultThemeID)
    /// 随时令：按日期自动换（节日 / 节气 / 季节）
    static let islandThemeFollowSeason = Key<Bool>("islandThemeFollowSeason", default: true)
    /// 跟随时间：自动按钟点（晨 / 昼 / 暮 / 夜）调光，或固定用某一档
    static let islandThemeDaylight = Key<IslandThemeDaylight>("islandThemeDaylight", default: .auto)
    /// 浓度：0 淡 / 1 适中 / 2 浓 / 3 很浓
    static let islandThemeDensity = Key<Int>("islandThemeDensity", default: 2)
    /// 指针互动：光晕和粒子跟着指针动
    static let islandThemePointerInteraction = Key<Bool>("islandThemePointerInteraction", default: true)
    /// 边缘装饰：上沿 / 下沿加一圈雪花、花瓣或星点
    static let islandThemeEdgeDecorations = Key<Bool>("islandThemeEdgeDecorations", default: true)
}

/// 「跟随时间」的选项：自动按钟点，或固定晨 / 昼 / 暮 / 夜
enum IslandThemeDaylight: String, CaseIterable, Defaults.Serializable, Identifiable {
    case auto
    case dawn
    case day
    case dusk
    case night

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动（跟随时间）"
        case .dawn: return "晨"
        case .day: return "昼"
        case .dusk: return "暮"
        case .night: return "夜"
        }
    }

    /// 自动时按钟点分四段：5–8 晨、8–17 昼、17–20 暮、其余夜
    func resolved(now: Date = Date(), calendar: Calendar = .current) -> IslandThemeTimeOfDay {
        switch self {
        case .dawn: return .dawn
        case .day: return .day
        case .dusk: return .dusk
        case .night: return .night
        case .auto:
            let hour = calendar.component(.hour, from: now)
            switch hour {
            case 5..<8: return .dawn
            case 8..<17: return .day
            case 17..<20: return .dusk
            default: return .night
            }
        }
    }
}

/// 场景调光用的四档时间
enum IslandThemeTimeOfDay: String, Equatable {
    case dawn, day, dusk, night
}

/// 主题分类（和 NookX 的六个分类一致）
enum IslandThemeCategory: String, CaseIterable, Identifiable {
    case seasons
    case festivals
    case solarTerms
    case nature
    case afar
    case fairyTales

    var id: String { rawValue }

    var title: String {
        switch self {
        case .seasons: return "四季"
        case .festivals: return "节日"
        case .solarTerms: return "节气"
        case .nature: return "自然"
        case .afar: return "远方"
        case .fairyTales: return "童话"
        }
    }
}

enum IslandThemeSeason: Equatable {
    case spring, summer, autumn, winter

    init(month: Int) {
        switch month {
        case 3...5: self = .spring
        case 6...8: self = .summer
        case 9...11: self = .autumn
        default: self = .winter
        }
    }
}

/// 随时令的自动规则：固定节日 / 农历节日 / 节气（交节起 5 天）/ 季节兜底
enum IslandThemeAutoRule: Equatable {
    case festival(month: Int, day: Int)
    case lunarFestival(month: Int, day: Int, span: Int)
    case solarTerm(month: Int, day: Int)
    case season(IslandThemeSeason)
}

/// 场景里的颜色用 RGB 存：要按时间调光、按日期转色相，直接算比拿 SwiftUI Color 反解稳
struct IslandThemeRGB: Equatable {
    let r: Double
    let g: Double
    let b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.r = Double((hex >> 16) & 0xFF) / 255
        self.g = Double((hex >> 8) & 0xFF) / 255
        self.b = Double(hex & 0xFF) / 255
    }

    var color: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }

    func mixed(with other: IslandThemeRGB, amount: Double) -> IslandThemeRGB {
        let t = min(max(amount, 0), 1)
        return IslandThemeRGB(
            r: r + (other.r - r) * t,
            g: g + (other.g - g) * t,
            b: b + (other.b - b) * t
        )
    }

    /// 色相转一个角度（每日一色用）
    func rotatedHue(by degrees: Double) -> IslandThemeRGB {
        let hsb = Self.rgbToHSB(self)
        return Self.hsbToRGB(h: hsb.h + degrees / 360, s: hsb.s, b: hsb.b)
    }

    private static func rgbToHSB(_ c: IslandThemeRGB) -> (h: Double, s: Double, b: Double) {
        let maxV = max(c.r, c.g, c.b)
        let minV = min(c.r, c.g, c.b)
        let delta = maxV - minV
        var h = 0.0
        if delta > 0 {
            if maxV == c.r {
                h = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxV == c.g {
                h = (c.b - c.r) / delta + 2
            } else {
                h = (c.r - c.g) / delta + 4
            }
            h /= 6
            if h < 0 { h += 1 }
        }
        let s = maxV == 0 ? 0 : delta / maxV
        return (h, s, maxV)
    }

    private static func hsbToRGB(h: Double, s: Double, b: Double) -> IslandThemeRGB {
        let hue = h - floor(h)
        let i = Int(hue * 6)
        let f = hue * 6 - Double(i)
        let p = b * (1 - s)
        let q = b * (1 - f * s)
        let t = b * (1 - (1 - f) * s)
        switch i % 6 {
        case 0: return IslandThemeRGB(r: b, g: t, b: p)
        case 1: return IslandThemeRGB(r: q, g: b, b: p)
        case 2: return IslandThemeRGB(r: p, g: b, b: t)
        case 3: return IslandThemeRGB(r: p, g: q, b: b)
        case 4: return IslandThemeRGB(r: t, g: p, b: b)
        default: return IslandThemeRGB(r: b, g: p, b: q)
        }
    }
}

struct IslandThemePalette: Equatable {
    let skyTop: IslandThemeRGB
    let skyBottom: IslandThemeRGB
    let accent: IslandThemeRGB
    let accent2: IslandThemeRGB
    let ground: IslandThemeRGB
    let glow: IslandThemeRGB

    /// 按晨 / 昼 / 暮 / 夜调光：晨偏暖粉、昼提亮、暮偏橙、夜压暗
    func adjusted(for timeOfDay: IslandThemeTimeOfDay) -> IslandThemePalette {
        let tint: IslandThemeRGB
        let amount: Double
        switch timeOfDay {
        case .dawn:
            tint = IslandThemeRGB(hex: 0xFFB08A)
            amount = 0.18
        case .day:
            tint = IslandThemeRGB(hex: 0xFFFFFF)
            amount = 0.10
        case .dusk:
            tint = IslandThemeRGB(hex: 0xFF8A5E)
            amount = 0.20
        case .night:
            tint = IslandThemeRGB(hex: 0x0A1024)
            amount = 0.22
        }
        return IslandThemePalette(
            skyTop: skyTop.mixed(with: tint, amount: amount),
            skyBottom: skyBottom.mixed(with: tint, amount: amount),
            accent: accent.mixed(with: tint, amount: amount * 0.45),
            accent2: accent2.mixed(with: tint, amount: amount * 0.45),
            ground: ground.mixed(with: tint, amount: amount * 0.6),
            glow: glow
        )
    }
}

/// 程序化场景的种类：渲染器按它画不同的层（不抄 NookX 的插画，全部用 Canvas 画）
enum IslandThemeSceneKind: String, Equatable {
    case petals
    case waves
    case leaves
    case snow
    case lanterns
    case moon
    case rain
    case fireflies
    case stars
    case gradient
    case train
    case lighthouse
    case balloons
    case cat
    case bubbles
    case dunes
    case bamboo
    case lotus
}

struct IslandSceneTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let category: IslandThemeCategory
    let scene: IslandThemeSceneKind
    let palette: IslandThemePalette
    let autoRule: IslandThemeAutoRule?
}

enum IslandThemeCatalog {
    static let defaultThemeID = "firstSnow"

    private static func p(
        _ top: UInt32, _ bottom: UInt32, _ accent: UInt32, _ accent2: UInt32,
        _ ground: UInt32, _ glow: UInt32
    ) -> IslandThemePalette {
        IslandThemePalette(
            skyTop: IslandThemeRGB(hex: top),
            skyBottom: IslandThemeRGB(hex: bottom),
            accent: IslandThemeRGB(hex: accent),
            accent2: IslandThemeRGB(hex: accent2),
            ground: IslandThemeRGB(hex: ground),
            glow: IslandThemeRGB(hex: glow)
        )
    }

    static let themes: [IslandSceneTheme] = [
        // 四季
        IslandSceneTheme(
            id: "springBreeze", name: "春风", subtitle: "花瓣随风，草色刚醒",
            category: .seasons, scene: .petals,
            palette: p(0x4A2F45, 0x2E4A3F, 0xF4A7C0, 0x8FD3A8, 0x17251F, 0xFFE1EC),
            autoRule: .season(.spring)
        ),
        IslandSceneTheme(
            id: "summerNight", name: "夏夜", subtitle: "海风、星子和远处的灯",
            category: .seasons, scene: .waves,
            palette: p(0x0E2A47, 0x0B3B4A, 0x5FD3E8, 0xF7D774, 0x071A26, 0xA8ECF7),
            autoRule: .season(.summer)
        ),
        IslandSceneTheme(
            id: "autumnLeaves", name: "秋叶", subtitle: "风一过，叶子就落下来",
            category: .seasons, scene: .leaves,
            palette: p(0x4A2A1E, 0x2E1F1A, 0xF2A65A, 0xD96C4A, 0x1B110D, 0xFFD9A8),
            autoRule: .season(.autumn)
        ),
        IslandSceneTheme(
            id: "firstSnow", name: "初雪", subtitle: "雪落在夜里，很轻",
            category: .seasons, scene: .snow,
            palette: p(0x16243D, 0x243B55, 0xDCEBFF, 0x9CC4E8, 0x0C1524, 0xFFFFFF),
            autoRule: .season(.winter)
        ),
        // 节日
        IslandSceneTheme(
            id: "newYear", name: "新春", subtitle: "灯笼与烟花，热热闹闹",
            category: .festivals, scene: .lanterns,
            palette: p(0x4A0F16, 0x2A0A0E, 0xFFD166, 0xFF6B5E, 0x1A0608, 0xFFE6A8),
            autoRule: .lunarFestival(month: 1, day: 1, span: 7)
        ),
        IslandSceneTheme(
            id: "lanternFestival", name: "元宵", subtitle: "灯火一盏盏浮起来",
            category: .festivals, scene: .lanterns,
            palette: p(0x3D1A12, 0x24100D, 0xFFB45E, 0xFF7A59, 0x160908, 0xFFE0B0),
            autoRule: .lunarFestival(month: 1, day: 15, span: 1)
        ),
        IslandSceneTheme(
            id: "dragonBoat", name: "端午", subtitle: "艾草、龙舟和水面的鼓点",
            category: .festivals, scene: .bamboo,
            palette: p(0x1E3A2E, 0x1B3A3A, 0xA8E6A1, 0xF7D774, 0x0F1F17, 0xE4FFE0),
            autoRule: .lunarFestival(month: 5, day: 5, span: 1)
        ),
        IslandSceneTheme(
            id: "midAutumn", name: "中秋", subtitle: "月亮很圆，云慢慢走",
            category: .festivals, scene: .moon,
            palette: p(0x101A3A, 0x1D2B55, 0xFFE08A, 0x9FB8FF, 0x0A1024, 0xFFF3C4),
            autoRule: .lunarFestival(month: 8, day: 15, span: 1)
        ),
        IslandSceneTheme(
            id: "christmas", name: "圣诞", subtitle: "雪夜、松枝和暖灯",
            category: .festivals, scene: .snow,
            palette: p(0x0F2E24, 0x1B3B2C, 0xFF6B6B, 0xF7D774, 0x081711, 0xFFF1D0),
            autoRule: .festival(month: 12, day: 25)
        ),
        IslandSceneTheme(
            id: "newYearDay", name: "元旦", subtitle: "新年的第一束光",
            category: .festivals, scene: .stars,
            palette: p(0x1A2148, 0x2E3B6E, 0xFFD166, 0x8FB8FF, 0x0C1024, 0xFFF0C2),
            autoRule: .festival(month: 1, day: 1)
        ),
        // 节气
        IslandSceneTheme(
            id: "lichun", name: "立春", subtitle: "冰化开，草芽探出头",
            category: .solarTerms, scene: .petals,
            palette: p(0x1E3A2E, 0x2E4A36, 0xA8E6A1, 0xF7D774, 0x0F1F17, 0xE4FFE0),
            autoRule: .solarTerm(month: 2, day: 4)
        ),
        IslandSceneTheme(
            id: "guyu", name: "谷雨", subtitle: "雨丝落进新绿里",
            category: .solarTerms, scene: .rain,
            palette: p(0x1B3A3A, 0x244A42, 0x8FD3C1, 0xC7E8A8, 0x0C1F1C, 0xD8FFF4),
            autoRule: .solarTerm(month: 4, day: 20)
        ),
        IslandSceneTheme(
            id: "bailu", name: "白露", subtitle: "露水挂在草叶上",
            category: .solarTerms, scene: .fireflies,
            palette: p(0x1B2F45, 0x2A4A52, 0xBFE8E0, 0xE8F4C8, 0x0C1A22, 0xF0FFFA),
            autoRule: .solarTerm(month: 9, day: 8)
        ),
        IslandSceneTheme(
            id: "daxue", name: "大雪", subtitle: "雪把远山盖成一条线",
            category: .solarTerms, scene: .snow,
            palette: p(0x1A2A3D, 0x2E4258, 0xE6F1FF, 0xA8C8E8, 0x0D1724, 0xFFFFFF),
            autoRule: .solarTerm(month: 12, day: 7)
        ),
        // 自然
        IslandSceneTheme(
            id: "rainyNight", name: "雨夜", subtitle: "雨敲着窗，灯还亮着",
            category: .nature, scene: .rain,
            palette: p(0x101B33, 0x1B2A45, 0xF2C572, 0x7FA8E8, 0x080F1C, 0xFFE2A8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "starryNight", name: "星夜", subtitle: "星星在头顶慢慢转",
            category: .nature, scene: .stars,
            palette: p(0x0E1230, 0x1B1F4A, 0xE8E4FF, 0xA8A0FF, 0x07091A, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "lotusPond", name: "荷塘", subtitle: "荷叶上滚着水珠",
            category: .nature, scene: .lotus,
            palette: p(0x0F2A2E, 0x1B3A36, 0x8FD3A8, 0xF7D774, 0x071A18, 0xE4FFF0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "dailyColor", name: "每日一色", subtitle: "每天换一种天色",
            category: .nature, scene: .gradient,
            palette: p(0x1B2A4A, 0x2A3A5A, 0xFFD166, 0x8FD3E8, 0x0C1220, 0xFFF0C2),
            autoRule: nil
        ),
        // 远方
        IslandSceneTheme(
            id: "snowTrain", name: "雪原列车", subtitle: "列车穿过雪原",
            category: .afar, scene: .train,
            palette: p(0x1A2A40, 0x2A3D55, 0xE8F1FF, 0xF2C572, 0x0C1624, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "lighthouse", name: "灯塔", subtitle: "光束扫过海面",
            category: .afar, scene: .lighthouse,
            palette: p(0x0E1E33, 0x16324A, 0xFFD27A, 0x8FD3E8, 0x07121E, 0xFFF0C2),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "balloons", name: "热气球", subtitle: "热气球飘过黄昏",
            category: .afar, scene: .balloons,
            palette: p(0x3A2A4A, 0x5A3A4A, 0xFFB07A, 0xFFD9A0, 0x1A1220, 0xFFE6C8),
            autoRule: nil
        ),
        // 童话
        IslandSceneTheme(
            id: "catOnRoof", name: "屋顶的猫", subtitle: "猫在屋顶看月亮",
            category: .fairyTales, scene: .cat,
            palette: p(0x141C36, 0x24304F, 0xFFD27A, 0xA8B8E8, 0x0A0F1C, 0xFFF0C2),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "ocean", name: "海底", subtitle: "鱼群和气泡慢慢游",
            category: .fairyTales, scene: .bubbles,
            palette: p(0x0B2A45, 0x0E3D55, 0x6FE0E8, 0xA8F0D8, 0x061A2A, 0xD8FFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "desertCaravan", name: "驼队", subtitle: "驼队走过落日沙丘",
            category: .fairyTales, scene: .dunes,
            palette: p(0x4A2A1E, 0x6A3A26, 0xFFC27A, 0xFF8A5E, 0x24120C, 0xFFE0B0),
            autoRule: nil
        ),
    ]

    static func theme(id: String) -> IslandSceneTheme {
        themes.first { $0.id == id } ?? themes.first { $0.id == defaultThemeID } ?? themes[0]
    }

    static func themes(in category: IslandThemeCategory?) -> [IslandSceneTheme] {
        guard let category else { return themes }
        return themes.filter { $0.category == category }
    }

    static func count(in category: IslandThemeCategory) -> Int {
        themes.filter { $0.category == category }.count
    }

    /// 每日一色：按一年里的第几天转色相；其余主题原样
    static func palette(for theme: IslandSceneTheme, date: Date, calendar: Calendar = .current) -> IslandThemePalette {
        guard theme.id == "dailyColor" else { return theme.palette }
        let day = dayOfYear(for: date, calendar: calendar)
        let daysInYear = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        let degrees = Double(day - 1) / Double(max(daysInYear, 1)) * 360.0
        let base = theme.palette
        return IslandThemePalette(
            skyTop: base.skyTop.rotatedHue(by: degrees),
            skyBottom: base.skyBottom.rotatedHue(by: degrees + 18),
            accent: base.accent.rotatedHue(by: degrees + 40),
            accent2: base.accent2.rotatedHue(by: degrees + 80),
            ground: base.ground.rotatedHue(by: degrees),
            glow: base.glow
        )
    }

    static func dayOfYear(for date: Date, calendar: Calendar = .current) -> Int {
        calendar.ordinality(of: .day, in: .year, for: date) ?? 1
    }

    /// 农历月 / 日 / 是否闰月（春节、元宵、端午、中秋这些按农历算；闰月不算节日）
    static func lunarComponents(for date: Date, calendar: Calendar = .current) -> (month: Int, day: Int, isLeap: Bool)? {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let parts = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        return (month, day, parts.isLeapMonth ?? false)
    }

    /// 四个有主题的节气在 2024–2035 年的实际交节日期（北京时间，按天文公式算好；
    /// 表外年份退回固定日期）。节气按「交节当天起 5 天」生效
    private static let solarTermDates: [Int: [Int: (month: Int, day: Int)]] = [
        // 立春（2 月）
        2: [
            2024: (2, 4), 2025: (2, 3), 2026: (2, 4), 2027: (2, 4),
            2028: (2, 4), 2029: (2, 3), 2030: (2, 4), 2031: (2, 4),
            2032: (2, 4), 2033: (2, 3), 2034: (2, 4), 2035: (2, 4),
        ],
        // 谷雨（4 月）
        4: [
            2024: (4, 19), 2025: (4, 20), 2026: (4, 20), 2027: (4, 20),
            2028: (4, 19), 2029: (4, 20), 2030: (4, 20), 2031: (4, 20),
            2032: (4, 19), 2033: (4, 20), 2034: (4, 20), 2035: (4, 20),
        ],
        // 白露（9 月）
        9: [
            2024: (9, 7), 2025: (9, 7), 2026: (9, 7), 2027: (9, 8),
            2028: (9, 7), 2029: (9, 7), 2030: (9, 7), 2031: (9, 8),
            2032: (9, 7), 2033: (9, 7), 2034: (9, 7), 2035: (9, 8),
        ],
        // 大雪（12 月）
        12: [
            2024: (12, 6), 2025: (12, 7), 2026: (12, 7), 2027: (12, 7),
            2028: (12, 6), 2029: (12, 7), 2030: (12, 7), 2031: (12, 7),
            2032: (12, 6), 2033: (12, 7), 2034: (12, 7), 2035: (12, 7),
        ],
    ]

    /// 某年某个节气的实际交节日期；表外年份退回规则里写的固定日期
    static func solarTermDate(month: Int, day: Int, year: Int) -> (month: Int, day: Int) {
        solarTermDates[month]?[year] ?? (month, day)
    }

    /// 随时令：节日 > 农历节日 > 节气（交节起 5 天）> 季节兜底
    static func autoThemeID(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 2000
        let month = parts.month ?? 1
        let day = parts.day ?? 1

        // 固定节日
        for theme in themes {
            if case .festival(let m, let d) = theme.autoRule, m == month, d == day {
                return theme.id
            }
        }
        // 农历节日（春节从初一起 span 天；闰月不算）
        if let lunar = lunarComponents(for: date, calendar: calendar), !lunar.isLeap {
            for theme in themes {
                if case .lunarFestival(let m, let d, let span) = theme.autoRule,
                   lunar.month == m, lunar.day >= d, lunar.day < d + span {
                    return theme.id
                }
            }
        }
        // 节气：交节当天起 5 天（按年份查实际交节日）
        let today = calendar.startOfDay(for: date)
        for theme in themes {
            if case .solarTerm(let m, let d) = theme.autoRule {
                let actual = solarTermDate(month: m, day: d, year: year)
                guard let termDate = calendar.date(from: DateComponents(year: year, month: actual.month, day: actual.day)) else { continue }
                let diff = calendar.dateComponents([.day], from: calendar.startOfDay(for: termDate), to: today).day ?? -1
                if diff >= 0, diff < 5 { return theme.id }
            }
        }
        // 季节兜底
        let season = IslandThemeSeason(month: month)
        if let theme = themes.first(where: {
            if case .season(let s) = $0.autoRule { return s == season }
            return false
        }) {
            return theme.id
        }
        return defaultThemeID
    }
}

// MARK: - 中心

/// 岛体主题的总管：算此刻该用哪个主题（随时令 / 手动）、按钟点调光、每日一色，交给 `IslandThemeBackdrop` 画。
/// 跟着灵动岛模块启停；每分钟对一次表（跨天 / 跨时段自动换主题）
@MainActor
final class IslandThemeManager: ObservableObject {
    static let shared = IslandThemeManager()

    @Published private(set) var activeTheme: IslandSceneTheme = IslandThemeCatalog.theme(id: IslandThemeCatalog.defaultThemeID)
    @Published private(set) var palette: IslandThemePalette = IslandThemeCatalog.theme(id: IslandThemeCatalog.defaultThemeID).palette
    @Published private(set) var timeOfDay: IslandThemeTimeOfDay = .night
    @Published private(set) var isEnabled = true
    @Published private(set) var density: Double = 0.85
    @Published private(set) var pointerInteraction = true
    @Published private(set) var edgeDecorations = true

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var isRunning = false

    private init() {}

    func start() {
        guard !isRunning else { return }
        isRunning = true
        Publishers.MergeMany(
            Defaults.publisher(.islandThemeEnabled, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeID, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeFollowSeason, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeDaylight, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeDensity, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemePointerInteraction, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeEdgeDecorations, options: []).map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.refresh() }
        .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        isRunning = false
        timer?.invalidate()
        timer = nil
        cancellables.removeAll()
    }

    /// 浓度档位 → 0.35 / 0.6 / 0.85 / 1.0
    static func densityValue(_ level: Int) -> Double {
        switch level {
        case 0: return 0.35
        case 1: return 0.6
        case 2: return 0.85
        default: return 1.0
        }
    }

    func refresh(now: Date = Date()) {
        let calendar = Calendar.current
        let themeID = Defaults[.islandThemeFollowSeason]
            ? IslandThemeCatalog.autoThemeID(for: now, calendar: calendar)
            : Defaults[.islandThemeID]
        let theme = IslandThemeCatalog.theme(id: themeID)
        let tod = Defaults[.islandThemeDaylight].resolved(now: now, calendar: calendar)
        let palette = IslandThemeCatalog.palette(for: theme, date: now, calendar: calendar)
        let enabled = Defaults[.islandThemeEnabled]
        let density = Self.densityValue(Defaults[.islandThemeDensity])
        let pointer = Defaults[.islandThemePointerInteraction]
        let edge = Defaults[.islandThemeEdgeDecorations]
        if activeTheme != theme { activeTheme = theme }
        if self.palette != palette { self.palette = palette }
        if timeOfDay != tod { timeOfDay = tod }
        if isEnabled != enabled { isEnabled = enabled }
        if self.density != density { self.density = density }
        if pointerInteraction != pointer { pointerInteraction = pointer }
        if edgeDecorations != edge { edgeDecorations = edge }
    }
}

#if DEBUG
extension IslandThemeManager {
    /// 自测用：把状态做成 JSON 能直接写出去的样子
    var debugState: [String: Any] {
        [
            "running": isRunning,
            "enabled": isEnabled,
            "followSeason": Defaults[.islandThemeFollowSeason],
            "manualThemeID": Defaults[.islandThemeID],
            "activeThemeID": activeTheme.id,
            "activeThemeName": activeTheme.name,
            "timeOfDay": timeOfDay.rawValue,
            "daylight": Defaults[.islandThemeDaylight].rawValue,
            "density": density,
            "densityLevel": Defaults[.islandThemeDensity],
            "pointerInteraction": pointerInteraction,
            "edgeDecorations": edgeDecorations,
            "themeCount": IslandThemeCatalog.themes.count,
        ]
    }

    /// 自测：只验不碰界面的规则（随时令、农历节日、节气、季节、时间分段、每日一色）
    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date()
        }

        // 固定节日
        check(IslandThemeCatalog.autoThemeID(for: date(2026, 12, 25), calendar: calendar) == "christmas",
              "12 月 25 日应该是圣诞")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 1, 1), calendar: calendar) == "newYearDay",
              "1 月 1 日应该是元旦")
        // 季节兜底
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 3, 15), calendar: calendar) == "springBreeze",
              "3 月中应该是春风")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 7, 15), calendar: calendar) == "summerNight",
              "7 月中应该是夏夜")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 10, 15), calendar: calendar) == "autumnLeaves",
              "10 月中应该是秋叶")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 1, 15), calendar: calendar) == "firstSnow",
              "1 月中应该是初雪")
        // 节气：交节起 5 天（避开农历春节那几天，春节优先）
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 2, 4), calendar: calendar) == "lichun",
              "2 月 4 日立春")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 2, 5), calendar: calendar) == "lichun",
              "立春第 2 天还是立春")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 20), calendar: calendar) == "guyu",
              "4 月 20 日谷雨")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 24), calendar: calendar) == "guyu",
              "谷雨第 5 天还是谷雨")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 25), calendar: calendar) == "springBreeze",
              "谷雨 5 天后回季节主题")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 7), calendar: calendar) == "daxue",
              "12 月 7 日大雪")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 12), calendar: calendar) == "firstSnow",
              "大雪 5 天后回季节主题")
        // 农历节日：2027-02-06 是农历正月初一（春节从初一起 7 天）
        let lunarNewYear = date(2027, 2, 6)
        check(IslandThemeCatalog.autoThemeID(for: lunarNewYear, calendar: calendar) == "newYear",
              "农历正月初一应该是新春")
        if let nextDay = calendar.date(byAdding: .day, value: 1, to: lunarNewYear) {
            check(IslandThemeCatalog.autoThemeID(for: nextDay, calendar: calendar) == "newYear",
                  "春节第二天还在新春里")
        }
        if let afterSpan = calendar.date(byAdding: .day, value: 7, to: lunarNewYear) {
            check(IslandThemeCatalog.autoThemeID(for: afterSpan, calendar: calendar) != "newYear",
                  "春节 7 天后不再算新春")
        }
        // 元宵 / 端午 / 中秋（2027 年）
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 2, 20), calendar: calendar) == "lanternFestival",
              "2027-02-20 元宵")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 6, 9), calendar: calendar) == "dragonBoat",
              "2027-06-09 端午")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 9, 15), calendar: calendar) == "midAutumn",
              "2027-09-15 中秋")
        // 闰月不算节日：2028 闰五月初五（6/27）不是端午，正五月初五（5/28）才是
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 6, 27), calendar: calendar) != "dragonBoat",
              "闰五月初五不该算端午")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 5, 28), calendar: calendar) == "dragonBoat",
              "2028-05-28 正五月初五才是端午")
        // 节气跨年浮动：2025 立春 2/3、2028 谷雨 4/19 / 白露 9/7 / 大雪 12/6
        // 2025 春节从 1/29（正月初一）起 7 天，正好盖住 2/2–2/4：春节优先于立春
        check(IslandThemeCatalog.autoThemeID(for: date(2025, 2, 2), calendar: calendar) == "newYear",
              "2025-02-02 还在春节里，春节优先")
        check(IslandThemeCatalog.autoThemeID(for: date(2025, 2, 3), calendar: calendar) == "newYear",
              "2025 立春是 2 月 3 日，但当天还是春节")
        check(IslandThemeCatalog.autoThemeID(for: date(2025, 2, 5), calendar: calendar) == "lichun",
              "2025-02-05 春节过后仍在立春 5 天内")
        check(IslandThemeCatalog.autoThemeID(for: date(2025, 2, 8), calendar: calendar) == "firstSnow",
              "2025-02-08 立春 5 天后回冬季")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 4, 19), calendar: calendar) == "guyu",
              "2028 谷雨是 4 月 19 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 4, 18), calendar: calendar) == "springBreeze",
              "2028-04-18 还没到谷雨")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 9, 7), calendar: calendar) == "bailu",
              "2028 白露是 9 月 7 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 9, 6), calendar: calendar) == "autumnLeaves",
              "2028-09-06 还没到白露")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 12, 6), calendar: calendar) == "daxue",
              "2028 大雪是 12 月 6 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 12, 5), calendar: calendar) == "firstSnow",
              "2028-12-05 还没到大雪")
        // 时间分段
        check(IslandThemeDaylight.auto.resolved(now: date(2027, 3, 15, hour: 6), calendar: calendar) == .dawn, "6 点是晨")
        check(IslandThemeDaylight.auto.resolved(now: date(2027, 3, 15, hour: 12), calendar: calendar) == .day, "12 点是昼")
        check(IslandThemeDaylight.auto.resolved(now: date(2027, 3, 15, hour: 18), calendar: calendar) == .dusk, "18 点是暮")
        check(IslandThemeDaylight.auto.resolved(now: date(2027, 3, 15, hour: 23), calendar: calendar) == .night, "23 点是夜")
        check(IslandThemeDaylight.dusk.resolved(now: date(2027, 3, 15, hour: 3), calendar: calendar) == .dusk, "固定暮不跟钟点")
        // 每日一色：不同日期色相不同
        let daily = IslandThemeCatalog.theme(id: "dailyColor")
        let p1 = IslandThemeCatalog.palette(for: daily, date: date(2027, 1, 1), calendar: calendar)
        let p2 = IslandThemeCatalog.palette(for: daily, date: date(2027, 7, 1), calendar: calendar)
        check(p1.skyTop != p2.skyTop, "每日一色不同日期应该换色")
        check(IslandThemeCatalog.palette(for: IslandThemeCatalog.theme(id: "firstSnow"), date: date(2027, 1, 1), calendar: calendar)
              == IslandThemeCatalog.theme(id: "firstSnow").palette, "普通主题不随日期换色")
        // 分类计数
        check(IslandThemeCatalog.themes.count == 24, "主题库应该有 24 个主题")
        check(IslandThemeCategory.allCases.allSatisfy { IslandThemeCatalog.count(in: $0) >= 3 }, "每个分类至少 3 个主题")
        check(IslandThemeCatalog.theme(id: "不存在").id == IslandThemeCatalog.defaultThemeID, "未知主题回退到默认")
        check(IslandThemeManager.densityValue(0) < IslandThemeManager.densityValue(2), "浓度档位递增")
        return failures
    }
}
#endif
