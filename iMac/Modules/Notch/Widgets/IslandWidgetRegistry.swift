import Defaults
import SwiftUI

/// 生成组件视图时需要的外部上下文
struct IslandWidgetContext {
    /// 封面展开动画用的命名空间（从主页传进来）
    let albumArtNamespace: Namespace.ID
}

/// 灵动岛主页上的一个小组件
struct IslandWidgetDescriptor: Identifiable {
    let id: String
    /// 卡片底部名字药丸里的名字，也是组件库与搜索里显示的名字
    let title: String
    let symbolName: String
    /// 卡片宽度（点）。吃剩余宽度的组件以此为下限
    let width: CGFloat
    /// 是否吃掉一排里剩下的宽度（播放器那种）
    let fillsRemainingWidth: Bool
    /// 自己不抢剩余宽度，但一排里没有能抢的卡片时由它来撑满（日历那种内容能跟着变宽的）
    let prefersFullWidth: Bool
    /// 没有功能开关的组件第一次启动时默认打不打开（带开关的看开关自己的默认值）
    let enabledByDefault: Bool
    /// 这个组件对应的功能开关。有开关的组件以开关为准——组件库里拨的就是它，
    /// 不另存一份状态；nil 表示这个组件没有独立的功能开关，由注册表记启用与否
    let featureKey: Defaults.Keys.Key<Bool>?
    /// 这个组件开着时主页页签一定存在（即使播放器、日历、镜子都关了）
    let keepsHomeTab: Bool
    /// 紧凑态卡片内容的高度（不含卡片自己的内边距）。组件板按一排里最高的那张卡片定主页高度
    let contentHeight: CGFloat
    /// 放大态内容的高度（点卡片下沿那颗放大钮之后换成 `makeExpandedView`，整行只留这一张）；
    /// 每次布局都会问。nil 表示没有放大态，或者放大的高度另算
    ///（日历放大后是整行的完整日历，见 `IslandWidgetBoard`）
    let expandedContentHeight: @MainActor () -> CGFloat?
    /// 编辑模式里卡片名字旁边那颗「设置」跳到灵动岛设置的哪一页
    let settingsRoute: IslandRoute
    /// 功能开关之外，此刻有没有内容可显示：没有摄像头的镜子、按设置让位给播放器的日历、
    /// 被别的开关整个关掉的流光声域……都算不可用。不带自己的 `featureKey`——那个由
    /// `isEnabled` 管，否则关掉的组件在「添加组件」里永远加不回来。每次布局都会问，要便宜
    let isAvailable: @MainActor () -> Bool
    /// 不可用时「添加组件」里悬停的说明
    let unavailableHint: String
    let makeView: (IslandWidgetContext) -> AnyView
    /// 放大态：和别的卡片同排时显示 `makeView` 的紧凑版，点卡片下沿的放大钮后整行只显示这一张、
    /// 换成这里的完整版。nil 表示没有放大态
    let makeExpandedView: ((IslandWidgetContext) -> AnyView)?

    init(
        id: String,
        title: String,
        symbolName: String,
        width: CGFloat,
        fillsRemainingWidth: Bool = false,
        prefersFullWidth: Bool = false,
        enabledByDefault: Bool = false,
        featureKey: Defaults.Keys.Key<Bool>?,
        keepsHomeTab: Bool = false,
        contentHeight: CGFloat = IslandWidgetBoard.compactContentHeight,
        isAvailable: @escaping @MainActor () -> Bool,
        unavailableHint: String = "",
        makeView: @escaping (IslandWidgetContext) -> AnyView,
        makeExpandedView: ((IslandWidgetContext) -> AnyView)? = nil,
        expandedContentHeight: @escaping @MainActor () -> CGFloat? = { nil },
        settingsRoute: IslandRoute = .page(.dashboard)
    ) {
        self.id = id
        self.title = title
        self.symbolName = symbolName
        self.width = width
        self.fillsRemainingWidth = fillsRemainingWidth
        self.prefersFullWidth = prefersFullWidth
        self.enabledByDefault = enabledByDefault
        self.featureKey = featureKey
        self.keepsHomeTab = keepsHomeTab
        self.contentHeight = contentHeight
        self.expandedContentHeight = expandedContentHeight
        self.settingsRoute = settingsRoute
        self.isAvailable = isAvailable
        self.unavailableHint = unavailableHint
        self.makeView = makeView
        self.makeExpandedView = makeExpandedView
    }

    /// 这个组件现在是否打开（带开关的看它自己的 Defaults 键）
    @MainActor
    func isEnabled(in registry: IslandWidgetRegistry) -> Bool {
        if let featureKey { return Defaults[featureKey] }
        return registry.isEnabled(id: id)
    }
}

/// 主页小组件的注册表：组件清单、显示顺序、启用与否（持久化）。
///
/// 顺序与「没有功能开关的组件」的启用状态存在 UserDefaults；带功能开关的组件
/// 直接读写各自的 Defaults 键，和设置页里的同一个开关保持同一条真相
@MainActor
final class IslandWidgetRegistry: ObservableObject {
    static let shared = IslandWidgetRegistry(descriptors: IslandWidgets.builtIn)

