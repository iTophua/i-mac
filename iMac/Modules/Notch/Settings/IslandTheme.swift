import SwiftUI

/// 灵动岛设置的视觉令牌。数值和配色是对着 NookX 的设置窗口逐项量的：
/// 窗口 800×665、左栏 155（收起 70）、右侧圆角面板上右下各留边 10、卡片圆角 12、
/// 开关行高 44、分段 35 高。深浅色跟随系统：深色是 NookX 夜里的样子；浅色是它白天的
/// 「天光」灰调——左栏 `#BDBDBD`、面板 `#E2E2E2`、卡片 `#DBDBDB`、蓝 `#3BA7FF`
/// （2026-12-21 实拍取样）。以后调样式只动这里
enum IslandTheme {
    /// 配色。浅色 / 深色各一副，用动态 NSColor 按绘制外观解析——整棵设置页跟着系统
    /// 深浅色切换，不用每个视图自己读 `colorScheme`；里面硬编码的悬停底 / 按钮字色
    /// 也收成这里的令牌，浅色下才不会白字压浅底
    enum Palette {
        /// 窗口底 = 左栏底（NookX 浅色左栏是灰雾底 `#BDBDBD`）
        static let window = AdaptiveColor(0xBDBDBD, 0x1A1A1A).color
        /// 右侧内容面板
        static let panel = AdaptiveColor(0xE2E2E2, 0x303030).color
        /// 设置卡片（浅色下比面板深一档的灰 `#DBDBDB`，同 NookX）
        static let card = AdaptiveColor(0xDBDBDB, 0x3E3E3E).color
        /// 分段控件的轨道（2026-12-24 实测 NookX 白天的轨道是 `#BFBFBF`，比卡片深一档）
        static let track = AdaptiveColor(0xBFBFBF, 0x5A5A5A).color
        /// 弹出按钮
        static let popup = AdaptiveColor(0xCFCFCF, 0x515151).color
        /// 卡片里的灰按钮（浅色下比卡片亮一档，像 NookX 卡片里的白灰药丸）
        static let button = AdaptiveColor(0xE9E9E9, 0x4C4C4C).color
        /// 「展开态组件」两张卡里药丸的底：和卡片差一档
        static let pill = AdaptiveColor(0xE5E5E5, 0x484848).color
        /// 头部的导航胶囊和文字按钮（NookX 浅色是白药丸）
        static let chrome = AdaptiveColor(0xFFFFFF, 0x505052).color
        /// 搜索框（浅色下比左栏底深一档 `#B3B3B3`）
        static let field = AdaptiveColor(0xB3B3B3, 0x333333).color
        /// 左栏选中的那一行（浅色下 `#ABABAB`）
        static let selectedRow = AdaptiveColor(0xABABAB, 0x404040).color
        /// 强调蓝：开关、滑杆、主按钮。浅色下是 NookX 的亮天蓝 `#3BA7FF`
        static let accent = AdaptiveColor(0x3BA7FF, 0x6CB6FA).color
        /// 强调蓝的亮端（滑杆强调渐变的亮端；分段选中块改走 `pillEdge` 了）
        static let accentLight = AdaptiveColor(0x5FB6FF, 0x8CC6FB).color
        /// 分段控件选中块的柔光边：饱和蓝的芯（accent）上下各渐隐到这个亮蓝
        /// （2026-12-24 实测 NookX 白天的药丸：芯 `#3BA7FF`、晕 `#9ED2FF`——是上下柔光，不是左右渐变）
        static let pillEdge = AdaptiveColor(0x9ED2FF, 0x8CC6FB).color
        /// 蓝色选中块上的字：浅深两色都是白（`buttonText` 是配灰底按钮的，浅色是墨字，别用错）
        static let segmentText = Color.white
        static let text = AdaptiveColor(0x1D1D20, 0xF2F2F2).color
        static let secondaryText = AdaptiveColor(0x666668, 0x8E8E8E).color
        static let sectionTitle = AdaptiveColor(0x6E6E70, 0xB5B5B5).color
        /// 行间的点状分隔线（NookX 浅色是带点蓝灰的细点线）
        static let dotted = AdaptiveColor(0xBFC4CC, 0x6A6A6A).color
        /// 滑杆没走过的那段
        static let offTrack = AdaptiveColor(0xC6C6C6, 0x4A4A4A).color
        /// 滑杆圆钮的描边：浅色下压深一点，白圆钮在浅灰轨道上才有边
        static let knobRim = AdaptiveColor(0x9FC2EC, 0xBFE0FE).color
        /// 灰按钮 / 导航胶囊 / 弹出块上的字色和图标色（深色下是白的，浅色下是墨色）
        static let buttonText = AdaptiveColor(0x1D1D20, 0xFFFFFF).color
        /// 行和药丸的悬停底：深色下垫一层白，浅色下垫一层黑
        static let hover = AdaptiveColor(inkAlpha: 0.06, whiteAlpha: 0.06).color
        /// 玻璃小样（HUD 预览）的描边：浅色下墨色 10%，深色下白色 10%
        static let hairline = AdaptiveColor(inkAlpha: 0.10, whiteAlpha: 0.10).color
    }

