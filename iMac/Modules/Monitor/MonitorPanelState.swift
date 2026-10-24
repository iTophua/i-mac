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

    /// 两张卡片在 SwiftUI .global（窗口左上原点）坐标的实时 frame——
    /// 模块转成屏幕坐标注册给截图检测（一窗两卡可分别框选）。
    /// 详情收回时由视图 onDisappear 清空
    @Published var mainCardFrame: CGRect?
    @Published var detailCardFrame: CGRect?

    /// 各详情页的自然高度（页面自报，数据变化后更新为新值）。详情卡内容
    /// 高度固定取「已见页面的最大值」：换卡时卡片高度完全不动、窗口不重排
    /// ——高度落差是换卡抖动屡治不绝的根源，这里从根上消灭它。代价是较矮
    /// 的页底部留白（CleanMyMac 式固定高度详情栏）。floor 单调不减：窗口
    /// 变高瞬时补足（透明区不可见），因此不存在任何需要动画对齐的高度突变
    var detailPageHeights: [Card: CGFloat] = [:]

    var detailFloorHeight: CGFloat? { detailPageHeights.values.max() }

    func noteDetailPageHeight(_ height: CGFloat, for card: Card) {
        guard height > 0 else { return }
        let old = detailPageHeights[card] ?? 0
        if abs(old - height) > 0.5 { detailPageHeights[card] = height }
    }

    /// 趋势图时间范围：主面板与各详情页共用同一选择。
    /// 放在这里而不是各视图的 @State：用户在 CPU 详情里切到 6 小时后，
    /// 主面板或换到内存详情时应该看到同一个范围，而不是每处各记一份。
    @Published var trendRange: MonitorTrendRange = .fiveMinutes

    /// 窗口可用内容高度（模块按当前屏幕可视区算好写入；0 = 尚未测量）。
    /// 为什么需要它：窗口高度是按内容自然高度撑出来的，但内容再高也不能
    /// 越过 Dock/菜单栏——到达上限后各面板要让自己的 ScrollView 接手滚动，
    /// 而不是把内容裁掉，所以必须让视图知道「天花板在哪」。
    @Published var availableHeight: CGFloat = 0

    /// 内容是否已经高到必须滚动。
    ///
    /// 为什么只在「真的放不下」时才启用 ScrollView：ScrollView 是贪婪容器，
    /// 一旦给它设置 `maxHeight`，它就会按上限吃满高度，卡片的紫色背板会随之
    /// 拉伸到整屏，而这套面板的设计恰恰是「每张卡贴合自己的内容高度、留出
    /// 独立小窗的观感」。所以这里按需切换而不是常开。
    ///
    /// 判据用**内容自然高度**（由视图内部上报，不受是否正在滚动影响），
    /// 因此不会出现「滚动后测得的高度变小 → 又不滚动」的来回抖动。
    var needsScrolling: Bool {
        availableHeight > 0 && contentHeight > availableHeight
    }

    /// 内存直清状态
    enum PurgeState {
        case idle
        case running
        case done(Int64)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    /// 直清状态：三个释放入口（主面板内存卡 / 待处理清单 / 内存详情页）
    /// 共用同一份。
    ///
    /// 为什么必须共享而不是各自 @State：各处自己持有的话，用户在待处理清单
    /// 点了释放、再切到内存详情页，那边的按钮还是"释放内存"的原状，会以为
    /// 刚才那一下没生效；反过来也一样。释放是全局动作，状态就不该是局部的
    @Published var purgeState = PurgeState.idle

    /// 释放量在按钮上停留的时长（纳秒）
    private static let purgeResetDelay: UInt64 = 2_500_000_000

    /// 一键直清（压缩式释放）。三个入口共用这一个动作调用，
    /// 避免各写一遍 purge 与复位时序
    func releaseMemory() {
        guard !purgeState.isRunning else { return }
        purgeState = .running
        Task { [self] in
            let freed = await MemoryReleaser.purge()
            finishPurge(freed)
        }
    }

    private func finishPurge(_ freed: Int64) {
        purgeState = .done(freed)
        Task { [self] in
            try? await Task.sleep(nanoseconds: Self.purgeResetDelay)
            // 期间用户若又点了一次（此刻是 .running），别把新状态复位掉
            if case .done = purgeState { purgeState = .idle }
        }
    }

    /// 根视图的四周内边距（固定 16，视图与这里都得知道）
    static let outerPadding: CGFloat = 16

    /// 主面板宽度（高度随内容自适应）
    static let mainWidth: CGFloat = 430
    /// 详情窗口宽度
    static let detailWidth: CGFloat = 430
    /// 两窗间隙
    static let gap: CGFloat = 10
}