    nonisolated static let orderKey = "notchWidgetsOrder"
    nonisolated static let enabledKey = "notchWidgetsEnabled"

    /// 全部已注册的组件（注册顺序即默认顺序）
    let descriptors: [IslandWidgetDescriptor]
    private let defaults: UserDefaults

    /// 用户排过的顺序；没出现在这里的组件排在后面，按注册顺序
    @Published private(set) var order: [String]
    /// 没有功能开关的组件里，被打开的那些
    @Published private(set) var enabledIDs: Set<String>

    init(descriptors: [IslandWidgetDescriptor], defaults: UserDefaults = .standard) {
        self.descriptors = descriptors
        self.defaults = defaults
        let known = Set(descriptors.map(\.id))
        // 存过的值里可能有用户新装版本里已经不存在的组件，读出来时顺手滤掉
        let savedOrder = (defaults.stringArray(forKey: Self.orderKey) ?? []).filter { known.contains($0) }
        order = savedOrder + descriptors.map(\.id).filter { !savedOrder.contains($0) }
        // 没存过启用状态 = 还没动过组件板：按各组件的默认值（播放器在上游主页上本来就有）
        let defaultEnabled = descriptors.filter(\.enabledByDefault).map(\.id)
        enabledIDs = Set((defaults.stringArray(forKey: Self.enabledKey) ?? defaultEnabled).filter { known.contains($0) })
    }

    /// 当前该显示的组件，按顺序；没打开或此刻不可用的不算
    var visible: [IslandWidgetDescriptor] {
        var seen = Set<String>()
        var list: [IslandWidgetDescriptor] = []
        for id in order + descriptors.map(\.id) where seen.insert(id).inserted {
            guard let descriptor = descriptor(id: id), descriptor.isAvailable(), descriptor.isEnabled(in: self) else { continue }
            list.append(descriptor)
        }
        return list
    }

    /// 有没有组件开着就会让主页页签存在（此刻有内容可显示的才算）
    var requiresHomeTab: Bool {
        descriptors.contains { $0.keepsHomeTab && $0.isAvailable() && $0.isEnabled(in: self) }
    }

    func descriptor(id: String) -> IslandWidgetDescriptor? {
        descriptors.first { $0.id == id }
    }

    /// 没有功能开关的组件是否打开（带开关的请看 `descriptor.isEnabled(in:)`）
    func isEnabled(id: String) -> Bool {
        enabledIDs.contains(id)
    }

    /// 打开 / 关闭一个组件。带功能开关的写它自己的 Defaults 键
    func setEnabled(id: String, _ enabled: Bool) {
        guard let descriptor = descriptor(id: id) else { return }
        // 番茄钟进行中把它从主页移走：这一轮跟着放弃。卡片没了就没有地方看它、停它，
        // 翅膀却还挂着「专注中」——不如当场收场
        if id == IslandWidgets.pomodoro.id, !enabled {
            PomodoroManager.shared.abandon()
        }
        if let featureKey = descriptor.featureKey {
            Defaults[featureKey] = enabled
        } else if enabled {
            guard enabledIDs.insert(id).inserted else { return }
            defaults.set(enabledIDs.sorted(), forKey: Self.enabledKey)
        } else {
            guard enabledIDs.remove(id) != nil else { return }
            defaults.set(enabledIDs.sorted(), forKey: Self.enabledKey)
        }
        objectWillChange.send()
    }

    /// 左右移动一个组件（卡片名字两侧的箭头）
    func move(id: String, offset: Int) {
        guard let index = order.firstIndex(of: id), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        defaults.set(order, forKey: Self.orderKey)
        objectWillChange.send()
    }

    enum DropSide {
        case before, after
    }

    /// 拖动排序：把 `id` 挪到 `targetID` 的前面或后面。
    /// 按标识而不是按下标来挪——顺序表里还有没显示出来的组件，下标对不上
    func move(id: String, beside targetID: String, side: DropSide) {
        guard id != targetID, let from = order.firstIndex(of: id) else { return }
        order.remove(at: from)
        // 目标不在顺序表里（不该发生）就放回原位
        guard let target = order.firstIndex(of: targetID) else {
            order.insert(id, at: from)
            return
        }
        order.insert(id, at: side == .before ? target : target + 1)
        defaults.set(order, forKey: Self.orderKey)
        objectWillChange.send()
    }

    /// 恢复默认顺序，并把没有功能开关的组件恢复成各自的默认开关
    func reset() {
        order = descriptors.map(\.id)
        enabledIDs = Set(descriptors.filter(\.enabledByDefault).map(\.id))
        defaults.set(order, forKey: Self.orderKey)
        defaults.set(enabledIDs.sorted(), forKey: Self.enabledKey)
        objectWillChange.send()
    }
}
