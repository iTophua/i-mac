import Defaults
import SwiftUI

/// 一只翅膀的三把尺子。落位和限宽只看前两把（不受「此刻画了多宽」影响，否则会来回抖），
/// 黑面和悬停区看第三把
struct IslandWingSize: Equatable {
    /// 不给菜单让位时想占多宽：平时那一行，悬停出来的详情不算
    var natural: CGFloat = 0
    /// 最窄的样子多宽（图标 + 占位字）：这一侧连它都放不下就不长
    var minimum: CGFloat = 0
    /// 此刻实际画出来多宽：限过宽之后
    var rendered: CGFloat = 0

    static let zero = IslandWingSize()

    func merged(with other: IslandWingSize) -> IslandWingSize {
        IslandWingSize(
            natural: max(natural, other.natural),
            minimum: max(minimum, other.minimum),
            rendered: max(rendered, other.rendered)
        )
    }
}

/// 左右两只翅膀的尺子，由 `IslandWingView` 报给 ContentView
struct IslandWingMetrics: Equatable {
    var leading = IslandWingSize.zero
    var trailing = IslandWingSize.zero

    /// 此刻画出来的两侧合计。布局按左右对称报宽（见 `IslandClosedWingLayout`），所以是较宽那只的两倍
    var renderedSpan: CGFloat { max(leading.rendered, trailing.rendered) * 2 }

    static let zero = IslandWingMetrics()

    static func side(leading size: IslandWingSize) -> IslandWingMetrics {
        var metrics = zero
        metrics.leading = size
        return metrics
    }

    static func side(trailing size: IslandWingSize) -> IslandWingMetrics {
        var metrics = zero
        metrics.trailing = size
        return metrics
    }
}

struct IslandWingMetricsKey: PreferenceKey {
    static let defaultValue = IslandWingMetrics.zero

    /// 同一只翅膀的三把尺子各由一个量尺报（没报的那项是 0），取大就是在拼起来
    static func reduce(value: inout IslandWingMetrics, nextValue: () -> IslandWingMetrics) {
        let next = nextValue()
        value.leading = value.leading.merged(with: next.leading)
        value.trailing = value.trailing.merged(with: next.trailing)
    }
}

/// 空着的刘海上（没有别的实时活动），iMac 自己的两只翅膀怎么摆。见 ContentView.closedSurfacePlan。
///
/// 规矩是「能不挪就不挪」：每只翅膀在自己那一侧放得下最窄的样子就居中，放不全的当场截短——
/// 按想占的宽判断的话，前台 app 一换、菜单宽了一点，翅膀就得左右横跳。只有哪一只在自己那侧
/// 连最窄都放不下，才看另一侧：两只都放得下就收拢过去，都放不下就保持居中、那只不长
enum IslandWingPlacement {
    static func idle(
        coreReach: CGFloat,
        upstreamWings: CGFloat,
        leading: IslandWingSize,
        trailing: IslandWingSize,
        rooms: (leading: CGFloat, trailing: CGFloat)
    ) -> ClosedActivityPlacement {
        guard leading.natural > 0 || trailing.natural > 0 else { return .centered }
        let symmetricReach = coreReach + upstreamWings / 2
        if symmetricReach + leading.minimum <= rooms.leading,
           symmetricReach + trailing.minimum <= rooms.trailing {
            return .centered
        }
        let gatheredMinimum = coreReach + upstreamWings + leading.minimum + trailing.minimum
        if gatheredMinimum <= rooms.trailing { return .trailing }
        if gatheredMinimum <= rooms.leading { return .leading }
        return .centered
    }
}

/// 上游此刻显示的是不是「空着的刘海」——没有别的实时活动，只有一块透明占位。
/// 只有这时 iMac 自己的两只翅膀才能收拢到一侧（见 ContentView.closedSurfacePlan）
struct IslandIdleNotchKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// 上游收起态内容自己的宽（不含 iMac 的翅膀）。位置只按它定，翅膀放不放得下另外算
struct IslandCoreWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 收起态整块黑色表面的形状：上游的刘海形状，只盖「中间 + 此刻实际长着的翅膀」。
///
/// 布局为了让中间那块落在刘海正中，对外按左右对称报宽（见 `IslandClosedWingLayout`）——
/// 只有一只宽翅膀时另一侧会空出一段。直接拿上游的形状铺满整个框，那一段就是一条空黑的横条，
/// 所以这里把上游形状挪进「中间 + 翅膀」那一小段里画，空出来的地方保持透明
struct IslandWingSurfaceShape: Shape {
    let base: AnyShape
    /// 中间那一块在布局里占的宽（不含窗口留边）
    let coreWidth: CGFloat
    let leadingWing: CGFloat
    let trailingWing: CGFloat
    /// 上游给形状左右各留的边（形状的框比内容宽出这么多）
    let horizontalPadding: CGFloat
    let placement: ClosedActivityPlacement
    /// 「两侧宽度」设成两侧对称：黑面以刘海为中心，两侧按较宽的那只留位；按内容时只盖实际长着的两侧
    var symmetricWings = false

