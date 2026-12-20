import SwiftUI

/// 灵动岛设置的视觉令牌。数值和配色是对着 NookX 的设置窗口逐项量的：
/// 窗口 800×665、左栏 155（收起 70）、右侧圆角面板上右下各留边 10、卡片圆角 12、
/// 开关行高 44、分段 36 高、恒深色。以后调样式只动这里
enum IslandTheme {
    /// 配色。灵动岛的东西永远是深色，不用语义色
    enum Palette {
        /// 窗口底 = 左栏底
        static let window = Color(islandHex: 0x1A1A1A)
        /// 右侧内容面板
        static let panel = Color(islandHex: 0x303030)
        /// 设置卡片
        static let card = Color(islandHex: 0x3E3E3E)
        /// 分段控件的轨道
        static let track = Color(islandHex: 0x5A5A5A)
        /// 弹出按钮
        static let popup = Color(islandHex: 0x515151)
        /// 卡片里的灰按钮
        static let button = Color(islandHex: 0x4C4C4C)
        /// 「展开态组件」两张卡里药丸的底：比卡片略亮
        static let pill = Color(islandHex: 0x484848)
        /// 头部的导航胶囊和文字按钮
        static let chrome = Color(islandHex: 0x505052)
        /// 搜索框
        static let field = Color(islandHex: 0x333333)
        /// 左栏选中的那一行
        static let selectedRow = Color(islandHex: 0x404040)
        /// 强调蓝：选中的分段、开关、主按钮
        static let accent = Color(islandHex: 0x6CB6FA)
        /// 强调蓝的亮端（分段选中块向右渐亮）
        static let accentLight = Color(islandHex: 0x8CC6FB)
        static let text = Color(islandHex: 0xF2F2F2)
        static let secondaryText = Color(islandHex: 0x8E8E8E)
        static let sectionTitle = Color(islandHex: 0xB5B5B5)
        /// 行间的点状分隔线
        static let dotted = Color(islandHex: 0x6A6A6A)
        /// 滑杆没走过的那段
        static let offTrack = Color(islandHex: 0x4A4A4A)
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
        static let segmentedHeight: CGFloat = 36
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
        static let subtitle = Font.system(size: 11)
        static let caption = Font.system(size: 10)
        static let button = Font.system(size: 13, weight: .semibold)
        static let smallButton = Font.system(size: 11, weight: .semibold)
        static let primary = Font.system(size: 15, weight: .bold)
    }

    /// 选中的分段、主按钮用的蓝：从左到右略微变亮
    static let accentGradient = LinearGradient(
        colors: [Palette.accent, Palette.accentLight],
        startPoint: .leading, endPoint: .trailing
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

        /// 上浅下深的两个端色
        var colors: (Color, Color) {
            switch self {
            case .blue: (Color(islandHex: 0x6AA0F5), Color(islandHex: 0x4F84EC))
            case .purple: (Color(islandHex: 0xB49BF8), Color(islandHex: 0x9376EE))
            case .teal: (Color(islandHex: 0x45C2E0), Color(islandHex: 0x2BA3CC))
            case .tan: (Color(islandHex: 0xC2A67A), Color(islandHex: 0xA98B5E))
            case .pink: (Color(islandHex: 0xEE85D0), Color(islandHex: 0xDD5FB4))
            case .sky: (Color(islandHex: 0x6FD0F8), Color(islandHex: 0x47B6EC))
            case .coral: (Color(islandHex: 0xF59468), Color(islandHex: 0xEE7448))
            case .magenta: (Color(islandHex: 0xF577BE), Color(islandHex: 0xE85AA6))
            case .amber: (Color(islandHex: 0xF8C050), Color(islandHex: 0xEEA533))
            case .tomato: (Color(islandHex: 0xF4867A), Color(islandHex: 0xEA665C))
            case .indigo: (Color(islandHex: 0x9FA9F7), Color(islandHex: 0x8490EF))
            case .bronze: (Color(islandHex: 0xE0B066), Color(islandHex: 0xCD9A4C))
            case .steel: (Color(islandHex: 0xC2CCDC), Color(islandHex: 0xA7B4C9))
            case .gray: (Color(islandHex: 0xCDCDD1), Color(islandHex: 0xB5B5BA))
            case .lavender: (Color(islandHex: 0xD3D7EA), Color(islandHex: 0xBCC2DD))
            case .mint: (Color(islandHex: 0x7BDBA2), Color(islandHex: 0x5FCB8B))
            case .aqua: (Color(islandHex: 0x86D6C4), Color(islandHex: 0x66C4B0))
            case .green: (Color(islandHex: 0x5FCF9A), Color(islandHex: 0x3FB87E))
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
            .foregroundStyle(enabled ? Color.white : IslandTheme.Palette.secondaryText)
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
                .foregroundStyle(enabled ? .white : IslandTheme.Palette.secondaryText)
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
