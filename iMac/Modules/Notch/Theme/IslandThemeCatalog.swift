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
    /// 画风：所有主题共用（电影 / 素夜 / 拓墨 / 点阵）
    static let islandThemeArtStyle = Key<IslandThemeArtStyle>("islandThemeArtStyle", default: .cinematic)
    /// 岛体背景样式：纯黑 / 毛玻璃 / 液态玻璃 / 仿液态（对标 NookX 主页「外形 › 背景样式」与右键「灵动岛外观」）
    static let islandBackgroundStyle = Key<IslandBackgroundStyle>("islandBackgroundStyle", default: .solidBlack)
}

// MARK: - 岛体背景样式

/// 岛体的底色材质（对标 NookX 的四种背景样式）。键名不带点（`islandBackgroundStyle`）
enum IslandBackgroundStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case solidBlack
    case frostedGlass
    case liquidGlass
    case fauxLiquid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solidBlack: return "纯黑色"
        case .frostedGlass: return "毛玻璃"
        case .liquidGlass: return "液态玻璃"
        case .fauxLiquid: return "仿液态"
        }
    }
}

/// 岛体底色层：画在岛形（`resolvedClipShape`）之后、内容之下。
/// 纯黑就是原来那层黑；毛玻璃走超薄材质再压一层暗色保白字可读；液态玻璃走 macOS 26 的
/// `glassEffect`（带黑色染色）；仿液态用材质 + 高光 / 渐变近似液态玻璃的光泽。
/// 设置页「背景样式」卡也用它，选什么看到什么
struct IslandBackgroundSurface: View {
    let shape: AnyShape
    let style: IslandBackgroundStyle