    func path(in rect: CGRect) -> Path {
        // 收起（给菜单让位让到头了）：和上游一样只剩中间那一块，翅膀不画
        if placement == .retracted { return base.path(in: rect) }
        let pad = horizontalPadding
        // 布局按左右对称报宽：两侧各按较宽的那只留槽（见 `IslandClosedWingLayout.sizeThatFits`）
        let reach = max(leadingWing, trailingWing)
        let barWidth: CGFloat
        let barMinX: CGFloat
        switch placement {
        case .centered, .retracted:
            if symmetricWings {
                barWidth = coreWidth + pad * 2 + reach * 2
                barMinX = rect.midX - coreWidth / 2 - pad - reach
            } else {
                barWidth = coreWidth + pad * 2 + leadingWing + trailingWing
                barMinX = rect.midX - coreWidth / 2 - pad - leadingWing
            }
        case .trailing:
            // 两只都在右侧：[中间][右翅膀][左翅膀]。布局把中间那块摆在框的左端，
            // 它的中心在框正中往左 reach 的地方。按 midX 算，留边在开合动画里变的时候也不跑偏
            barWidth = coreWidth + pad * 2 + leadingWing + trailingWing
            barMinX = rect.midX - coreWidth / 2 - pad - reach
        case .leading:
            // 两只都在左侧：[左翅膀][右翅膀][中间]，中间那块在框的右端
            barWidth = coreWidth + pad * 2 + leadingWing + trailingWing
            barMinX = rect.midX + coreWidth / 2 + pad + reach - barWidth
        }
        return base.path(in: CGRect(x: barMinX, y: rect.minY, width: barWidth, height: rect.height))
    }
}

/// 收起态的翅膀布局：[左翅膀][上游的刘海内容][右翅膀]，零间隔，连成同一条黑色横条。
///
/// 中间那一块（上游的收起态内容，连同它自己的封面 / 频谱翅膀）永远落在刘海正中，两侧的翅膀各朝外长。
/// 上游把整块内容摆在窗口正中，再拿「内容宽 − 中间宽」算居中偏移和悬停命中区——为了让那套公式
/// 一个字不用改，这里对外报的宽度按左右对称算（两边各按较宽的那只），窄的那只旁边留一段透明。
/// 菜单挤过来时翅膀和上游的封面 / 频谱一起收拢到有余量的一侧，顺序和上游的
/// `ClosedMusicSectionsLayout` 一致；没有翅膀时原样透传，尺寸和接上这里之前一模一样
struct IslandClosedWingLayout: Layout {
    /// 翅膀收拢到哪一侧（上游按前台 app 的菜单算，见 `closedActivityPlacement`）
    var placement: ClosedActivityPlacement
    /// 有翅膀时中间那一块至少这么宽：上游收拢后按它算居中偏移
    var coreMinWidth: CGFloat

    /// 翅膀长到这么宽，中间那一块就撑足 `coreMinWidth`；再窄按比例收。取一个小数，
    /// 翅膀出现 / 收走时中间那块的宽跟着连续变，不会在最后一帧跳一下
    static let slotBlendDistance: CGFloat = 10

    /// 中间那一块在布局里占的宽：没翅膀（或都收到 0）时就是上游内容自己的宽，
    /// 有翅膀时至少撑到 `coreMinWidth`。形状（`IslandWingSurfaceShape`）和这里用同一个算式
    static func coreSlotWidth(natural: CGFloat, coreMinWidth: CGFloat, reach: CGFloat) -> CGFloat {
        guard reach > 0 else { return natural }
        let floor = max(natural, coreMinWidth)
        return natural + (floor - natural) * min(1, reach / slotBlendDistance)
    }

