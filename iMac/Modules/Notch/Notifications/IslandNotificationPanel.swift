import AppKit
import Combine
import SkyLightWindow
import SwiftUI

/// 通知面板：刘海正下方的一个面板窗口，通知从岛的下边缘掉出来（下落揭示动画复用上游
/// flyout 的那套）。岛展开多高它就跟到多低；岛在全屏 app 下隐藏、或锁屏时它也收起
///
/// 窗口的大小和位置不在这里猜：内容是异步布局的，由内容量好自己的尺寸报上来
///（`contentSizeDidChange`），面板再摆窗口
@MainActor
final class IslandNotificationPanel {
    private weak var center: IslandNotificationCenter?
    private let presentation = FlyoutPresentationState()
    private var window: NSPanel?
    private var hosting: NSHostingView<FlyoutDropContainer<IslandNotificationStackView>>?
    private var cancellables = Set<AnyCancellable>()
    private var notchCancellables = Set<AnyCancellable>()
    private weak var observedViewModel: DynamicIslandViewModel?

    /// 岛的下边缘到面板之间留的空
    private static let gap: CGFloat = 6
    /// 通知最宽到哪：内容视图恒定这么宽，窗口只取内容自然大小那一块
    static let maxWidth: CGFloat = 460
    /// 内容最近的尺寸
    private var contentSize: CGSize = .zero
    /// 最近一次挂靠的刘海：内容的尺寸晚一轮才到，到的时候要拿它摆位
    private var lastAnchor: NotchAnchor?
    private var frameGeneration: UInt = 0
    private var isHiding = false
    private let hoverSuppressionToken = UUID()
    private weak var hoverSuppressedViewModel: DynamicIslandViewModel?

    init(center: IslandNotificationCenter) {
        self.center = center
        center.$visible
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        LockScreenManager.shared.$isLocked
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
    }

    /// 通知列表、锁屏、岛的状态变了之后调。不该显示就收起；该显示而已在屏上就按岛此刻的
    /// 位置重摆（岛开合、换屏）；还没上屏的等内容的尺寸到了再说（见 `contentSizeDidChange`，
    /// 窗口先于内容上屏会在屏幕中央闪一下）
    func sync() {
        guard let center else { return }
        guard !center.visible.isEmpty, let anchor = notchAnchor() else {
            hide(animated: true)
            return
        }
        lastAnchor = anchor
        observeNotchState(of: anchor.viewModel)
        // 把内容装进窗口（没装过的话）；内容变了尺寸它自己会报上来，这里只按已知尺寸先摆着——
        // 岛开合、换屏时就是这一下让面板跟着走
        installHosting(into: ensureWindow(on: anchor.screen))
        guard contentSize.height > 0, let window else { return }
        // 正在收回的中途又来通知也走这里重新上屏：新来的那条要是和原来一样高，内容不会报新尺寸，
        // 只靠 contentSizeDidChange 是接不住它的
        if !window.isVisible || !presentation.isPresented {
            // 之前被锁屏 / 全屏隐藏收起来了，手上的通知还在：按上次的尺寸重新上屏
            presentFresh(in: window, anchor: anchor)
        } else {
            place(anchor)
        }
    }

    /// 内容是否正在面板上显示着（锁屏、全屏隐藏时不算——通知中心据此让倒计时先停一停）
    var isPresenting: Bool {
        window?.isVisible == true && presentation.isPresented
    }

    /// 内容报上来了自己在布局里的大小。承载内容的视图始终按「最宽 460」排（见 `layoutHosting`），
    /// 所以这里是内容的自然宽度——胶囊有多宽就多宽，字太长时在 460 以内截断
    func contentSizeDidChange(_ size: CGSize) {
        let measured = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard measured.height > 0, measured.width > 0 else { return }
        // 空内容那一小块（只剩内边距）不算数：不拿它当通知摆出去，也不拿它覆盖上次的尺寸——
        // 面板被收起来之后要靠上次的尺寸重新上屏
        guard let center, !center.visible.isEmpty else { return }
        guard measured != contentSize || contentSize.height <= 0 else { return }
        contentSize = measured
        guard let anchor = lastAnchor ?? notchAnchor() else { return }
        lastAnchor = anchor
        observeNotchState(of: anchor.viewModel)
        let window = ensureWindow(on: anchor.screen)
        installHosting(into: window)
        // 正在收回的中途又来通知：从头来一遍，别让这一轮「收回」的收尾把 isHiding 永远留成真
        if !window.isVisible || !presentation.isPresented || isHiding {
            presentFresh(in: window, anchor: anchor)
        } else {
            place(anchor)
        }
    }

