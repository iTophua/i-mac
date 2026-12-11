import SwiftUI

// MARK: - 模块身份色

/// 全 app「一模块一主色」的唯一出口。
///
/// 设计语言（2026-12-05 定稿，离屏预览确认）：面板本体是中性的墨纸底，颜色
/// 只出现在「模块身份」上——面板顶部的模块色晕、发光描边的上缘、搜索镜 /
/// 聚焦环 / 选中块 / 主按钮这些强调点。参考 Apple Music / Arc 的环境色洗：
/// 控件保持中性可读，颜色负责说明「这是哪个模块」。
///
/// 浅色 / 深色各一副面孔：深色底上颜色天生显艳，直接用亮色；浅色底上要
/// 压暗一档才读得出来，所以 accent（文字 / 图标用的可读版）比 halo 深。
///
/// accent 有两条硬约束，各模块的强调色轻重才一致：浅色对底最深的一端
/// （#EDF0F5）不低于 4.5:1；深色的 OKLCH 明度落在 0.80–0.84。改色先过这两条
/// （原先终端绿浅色 2.9:1、插件橙 3.1:1；深色翻译对底 5.8:1 而终端 13:1）。
struct IdentityFace {
    /// 文字 / 图标 / 描边用的可读版
    let accent: Color
    /// 主按钮 / 磁贴渐变
    let gradient: [Color]
    /// 色晕 / 发光用的亮色
    let halo: Color
}

enum ModuleIdentity: String, CaseIterable {
    /// 启动台 · 青（与图标伞点同源）
    case launcher
    /// 翻译 · 紫罗兰
    case translate
    /// 剪贴板 · 蓝
    case clipboard
    /// 截图 · 品红（品牌粉同源）
    case screenshot
    /// 终端 · 绿（荧光绿是终端的心智色）
    case terminal
    /// 系统维护 · 紫（监控 / 清理中心都归它）
    case systemcare
    /// 插件 · 橙
    case plugins

    var light: IdentityFace {
        switch self {
        case .launcher:
            return .init(accent: dsHex(0x0E7490), gradient: [dsHex(0x06B6D4), dsHex(0x0891B2)], halo: dsHex(0x22D3EE))
        case .translate:
            return .init(accent: dsHex(0x7C3AED), gradient: [dsHex(0x8B5CF6), dsHex(0x6366F1)], halo: dsHex(0x8B5CF6))
        case .clipboard:
            return .init(accent: dsHex(0x2563EB), gradient: [dsHex(0x3B82F6), dsHex(0x06B6D4)], halo: dsHex(0x3B82F6))
        case .screenshot:
            return .init(accent: dsHex(0xD1196F), gradient: [dsHex(0xEC4899), dsHex(0xA855F7)], halo: dsHex(0xEC4899))
        case .terminal:
            return .init(accent: dsHex(0x007E35), gradient: [dsHex(0x22C55E), dsHex(0x10B981)], halo: dsHex(0x22C55E))
        case .systemcare:
            return .init(accent: dsHex(0x7C3AED), gradient: [dsHex(0xA855F7), dsHex(0x6366F1)], halo: dsHex(0xA855F7))
        case .plugins:
            return .init(accent: dsHex(0xC04400), gradient: [dsHex(0xF97316), dsHex(0xF59E0B)], halo: dsHex(0xFB923C))
        }
    }

    var dark: IdentityFace {
        switch self {
        case .launcher:
            return .init(accent: dsHex(0x5EE0F1), gradient: [dsHex(0x22D3EE), dsHex(0x0891B2)], halo: dsHex(0x22D3EE))
        case .translate:
            return .init(accent: dsHex(0xC1B0FF), gradient: [dsHex(0xA78BFA), dsHex(0x818CF8)], halo: dsHex(0x8B5CF6))
        case .clipboard:
            return .init(accent: dsHex(0x93C5FD), gradient: [dsHex(0x60A5FA), dsHex(0x22D3EE)], halo: dsHex(0x3B82F6))
        case .screenshot:
            return .init(accent: dsHex(0xF9A8D4), gradient: [dsHex(0xF472B6), dsHex(0xC084FC)], halo: dsHex(0xEC4899))
        case .terminal:
            return .init(accent: dsHex(0x7CE5A2), gradient: [dsHex(0x4ADE80), dsHex(0x34D399)], halo: dsHex(0x22C55E))
        case .systemcare:
            return .init(accent: dsHex(0xC4B5FD), gradient: [dsHex(0xC084FC), dsHex(0x818CF8)], halo: dsHex(0xA855F7))
        case .plugins:
            return .init(accent: dsHex(0xFDBA74), gradient: [dsHex(0xFB923C), dsHex(0xFBBF24)], halo: dsHex(0xFB923C))
        }
    }

    func face(isDark: Bool) -> IdentityFace {
        isDark ? dark : light
    }

    /// 由模块 id 取身份。监控 / 清理是系统维护的子模块，共用它的颜色
    static func forModule(_ id: String) -> ModuleIdentity? {
        switch id {
        case "monitor", "clean": return .systemcare
        default: return ModuleIdentity(rawValue: id)
        }
    }
}

/// 设计令牌用的十六进制色（#RRGGBB）
func dsHex(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xFF) / 255,
          green: Double((value >> 8) & 0xFF) / 255,
          blue: Double(value & 0xFF) / 255)
}