    /// 状态色（成功 / 提醒 / 错误 / 警示 / 紫）：浅色下压深一档，压在灰卡片上才读得出；
    /// 深色下保持原来的亮色
    enum Status {
        static let ok = AdaptiveColor(0x1E8E3E, 0x34C759).color
        static let warn = AdaptiveColor(0xB25000, 0xFF9F0A).color
        static let bad = AdaptiveColor(0xD70015, 0xFF453A).color
        static let caution = AdaptiveColor(0x9A6700, 0xFFD60A).color
        static let purple = AdaptiveColor(0x8944AB, 0xBF5AF2).color
    }

    enum Metric {
        /// 装进设置窗口时这一块想要多大：NookX 的设置窗口就是这个尺寸，
        /// 模块页分到的地方不够时设置窗口会长到放得下
        static let preferredWidth: CGFloat = 800
        static let preferredHeight: CGFloat = 665
        /// 左栏顶上留的空
        static let sidebarTop: CGFloat = 14
        /// 左栏宽；收起后只剩图标
        static let sidebarWidth: CGFloat = 155
        static let sidebarRailWidth: CGFloat = 70
        /// 内容面板离这一块上 / 右 / 下边的距离
        static let panelInset: CGFloat = 10
        static let panelRadius: CGFloat = 12
        /// 面板里的头部（导航胶囊那一行）高；内容从它下面滚过
        static let headerHeight: CGFloat = 64
        /// 滚动内容第一段的标题离面板顶多远
        static let contentTop: CGFloat = 73
        static let contentBottom: CGFloat = 28
        /// 内容列离面板左右边的距离
        static let columnInset: CGFloat = 20
        /// 卡片比内容列每边宽出去一点
        static let cardBleed: CGFloat = 4
        static let cardRadius: CGFloat = 12
        /// 并排的两张卡（主页「展开态组件」）的圆角：NookX 这两张比别的卡更圆一点
        static let pairedCardRadius: CGFloat = 16
        /// 卡片里左右内边距
        static let cardPadding: CGFloat = 16
        /// 行的上留白；开关行的下留白也是它
        static let rowPadding: CGFloat = 14
        /// 一行标签文字的高
        static let labelHeight: CGFloat = 16
        /// 叠放行：标签下面到控件的距离
        static let stackedGap: CGFloat = 14
        /// 叠放行的控件下面到下一行的距离（连同下一行的上留白 14 是 26）
        static let stackedBottom: CGFloat = 12
        /// 带磁贴的行（标题 + 副标题）
        static let iconRowHeight: CGFloat = 55
        /// 通栏分段控件的高（NookX 实测 35；选中块 30，离轨道上下各 2.5）
        static let segmentedHeight: CGFloat = 35
        /// 不带轨道的分段（预览的「紧凑态 / 展开态」那颗）：NookX 实测 28，选中块满高
        static let bareSegmentedHeight: CGFloat = 28
        static let sliderHeight: CGFloat = 24
        static let sliderKnob: CGFloat = 22
        static let popupWidth: CGFloat = 140
        static let popupHeight: CGFloat = 28
        static let buttonHeight: CGFloat = 28
        /// 段落标题右边那种小的「重置」
        static let smallButtonHeight: CGFloat = 15
    }

