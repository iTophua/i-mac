import SwiftUI

// MARK: - 监控维护中心各页的磁贴

extension CleanScanView.Page {
    /// 左栏磁贴上的图标
    var symbolName: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.50percent"
        case .monitorCenter: return "waveform.path.ecg"
        case .smartScan: return "sparkles"
        case .junkClean: return "trash.circle.fill"
        case .appUninstall: return "arrow.down.app.fill"
        case .duplicates: return "doc.on.doc.fill"
        case .snapshots: return "externaldrive.badge.timemachine"
        case .spaceLens: return "chart.pie"
        case .loginItems: return "arrow.up.forward.app.fill"
        }
    }

    /// 左栏磁贴的渐变：一页一个色相（系统设置左栏的做法，便于定位），中明度，
    /// 白色符号在浅色 / 深色底上都立得住。
    ///
    /// 窗口左栏和启动台里「打开某一页」的入口（LauncherEntryStyle）都从这里取：
    /// 同一页在两处是同一块磁贴。表放在这个文件里而不是 CleanScanView.swift，
    /// 是为了启动台不必拖着整个窗口视图就能拿到它
    var tileGradient: [Color] {
        switch self {
        case .dashboard: return [dsHex(0x818CF8), dsHex(0x4F46E5)]
        case .monitorCenter: return [dsHex(0xFB7185), dsHex(0xE11D48)]
        case .smartScan: return CMM.gradient
        case .junkClean: return [dsHex(0x34D399), dsHex(0x059669)]
        case .appUninstall: return [dsHex(0x38BDF8), dsHex(0x0284C7)]
        case .duplicates: return [dsHex(0xFBBF24), dsHex(0xD97706)]
        case .snapshots: return [dsHex(0x2DD4BF), dsHex(0x0D9488)]
        case .spaceLens: return [dsHex(0xE879F9), dsHex(0xC026D3)]
        case .loginItems: return [dsHex(0xFB923C), dsHex(0xEA580C)]
        }
    }
}