    private struct Sizes {
        var leading: CGSize
        var trailing: CGSize
        /// 上游内容自己的自然尺寸
        var coreNatural: CGSize
        /// 两侧按较宽的那只留的槽
        var reach: CGFloat
        /// 中间那一块在布局里占的宽
        var coreWidth: CGFloat
        var hasWings: Bool
    }

    private func sizes(_ subviews: Subviews) -> Sizes {
        let natural = subviews[1].sizeThatFits(.unspecified)
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[2].sizeThatFits(.unspecified)
        // 翅膀画出来多宽说了算（高度不看）：被菜单挤到限宽为 0 的那只等于没有
        let reach = max(leading.width, trailing.width)
        return Sizes(
            leading: leading,
            trailing: trailing,
            coreNatural: natural,
            reach: reach,
            coreWidth: Self.coreSlotWidth(natural: natural.width, coreMinWidth: coreMinWidth, reach: reach),
            hasWings: reach > 0
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(subviews)
        guard sizes.hasWings else {
            // 原样透传：上游内容拿到它本来会拿到的提议（展开态的页眉要靠它撑满）
            return subviews[1].sizeThatFits(proposal)
        }
        let height = max(sizes.coreNatural.height, max(sizes.leading.height, sizes.trailing.height))
        // 报对称宽度：中间 + 两侧各按较宽的那只
        return CGSize(width: sizes.coreWidth + sizes.reach * 2, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(subviews)
        guard sizes.hasWings else {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: proposal)
            return
        }
        let y = bounds.midY

        switch placement {
        case .centered, .retracted:
            // 中间那一块的上游内容在它占的宽度里居中（上游内容比 coreMinWidth 窄时两侧各让一半）
            let coreMinX = bounds.midX - sizes.coreWidth / 2
            placeCore(subviews[1], minX: coreMinX, width: sizes.coreWidth, y: y, natural: sizes.coreNatural)
            // 左翅膀的右缘贴着中间，右翅膀的左缘贴着中间
            subviews[0].place(at: CGPoint(x: coreMinX, y: y), anchor: .trailing, proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: coreMinX + sizes.coreWidth, y: y), anchor: .leading, proposal: .unspecified)

        case .trailing:
            // 全部收拢到刘海右侧，紧挨着排：[中间][右翅膀][左翅膀]；框的右半边余下的部分透明
            let coreMinX = bounds.minX
            placeCore(subviews[1], minX: coreMinX, width: sizes.coreWidth, y: y, natural: sizes.coreNatural)
            subviews[2].place(at: CGPoint(x: coreMinX + sizes.coreWidth, y: y), anchor: .leading, proposal: .unspecified)
            subviews[0].place(at: CGPoint(x: coreMinX + sizes.coreWidth + sizes.trailing.width, y: y), anchor: .leading, proposal: .unspecified)

        case .leading:
            // 全部收拢到刘海左侧，紧挨着排：[左翅膀][右翅膀][中间]
            let coreMaxX = bounds.maxX
            placeCore(subviews[1], minX: coreMaxX - sizes.coreWidth, width: sizes.coreWidth, y: y, natural: sizes.coreNatural)
            subviews[0].place(at: CGPoint(x: coreMaxX - sizes.coreWidth, y: y), anchor: .trailing, proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: coreMaxX - sizes.coreWidth - sizes.leading.width, y: y), anchor: .trailing, proposal: .unspecified)
        }
    }

    /// 中间那一块从 `minX` 起占 `width` 这么宽；上游内容在里头居中
    private func placeCore(_ subview: LayoutSubview, minX: CGFloat, width: CGFloat, y: CGFloat, natural: CGSize) {
        subview.place(
            at: CGPoint(x: minX + (width - natural.width) / 2, y: y),
            anchor: .leading,
            proposal: ProposedViewSize(width: natural.width, height: natural.height)
        )
    }
}

/// 一只翅膀：图标 + 一行字。鼠标停上去换成详情行（翅膀跟着变宽，最宽到这一侧的剩余地方）。
/// 承载翅膀通知时还管三件事：点了交给通知中心、鼠标停上去计时暂停、把「画没画出来」报给 `IslandWings`
struct IslandWingView: View {
    /// 左侧那只还是右侧那只
    let isLeading: Bool
    /// 和上游的封面 / 频谱翅膀同高
    let height: CGFloat
    /// 此刻能不能长（收起、没被藏起来、没有速览占着）；不能时这只不占地方
    let isVisible: Bool
    /// 这一侧到最近的菜单为止还剩多宽（nil = 不用给菜单让位，不限）。歌词超了截短；
    /// 连最窄的样子都放不下就不长——比挤出半截强
    let maxWidth: CGFloat?

