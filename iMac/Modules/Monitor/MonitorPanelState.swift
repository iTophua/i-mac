import Combine
import Foundation

/// 监控面板 UI 共享状态：视图设置选中卡片，模块据此滑出/收回独立的
/// 二级详情窗口（CleanMyMac 式：主面板常驻，详情是独立窗口，从主面板
/// 底下向左滑出，两窗间 10pt 间隙，顶边对齐）。
@MainActor
final class MonitorPanelState: ObservableObject {
    static let shared = MonitorPanelState()

    /// 详情卡片种类
    enum Card: String, CaseIterable {
        case storage = "Macintosh HD"
        case memory = "内存"
        case battery = "电池"
        case cpu = "CPU"
        case network = "网络"
        case bluetooth = "已连接的设备"
    }

    @Published var selectedCard: Card?

    /// 根视图排版后的实际高度（视图内 GeometryReader 上报，
    /// 模块据此设定窗口高度——不依赖 NSHostingView.fittingSize 的时机）
    @Published var contentHeight: CGFloat = 0

    /// 主面板「测速」按钮置位 → 网络详情挂载时自动开始测速（一次性）
    @Published var autoStartSpeedTest = false

    /// 主面板宽度（高度随内容自适应）
    static let mainWidth: CGFloat = 430
    /// 详情窗口宽度
    static let detailWidth: CGFloat = 430
    /// 两窗间隙
    static let gap: CGFloat = 10
}
