import Combine
import Foundation

/// 监控面板 UI 共享状态：视图设置选中卡片，模块据此动画调整 NSPanel 宽度
/// （CleanMyMac 式两栏：右主面板常驻，点卡片后左侧滑出详情）。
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

    /// 主面板宽度（右栏常驻）
    static let mainWidth: CGFloat = 420
    /// 详情面板宽度
    static let detailWidth: CGFloat = 430
    /// 面板高度
    static let panelHeight: CGFloat = 700

    var panelWidth: CGFloat {
        selectedCard == nil ? Self.mainWidth : Self.mainWidth + Self.detailWidth
    }
}