    /// 内容变了要重新量：通知条数变了内容一定变，等 SwiftUI 把新内容画出来，内容会把新尺寸报上来。
    /// 这里只负责把内容装进窗口并按旧尺寸先摆着
    private func installHosting(into window: NSPanel) {
        let hosting = ensureHosting()
        if window.contentView !== hosting {
            // 不跟着窗口伸缩：窗口只取内容自然大小那一块，内容视图保持最宽 460（多出来的部分在窗口外，
            // 看不见也接不到事件）。只有这样 SwiftUI 才是按宽裕的宽度排的，而不是被窗口压窄
            hosting.autoresizingMask = []
            window.contentView = hosting
        }
        layoutHosting(in: window)
    }

    private func layoutHosting(in window: NSPanel) {
        guard let hosting else { return }
        let height = window.contentRect(forFrameRect: window.frame).height
        let frame = NSRect(x: 0, y: 0, width: Self.maxWidth, height: max(height, contentSize.height))
        if hosting.frame != frame {
            hosting.frame = frame
        }
    }

    /// 灵动岛模块关掉 / 拆窗口时调：面板窗口一并关掉（它不挂在刘海的窗口表里，没人替它收）
    func teardown() {
        frameGeneration &+= 1
        presentation.isPresented = false
        endHoverSuppression(recheckHover: false)
        center?.setPausedByHover(false)
        if let window {
            ScreenCaptureVisibilityManager.shared.unregister(window)
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        window = nil
        hosting = nil
        contentSize = .zero
        lastAnchor = nil
        isHiding = false
    }

    /// 鼠标停到了面板上：让岛先别自动收起（否则人从岛上往通知上挪的那一下岛就缩回去了，
    /// 通知又跟着往上跳），并且面板的位置保持不动
    func setIsHovered(_ hovering: Bool) {
        if hovering {
            guard let viewModel = lastAnchor?.viewModel else { return }
            hoverSuppressedViewModel = viewModel
            viewModel.setAutoCloseSuppression(true, token: hoverSuppressionToken)
        } else {
            endHoverSuppression(recheckHover: true)
        }
    }

    /// 按当初被压住的那个视图模型释放（鼠标停着的中途换了屏也对得上）
    private func endHoverSuppression(recheckHover: Bool) {
        let viewModel = hoverSuppressedViewModel
        hoverSuppressedViewModel = nil
        guard let viewModel else { return }
        viewModel.setAutoCloseSuppression(false, token: hoverSuppressionToken)
        // 鼠标这会儿可能已经不在岛上了：补一次悬停复查，该收就收
        if recheckHover { viewModel.shouldRecheckHover.toggle() }
    }

    func hide(animated: Bool) {
        frameGeneration &+= 1
        let generation = frameGeneration
        // 窗口在指针底下被收走时 onHover(false) 不一定送得到：悬停抑制和暂停计时在这里先复位，
        // 并且要在清掉 lastAnchor 之前（释放抑制要靠它找到当初压住的那个视图模型）
        endHoverSuppression(recheckHover: true)
        center?.setPausedByHover(false)
        lastAnchor = nil
        guard let window, window.isVisible, window.alphaValue > 0.01 else { return }
        let finish = { [weak self] in
            window.orderOut(nil)
            window.alphaValue = 0
            self?.isHiding = false
        }
        guard animated, presentation.isPresented else {
            presentation.isPresented = false
            finish()
            return
        }
        isHiding = true
        withAnimation(.spring(response: 0.4, dampingFraction: 0.95), completionCriteria: .removed) {
            presentation.isPresented = false
        } completion: { [weak self] in
            Task { @MainActor in
                // 收回的中途又被叫出来：这一轮的收尾作废
                guard let self, self.frameGeneration == generation else { return }
                finish()
            }
        }
    }

    // MARK: 上屏与摆位

    /// 第一次上屏：先把窗口摆到位再显形，然后做下落揭示
    private func presentFresh(in window: NSPanel, anchor: NotchAnchor) {
        frameGeneration &+= 1
        let generation = frameGeneration
        isHiding = false
        presentation.isPresented = false
        window.setFrame(frame(for: contentSize, anchor: anchor), display: false)
        layoutHosting(in: window)
        window.orderFrontRegardless()
        window.alphaValue = 1
        // 新出现的窗口要先按收起的样子画一帧，再展开，SwiftUI 才有动画的起点
        DispatchQueue.main.async { [weak self] in
            guard let self, self.frameGeneration == generation, self.window === window, !self.isHiding else { return }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.8)) {
                self.presentation.isPresented = true
            }
        }
    }

    /// 按此刻内容的尺寸和岛的位置摆窗口。已经在屏上就顺着一段短动画挪过去
    private func place(_ anchor: NotchAnchor) {
        guard let window, contentSize.height > 0 else { return }
        let target = frame(for: contentSize, anchor: anchor)
        guard window.frame != target else { return }
        frameGeneration &+= 1
        let generation = frameGeneration
        // 内容视图是以窗口左下角为原点钉着的，而这个窗口动的是底边：高度一变就会漂一下再跳回来。
        // 所以通知增减（尺寸变）直接到位，只有岛开合那种纯挪位置才做动画
        if !window.isVisible || window.frame.size != target.size {
            window.setFrame(target, display: false)
            layoutHosting(in: window)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.frameGeneration == generation, self.window === window else { return }
                window.setFrame(target, display: false)
                self.layoutHosting(in: window)
            }
        }
    }

    // MARK: 窗口与内容

    private func ensureHosting() -> NSHostingView<FlyoutDropContainer<IslandNotificationStackView>> {
        if let hosting { return hosting }
        // 根视图只建一次：之后内容跟着 center.visible 自己变，重建会把动画和状态清掉
        let root = FlyoutDropContainer(
            presentation: presentation,
            content: IslandNotificationStackView(center: center ?? .shared)
        )
        let view = NSHostingView(rootView: root)
        hosting = view
        return view
    }

    private func ensureWindow(on screen: NSScreen) -> NSPanel {
        if let window { return window }
        // 同上游 flyout：不激活 app 的无边框面板、盖在全屏 app 上、不进截屏
        let window = NSPanel(
            contentRect: NSRect(x: screen.frame.midX, y: screen.frame.midY, width: 10, height: 10),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isMovable = false
        window.ignoresMouseEvents = false
        // 摆到位之前不显形
        window.alphaValue = 0
        ScreenCaptureVisibilityManager.shared.register(window, scope: .entireInterface)
        SkyLightOperator.shared.delegateWindow(window)
        self.window = window
        return window
    }

    /// 横向跟着岛居中；纵向贴在岛的下边缘再留一点空。岛的下边缘按上游算悬停命中区的
    /// 同一套式子来（屏幕顶边减去灵动岛顶部边距，再减去此刻的高度）
    private func frame(for size: CGSize, anchor: NotchAnchor) -> NSRect {
        let screenFrame = anchor.screen.frame
        let topOffset = shouldUseDynamicIslandMode(for: anchor.screen.localizedName) ? dynamicIslandTopOffset : 0
        let notchHeight = anchor.viewModel.notchState == .open
            ? anchor.viewModel.notchSize.height
            : anchor.viewModel.effectiveClosedNotchHeight
        let islandBottom = screenFrame.maxY - topOffset - notchHeight
        return NSRect(
            x: (screenFrame.midX - size.width / 2).rounded(),
            y: (islandBottom - Self.gap - size.height).rounded(),
            width: size.width,
            height: size.height
        )
    }

    // MARK: 找岛

    private struct NotchAnchor {
        let window: NSWindow
        let viewModel: DynamicIslandViewModel
        let screen: NSScreen
    }

    /// 此刻可以挂靠的刘海：没锁屏、岛没被全屏规则藏起来。多屏时取鼠标所在那块屏的，
    /// 没有就取常驻的那一个
    private func notchAnchor() -> NotchAnchor? {
        guard let delegate = AppDelegate.shared, !LockScreenManager.shared.currentLockStatus else { return nil }
        var candidates: [(window: NSWindow, viewModel: DynamicIslandViewModel)] = delegate.windows.compactMap { screen, window in
            delegate.viewModels[screen].map { (window, $0) }
        }
        if let window = delegate.window {
            candidates.append((window, delegate.vm))
        }
        let anchored = candidates.compactMap { entry -> NotchAnchor? in
            let screen = entry.window.screen ?? NSScreen.screens.first { $0.frame.intersects(entry.window.frame) }
            guard let screen, !entry.viewModel.hideOnClosed else { return nil }
            return NotchAnchor(window: entry.window, viewModel: entry.viewModel, screen: screen)
        }
        return anchored.first { $0.screen == NSScreen.main } ?? anchored.first
    }

    /// 岛开合、换屏时跟着重摆
    private func observeNotchState(of viewModel: DynamicIslandViewModel) {
        guard observedViewModel !== viewModel else { return }
        observedViewModel = viewModel
        notchCancellables.removeAll()
        Publishers.Merge3(
            viewModel.$notchState.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$notchSize.map { _ in () }.eraseToAnyPublisher(),
            viewModel.$hideOnClosed.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.sync() }
        .store(in: &notchCancellables)
    }
}