    enum Typography {
        static let pageTitle = Font.system(size: 17, weight: .semibold)
        static let sectionTitle = Font.system(size: 13, weight: .semibold)
        static let sidebar = Font.system(size: 13, weight: .semibold)
        static let row = Font.system(size: 13)
        static let rowStrong = Font.system(size: 13, weight: .semibold)
        /// 分段控件每一格的字（NookX 实测约 12.5，比行字小半号才显得轻）
        static let segment = Font.system(size: 12.5, weight: .medium)
        static let subtitle = Font.system(size: 11)
        static let caption = Font.system(size: 10)
        static let button = Font.system(size: 13, weight: .semibold)
        static let smallButton = Font.system(size: 11, weight: .semibold)
        static let primary = Font.system(size: 15, weight: .bold)
    }

    /// 滑杆走过的那段用的强调渐变：从左到右略微变亮
    static let accentGradient = LinearGradient(
        colors: [Palette.accent, Palette.accentLight],
        startPoint: .leading, endPoint: .trailing
    )

    /// 分段控件的选中块：饱和蓝的芯、上下各渐隐到亮蓝的柔光边（NookX 实测是上下渐隐，
    /// 不是左右渐变；浅色芯 `#3BA7FF` / 晕 `#9ED2FF`，深色 `#6CB6FA` / `#8CC6FB`）
    static let segmentGradient = LinearGradient(
        stops: [
            .init(color: Palette.pillEdge, location: 0),
            .init(color: Palette.accent, location: 0.27),
            .init(color: Palette.accent, location: 0.73),
            .init(color: Palette.pillEdge, location: 1),
        ],
        startPoint: .top, endPoint: .bottom
    )
}