    @ObservedObject private var wings = IslandWings.shared
    @State private var isHovering = false
    /// 鼠标正停在「这一只」承载的通知上。悬停暂停只跟着它走：旁边另一只翅膀换内容、换数字都不能把停着的解除
    @State private var isHoveringNotification = false
    /// 量尺量出来的两把尺子（见 `ruler`）
    @State private var naturalWidth: CGFloat = 0
    @State private var minimumWidth: CGFloat = 0
    /// 最窄宽度量的是哪一块内容：换了内容（换了一枚图标）就得重新量，旧读数不能用
    @State private var measuredKey: String?
    /// 极简界面把翅膀关了：承载通知时要靠它分清「先等等」和「画不了」（见 `notificationReport`）
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    /// 「内容留白」：两侧内容之外多留的宽度（合计；左右各一半）。被挤窄时先减掉这一段再裁内容
    @Default(.islandWidthSlack) private var widthSlack
    /// 向 `IslandWings` 回报翅膀通知的处境时认的身份（每块屏左右各一只）
    @State private var presenceID = UUID()

    private var model: IslandWingContent? {
        isLeading ? wings.leading : wings.trailing
    }

    /// 每侧的内边距：留白按两侧分；钳到 0…40 防旧值 / 调试写坏
    private var wingPadding: CGFloat {
        IslandWingPadding.base(slack: widthSlack)
    }

    /// 侧边空间不够时先把留白减掉，内容还放不下才裁字（「把灵动岛调窄时先减掉这一段」）
    private func effectivePadding() -> CGFloat {
        IslandWingPadding.effective(base: wingPadding, naturalWidth: naturalWidth, cap: widthCap)
    }

    /// 最窄宽度只取决于图标和占位字
    private static func minimumKey(of content: IslandWingContent) -> String {
        "\(content.symbolName)|\(content.reserveText ?? "")"
    }

    /// 量尺的读数此刻能不能用：没有内容、或者换了内容还没重量，都算没有
    private var isMeasured: Bool {
        guard let model else { return false }
        return measuredKey == Self.minimumKey(of: model) && minimumWidth > 0
    }

    private var content: IslandWingContent? {
        // 还没量过最窄多宽就先不长：第一帧按错的限宽画出来，下一帧再改会闪一下
        guard isVisible, isMeasured, let model else { return nil }
        return model
    }

    /// 实际用的限宽：剩余地方和最窄宽度取大（能长出来就至少是最窄的样子），连最窄都放不下就是 0
    private var widthCap: CGFloat? {
        guard let maxWidth else { return nil }
        return maxWidth < minimumWidth ? 0 : max(maxWidth, minimumWidth)
    }

    /// 翅膀通知在这只翅膀上的处境，报给 `IslandWings`（这只翅膀没承载通知时是 nil）。
    /// 画不了 = 极简界面把翅膀关了，或者这会儿本来能长、自己也量过最窄多宽，这一侧的余量却连它都放不下
    ///（ContentView 落位时另一侧也放不下才会这样）。被挤到 0 宽的翅膀视图还在，只是什么都看不见，
    /// 所以先判放不放得下、再算画着。其余都是「先等等」——岛展开着、锁屏、速览占着、菜单还没量完，
    /// 之后还会出来
    private var notificationReport: IslandWingPresenceReport? {
        guard let model, case .notification(let id) = model.kind else { return nil }
        let noRoom = isVisible && isMeasured && widthCap == 0
        if enableMinimalisticUI || noRoom {
            return IslandWingPresenceReport(notificationID: id, presence: .blocked)
        }
        return IslandWingPresenceReport(
            notificationID: id, presence: content != nil ? .presented : .pending
        )
    }