// MARK: - 视图

/// 面板里的内容：一叠通知，新的在上面
struct IslandNotificationStackView: View {
    @ObservedObject var center: IslandNotificationCenter

    var body: some View {
        VStack(spacing: 6) {
            ForEach(center.visible) { notification in
                IslandNotificationItemView(notification: notification, center: center)
                    .transition(.asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity),
                        removal: .opacity.combined(with: .move(edge: .top))
                    ))
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        // 内容是异步布局的：尺寸一变就报给面板，面板据此定窗口的位置和大小。量的是这一叠通知
        // 连内边距的自然大小（内容视图恒定按最宽 460 排，见面板的 installHosting）
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size, initial: true) { _, size in
                        center.panel.contentSizeDidChange(size)
                    }
            }
        }
        // 撑满内容视图的宽度、靠左：窗口只取内容自然大小那一块，内容不会在里头漂
        .frame(maxWidth: .infinity, alignment: .topLeading)
        // 鼠标停在上面时自动收起先停一停
        .onHover { hovering in
            center.setPausedByHover(hovering)
            center.panel.setIsHovered(hovering)
        }
    }
}

/// 一条通知：胶囊（图标 + 一句话）或卡片（带正文与动作按钮）。岛是纯黑的底，这里也是
struct IslandNotificationItemView: View {
    let notification: IslandNotification
    @ObservedObject var center: IslandNotificationCenter
    @State private var isHovering = false