extension Color {
    init(islandHex hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - 图标磁贴

/// 彩色圆角方块里一个白色符号。左栏 20、页头 22、卡片里 26，三处同一个样子
struct IslandTile: View {
    enum Tint: Equatable {
        case blue, purple, teal, tan, pink, sky, coral, magenta, amber, tomato
        case indigo, bronze, steel, gray, lavender, mint, aqua, green

        /// 上浅下深的两个端色。浅色下用深一档的同一色相（原来那套粉彩是给深底调的，
        /// 压在浅色左栏 / 卡片上发白），深色下保持原来那套
        var colors: (Color, Color) {
            switch self {
            case .blue: (AdaptiveColor(0x5B93F0, 0x6AA0F5).color, AdaptiveColor(0x3F78E0, 0x4F84EC).color)
            case .purple: (AdaptiveColor(0x9F84F0, 0xB49BF8).color, AdaptiveColor(0x7F63E6, 0x9376EE).color)
            case .teal: (AdaptiveColor(0x2FB5D4, 0x45C2E0).color, AdaptiveColor(0x1C97BE, 0x2BA3CC).color)
            case .tan: (AdaptiveColor(0xB59466, 0xC2A67A).color, AdaptiveColor(0x9B7C50, 0xA98B5E).color)
            case .pink: (AdaptiveColor(0xE56BC4, 0xEE85D0).color, AdaptiveColor(0xD24DA8, 0xDD5FB4).color)
            case .sky: (AdaptiveColor(0x4FBEEA, 0x6FD0F8).color, AdaptiveColor(0x2FA8DC, 0x47B6EC).color)
            case .coral: (AdaptiveColor(0xEC7B50, 0xF59468).color, AdaptiveColor(0xDF5E34, 0xEE7448).color)
            case .magenta: (AdaptiveColor(0xE85FAE, 0xF577BE).color, AdaptiveColor(0xD64093, 0xE85AA6).color)
            case .amber: (AdaptiveColor(0xE0A526, 0xF8C050).color, AdaptiveColor(0xCB8E14, 0xEEA533).color)
            case .tomato: (AdaptiveColor(0xE96A5D, 0xF4867A).color, AdaptiveColor(0xD94D42, 0xEA665C).color)
            case .indigo: (AdaptiveColor(0x8792F0, 0x9FA9F7).color, AdaptiveColor(0x6B78E6, 0x8490EF).color)
            case .bronze: (AdaptiveColor(0xCE9E4E, 0xE0B066).color, AdaptiveColor(0xB88636, 0xCD9A4C).color)
            case .steel: (AdaptiveColor(0x9EACC2, 0xC2CCDC).color, AdaptiveColor(0x8293AD, 0xA7B4C9).color)
            case .gray: (AdaptiveColor(0xA8A8AE, 0xCDCDD1).color, AdaptiveColor(0x8F8F96, 0xB5B5BA).color)
            case .lavender: (AdaptiveColor(0xAEB5D4, 0xD3D7EA).color, AdaptiveColor(0x969EC3, 0xBCC2DD).color)
            case .mint: (AdaptiveColor(0x55C883, 0x7BDBA2).color, AdaptiveColor(0x3AB16B, 0x5FCB8B).color)
            case .aqua: (AdaptiveColor(0x5FC3AF, 0x86D6C4).color, AdaptiveColor(0x44AD98, 0x66C4B0).color)
            case .green: (AdaptiveColor(0x3FBA7E, 0x5FCF9A).color, AdaptiveColor(0x2AA065, 0x3FB87E).color)
            }
        }
    }

    let symbol: String
    let tint: Tint
    let size: CGFloat
    var radius: CGFloat?

    init(_ symbol: String, tint: Tint, size: CGFloat, radius: CGFloat? = nil) {
        self.symbol = symbol
        self.tint = tint
        self.size = size
        self.radius = radius
    }

    var body: some View {
        let colors = tint.colors
        RoundedRectangle(cornerRadius: radius ?? size * 0.3, style: .continuous)
            .fill(LinearGradient(colors: [colors.0, colors.1], startPoint: .top, endPoint: .bottom))
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.56, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - 按钮

/// 两种圆角按钮：
/// - `.gray`：卡片里的「预览 / 录制快捷键 / 打开启动台」，28 高，圆角 10，底色比卡片浅一点；
/// - `.chrome`：面板头部右上角的文字按钮，28 高，圆角 10
struct IslandPillButton: View {
    enum Style {
        case gray, chrome

        var height: CGFloat { IslandTheme.Metric.buttonHeight }

        var fill: Color {
            self == .gray ? IslandTheme.Palette.button : IslandTheme.Palette.chrome
        }
    }

    let title: String
    var systemImage: String?
    var style: Style = .gray
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .bold))
                }
                Text(title)
            }
            .font(IslandTheme.Typography.button)
            .foregroundStyle(enabled ? IslandTheme.Palette.buttonText : IslandTheme.Palette.secondaryText)
            .padding(.horizontal, 13)
            .frame(height: style.height)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(style.fill))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
    }
}

/// 面板头部右上角的圆形图标钮（图标-only 的「重置」）
struct IslandChromeButton: View {
    let systemImage: String
    let help: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? IslandTheme.Palette.buttonText : IslandTheme.Palette.secondaryText)
                .frame(width: 36, height: 32)
                .background(Capsule().fill(IslandTheme.Palette.chrome))
                .contentShape(Capsule())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 段落标题右边那种小字按钮（「↺ 重置」「+ 新任务」）：15 高，不画底
struct IslandSmallButton: View {
    let title: String
    var systemImage: String?
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 10, weight: .bold))
                }
                Text(title)
            }
            .font(IslandTheme.Typography.smallButton)
            .foregroundStyle(enabled ? IslandTheme.Palette.secondaryText : IslandTheme.Palette.secondaryText.opacity(0.45))
            .frame(minHeight: IslandTheme.Metric.smallButtonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .disabled(!enabled)
    }
}

/// 标签后面的小 ⓘ：悬停出说明
struct IslandInfoBadge: View {
    let text: String

    var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 13))
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .help(text)
            .accessibilityLabel(text)
    }
}