    var body: some View {
        Group {
            if let content {
                // 悬停区按限宽之后的框算：被菜单挤到 0 宽时，看不见的翅膀不能还在菜单上接悬停
                capped(wing(content))
                    .contentShape(Rectangle())
                    .onHover(perform: hoverChanged)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .background {
            // 此刻画出来多宽；连同量尺量出来的另两把一起报上去。没有内容时报全零——
            // 报上一块的旧读数，ContentView 会把一只早就不存在的翅膀算进落位里
            GeometryReader { geometry in
                let size = isMeasured
                    ? IslandWingSize(natural: naturalWidth, minimum: minimumWidth, rendered: geometry.size.width)
                    : IslandWingSize.zero
                Color.clear.preference(
                    key: IslandWingMetricsKey.self,
                    value: isLeading ? .side(leading: size) : .side(trailing: size)
                )
            }
        }
        .background {
            if let model {
                ruler(model, padding: wingPadding) { idleLabel(model) } measure: { naturalWidth = $0 }
                // 最窄的样子按「没有留白」量：被挤窄时留白先减到 0，再剩不下才不长
                ruler(model, padding: 0) { minimumLabel(model) } measure: { width in
                    minimumWidth = width
                    measuredKey = Self.minimumKey(of: model)
                }
            }
        }
        .onChange(of: content) { _, newContent in
            if newContent == nil, isHovering { isHovering = false }
            // 这只翅膀不再承载通知了（收走、换成了别的内容）：它自己上面的悬停暂停一并解除。
            // 翅膀在指针底下变掉时 onHover(false) 不一定送得到。只看自己——别的翅膀换内容不关它的事
            if isHoveringNotification, newContent?.isNotification != true {
                isHoveringNotification = false
                wings.setNotificationHovered(false, from: presenceID)
            }
        }
        .onChange(of: notificationReport, initial: true) {
            _, report in wings.reportNotificationPresence(from: presenceID, report)
        }
        // 这只翅膀跟着窗口拆了：它报过的处境作废，停在它上面的悬停也解除
        .onDisappear {
            wings.reportNotificationPresence(from: presenceID, nil)
            if isHoveringNotification {
                isHoveringNotification = false
                wings.setNotificationHovered(false, from: presenceID)
            }
        }
        // 速览 / 展开态把翅膀收掉、再放出来，和菜单挤过来时长宽：都带着动画，别闪一下
        .animation(.smooth(duration: 0.22), value: isVisible)
        .animation(.smooth(duration: 0.25), value: widthCap)
    }

    private func hoverChanged(_ hovering: Bool) {
        withAnimation(.smooth(duration: 0.22)) { isHovering = hovering }
        // 鼠标停在翅膀通知上：它的停留计时先停一停。只管自己承载着通知的时候——
        // 旁边另一只翅膀（常驻图标）上的悬停不该让它停下来；离开时也只解除自己记下的那一份
        if hovering, content?.isNotification == true {
            isHoveringNotification = true
            wings.setNotificationHovered(true, from: presenceID)
        } else if isHoveringNotification, !hovering {
            isHoveringNotification = false
            wings.setNotificationHovered(false, from: presenceID)
        }
    }

    /// 给菜单让位：这一侧放不下就截短，悬停出来的详情也一样。截下来的部分裁掉，不从另一头冒出来
    @ViewBuilder
    private func capped(_ view: some View) -> some View {
        if let widthCap {
            view.frame(maxWidth: widthCap, alignment: .leading).clipped()
        } else {
            view
        }
    }

    private func wing(_ content: IslandWingContent) -> some View {
        IslandWingFace(content: content, showsDetail: isHovering, padding: effectivePadding())
            .frame(height: height)
            .overlay {
                IslandWingTapLayer(isActive: content.isNotification) {
                    wings.activateNotification()
                }
            }
    }

    @ViewBuilder
    private func idleLabel(_ content: IslandWingContent) -> some View {
        IslandWingFace.idleLabel(content)
    }

    /// 最窄的样子那一行：会变的数字按占位字算，歌词按两个字算，通知按四个字算
    private func minimumLabel(_ content: IslandWingContent) -> some View {
        Text(IslandWingFace.minimumPlaceholder(for: content))
            .lineLimit(1)
            .fixedSize()
    }

    /// 量尺：和翅膀同样的排版，不限宽、看不见、不占地方。宽一变就报给 `measure`
    private func ruler<Label: View>(
        _ content: IslandWingContent,
        padding: CGFloat,
        @ViewBuilder label: () -> Label,
        measure: @escaping (CGFloat) -> Void
    ) -> some View {
        IslandWingFace.chrome(content, padding: padding, label: label)
            .fixedSize()
            .hidden()
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { measure(geometry.size.width) }
                        .onChange(of: geometry.size.width) { _, width in measure(width) }
                }
            }
    }
}

/// 翅膀通知的点击面：点了 = 主动作（没有就收起）。盖在翅膀上的一层一直都在，只在承载通知时才接得到点击；
/// 别的时候它对点击是透明的，点常驻图标 / 歌词的翅膀照旧落到 ContentView 的「点击展开」上。
/// 不写成「有通知才挂一层」：那样内容在通知和别的东西之间换时，这只翅膀就成了两只，
/// 旧的淡出、新的淡入，宽度还会跳一下
private struct IslandWingTapLayer: View {
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .allowsHitTesting(isActive)
    }
}