    var body: some View {
        switch style {
        case .solidBlack:
            shape.fill(Color.black)
        case .frostedGlass:
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.72))
            }
        case .liquidGlass:
            ZStack {
                shape.fill(Color.white.opacity(0.001))
                    .glassEffect(.regular.tint(Color.black.opacity(0.75)), in: shape)
                shape.fill(Color.black.opacity(0.42))
                shape.fill(LinearGradient(
                    colors: [Color.white.opacity(0.14), .clear, Color.black.opacity(0.15)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                shape.stroke(LinearGradient(
                    colors: [Color.white.opacity(0.55), Color.white.opacity(0.10), Color.white.opacity(0.22)],
                    startPoint: .top,
                    endPoint: .bottom
                ), lineWidth: 1.2)
            }
        case .fauxLiquid:
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(Color.black.opacity(0.70))
                shape.fill(LinearGradient(
                    colors: [
                        Color.white.opacity(0.18),
                        Color.white.opacity(0.04),
                        Color.black.opacity(0.22),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
                shape.stroke(LinearGradient(
                    colors: [Color.white.opacity(0.48), Color.white.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                ), lineWidth: 1)
            }
        }
    }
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

/// 画风：套在所有主题上的渲染风格（对标 NookX 主题页底部的「画风」四张卡）
enum IslandThemeArtStyle: String, CaseIterable, Identifiable, Defaults.Serializable {
    case cinematic
    case monoNight
    case ink
    case dotMatrix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cinematic: return "电影"
        case .monoNight: return "素夜"
        case .ink: return "拓墨"
        case .dotMatrix: return "点阵"
        }
    }

    var subtitle: String {
        switch self {
        case .cinematic: return "真实受光与景深，像实拍"
        case .monoNight: return "银白单色，最贴近灵动岛"
        case .ink: return "宣纸枯笔，一点朱红"
        case .dotMatrix: return "对齐网格的光点，科技感"
        }
    }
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

/// 随时令的自动规则：固定节日 / 农历节日 / 第 n 个星期几 / 节气（交节起 span 天）/ 季节兜底
enum IslandThemeAutoRule: Equatable {
    case festival(month: Int, day: Int)
    case lunarFestival(month: Int, day: Int, span: Int)
    case nthWeekday(month: Int, weekday: Int, nth: Int)
    case solarTerm(month: Int, day: Int, span: Int)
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

    /// 人眼亮度（素夜画风转单色用）
    var luminance: Double {
        0.299 * r + 0.587 * g + 0.114 * b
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

    /// 画风对配色的处理：电影不改；素夜转银白单色；拓墨转暗纸墨色（朱红那一点在渲染器里画）；
    /// 点阵稍提亮，网格里的每个光点才读得出来
    func styled(_ style: IslandThemeArtStyle) -> IslandThemePalette {
        switch style {
        case .cinematic:
            return self
        case .monoNight:
            func mono(_ c: IslandThemeRGB, gain: Double = 1, lift: Double = 0) -> IslandThemeRGB {
                let l = min(1, max(0, c.luminance * gain + lift))
                return IslandThemeRGB(
                    r: min(1, l * 0.94 + 0.02),
                    g: min(1, l * 0.96 + 0.02),
                    b: min(1, l + 0.04)
                )
            }
            return IslandThemePalette(
                skyTop: mono(skyTop),
                skyBottom: mono(skyBottom),
                accent: mono(accent, gain: 1.15, lift: 0.08),
                accent2: mono(accent2, gain: 1.05, lift: 0.04),
                ground: mono(ground),
                glow: IslandThemeRGB(r: 0.96, g: 0.97, b: 1.0)
            )
        case .ink:
            // 墨纸的底、墨白和纸色保持拓墨的样子，但留一点原配色的色温：
            // 天光四档（晨 / 昼 / 暮 / 夜）会透出暖 / 亮 / 橙 / 冷，每日一色也会跟着日期换色相
            let paper = IslandThemeRGB(hex: 0xEDE4D2)
            let ink = IslandThemeRGB(hex: 0x8C8478)
            return IslandThemePalette(
                skyTop: IslandThemeRGB(hex: 0x2A2622).mixed(with: skyTop, amount: 0.5),
                skyBottom: IslandThemeRGB(hex: 0x181512).mixed(with: skyBottom, amount: 0.45),
                accent: paper.mixed(with: accent, amount: 0.15),
                accent2: ink.mixed(with: accent2, amount: 0.22),
                ground: IslandThemeRGB(hex: 0x100E0B).mixed(with: ground, amount: 0.3),
                glow: IslandThemeRGB(hex: 0xD9CFBC).mixed(with: glow, amount: 0.12)
            )
        case .dotMatrix:
            func lifted(_ c: IslandThemeRGB) -> IslandThemeRGB {
                c.mixed(with: IslandThemeRGB(r: 1, g: 1, b: 1), amount: 0.14)
            }
            return IslandThemePalette(
                skyTop: lifted(skyTop),
                skyBottom: lifted(skyBottom),
                accent: lifted(accent),
                accent2: lifted(accent2),
                ground: ground,
                glow: glow
            )
        }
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
    case pumpkin
    case fireworks
    case hearts
    case clouds
    case peaks
    case aurora
    case waterfall
    case cranes
    case meadow
    case thunder
    case whale
    case forest
    case castle
    case beanstalk
    case cards
    case lamp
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

    // MARK: 主题数据（对标 NookX 57 个 + 每日一色）

    /// 四季 4
    private static let seasonThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "firstSnow", name: "初雪", subtitle: "雪落在夜里，很轻",
            category: .seasons, scene: .snow,
            palette: p(0x16243D, 0x243B55, 0xDCEBFF, 0x9CC4E8, 0x0C1524, 0xFFFFFF),
            autoRule: .season(.winter)
        ),
        IslandSceneTheme(
            id: "sakura", name: "樱花", subtitle: "花瓣随风旋转，绕着指针打旋",
            category: .seasons, scene: .petals,
            palette: p(0x3D2740, 0x4A3347, 0xFFB7D0, 0xFFE3EE, 0x1F1525, 0xFFEAF2),
            autoRule: .season(.spring)
        ),
        IslandSceneTheme(
            id: "lotusPond", name: "荷塘", subtitle: "荷叶上滚着水珠",
            category: .seasons, scene: .lotus,
            palette: p(0x0F2A2E, 0x1B3A36, 0x8FD3A8, 0xF7D774, 0x071A18, 0xE4FFF0),
            autoRule: .season(.summer)
        ),
        IslandSceneTheme(
            id: "autumnLeaves", name: "落叶", subtitle: "风一过，叶子就落下来",
            category: .seasons, scene: .leaves,
            palette: p(0x4A2A1E, 0x2E1F1A, 0xF2A65A, 0xD96C4A, 0x1B110D, 0xFFD9A8),
            autoRule: .season(.autumn)
        ),
    ]

    /// 节日 17
    private static let festivalThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "qixi", name: "七夕", subtitle: "银河两边，星光连成桥",
            category: .festivals, scene: .stars,
            palette: p(0x1A1B4A, 0x2A2255, 0xFFB7D0, 0xA8B8FF, 0x0C0C24, 0xFFF0F6),
            autoRule: .lunarFestival(month: 7, day: 7, span: 1)
        ),
        IslandSceneTheme(
            id: "halloween", name: "万圣", subtitle: "南瓜亮起来，蝙蝠掠过月亮",
            category: .festivals, scene: .pumpkin,
            palette: p(0x2A1A3A, 0x3A241F, 0xFF8A3D, 0xB07AFF, 0x120C18, 0xFFE0A8),
            autoRule: .festival(month: 10, day: 31)
        ),
        IslandSceneTheme(
            id: "midAutumn", name: "中秋", subtitle: "月亮很圆，云慢慢走",
            category: .festivals, scene: .moon,
            palette: p(0x101A3A, 0x1D2B55, 0xFFE08A, 0x9FB8FF, 0x0A1024, 0xFFF3C4),
            autoRule: .lunarFestival(month: 8, day: 15, span: 1)
        ),
        IslandSceneTheme(
            id: "childrensDay", name: "儿童节", subtitle: "气球升起来，彩色满天",
            category: .festivals, scene: .balloons,
            palette: p(0x1B2A5A, 0x2A3A6E, 0xFFD166, 0xFF8A8A, 0x0C1230, 0xFFF3C4),
            autoRule: .festival(month: 6, day: 1)
        ),
        IslandSceneTheme(
            id: "lanternFestival", name: "元宵", subtitle: "灯火一盏盏浮起来",
            category: .festivals, scene: .lanterns,
            palette: p(0x3D1A12, 0x24100D, 0xFFB45E, 0xFF7A59, 0x160908, 0xFFE0B0),
            autoRule: .lunarFestival(month: 1, day: 15, span: 1)
        ),
        IslandSceneTheme(
            id: "newYearDay", name: "元旦", subtitle: "新年的第一束光，在夜空绽开",
            category: .festivals, scene: .fireworks,
            palette: p(0x141A3A, 0x2A2A5A, 0xFFD166, 0xFF6B8E, 0x080C1C, 0xFFF0C2),
            autoRule: .festival(month: 1, day: 1)
        ),
        IslandSceneTheme(
            id: "winterSolstice", name: "冬至", subtitle: "最长的夜里，一碗热汤",
            category: .festivals, scene: .snow,
            palette: p(0x16243D, 0x243B55, 0xFFD9A8, 0x9CC4E8, 0x0C1524, 0xFFFFFF),
            autoRule: .solarTerm(month: 12, day: 22, span: 1)
        ),
        IslandSceneTheme(
            id: "christmas", name: "圣诞", subtitle: "雪夜、松枝和暖灯",
            category: .festivals, scene: .snow,
            palette: p(0x0F2E24, 0x1B3B2C, 0xFF6B6B, 0xF7D774, 0x081711, 0xFFF1D0),
            autoRule: .festival(month: 12, day: 25)
        ),
        IslandSceneTheme(
            id: "christmasEve", name: "圣诞夜", subtitle: "雪落满屋，窗里亮着灯",
            category: .festivals, scene: .snow,
            palette: p(0x0E1E3A, 0x1B2E4A, 0xFFD9A8, 0x8FB8E8, 0x07101E, 0xFFF4E0),
            autoRule: .festival(month: 12, day: 24)
        ),
        IslandSceneTheme(
            id: "valentinesDay", name: "情人节", subtitle: "玫瑰色的夜，心跳浮上来",
            category: .festivals, scene: .hearts,
            palette: p(0x3A1626, 0x2A1220, 0xFF6B8E, 0xFFB7C8, 0x1A0A12, 0xFFD9E2),
            autoRule: .festival(month: 2, day: 14)
        ),
        IslandSceneTheme(
            id: "thanksgiving", name: "感恩节", subtitle: "麦田金黄，火鸡的香气",
            category: .festivals, scene: .meadow,
            palette: p(0x3A2418, 0x5A3520, 0xFFB45E, 0xFFD9A0, 0x1F120A, 0xFFE6B8),
            autoRule: .nthWeekday(month: 11, weekday: 5, nth: 4)
        ),
        IslandSceneTheme(
            id: "diwali", name: "排灯节", subtitle: "一排小灯，照亮夜晚",
            category: .festivals, scene: .lanterns,
            palette: p(0x2A1440, 0x3A1A2A, 0xFFC857, 0xFF7A59, 0x140A20, 0xFFE8B0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "newYear", name: "新春", subtitle: "灯笼与烟花，热热闹闹",
            category: .festivals, scene: .lanterns,
            palette: p(0x4A0F16, 0x2A0A0E, 0xFFD166, 0xFF6B5E, 0x1A0608, 0xFFE6A8),
            autoRule: .lunarFestival(month: 1, day: 1, span: 7)
        ),
        IslandSceneTheme(
            id: "mothersDay", name: "母亲节", subtitle: "康乃馨飘下来，落在肩头",
            category: .festivals, scene: .petals,
            palette: p(0x3A1F2E, 0x4A2A38, 0xFFB7C8, 0xFFD9A8, 0x1F1018, 0xFFF0E6),
            autoRule: .nthWeekday(month: 5, weekday: 1, nth: 2)
        ),
        IslandSceneTheme(
            id: "qingming", name: "清明", subtitle: "细雨里，柳枝轻轻摆",
            category: .festivals, scene: .rain,
            palette: p(0x1E3A3A, 0x2A4A42, 0xA8D8C8, 0xD8E8D8, 0x0C1F1C, 0xE8FFF8),
            autoRule: .solarTerm(month: 4, day: 4, span: 1)
        ),
        IslandSceneTheme(
            id: "dragonBoat", name: "端午", subtitle: "艾草、龙舟和水面的鼓点",
            category: .festivals, scene: .bamboo,
            palette: p(0x1E3A2E, 0x1B3A3A, 0xA8E6A1, 0xF7D774, 0x0F1F17, 0xE4FFE0),
            autoRule: .lunarFestival(month: 5, day: 5, span: 1)
        ),
        IslandSceneTheme(
            id: "doubleNinth", name: "重阳", subtitle: "登高望远，菊花满地",
            category: .festivals, scene: .leaves,
            palette: p(0x3A2A1E, 0x4A3524, 0xFFD166, 0xFF9A5E, 0x1F160E, 0xFFF0C2),
            autoRule: .lunarFestival(month: 9, day: 9, span: 1)
        ),
    ]

    /// 节气 8
    private static let solarTermThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "summerSolstice", name: "夏至", subtitle: "白天最长，太阳落在海面上",
            category: .solarTerms, scene: .waves,
            palette: p(0x1A3A5A, 0x0F4A5A, 0xFFE08A, 0x6FE0E8, 0x071C26, 0xFFF4D0),
            autoRule: .solarTerm(month: 6, day: 21, span: 5)
        ),
        IslandSceneTheme(
            id: "daxue", name: "大雪", subtitle: "雪把远山盖成一条线",
            category: .solarTerms, scene: .snow,
            palette: p(0x1A2A3D, 0x2E4258, 0xE6F1FF, 0xA8C8E8, 0x0D1724, 0xFFFFFF),
            autoRule: .solarTerm(month: 12, day: 7, span: 5)
        ),
        IslandSceneTheme(
            id: "jingzhe", name: "惊蛰", subtitle: "第一声春雷，把万物叫醒",
            category: .solarTerms, scene: .thunder,
            palette: p(0x1A2A3A, 0x243A2E, 0xC7E8A8, 0xF7E8A0, 0x0C1418, 0xE8FFF0),
            autoRule: .solarTerm(month: 3, day: 5, span: 5)
        ),
        IslandSceneTheme(
            id: "bailu", name: "白露", subtitle: "露水挂在草叶上",
            category: .solarTerms, scene: .fireflies,
            palette: p(0x1B2F45, 0x2A4A52, 0xBFE8E0, 0xE8F4C8, 0x0C1A22, 0xF0FFFA),
            autoRule: .solarTerm(month: 9, day: 7, span: 5)
        ),
        IslandSceneTheme(
            id: "lichun", name: "立春", subtitle: "冰化开，草芽探出头",
            category: .solarTerms, scene: .petals,
            palette: p(0x1E3A2E, 0x2E4A36, 0xA8E6A1, 0xF7D774, 0x0F1F17, 0xE4FFE0),
            autoRule: .solarTerm(month: 2, day: 4, span: 5)
        ),
        IslandSceneTheme(
            id: "mangzhong", name: "芒种", subtitle: "麦子低头，风吹成浪",
            category: .solarTerms, scene: .meadow,
            palette: p(0x2A3A1E, 0x4A4A26, 0xE8D87A, 0xA8D86A, 0x141C0C, 0xFFF4C2),
            autoRule: .solarTerm(month: 6, day: 5, span: 5)
        ),
        IslandSceneTheme(
            id: "guyu", name: "谷雨", subtitle: "雨丝落进新绿里",
            category: .solarTerms, scene: .rain,
            palette: p(0x1B3A3A, 0x244A42, 0x8FD3C1, 0xC7E8A8, 0x0C1F1C, 0xD8FFF4),
            autoRule: .solarTerm(month: 4, day: 20, span: 5)
        ),
        IslandSceneTheme(
            id: "shuangjiang", name: "霜降", subtitle: "一夜霜落，叶子红了",
            category: .solarTerms, scene: .leaves,
            palette: p(0x1E2A3A, 0x3A2A2A, 0xFFB07A, 0xE8E4F0, 0x0C121A, 0xFFF0E0),
            autoRule: .solarTerm(month: 10, day: 23, span: 5)
        ),
    ]

    /// 自然 15 + 每日一色（每日一色是我们自己加的，不算在 NookX 的 57 个里）
    private static let natureThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "clouds", name: "云上", subtitle: "云海在脚下慢慢流",
            category: .nature, scene: .clouds,
            palette: p(0x1A2440, 0x3A4A6A, 0xFFD9A8, 0xA8C8E8, 0x0C1424, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "mistyPeaks", name: "云雾青山", subtitle: "雾从山腰漫过去",
            category: .nature, scene: .peaks,
            palette: p(0x0F2A2A, 0x244A3A, 0xA8D8B8, 0xE8F4D0, 0x071414, 0xE8FFF0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "starryNight", name: "星夜", subtitle: "星星在头顶慢慢转",
            category: .nature, scene: .stars,
            palette: p(0x0E1230, 0x1B1F4A, 0xE8E4FF, 0xA8A0FF, 0x07091A, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "aurora", name: "极光", subtitle: "光幕在顶上起伏",
            category: .nature, scene: .aurora,
            palette: p(0x0A1A2A, 0x0E2E3A, 0x6FFFB0, 0xB07AFF, 0x050C16, 0xC8FFE0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "ocean", name: "海底", subtitle: "鱼群和气泡慢慢游",
            category: .nature, scene: .bubbles,
            palette: p(0x0B2A45, 0x0E3D55, 0x6FE0E8, 0xA8F0D8, 0x061A2A, 0xD8FFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "oceanWaves", name: "海浪", subtitle: "浪一层层推上来",
            category: .nature, scene: .waves,
            palette: p(0x0E2A47, 0x0B3B4A, 0x5FD3E8, 0xF7D774, 0x071A26, 0xA8ECF7),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "waterfall", name: "瀑布", subtitle: "水从崖上落下来，带起一层雾",
            category: .nature, scene: .waterfall,
            palette: p(0x12283A, 0x1B3A3A, 0xBFE8E8, 0x8FD3A8, 0x08141A, 0xF0FFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "cranes", name: "白鹤", subtitle: "白鹤从水面掠过",
            category: .nature, scene: .cranes,
            palette: p(0x1B2A2E, 0x2E4A3A, 0xF0F4F0, 0xD8E8D8, 0x0C1414, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "bambooForest", name: "竹林", subtitle: "竹林深处，风过叶响",
            category: .nature, scene: .bamboo,
            palette: p(0x122A1E, 0x1A3A2A, 0x8FD8A8, 0xC8E8B0, 0x08140C, 0xE4FFE8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "meadow", name: "草原", subtitle: "草浪一直推到天边",
            category: .nature, scene: .meadow,
            palette: p(0x1B3A3A, 0x2A4A2A, 0xA8E6A1, 0xF7E08A, 0x0C1A0C, 0xEFFFE4),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "fireflyGlow", name: "萤火", subtitle: "萤火在草间一明一灭",
            category: .nature, scene: .fireflies,
            palette: p(0x0E1E1A, 0x1A2A1E, 0xC8FF8A, 0xF7E8A0, 0x050C08, 0xF4FFD0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "rainyNight", name: "雨夜", subtitle: "雨敲着窗，灯还亮着",
            category: .nature, scene: .rain,
            palette: p(0x101B33, 0x1B2A45, 0xF2C572, 0x7FA8E8, 0x080F1C, 0xFFE2A8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "snowMountain", name: "雪山", subtitle: "雪顶映着天光",
            category: .nature, scene: .peaks,
            palette: p(0x14243A, 0x2A3A55, 0xE8F1FF, 0x9CC4E8, 0x0A1220, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "thunderstorm", name: "雷暴", subtitle: "乌云压下来，闪电劈开夜空",
            category: .nature, scene: .thunder,
            palette: p(0x141A2A, 0x1E2638, 0xC8D8FF, 0x8FA8E8, 0x080C14, 0xF0F4FF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "whale", name: "鲸", subtitle: "鲸从深海里慢慢游过",
            category: .nature, scene: .whale,
            palette: p(0x0B2A45, 0x0E3D55, 0x8FD8E8, 0xB8A8F0, 0x051624, 0xD8FFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "dailyColor", name: "每日一色", subtitle: "每天换一种天色",
            category: .nature, scene: .gradient,
            palette: p(0x1B2A4A, 0x2A3A5A, 0xFFD166, 0x8FD3E8, 0x0C1220, 0xFFF0C2),
            autoRule: nil
        ),
    ]

    /// 远方 5
    private static let afarThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "catOnRoof", name: "屋顶的猫", subtitle: "猫在屋顶看月亮",
            category: .afar, scene: .cat,
            palette: p(0x141C36, 0x24304F, 0xFFD27A, 0xA8B8E8, 0x0A0F1C, 0xFFF0C2),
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
        IslandSceneTheme(
            id: "snowTrain", name: "雪原列车", subtitle: "列车穿过雪原",
            category: .afar, scene: .train,
            palette: p(0x1A2A40, 0x2A3D55, 0xE8F1FF, 0xF2C572, 0x0C1624, 0xFFFFFF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "desertCaravan", name: "驼队", subtitle: "驼队走过落日沙丘",
            category: .afar, scene: .dunes,
            palette: p(0x4A2A1E, 0x6A3A26, 0xFFC27A, 0xFF8A5E, 0x24120C, 0xFFE0B0),
            autoRule: nil
        ),
    ]

    /// 童话 8
    private static let fairyTaleThemes: [IslandSceneTheme] = [
        IslandSceneTheme(
            id: "threePigs", name: "三只小猪", subtitle: "小屋里亮着灯，烟囱冒着烟",
            category: .fairyTales, scene: .forest,
            palette: p(0x2A2238, 0x3A2A2A, 0xFFD166, 0xFF9A7A, 0x14101C, 0xFFF0C8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "littleRedRidingHood", name: "小红帽", subtitle: "林子里，红斗篷一闪而过",
            category: .fairyTales, scene: .forest,
            palette: p(0x1A2430, 0x2A2A38, 0xFF6B6B, 0xFFB07A, 0x0C1018, 0xFFE0C8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "littleMermaid", name: "小美人鱼", subtitle: "珊瑚间，气泡往海面跑",
            category: .fairyTales, scene: .bubbles,
            palette: p(0x0E2A4A, 0x2A1A4A, 0xFF8AC8, 0x6FE0E8, 0x071226, 0xFFD8F0),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "jackAndBeanstalk", name: "杰克与魔豆", subtitle: "魔豆藤一夜长到云里",
            category: .fairyTales, scene: .beanstalk,
            palette: p(0x14283A, 0x1E3A2A, 0x8FD86A, 0xFFD9A0, 0x08140C, 0xF0FFC8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "cinderella", name: "灰姑娘", subtitle: "钟声快响了，城堡亮着灯",
            category: .fairyTales, scene: .castle,
            palette: p(0x1A1A40, 0x2A2A55, 0xBFD8FF, 0xFFD9A8, 0x08081C, 0xF0F4FF),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "alice", name: "爱丽丝", subtitle: "扑克牌从天上落下来",
            category: .fairyTales, scene: .cards,
            palette: p(0x1E1A3A, 0x2A2A4A, 0xFF8A8A, 0xA8D8FF, 0x0C0A1C, 0xFFF0D8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "snowWhite", name: "白雪公主", subtitle: "森林深处，苹果红得发亮",
            category: .fairyTales, scene: .forest,
            palette: p(0x1A2A3A, 0x2A3A2A, 0xFF6B6B, 0xFFE08A, 0x0A1414, 0xFFF4E8),
            autoRule: nil
        ),
        IslandSceneTheme(
            id: "aladdin", name: "阿拉丁神灯", subtitle: "神灯亮起，精灵升上夜空",
            category: .fairyTales, scene: .lamp,
            palette: p(0x1A1A3A, 0x2A1F2A, 0xFFD166, 0xB07AFF, 0x0C0A1A, 0xFFF0C2),
            autoRule: nil
        ),
    ]

    static let themes: [IslandSceneTheme] =
        seasonThemes + festivalThemes + solarTermThemes + natureThemes + afarThemes + fairyTaleThemes

    /// 改过名的老主题：用户偏好里存的旧 id 还能落到新主题上
    private static let legacyThemeIDs: [String: String] = [
        "springBreeze": "sakura",
        "summerNight": "oceanWaves",
    ]

    static func theme(id: String) -> IslandSceneTheme {
        let resolved = legacyThemeIDs[id] ?? id
        return themes.first { $0.id == resolved } ?? themes.first { $0.id == defaultThemeID } ?? themes[0]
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

    /// 十个有主题的节气在 2024–2035 年的实际交节日期（北京时间，按天文公式算好；
    /// 表外年份退回固定日期）。键是规则里写的「月-日」——清明和谷雨同在 4 月，按月存会撞；
    /// 节气按「交节当天起 span 天」生效（节气主题 5 天，清明 / 冬至当节日算 1 天）
    private static let solarTermDates: [String: [Int: (month: Int, day: Int)]] = [
        // 立春（2 月）
        "2-4": [
            2024: (2, 4), 2025: (2, 3), 2026: (2, 4), 2027: (2, 4),
            2028: (2, 4), 2029: (2, 3), 2030: (2, 4), 2031: (2, 4),
            2032: (2, 4), 2033: (2, 3), 2034: (2, 4), 2035: (2, 4),
        ],
        // 惊蛰（3 月）
        "3-5": [
            2024: (3, 5), 2025: (3, 5), 2026: (3, 5), 2027: (3, 6),
            2028: (3, 5), 2029: (3, 5), 2030: (3, 5), 2031: (3, 6),
            2032: (3, 5), 2033: (3, 5), 2034: (3, 5), 2035: (3, 6),
        ],
        // 清明（4 月）
        "4-4": [
            2024: (4, 4), 2025: (4, 4), 2026: (4, 5), 2027: (4, 5),
            2028: (4, 4), 2029: (4, 4), 2030: (4, 5), 2031: (4, 5),
            2032: (4, 4), 2033: (4, 4), 2034: (4, 5), 2035: (4, 5),
        ],
        // 谷雨（4 月）
        "4-20": [
            2024: (4, 19), 2025: (4, 20), 2026: (4, 20), 2027: (4, 20),
            2028: (4, 19), 2029: (4, 20), 2030: (4, 20), 2031: (4, 20),
            2032: (4, 19), 2033: (4, 20), 2034: (4, 20), 2035: (4, 20),
        ],
        // 芒种（6 月）
        "6-5": [
            2024: (6, 5), 2025: (6, 5), 2026: (6, 5), 2027: (6, 6),
            2028: (6, 5), 2029: (6, 5), 2030: (6, 5), 2031: (6, 6),
            2032: (6, 5), 2033: (6, 5), 2034: (6, 5), 2035: (6, 6),
        ],
        // 夏至（6 月）
        "6-21": [
            2024: (6, 21), 2025: (6, 21), 2026: (6, 21), 2027: (6, 21),
            2028: (6, 21), 2029: (6, 21), 2030: (6, 21), 2031: (6, 21),
            2032: (6, 21), 2033: (6, 21), 2034: (6, 21), 2035: (6, 21),
        ],
        // 白露（9 月）
        "9-7": [
            2024: (9, 7), 2025: (9, 7), 2026: (9, 7), 2027: (9, 8),
            2028: (9, 7), 2029: (9, 7), 2030: (9, 7), 2031: (9, 8),
            2032: (9, 7), 2033: (9, 7), 2034: (9, 7), 2035: (9, 8),
        ],
        // 霜降（10 月）
        "10-23": [
            2024: (10, 23), 2025: (10, 23), 2026: (10, 23), 2027: (10, 23),
            2028: (10, 23), 2029: (10, 23), 2030: (10, 23), 2031: (10, 23),
            2032: (10, 23), 2033: (10, 23), 2034: (10, 23), 2035: (10, 23),
        ],
        // 大雪（12 月）
        "12-7": [
            2024: (12, 6), 2025: (12, 7), 2026: (12, 7), 2027: (12, 7),
            2028: (12, 6), 2029: (12, 7), 2030: (12, 7), 2031: (12, 7),
            2032: (12, 6), 2033: (12, 7), 2034: (12, 7), 2035: (12, 7),
        ],
        // 冬至（12 月）
        "12-22": [
            2024: (12, 21), 2025: (12, 21), 2026: (12, 22), 2027: (12, 22),
            2028: (12, 21), 2029: (12, 21), 2030: (12, 22), 2031: (12, 22),
            2032: (12, 21), 2033: (12, 21), 2034: (12, 22), 2035: (12, 22),
        ],
    ]

    /// 某年某个节气的实际交节日期；表外年份退回规则里写的固定日期
    static func solarTermDate(month: Int, day: Int, year: Int) -> (month: Int, day: Int) {
        solarTermDates["\(month)-\(day)"]?[year] ?? (month, day)
    }

    /// 某年某月第 n 个星期几（weekday 用公历：1 周日 … 7 周六；母亲节 5 月第 2 个周日、感恩节 11 月第 4 个周四）
    static func nthWeekdayDate(month: Int, weekday: Int, nth: Int, year: Int, calendar: Calendar) -> (month: Int, day: Int)? {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) else { return nil }
        let firstWeekday = calendar.component(.weekday, from: first)
        let offset = (weekday - firstWeekday + 7) % 7
        let day = 1 + offset + (nth - 1) * 7
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.month, from: date) == month,
              calendar.component(.day, from: date) == day else { return nil }
        return (month, day)
    }

    /// 随时令：固定节日 > 农历节日 > 第 n 个星期几（母亲节 / 感恩节）> 节气（交节起 span 天）> 季节兜底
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
        // 第 n 个星期几（母亲节 / 感恩节）
        for theme in themes {
            if case .nthWeekday(let m, let weekday, let nth) = theme.autoRule,
               let target = nthWeekdayDate(month: m, weekday: weekday, nth: nth, year: year, calendar: calendar),
               target.month == month, target.day == day {
                return theme.id
            }
        }
        // 节气：交节当天起 span 天（按年份查实际交节日；清明 / 冬至当节日算 1 天）
        let today = calendar.startOfDay(for: date)
        for theme in themes {
            if case .solarTerm(let m, let d, let span) = theme.autoRule {
                let actual = solarTermDate(month: m, day: d, year: year)
                guard let termDate = calendar.date(from: DateComponents(year: year, month: actual.month, day: actual.day)) else { continue }
                let diff = calendar.dateComponents([.day], from: calendar.startOfDay(for: termDate), to: today).day ?? -1
                if diff >= 0, diff < span { return theme.id }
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
    @Published private(set) var artStyle: IslandThemeArtStyle = .cinematic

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
            Defaults.publisher(.islandThemeEdgeDecorations, options: []).map { _ in () }.eraseToAnyPublisher(),
            Defaults.publisher(.islandThemeArtStyle, options: []).map { _ in () }.eraseToAnyPublisher()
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
        let style = Defaults[.islandThemeArtStyle]
        if activeTheme != theme { activeTheme = theme }
        if self.palette != palette { self.palette = palette }
        if timeOfDay != tod { timeOfDay = tod }
        if isEnabled != enabled { isEnabled = enabled }
        if self.density != density { self.density = density }
        if pointerInteraction != pointer { pointerInteraction = pointer }
        if edgeDecorations != edge { edgeDecorations = edge }
        if artStyle != style { artStyle = style }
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
            "artStyle": artStyle.rawValue,
            "artStyleCount": IslandThemeArtStyle.allCases.count,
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
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 2, 14), calendar: calendar) == "valentinesDay",
              "2 月 14 日应该是情人节")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 6, 1), calendar: calendar) == "childrensDay",
              "6 月 1 日应该是儿童节")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 10, 31), calendar: calendar) == "halloween",
              "10 月 31 日应该是万圣")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 24), calendar: calendar) == "christmasEve",
              "12 月 24 日应该是圣诞夜")
        // 第 n 个星期几：2027 母亲节 5/9、感恩节 11/25
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 5, 9), calendar: calendar) == "mothersDay",
              "2027-05-09 应该是母亲节")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 11, 25), calendar: calendar) == "thanksgiving",
              "2027-11-25 应该是感恩节")
        // 季节兜底：春樱花 / 夏荷塘 / 秋落叶 / 冬初雪
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 3, 15), calendar: calendar) == "sakura",
              "3 月中应该是樱花")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 7, 15), calendar: calendar) == "lotusPond",
              "7 月中应该是荷塘")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 10, 15), calendar: calendar) == "autumnLeaves",
              "10 月中应该是落叶")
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
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 25), calendar: calendar) == "sakura",
              "谷雨 5 天后回季节主题")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 7), calendar: calendar) == "daxue",
              "12 月 7 日大雪")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 12), calendar: calendar) == "firstSnow",
              "大雪 5 天后回季节主题")
        // 新节气：惊蛰 / 芒种 / 夏至 / 霜降
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 3, 6), calendar: calendar) == "jingzhe",
              "2027 惊蛰是 3 月 6 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 3, 10), calendar: calendar) == "jingzhe",
              "惊蛰第 5 天还是惊蛰")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 3, 11), calendar: calendar) == "sakura",
              "惊蛰 5 天后回春季")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 6, 6), calendar: calendar) == "mangzhong",
              "2027 芒种是 6 月 6 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 6, 21), calendar: calendar) == "summerSolstice",
              "2027 夏至是 6 月 21 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 10, 23), calendar: calendar) == "shuangjiang",
              "2027 霜降是 10 月 23 日")
        // 清明 / 冬至当节日算 1 天（2027 清明 4/5、冬至 12/22）
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 5), calendar: calendar) == "qingming",
              "2027 清明是 4 月 5 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 6), calendar: calendar) == "sakura",
              "清明只算当天")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 4, 4), calendar: calendar) == "sakura",
              "2027-04-04 还没到清明")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 22), calendar: calendar) == "winterSolstice",
              "2027 冬至是 12 月 22 日")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 12, 23), calendar: calendar) == "firstSnow",
              "冬至只算当天")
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
        // 元宵 / 端午 / 中秋 / 七夕 / 重阳（2027 年）
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 2, 20), calendar: calendar) == "lanternFestival",
              "2027-02-20 元宵")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 6, 9), calendar: calendar) == "dragonBoat",
              "2027-06-09 端午")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 9, 15), calendar: calendar) == "midAutumn",
              "2027-09-15 中秋")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 8, 8), calendar: calendar) == "qixi",
              "2027-08-08 七夕")
        check(IslandThemeCatalog.autoThemeID(for: date(2027, 10, 8), calendar: calendar) == "doubleNinth",
              "2027-10-08 重阳")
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
        check(IslandThemeCatalog.autoThemeID(for: date(2028, 4, 18), calendar: calendar) == "sakura",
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
        // 分类计数：NookX 57 个（四季 4 / 节日 17 / 节气 8 / 自然 15 / 远方 5 / 童话 8）+ 每日一色
        check(IslandThemeCatalog.themes.count == 58, "主题库应该有 58 个主题（NookX 57 + 每日一色）")
        check(IslandThemeCatalog.count(in: .seasons) == 4, "四季应该 4 个")
        check(IslandThemeCatalog.count(in: .festivals) == 17, "节日应该 17 个")
        check(IslandThemeCatalog.count(in: .solarTerms) == 8, "节气应该 8 个")
        check(IslandThemeCatalog.count(in: .nature) == 16, "自然 15 个 + 每日一色")
        check(IslandThemeCatalog.count(in: .afar) == 5, "远方应该 5 个")
        check(IslandThemeCatalog.count(in: .fairyTales) == 8, "童话应该 8 个")
        check(IslandThemeCatalog.themes.allSatisfy { IslandThemeCatalog.theme(id: $0.id).id == $0.id }, "主题 id 不重复")
        check(IslandThemeCatalog.theme(id: "不存在").id == IslandThemeCatalog.defaultThemeID, "未知主题回退到默认")
        check(IslandThemeCatalog.theme(id: "springBreeze").id == "sakura", "旧主题 id 落到樱花")
        check(IslandThemeCatalog.theme(id: "summerNight").id == "oceanWaves", "旧主题 id 落到海浪")
        // 画风
        check(IslandThemeArtStyle.allCases.count == 4, "画风应该 4 种")
        let basePalette = IslandThemeCatalog.theme(id: "firstSnow").palette
        let mono = basePalette.styled(.monoNight)
        check(abs(mono.accent.r - mono.accent.g) < 0.12 && abs(mono.accent.g - mono.accent.b) < 0.12,
              "素夜应该转成银白单色")
        check(basePalette.styled(.ink).accent != basePalette.accent, "拓墨应该换成墨色纸白")
        check(basePalette.adjusted(for: .dawn).styled(.ink) != basePalette.adjusted(for: .night).styled(.ink),
              "拓墨也要跟着天光变")
        let dailyInk1 = IslandThemeCatalog.palette(for: daily, date: date(2027, 1, 1), calendar: calendar).styled(.ink)
        let dailyInk2 = IslandThemeCatalog.palette(for: daily, date: date(2027, 7, 1), calendar: calendar).styled(.ink)
        check(dailyInk1 != dailyInk2, "拓墨也要跟着每日一色变")
        check(basePalette.styled(.cinematic) == basePalette, "电影不应该改配色")
        check(IslandThemeManager.densityValue(0) < IslandThemeManager.densityValue(2), "浓度档位递增")
        return failures
    }
}
#endif
