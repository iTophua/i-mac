import SwiftUI

/// 启动台里非应用入口的图标块：入口属于谁，就用谁的颜色；图标说明它是哪个动作。
///
/// 内置模块的配色和图标在这里内置。颜色一律取 app 里现成的出处，不另起一套：
/// - 模块的命令 → 模块身份色（与设置侧栏的磁贴、面板色晕同源）；
/// - 监控维护中心各页的入口 → 窗口左栏那一页的磁贴，颜色和图标都一样；
/// - 设置 → 石墨灰（设置侧栏「通用」同款），灵动岛 → 黑磁贴（设置侧栏同款）；
/// - 自检命令（Debug 构建才有）→ 同样的石墨灰，不跟正式入口抢眼。
///
/// 插件的入口不在这里定：颜色和图标由插件清单声明（color / symbol / icon），注册
/// 命令时随 `accent` 带过来；没声明的落到插件的默认色。
@MainActor
enum LauncherEntryStyle {
    /// 插件没声明颜色时的默认：插件模块的身份色
    static let defaultPlugin = TileStyle.identity(.plugins)

    /// 插件没声明图标、也没带图标文件时画的图标
    static let pluginFallbackSymbol = "puzzlepiece.extension"

    /// 网页搜索入口（不属于任何模块，沿用它原来的一对颜色）
    static let webSearch = TileStyle.custom(gradient: [.teal, .blue], glow: .teal)

    /// 命令入口的磁贴
    static func tileStyle(for command: CommandRegistry.Command) -> TileStyle {
        // 注册方自己声明了颜色（插件按清单）：照用
        if let accent = command.accent {
            return custom(accent)
        }
        let parts = command.id.split(separator: ".").map(String.init)
        // 自检命令：id 里带一段 debug 开头的（clean.debugpage、settings.debugclose…）
        if parts.dropFirst().contains(where: { $0.hasPrefix("debug") }) {
            return .neutral
        }
        if let page = centerPages[command.id] {
            return .custom(gradient: page.tileGradient, glow: page.tileGradient[0])
        }
        switch parts.first {
        case "plugin":
            // 插件的命令没带颜色过来（清单没声明）
            return defaultPlugin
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

    /// 命令入口的图标
    static func symbol(for command: CommandRegistry.Command) -> String {
        // 监控维护中心的入口落在仪表盘、用仪表盘的页色，但图标不跟着用仪表——那个
        // 图标是「系统监控面板」的，两个入口挨着会认错。换成带边栏的窗口
        if command.id == "clean.center" {
            return DSTile.existing(centerEntrySymbol, fallback: DSTile.fallbackSymbol)
        }
        if let page = centerPages[command.id] {
            return DSTile.existing(page.symbolName, fallback: DSTile.fallbackSymbol)
        }
        let fallback = command.id.hasPrefix("plugin.") ? pluginFallbackSymbol : DSTile.fallbackSymbol
        return DSTile.existing(command.symbolName, fallback: fallback)
    }

    /// 插件整体入口（「插件」分区里那一条）的磁贴：清单声明了颜色就用，没有 = 默认色
    static func tileStyle(for plugin: InstalledPlugin) -> TileStyle {
        plugin.manifest.accent.map(custom) ?? defaultPlugin
    }

    /// 插件整体入口的图标（清单没带图标文件时画的那个）
    static func symbol(for plugin: InstalledPlugin) -> String {
        DSTile.existing(plugin.manifest.resolvedSymbol, fallback: pluginFallbackSymbol)
    }

    private static func custom(_ accent: CommandAccent) -> TileStyle {
        .custom(gradient: accent.gradient, glow: accent.glow)
    }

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