/// 一只翅膀长什么样：图标 + 一行字 + 左右内边距。岛上的翅膀（`IslandWingView`）、设置页的岛预览
/// 共用这一份，量尺也拿它排版，量出来的宽才准
struct IslandWingFace: View {
    /// 歌词最窄的样子按这两个字估：连「图标 + 两个字」都放不下就不值得长
    static let lyricPlaceholder = "歌词"
    /// 翅膀通知最窄的样子按这四个字估：再窄就只剩图标、看不出是什么通知了，不如退回胶囊
    static let notificationPlaceholder = "通知标题"
    /// 实时活动的翅膀：没有固定数字占位时按这四个字估（标题 / 右侧文字 / 说明都按内容宽）
    static let liveActivityPlaceholder = "实时活动"
    /// 日程倒计时 / 会议进行中的翅膀：没有固定数字占位时按这两个字估
    static let schedulePlaceholder = "日程"
    /// 天气（日落倒计时）的翅膀：左翼按这两个字估，右翼倒计时垫 88:88
    static let weatherPlaceholder = "日落"
    /// AI Agent 的翅膀：没有固定数字占位时按这个估
    static let agentPlaceholder = "Agent"

    let content: IslandWingContent
    /// 悬停时换成详情行
    var showsDetail = false
    /// 左右内边距（内容留白每侧一半）
    var padding: CGFloat = 12

    /// 最窄的样子那一行按什么量（`IslandWingView` 的量尺用）：常驻图标垫自己的占位字
    ///（前台应用的名字没有占位字，按歌词那样两个字估），歌词、通知各按自己的占位字
    static func minimumPlaceholder(for content: IslandWingContent) -> String {
        switch content.kind {
        case .resident, .lyric: return content.reserveText ?? lyricPlaceholder
        // 番茄钟左翼那几个字是定长的（专注中 / 休息中 / 已暂停），按它自己量
        case .pomodoro: return content.reserveText ?? content.text
        case .notification: return notificationPlaceholder
        // 实时活动的两翼：倒计时 / 进度垫自己的占位字（88:88 / 100%），其余按内容宽、最窄按四个字估
        case .liveActivity: return content.reserveText ?? liveActivityPlaceholder
        // 日程：左边标题按两个字估，右边倒计时 / 结束钟点垫自己的占位字（88:88 / 8:88:88）
        case .schedule: return content.reserveText ?? schedulePlaceholder
        // 天气：左边「日落」按两个字估，右边倒计时垫 88:88
        case .weather: return content.reserveText ?? weatherPlaceholder
        // Agent：左边标题按内容宽、最窄按 Agent 估；右边状态垫「待审批」
        case .agent: return content.reserveText ?? agentPlaceholder
        // 前台应用联动右侧信息：应用名按三个字估，占用内存垫 888.8G
        case .frontAppInfo: return content.reserveText ?? "应用名"
        // 音乐歌名：按三个字估
        case .musicTitle: return content.reserveText ?? "歌名"
        // 设备状态：断网计时左「断网」/ 右垫 0:00；电池续航左「续航」/ 右垫占位；输入法闪现按名字
        case .offlineTimer: return content.reserveText ?? "断网"
        case .batteryLife: return content.reserveText ?? "续航"
        case .inputSource: return content.reserveText ?? content.text
        }
    }