    private var tint: Color { notification.category.tint }

    var body: some View {
        Group {
            if notification.presentation == .card {
                card
            } else {
                capsule
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture { center.activate(notification) }
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
    }

    private var icon: some View {
        Image(systemName: notification.symbolName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 18)
    }

    private var title: some View {
        Text(notification.title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    private var capsule: some View {
        HStack(spacing: 8) {
            icon
            title
            if !notification.body.isEmpty {
                Text(notification.body)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            actionsOrDismiss
        }
        .padding(.leading, 12)
        .padding(.trailing, isHovering ? 8 : 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().stroke(Color.white.opacity(isHovering ? 0.18 : 0.10), lineWidth: 1))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                icon
                Text(notification.category.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint.opacity(0.9))
                title
            }
            if !notification.body.isEmpty {
                Text(notification.body)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !notification.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(notification.actions) { action in
                        Button {
                            center.perform(action, on: notification)
                        } label: {
                            Text(action.title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(action.isPrimary ? .black : .white.opacity(0.85))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(action.isPrimary ? Color.white : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(isHovering ? 0.18 : 0.10), lineWidth: 1)
        )
    }

    /// 悬停时露出动作按钮；没有动作的，露出一个收起的叉
    @ViewBuilder
    private var actionsOrDismiss: some View {
        if isHovering {
            if notification.actions.isEmpty {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 18, height: 18)
            } else {
                ForEach(notification.actions) { action in
                    Button {
                        center.perform(action, on: notification)
                    } label: {
                        Text(action.title)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
