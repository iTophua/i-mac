import SwiftUI

/// 启动台里非应用入口的图标：入口属于谁，就用谁的颜色；图标说明它是哪个动作。
///
/// 内置模块的配色和图标在这里内置，画成实色磁贴（DSTile）。颜色一律取 app 里现成的
/// 出处，不另起一套：
/// - 模块的命令 → 模块身份色（与设置侧栏的磁贴、面板色晕同源）；
/// - 监控维护中心各页的入口 → 窗口左栏那一页的磁贴，颜色和图标都一样；
/// - 设置 → 石墨灰（设置侧栏「通用」同款），灵动岛 → 黑磁贴（设置侧栏同款）；
/// - 自检命令（Debug 构建才有）→ 同样的石墨灰，不跟正式入口抢眼。
///
/// 插件的入口不套实色磁贴，图标和颜色都由插件清单说了算（plugin.json）：
/// - 带了图标文件（icon）：原样用，图标自己的颜色就是它的颜色；
/// - 只声明了 SF Symbol（symbol）：图标染色——符号用插件的颜色（color）画，底下垫一层
///   同色的浅底；
/// - 都没有：默认图标（拼图）配默认色，同一种画法。
/// 插件声明的命令跟插件走：命令自己的 symbol / color 优先，没有就用插件的。
@MainActor
enum LauncherEntryStyle {
    /// 没声明颜色的插件用的默认色：插件模块的身份色（设置侧栏里「插件」那一格同色）
    private static let defaultPluginLight = ModuleIdentity.plugins.light.accent
    private static let defaultPluginDark = ModuleIdentity.plugins.dark.accent

    /// 插件没声明图标、也没带图标文件时画的图标
    static let pluginFallbackSymbol = "puzzlepiece.extension"

    /// 网页搜索入口（不属于任何模块，沿用它原来的一对颜色）
    static let webSearch = TileStyle.custom(gradient: [.teal, .blue], glow: .teal)

    /// 启动台入口磁贴 / 染色图标的边长（图标位本身是 44pt，应用图标和插件的图标文件占满）
    private static let iconSize: CGFloat = 34

    // MARK: - 命令

    /// 是不是插件声明的命令（id 形如 plugin.<插件 id>.<命令 id>）
    static func isPluginCommand(_ command: CommandRegistry.Command) -> Bool {
        command.id.hasPrefix("plugin.")
    }

    /// 命令入口的图标：插件的命令是染色图标，其余是实色磁贴
    @ViewBuilder
    static func icon(for command: CommandRegistry.Command) -> some View {
        if isPluginCommand(command) {
            DSTintedIcon(
                symbol: pluginSymbol(command.symbolName),
                light: pluginTint(command.accent).light,
                dark: pluginTint(command.accent).dark,
                size: iconSize
            )
        } else {
            DSTile(symbol: symbol(for: command), style: tileStyle(for: command), size: iconSize)
        }
    }

    /// 内置命令的磁贴配色（插件的命令不走这里，见 icon(for:)）
    static func tileStyle(for command: CommandRegistry.Command) -> TileStyle {
        let parts = command.id.split(separator: ".").map(String.init)
        // 自检命令：id 里带一段 debug 开头的（clean.debugpage、settings.debugclose…）
        if parts.dropFirst().contains(where: { $0.hasPrefix("debug") }) {
            return .neutral
        }
        if let page = centerPages[command.id] {
            return .custom(gradient: page.tileGradient, glow: page.tileGradient[0])
        }
        switch parts.first {
        case "settings", "menu":
            return .neutral
        case "notch":
            return .tinted(.black)
        default:
            break
        }
        if let identity = parts.first.flatMap(ModuleIdentity.forModule) {
            return .identity(identity)
        }
        return .neutral
    }

    /// 内置命令的图标
    static func symbol(for command: CommandRegistry.Command) -> String {
        // 监控维护中心的入口落在仪表盘、用仪表盘的页色，但图标不跟着用仪表——那个
        // 图标是「系统监控面板」的，两个入口挨着会认错。换成带边栏的窗口
        if command.id == "clean.center" {
            return DSTile.existing(centerEntrySymbol, fallback: DSTile.fallbackSymbol)
        }
        if let page = centerPages[command.id] {
            return DSTile.existing(page.symbolName, fallback: DSTile.fallbackSymbol)
        }
        return DSTile.existing(command.symbolName, fallback: DSTile.fallbackSymbol)
    }

    // MARK: - 插件

    /// 插件整体入口（「插件」分区里那一条）的图标
    @ViewBuilder
    static func icon(for plugin: InstalledPlugin) -> some View {
        // 清单带了图标文件：原样用，不染色不垫底，占满图标位（和应用图标一样大）
        if let image = plugin.manifest.iconImage(in: plugin.directory) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
        } else {
            DSTintedIcon(
                symbol: pluginSymbol(plugin.manifest.resolvedSymbol),
                light: pluginTint(plugin.manifest.accent).light,
                dark: pluginTint(plugin.manifest.accent).dark,
                size: iconSize
            )
        }
    }

    /// 染色图标在两种外观下用的颜色：浅色用深一档、深色用亮一档（见 CommandAccent）；
    /// 插件没声明颜色就是插件模块的默认色
    static func pluginTint(_ accent: CommandAccent?) -> (light: Color, dark: Color) {
        guard let accent, accent.gradient.count > 1 else {
            return (light: defaultPluginLight, dark: defaultPluginDark)
        }
        return (light: accent.gradient[1], dark: accent.gradient[0])
    }

    /// 插件给的符号名不存在时退回拼图（写错的名字什么都不画）
    static func pluginSymbol(_ name: String) -> String {
        DSTile.existing(name, fallback: pluginFallbackSymbol)
    }

    // MARK: - 监控维护中心

    /// 「监控维护中心」入口的图标
    private static let centerEntrySymbol = "sidebar.left"

    /// 监控维护中心里某一页的入口 → 窗口左栏的那一页。
    /// 「监控维护中心」命令打开窗口时落在仪表盘
    private static let centerPages: [String: CleanScanView.Page] = [
        "clean.center": .dashboard,
        "clean.monitorCenter": .monitorCenter,
        "clean.smartScan": .smartScan,
        "clean.duplicates": .duplicates,
        "clean.loginItems": .loginItems,
    ]
}