    var body: some View {
        Self.chrome(content, padding: padding) {
            if showsDetail {
                Text(content.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Self.idleLabel(content)
            }
        }
        // 字的颜色写死：岛是纯黑的底，刘海窗口不强制深色外观，系统是浅色模式时默认的字色是黑的，
        // 画出来黑字压黑底。图标有自己的 tint，不受影响
        .foregroundStyle(Color.white.opacity(0.92))
    }

    /// 翅膀的骨架：图标 + 一行字 + 左右内边距。带了图（前台应用的图标）就画图，不然画 SF Symbol
    static func chrome<Label: View>(_ content: IslandWingContent, padding: CGFloat = 12, @ViewBuilder label: () -> Label) -> some View {
        HStack(spacing: 5) {
            if let appIcon = content.appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
            } else {
                Image(systemName: content.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(content.tint)
            }
            label()
        }
        .padding(.horizontal, padding)
    }

    @ViewBuilder
    static func idleLabel(_ content: IslandWingContent) -> some View {
        if let reserve = content.reserveText {
            // 会变的数字：底下垫一行最宽的占位字，数字变了宽度不变，翅膀不抖
            ZStack(alignment: .leading) {
                Text(reserve).hidden()
                Text(content.text)
            }
            .lineLimit(1)
            .fixedSize()
        } else {
            // 歌词 / 通知 / 前台应用的名字按内容宽，太长截断
            Text(content.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: IslandWings.maxLyricWidth)
        }
    }
}

// MARK: - 音乐与 Agent 同时进行：分离小岛 / 封面徽标

/// 收起态的「分离小岛」与「封面徽标」覆盖层（和主岛同一个窗口，跟着主岛一起挪）：
/// - 音乐 / Agent 同时进行时按主岛归属把「另一方」画成主岛旁的小胶囊或角上的徽标；
/// - 「歌名与歌词位置」选左侧小岛 / 右侧小岛时，把歌名和当前一句歌词画成旁边的小岛。
/// 只在收起态出现；展开、极简界面下不画
struct IslandCompactCoexistOverlay: View {
    /// 主岛表面从窗口中心往一侧最远到哪儿（含翅膀）；旁边的小岛从它外面摆
    var surfaceHalfWidth: CGFloat?

    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var coexist = IslandCompactCoexistence.shared
    @ObservedObject private var wings = IslandWings.shared
    @ObservedObject private var music = MusicManager.shared
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    // 这两个键变了要重画小岛（文字可能只从主岛翅膀挪到旁边小岛，翅膀本身没变化）
    @Default(.islandCompactMusicTextPlacement) private var textPlacement
    @Default(.islandCompactShowSongName) private var showSongName

    private struct Chip: Identifiable {
        enum Kind: Equatable {
            case musicText
            case secondary(IslandCompactOwner)
        }

        let id: String
        let kind: Kind
        let side: IslandCompactCoexistSide
        let width: CGFloat
    }

    private struct PositionedChip: Identifiable {
        let chip: Chip
        let point: CGPoint
        var id: String { chip.id }
    }

    var body: some View {
        GeometryReader { proxy in
            let snap = coexist.snapshot
            let chips = chips(for: snap)
            let badge = badgeOwner(for: snap)
            if vm.notchState == .closed, !enableMinimalisticUI {
                ZStack(alignment: .topLeading) {
                    ForEach(positionedChips(chips, in: proxy.size)) { item in
                        chipView(item.chip, snap: snap)
                            .frame(width: item.chip.width, height: 26)
                            .position(item.point)
                    }
                    if let badge {
                        badgeView(badge, snap: snap)
                            .position(badgePoint(in: proxy.size))
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
        }
        .allowsHitTesting(true)
    }

    // MARK: 该画哪些小岛

    private func chips(for snap: IslandCompactCoexistence.Snapshot) -> [Chip] {
        _ = (textPlacement, showSongName)
        var result: [Chip] = []
        let secondaryIsland = snap.bothActive && snap.secondaryVisible && snap.style == .separateIsland
        let musicIsSecondary = snap.bothActive && snap.owner == .agent
        let musicTextState = IslandCompactMusicText.current(
            debugLyric: wings.debugLyric,
            debugLyricsEnabled: wings.debugLyricsEnabled
        )
        // 歌名与歌词放在左侧 / 右侧小岛：只要音乐文字有内容就画；音乐退成次方（主岛归 Agent）时
        // 由「另一方显示为」决定（分离小岛 / 徽标 / 隐藏），不再另画一颗音乐文字小岛
        if let textSide = musicTextState.placement.smallIslandSide, !musicTextState.isEmpty, !musicIsSecondary {
            result.append(Chip(id: "musicText", kind: .musicText, side: textSide, width: 220))
        }
        if secondaryIsland, let secondary = snap.secondary {
            result.append(Chip(
                id: "secondary-\(secondary.rawValue)",
                kind: .secondary(secondary),
                side: snap.side,
                width: secondary == .music ? 150 : 144
            ))
        }
        return result
    }

    private func badgeOwner(for snap: IslandCompactCoexistence.Snapshot) -> IslandCompactOwner? {
        guard snap.bothActive, snap.secondaryVisible, snap.style == .coverBadge else { return nil }
        return snap.secondary
    }

    private func positionedChips(_ chips: [Chip], in size: CGSize) -> [PositionedChip] {
        let centerX = size.width / 2
        let coreWidth = max(vm.closedNotchSize.width, 96)
        let baseHalf = max(surfaceHalfWidth ?? 0, coreWidth / 2)
        let topInset = shouldUseDynamicIslandMode(for: vm.screen) ? dynamicIslandTopOffset : notchTopScreenBleedAmount
        let centerY = topInset + vm.effectiveClosedNotchHeight / 2
        let gap: CGFloat = 8
        let spacing: CGFloat = 6
        var usedLeading = baseHalf + gap
        var usedTrailing = baseHalf + gap
        var result: [PositionedChip] = []
        for chip in chips {
            switch chip.side {
            case .leading:
                let x = centerX - usedLeading - chip.width / 2
                usedLeading += chip.width + spacing
                result.append(PositionedChip(chip: chip, point: CGPoint(x: max(4 + chip.width / 2, x), y: centerY)))
            case .trailing:
                let x = centerX + usedTrailing + chip.width / 2
                usedTrailing += chip.width + spacing
                result.append(PositionedChip(chip: chip, point: CGPoint(x: min(size.width - 4 - chip.width / 2, x), y: centerY)))
            }
        }
        return result
    }

    private func badgePoint(in size: CGSize) -> CGPoint {
        let centerX = size.width / 2
        let coreWidth = max(vm.closedNotchSize.width, 96)
        let topInset = shouldUseDynamicIslandMode(for: vm.screen) ? dynamicIslandTopOffset : notchTopScreenBleedAmount
        return CGPoint(
            x: centerX + coreWidth / 2 - 6,
            y: topInset + vm.effectiveClosedNotchHeight - 4
        )
    }

    // MARK: 画法

    @ViewBuilder
    private func chipView(_ chip: Chip, snap: IslandCompactCoexistence.Snapshot) -> some View {
        switch chip.kind {
        case .musicText:
            let textState = IslandCompactMusicText.current(
                debugLyric: wings.debugLyric,
                debugLyricsEnabled: wings.debugLyricsEnabled
            )
            Button {
                openMusicDetail()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: textState.lyric == nil ? "music.note" : "music.quarternote.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.88))
                    Text(textState.sideIslandLine ?? "")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Capsule().fill(Color.black.opacity(0.92)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        case .secondary(let owner):
            Button {
                handleTap(owner, snap: snap)
            } label: {
                Group {
                    if owner == .music {
                        HStack(spacing: 6) {
                            Image(nsImage: music.albumArt)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 18, height: 18)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            Text(snap.musicTitle.isEmpty ? "音乐" : snap.musicTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.leading, 5)
                        .padding(.trailing, 9)
                    } else {
                        HStack(spacing: 5) {
                            Image(systemName: snap.agentSymbolName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(snap.agentTint)
                            Text(snap.agentTitle.isEmpty ? "Agent" : snap.agentTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.92))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 9)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Capsule().fill(Color.black.opacity(0.92)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(owner == .agent ? snap.agentDetail : [snap.musicTitle, snap.musicArtist].filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }

    @ViewBuilder
    private func badgeView(_ owner: IslandCompactOwner, snap: IslandCompactCoexistence.Snapshot) -> some View {
        ZStack {
            Circle().fill(Color.black)
            if owner == .music {
                Image(nsImage: music.albumArt)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .clipShape(Circle())
            } else {
                Image(systemName: snap.agentSymbolName)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(snap.agentTint)
            }
        }
        .frame(width: 16, height: 16)
        .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 0.5)
        .allowsHitTesting(false)
    }

    // MARK: 动作

    private func handleTap(_ owner: IslandCompactOwner, snap: IslandCompactCoexistence.Snapshot) {
        if snap.tap == .swap {
            IslandCompactCoexistence.shared.swapOwners()
            return
        }
        switch owner {
        case .music:
            openMusicDetail()
        case .agent:
            openAgentDetail()
        }
    }

    /// 音乐详情＝展开主岛回主页（播放器卡片在主页）
    private func openMusicDetail() {
        DynamicIslandViewCoordinator.shared.currentView = .home
        if vm.notchState == .closed { vm.open() }
    }

    /// Agent 详情＝打开设置中心的 AI Agent 页（会话列表 / 会话状态在那里）
    private func openAgentDetail() {
        IslandSettingsRouter.shared.go(to: .page(.agents))
        ModuleSettingsShortcut.open(moduleID: "notch")
    }
}
