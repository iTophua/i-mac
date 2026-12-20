import AppKit
import Defaults
import SwiftUI

// 投放大厅的偏好键
extension Defaults.Keys {
    /// 「拖入文件时展开」：拖着文件靠近灵动岛就展开成投放大厅（对标 NookX）。
    /// 关掉后维持上游原来的行为——拖着文件经过只打开暂存页，把文件真正放到灵动岛上才进暂存
    static let islandShelfDropExpands = Key<Bool>("island.shelf.dropExpands", default: true)
    /// 「拖入时显示快捷动作」：大厅右边显示隔空投送 / 压缩 / 转换格式三块；关掉只剩「放进暂存」
    static let islandShelfDropQuickActions = Key<Bool>("island.shelf.dropQuickActions", default: true)
}

/// 大厅里的四块
enum IslandLobbyTile: Hashable, CaseIterable {
    /// 默认目标
    case shelf
    case airDrop
    case compress
    case convert

    var title: String {
        switch self {
        case .shelf: return "放进暂存"
        case .airDrop: return "隔空投送"
        case .compress: return "压缩"
        case .convert: return "转换格式"
        }
    }

    /// 右边三块的副标题。「转换格式」照上游 `ShelfConversionMatrix` 如实写：图片、视频、音频，还有富文本
    ///（纯文本、RTF、HTML、DOCX 这些它也给得出目标）；块只有 100pt 宽，排成两行
    var subtitle: String {
        switch self {
        case .shelf: return ""
        case .airDrop: return "直接发送"
        case .compress: return "打包后暂存"
        case .convert: return "图片、视频、音频\n富文本"
        }
    }

    /// SF Symbol（NookX 的图标有版权，只借意思：托盘、向两边的波纹、带拉链的文档、一来一去的箭头）
    var symbol: String {
        switch self {
        case .shelf: return "tray.and.arrow.down"
        case .airDrop: return "dot.radiowaves.left.and.right"
        case .compress: return "doc.zipper"
        case .convert: return "arrow.left.arrow.right"
        }
    }
}

/// 从这次拖动自带的粘贴板上读出拖着的是哪些文件 / 文件夹。
///
/// 读的是拖放协议交给接收方的 `draggingPasteboard`（上游经 NSItemProvider 最终读的也是它），
/// 不是系统剪贴板，不会碰到系统的粘贴板隐私提示。拖的源不是文件（一段文字、浏览器里的图片）时返回空
enum IslandDraggedFiles {
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        var urls: [URL] = []
        for item in items {
            guard let data = item.data(forType: .fileURL),
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  url.isFileURL else { continue }
            urls.append(url)
        }
        return urls
    }
}

/// 投放大厅的一次拖动会话（会话级，不持久化）。
///
/// 拖着文件进入刘海底下的探测器 → 岛展开到暂存页、显示大厅（`isActive`）；拖放面报上来指针停在哪一块；
/// 松手或离开 → 大厅收起，岛回到拖动之前的状态：原来收着就收回去，原来展开在别的页签就切回去。
///
/// 两个拖放目标：上游的探测器（SwiftUI 的 `onDrop`，在窗口背后，什么都收）和大厅自己的拖放面
///（`IslandDropLobbySurface`，盖在岛的前面，只认文件）。大厅一出来，AppKit 就把文件拖动交给拖放面，
/// 探测器跟着收到一次「离开」——那一下不算结束，结束只认拖放面报上来的。拖着不是文件的东西时拖放面
/// 不接管，松手落在探测器上，照样按默认目标处理（走上游「拖到刘海上松手」那条路）。
///
/// 从暂存区往外拖东西不在这里头：那是自己拖自己，探测器照样会被碰到，`begin` 把它挡回去走上游原来的路
@MainActor
final class IslandDropLobby: ObservableObject {
    static let shared = IslandDropLobby()

    /// 大厅此刻在不在显示。暂存页签的高度宽度（`notchTabContentSize`）、视图（`NotchShelfView`）
    /// 和盖在岛前面的拖放面（ContentView）都看它
    @Published private(set) var isActive = false
    /// 指针停在拖放面上的位置落在哪一块（用得上的才算）；nil = 没停在块上，默认目标「放进暂存」高亮
    @Published private(set) var hovered: IslandLobbyTile?
    /// 拖进来几项；还没读到（或者拖的不是文件）时是 nil
    @Published private(set) var incomingCount: Int?
    /// 拖进来的东西里有没有转得成格式的（上游 `ShelfConversionMatrix` 说了算；后台算完才发布，算之前是 false）
    @Published private(set) var canConvert = false
    /// 右边三块显示不显示（设置里的「拖入时显示快捷动作」，开大厅时读一次）
    @Published private(set) var showsQuickActions = true

    /// 各块此刻在窗口里的位置（SwiftUI 的全局坐标：窗口内容视图的左上角是原点，y 向下）。
    /// 大厅视图量好了写进来，拖放面拿它判断指针停在哪一块。只在大厅的布局变了时才变，不发通知
    var tileFrames: [IslandLobbyTile: CGRect] = [:]

    /// 这次会话在哪一块屏的视图模型上开的（多屏时每块屏各有一份）。自测预览时是 nil
    private(set) weak var viewModel: DynamicIslandViewModel?

    /// 判断「转得成格式」最多看到第几项：类型是一个一个到磁盘上问的，拖进来一大堆时只看前面这些，
    /// 有一项能转这块就可用
    private static let availabilityCheckLimit = 12

    private var wasOpen = false
    private var previousView: NotchViews?
    /// 拖进来的文件 / 文件夹（按拖动带来的顺序）；大厅视图算「松手后有几项」要用
    private(set) var incomingURLs: [URL] = []
    private var suppressionToken = UUID()
    /// 此刻手里攥着 vm 的那把「先别自动收起」。不管从哪条路收场都得还回去（见 `releaseSuppression`）
    private var hasSuppression = false
    /// 拖放面收下了松手、还没执行的那一下
    private var pendingDrop: (tile: IslandLobbyTile?, urls: [URL])?
    /// 这一会话里拖放面接没接过手（接过之后探测器再报「离开」就只是移交）；接手的是哪一个视图
    private var probeEntered = false
    private weak var activeSurface: NSView?
    private var isFinishing = false
    private var isDebugPreview = false
    /// 后台算「能不能转格式」的那个任务；换了一拨拖进来的东西就取消重算
    private var availabilityTask: Task<Void, Never>?

    #if DEBUG
    /// 自测用：松手之后「交给执行方」的那一步换成它（见 `dispatch`）。平时是 nil
    var debugDispatchSink: ((IslandLobbyTile, [URL]) -> Void)?
    #endif

    private init() {}

    // MARK: - 用不用得上

    /// 这一块对拖进来的东西用不用得上。用不上的块压暗、不高亮、松手在上面等于松在别处
    func isAvailable(_ tile: IslandLobbyTile) -> Bool {
        switch tile {
        case .shelf:
            return true
        case .airDrop, .compress:
            // 读到了文件 / 文件夹才行；隔空投送本身能不能用由上游的共享服务在发送时判断
            return !incomingURLs.isEmpty
        case .convert:
            return canConvert
        }
    }

    /// 此刻高亮的是哪一块：指针停在用得上的块上就是它，否则是默认目标
    var highlightedTile: IslandLobbyTile {
        hovered ?? .shelf
    }

    /// 这个位置（SwiftUI 的全局坐标）落在哪一块用得上的块上；哪块都不是就是 nil
    func tile(at point: CGPoint) -> IslandLobbyTile? {
        for (tile, frame) in tileFrames where frame.contains(point) {
            if isAvailable(tile) {
                return tile
            }
        }
        return nil
    }

    // MARK: - 探测器（上游在刘海根部那块，什么都收）

    /// 上游探测器的悬停状态变了。返回 true = 这一下归大厅管，调用方（ContentView 的 `dragDetector`）
    /// 照常的那段逻辑不要跑
    func handleDetectorTargeting(_ isTargeted: Bool, on vm: DynamicIslandViewModel) -> Bool {
        if isTargeted {
            // 只在「拖入文件时展开」开着时开大厅；关着就走上游原来的路。展开到暂存页这一步
            // 两种情况都还是由上游那句 `openNotch(target: .shelf)` 做
            if Defaults[.islandShelfDropExpands] {
                begin(on: vm)
            }
            return false
        }
        guard isActive else { return false }
        // 探测器报「离开」。大厅开着的时候这多半是它把手里的拖动交给了大厅的拖放面（那一拍两边一出一进），
        // 真正的结束只认拖放面报上来的——这里接住，免得岛在移交的那一拍被上游收起
        //
        // 可还有一种：拖着东西飞快掠过刘海，大厅还没摆出来东西就走了——拖放面从头到尾没接管，就没人来报结束。
        // 挪到下一拍再看一眼：那时拖放面接了手就没事（移交的那一拍两边一出一进，先后不一定），还接不上就收
        Task { @MainActor [weak self] in
            guard let self, self.isActive, !self.probeEntered, self.viewModel === vm,
                  !vm.anyDropZoneTargeting else { return }
            self.finish(droppedOn: nil, urls: [])
        }
        return true
    }

    /// 探测器收到了松手：大厅开着、可拖放面没接管（拖的不是文件）——按默认目标处理，
    /// 走的就是上游「拖到刘海上松手」那条路（`dropEvent` 拦住收起 + `load`）
    func detectorReceivedDrop(_ providers: [NSItemProvider], on vm: DynamicIslandViewModel) {
        guard isActive, !isFinishing, !isDebugPreview else { return }
        if providers.isEmpty {
            finish(droppedOn: nil, urls: [])
            return
        }
        vm.dropEvent = true
        ShelfStateViewModel.shared.load(providers)
        finish(droppedOn: .shelf, urls: [])
    }

    private func begin(on vm: DynamicIslandViewModel) {
        guard !isActive, !isFinishing else { return }
        guard Defaults[.dynamicShelf], !Defaults[.enableMinimalisticUI] else { return }
        // 从暂存区往外拖东西时探测器也会被碰到（它什么都收）。那是自己拖自己：这时候开大厅，正在被拖的
        // 那个格子就被拆了（ShelfView 换成了大厅），大厅还会把自己拖的这项当成外来的文件。
        // 和上游 ShelfView.handleDrop 一样，这种时候不接，照上游原来的路走（拖动期间上游本来就不让岛收起）
        guard !ShelfSelectionModel.shared.isDragging, !ShelfSelectionModel.shared.isMarqueeSelecting else { return }

        viewModel = vm
        wasOpen = vm.notchState == .open
        let coordinator = DynamicIslandViewCoordinator.shared
        previousView = wasOpen ? coordinator.currentView : nil
        incomingURLs = []
        pendingDrop = nil
        probeEntered = false
        activeSurface = nil
        hovered = nil
        incomingCount = nil
        canConvert = false
        showsQuickActions = Defaults[.islandShelfDropQuickActions]
        // 上一回要是留下过 dropEvent，上游下次「拖着文件路过又离开」会被它拦住不收
        vm.dropEvent = false
        isActive = true
        // 拖动中指针可能离开岛，岛不能在这时候自己收起（拖放面就挂在岛上，岛一收它就没了）。
        // 每一回都重新上这把锁（vm 那边按令牌记，同一把重复上没关系），不去猜上一回还干净了没有
        vm.setAutoCloseSuppression(true, token: suppressionToken)
        hasSuppression = true
        // 隔空投送要用的共享服务列表是惰性发现的，趁拖着的时候先发现好
        QuickShareService.shared.ensureDiscovered()
        // 已经展开着的话切到暂存页（收起态由上游那句 openNotch 展开）；先置 isActive 再切，
        // 切页签时量的高度就是大厅的
        if wasOpen, previousView != .shelf {
            coordinator.currentView = .shelf
        }
    }

    // MARK: - 拖放面（`IslandDropLobbySurface` 报上来的）

    /// 拖着东西进了这个拖放面
    func surfaceEntered(_ urls: [URL], from surface: NSView) {
        guard isActive, !isFinishing, !isDebugPreview else { return }
        probeEntered = true
        activeSurface = surface
        incomingURLs = urls
        incomingCount = urls.isEmpty ? nil : urls.count
        refreshConvertAvailability()
    }

    /// 拖放面里指针挪到了这个位置（SwiftUI 的全局坐标）
    func surfaceMoved(to point: CGPoint) {
        guard isActive, !isFinishing, !isDebugPreview else { return }
        let next = tile(at: point)
        if hovered != next {
            hovered = next
        }
    }

    /// 拖放面收下了松手。真正做什么等拖放会话收尾（`surfaceConcluded`）再执行
    func surfaceDropped(_ urls: [URL]) {
        guard isActive, !isFinishing, !isDebugPreview else { return }
        pendingDrop = (hovered, urls)
    }

    /// 拖放会话收尾了（松手被接住之后）
    func surfaceConcluded() {
        guard pendingDrop != nil else { return }
        finish(droppedOn: pendingDrop?.tile, urls: pendingDrop?.urls ?? [])
    }

    /// 拖动结束了，可是没有松手落在拖放面上：指针离开了岛，或者按 Esc 取消了
    func surfaceEnded() {
        guard pendingDrop == nil else { return }
        finish(droppedOn: nil, urls: [])
    }

    /// 拖放面从窗口里被拿掉了（切显示器、关模块、窗口拆了、SwiftUI 重建这一层）。没有人会再来报结束，
    /// 会话就到这儿作废：大厅收起、令牌还回去、岛还原成拖动之前的样子——不然大厅会一直开着。
    /// 这是视图被拆的当口调进来的，真正的收场挪到下一拍
    func surfaceRemoved(_ surface: NSView) {
        guard isActive, !isFinishing, !isDebugPreview else { return }
        // 多屏时每块屏各有一个拖放面，没接到手的那个被拆了不算
        guard activeSurface == nil || activeSurface === surface else { return }
        finish(droppedOn: nil, urls: [])
    }

    /// 「转换格式」那条路的收场，`IslandLobbyActionRunner.convert` 在弹菜单前那一刻调：
    /// 把留着的抑制令牌还回去、会话清掉。岛不动——它停在展开的暂存页上，之后交给常规的悬停收起
    func finishConvertHandoff() {
        guard isFinishing else { return }
        viewModel?.dropEvent = false
        reset()
    }

    private func refreshConvertAvailability() {
        availabilityTask?.cancel()
        canConvert = false
        guard Defaults[.enableShelfConversion], !incomingURLs.isEmpty else { return }
        let urls = incomingURLs
        let limit = Self.availabilityCheckLimit
        // 文件的类型要到磁盘上一个一个问，网络卷、没挂载的盘会卡住——不在拖放回调里做，丢到后台，算完再发布。
        // 判断本身和右键菜单里那一格一样：`ShelfConversionMatrix` 给得出目标才叫能转
        availabilityTask = Task { @MainActor [weak self] in
            let found = await IslandLobbyActions.hasConvertible(in: urls, limit: limit)
            guard !Task.isCancelled, let self, self.isActive, self.incomingURLs == urls else { return }
            self.canConvert = found
        }
    }

    // MARK: - 结束

    private func finish(droppedOn tile: IslandLobbyTile?, urls: [URL]) {
        guard isActive, !isFinishing else { return }
        isFinishing = true
        pendingDrop = nil
        // 这些都是拖放回调里调进来的：不在回调里改视图层级（拖放面自己就在要被换掉的那一层里），挪到下一拍
        Task { @MainActor [weak self] in
            self?.conclude(tile: tile, urls: urls)
        }
    }

    private func conclude(tile: IslandLobbyTile?, urls: [URL]) {
        guard isActive else {
            reset()
            return
        }
        hovered = nil
        isActive = false
        // 没有松手（离开 / 取消 / 拖放面被拆），或者拖的其实不是文件：只把岛还原
        guard let tile else {
            restore()
            return
        }
        // 松在了用不上的块上，上面按没停在块上算，落到默认目标
        let resolved: IslandLobbyTile = isAvailable(tile) ? tile : .shelf
        let anchor = viewModel.flatMap { Self.anchorView(on: $0) }
        dispatch(resolved, urls: urls, anchor: anchor)
        // 转换格式（见 dispatch 里）：执行方接手之后令牌还得留一阵，这一趟不还原，由它收尾
        if resolved != .convert {
            restore()
        }
    }

    /// 把松手的结果交给执行方。除了转换格式都是起了任务就完事，岛的还原由调用方接着做
    private func dispatch(_ tile: IslandLobbyTile, urls: [URL], anchor: NSView?) {
        #if DEBUG
        // 自测用：把「交给执行方」这一步换成替身，就能在不真往暂存里放东西的前提下看这一刻令牌在谁手上
        if let debugDispatchSink {
            Task { @MainActor in debugDispatchSink(tile, urls) }
            return
        }
        #endif
        switch tile {
        case .convert:
            // 转换格式：先把这几项放进暂存，再对它们弹上游的「转换为」菜单。菜单要弹在暂存页上，岛留在
            // 展开的暂存页，之后交给常规的悬停收起。放文件要等磁盘（建书签），这段时间里指针要是离开了岛，
            // 岛不能先收走——抑制令牌先留着，由执行方在弹菜单前那一刻归还（finishConvertHandoff）
            Task { await IslandLobbyActionRunner.convert(urls, anchor: anchor, lobby: self) }
        case .shelf:
            Task { await IslandLobbyActionRunner.addToShelf(urls) }
        case .airDrop:
            Task { await IslandLobbyActionRunner.airDrop(urls, anchor: anchor) }
        case .compress:
            Task { await IslandLobbyActionRunner.compress(urls) }
        }
    }

    /// 大厅收起后把岛还原成拖动之前的样子
    private func restore() {
        // 先把攥着的东西还回去，再看视图模型还在不在（切显示器、关模块的时候它可能已经没了）
        guard let vm = viewModel else {
            reset()
            return
        }
        // 上游用 dropEvent 拦「松手后收起」。大厅的收放自己管，给它清回去
        vm.dropEvent = false
        releaseSuppression()
        if !wasOpen {
            // 原来收着就收回去。弹窗、共享选择器这些开着的时候不收，和探测器收岛前问的是同一组条件
            if !Self.preventsAutoClose(vm) {
                vm.close()
            }
        } else if let previousView, previousView != .shelf,
                  DynamicIslandViewCoordinator.shared.currentView == .shelf {
            // 原来展开在别的页签就切回去（原来就在暂存页的不动）
            DynamicIslandViewCoordinator.shared.currentView = previousView
        }
        reset()
    }

    /// 还掉拦自动收起的那把锁。vm 那边是按令牌记数的，攥着不还，岛就一直不会自己收起——
    /// 所以不管是哪条路收场，最后都要经过这里
    private func releaseSuppression() {
        guard hasSuppression else { return }
        hasSuppression = false
        viewModel?.setAutoCloseSuppression(false, token: suppressionToken)
    }

    /// 会话清场：什么都回到没开过大厅的样子，「大厅开着」和手里的那把锁一起
    private func reset() {
        releaseSuppression()
        if isActive {
            isActive = false
        }
        availabilityTask?.cancel()
        availabilityTask = nil
        viewModel = nil
        wasOpen = false
        previousView = nil
        incomingURLs = []
        pendingDrop = nil
        probeEntered = false
        activeSurface = nil
        hovered = nil
        incomingCount = nil
        canConvert = false
        isFinishing = false
        isDebugPreview = false
        tileFrames = [:]
    }

    /// 此刻适不适合让岛自己收起。条件和 ContentView 的 `shouldPreventAutoClose()` 是同一组
    ///（那边是私有的，这里照着列一遍）
    private static func preventsAutoClose(_ vm: DynamicIslandViewModel) -> Bool {
        DynamicIslandViewCoordinator.shared.firstLaunch
            || vm.isBatteryPopoverActive
            || vm.isTimerPopoverActive
            || vm.isPerAppVolumePopoverActive
            || vm.isMediaOutputPopoverActive
            || vm.isReminderPopoverActive
            || vm.isAutoCloseSuppressed
            || ShelfSelectionModel.shared.isDragging
            || SharingStateManager.shared.preventNotchClose
            || IslandBoardState.shared.preventsAutoClose
    }

    /// 这块屏的岛窗口（共享选择器、菜单要挂在它的内容视图上）
    static func anchorView(on vm: DynamicIslandViewModel) -> NSView? {
        NSApp.windows
            .compactMap { $0 as? DynamicIslandWindow }
            .first { $0.notchViewModel === vm }?
            .contentView
    }

    #if DEBUG
    // MARK: - 自测预览（`notch.shelf` 命令）

    /// 不用真的拖：把大厅强制摆出来。`tile` 是当成指针停在哪一块（nil = 默认目标高亮）。
    /// 不碰岛的开合，也不拦自动收起——截图脚本自己先锁上再切到暂存页
    func debugPreview(tile: IslandLobbyTile?, quickActions: Bool) {
        guard !isFinishing else { return }
        reset()
        isDebugPreview = true
        showsQuickActions = quickActions
        incomingURLs = [URL(fileURLWithPath: "/dev/null/island-lobby-preview")]
        incomingCount = 1
        canConvert = true
        hovered = tile
        isActive = true
    }

    func debugEndPreview() {
        guard isDebugPreview else { return }
        reset()
    }

    /// 自测：不用真的拖，把「指针在窗口里的坐标 → SwiftUI 的全局坐标 → 落在哪一块」这条路在大厅摆着的时候
    /// 走一遍。每一块取正中、下半各一点，再取四块上方和下方各一个对照点：先换算成指针在窗口里的坐标，
    /// 再按拖放回调里同一个换算换回来、问落在哪一块。换算要是多翻一次或少翻一次，块的下半就对不上了。
    /// 括号里是改之前那种多翻一次的写法会落在哪里，留着对照
    func debugCoordinateReport() -> [String] {
        let windows = NSApp.windows.compactMap { $0 as? DynamicIslandWindow }.filter(\.isVisible)
        guard windows.count == 1, let content = windows.first?.contentView else {
            return ["坐标自测：在屏的岛窗口有 \(windows.count) 个，量不了（要正好一个）"]
        }
        guard !tileFrames.isEmpty else {
            return ["坐标自测：大厅没摆出来，各块的位置还没量到"]
        }
        let height = content.bounds.height
        var lines = ["坐标自测：窗口内容视图是 \(type(of: content))，isFlipped=\(content.isFlipped)，\(Int(content.bounds.width))×\(Int(height))pt"]
        let ordered = IslandLobbyTile.allCases.filter { tileFrames[$0] != nil }
        var probes: [(name: String, point: CGPoint, expect: IslandLobbyTile?)] = []
        for tile in ordered {
            guard let frame = tileFrames[tile] else { continue }
            probes.append(("「\(tile.title)」正中", CGPoint(x: frame.midX, y: frame.midY), tile))
            probes.append(("「\(tile.title)」下半（离下沿 12pt）", CGPoint(x: frame.midX, y: frame.maxY - 12), tile))
        }
        if let first = ordered.first, let frame = tileFrames[first] {
            probes.append(("对照·四块上方 10pt", CGPoint(x: frame.midX, y: frame.minY - 10), nil))
            probes.append(("对照·四块下方 8pt", CGPoint(x: frame.midX, y: frame.maxY + 8), nil))
        }
        var allPass = true
        for probe in probes {
            let inWindow = content.convert(probe.point, to: nil)
            let back = IslandLobbyDropView.globalPoint(fromDraggingLocation: inWindow, in: content)
            let hit = tile(at: back)
            let pass = hit == probe.expect
            allPass = allPass && pass
            let hitText = hit.map { "「" + $0.title + "」" } ?? "块外"
            let expectText = probe.expect.map { "「" + $0.title + "」" } ?? "块外"
            // 改之前的写法：换到内容视图的坐标之后又按「高度减 y」翻了一次
            var oldText = "（内容视图不是翻转的，旧写法在这台机器上不多翻）"
            if content.isFlipped {
                let flipped = content.convert(inWindow, from: nil)
                let oldHit = tile(at: CGPoint(x: flipped.x, y: height - flipped.y))
                oldText = oldHit.map { "「" + $0.title + "」" } ?? "块外"
            }
            lines.append("  " + probe.name + "：窗口坐标 (" + Int(inWindow.x).description + ", " + Int(inWindow.y).description
                + ") → 全局 (" + Int(back.x).description + ", " + Int(back.y).description + ") → " + hitText
                + (pass ? "，对" : "，错，应该在 " + expectText) + "（多翻一次的旧写法会落在 " + oldText + "）")
        }
        lines.append(allPass ? "坐标自测：通过" : "坐标自测：不通过")
        return lines
    }

    /// 自测：不用真的拖，把会话的几条路各走一遍，看状态有没有收干净（真拖动要合并后用鼠标验，这里先把
    /// 不依赖 AppKit 拖放会话的那部分走了）：① 从暂存区往外拖不该开大厅；② 拖放面被拆，大厅要收、令牌要还、
    /// 岛要回原样；③ 拖着进来又离开，同上；④ 「转换格式」的可用性是后台算完才发布的，指针停在哪一块就高亮哪一块；
    /// ⑤ 松手在「转换格式」上，令牌留到执行方收尾才还；⑥ 对照，松手在「放进暂存」上，执行方接手时已经还原完。
    /// 走的是和拖放回调同一个入口，只是「交给执行方」那一步换成替身（不放进暂存、不发送、不弹菜单）
    func debugSessionReport(fileURLs: [URL]) async -> [String] {
        guard let vm = NSApp.windows.compactMap({ $0 as? DynamicIslandWindow }).first?.notchViewModel else {
            return ["会话自测：没找到岛窗口"]
        }
        debugEndPreview()
        let coordinator = DynamicIslandViewCoordinator.shared
        var lines: [String] = []
        var allPass = true
        // 替拖放面站台用的一个空视图（会话里是弱引用它，得有变量攥着）
        let standIn = NSView(frame: .zero)
        let wasOpen = vm.notchState == .open
        let wasTab = coordinator.currentView
        func islandBack() -> Bool {
            vm.notchState == (wasOpen ? .open : .closed) && coordinator.currentView == wasTab
        }

        // ① 自己拖自己
        ShelfSelectionModel.shared.beginDrag()
        _ = handleDetectorTargeting(true, on: vm)
        let notOpened = !isActive
        ShelfSelectionModel.shared.endDrag()
        lines.append("① 从暂存区往外拖、探测器报「进来」：大厅" + (notOpened ? "没开，对" : "开了，错"))
        allPass = allPass && notOpened

        // ② 拖放面被拆
        _ = handleDetectorTargeting(true, on: vm)
        let started = isActive
        let held = vm.isAutoCloseSuppressed
        surfaceRemoved(standIn)
        try? await Task.sleep(for: .milliseconds(250))
        let released = !vm.isAutoCloseSuppressed
        let closedAfterRemoval = !isActive
        let backAfterRemoval = islandBack()
        lines.append("② 开着大厅时拖放面被拆：大厅" + (started ? "开起来了" : "没开起来，错") + "，拦自动收起的令牌"
            + (held ? "在手上" : "没拿到，错") + "；拆掉之后大厅" + (closedAfterRemoval ? "收了" : "还开着，错")
            + "、令牌" + (released ? "还了" : "没还，错") + "、岛" + (backAfterRemoval ? "回到原样" : "没回到原样，错"))
        allPass = allPass && started && held && released && closedAfterRemoval && backAfterRemoval

        // ③ 拖着进来又离开
        _ = handleDetectorTargeting(true, on: vm)
        surfaceEntered(fileURLs, from: standIn)
        surfaceEnded()
        try? await Task.sleep(for: .milliseconds(250))
        let leftClean = !isActive && !vm.isAutoCloseSuppressed && !vm.dropEvent && islandBack()
        lines.append("③ 拖着进来又离开：大厅" + (isActive ? "还开着，错" : "收了") + "，令牌"
            + (vm.isAutoCloseSuppressed ? "没还，错" : "还了") + "，dropEvent" + (vm.dropEvent ? "还留着，错" : "是清的")
            + "，岛" + (islandBack() ? "回到原样" : "没回到原样，错"))
        allPass = allPass && leftClean

        // ④ 可用性后台算、指针停在哪一块高亮哪一块
        _ = handleDetectorTargeting(true, on: vm)
        surfaceEntered(fileURLs, from: standIn)
        let immediate = canConvert
        try? await Task.sleep(for: .milliseconds(700))
        let settled = canConvert
        var hoverText = "各块的位置没量到"
        var hoverPass = false
        if let frame = tileFrames[.compress] {
            let center = CGPoint(x: frame.midX, y: frame.midY)
            let lower = CGPoint(x: frame.midX, y: frame.maxY - 12)
            let below = CGPoint(x: frame.midX, y: frame.maxY + 8)
            surfaceMoved(to: center)
            let hitCenter = hovered
            surfaceMoved(to: lower)
            let hitLower = hovered
            surfaceMoved(to: below)
            let hitBelow = hovered
            hoverPass = hitCenter == .compress && hitLower == .compress && hitBelow == nil
            hoverText = "停在「压缩」正中亮的是" + (hitCenter?.title ?? "默认目标") + "，停在它下半亮的是"
                + (hitLower?.title ?? "默认目标") + "，停在四块下方 8pt 亮的是" + (hitBelow?.title ?? "默认目标")
        }
        surfaceEnded()
        try? await Task.sleep(for: .milliseconds(250))
        let endedClean = !isActive && !vm.isAutoCloseSuppressed && islandBack()
        lines.append("④ 读到文件那一刻「转换格式」" + (immediate ? "就亮了，错（说明在回调里同步问了磁盘）" : "还没亮")
            + "，后台算完" + (settled ? "亮了" : "没亮，错（这几项里应该有能转的）") + "；" + hoverText
            + (hoverPass ? "，对" : "，错") + "；离开之后" + (endedClean ? "收干净了" : "没收干净，错"))
        allPass = allPass && !immediate && settled && hoverPass && endedClean

        // ⑤ 松手在「转换格式」上：执行方接手的那一刻大厅已经收了、令牌还在手上（文件进暂存要等磁盘，这段时间
        //    指针离开岛也不能收）；执行方收尾（finishConvertHandoff）之后令牌才还。用替身接手，不真往暂存里放
        var handoff: (tile: IslandLobbyTile, lobbyActive: Bool, tokenHeld: Bool)?
        debugDispatchSink = { tile, _ in
            handoff = (tile, self.isActive, vm.isAutoCloseSuppressed)
        }
        _ = handleDetectorTargeting(true, on: vm)
        surfaceEntered(fileURLs, from: standIn)
        try? await Task.sleep(for: .milliseconds(700))
        if let frame = tileFrames[.convert] {
            surfaceMoved(to: CGPoint(x: frame.midX, y: frame.midY))
        }
        surfaceDropped(fileURLs)
        surfaceConcluded()
        try? await Task.sleep(for: .milliseconds(250))
        let convertHandedOff = handoff?.tile == .convert
        let heldForConvert = handoff?.lobbyActive == false && handoff?.tokenHeld == true && vm.isAutoCloseSuppressed
        finishConvertHandoff()
        let releasedByHandoff = !vm.isAutoCloseSuppressed && !isFinishing && !isActive
        lines.append("⑤ 松手在「转换格式」上：" + (convertHandedOff ? "交给的是转换格式" : "交给的不是转换格式，错")
            + "，执行方接手那一刻大厅" + (handoff?.lobbyActive == false ? "已收" : "还开着，错") + "、令牌"
            + (handoff?.tokenHeld == true ? "还留着，对" : "已经还了，错") + "；执行方收尾后"
            + (releasedByHandoff ? "令牌还了、会话清了，对" : "没收干净，错"))
        allPass = allPass && convertHandedOff && heldForConvert && releasedByHandoff

        // ⑥ 对照：松手在「放进暂存」的下半上，执行方接手那一刻就已经还原完了（令牌已还）
        handoff = nil
        _ = handleDetectorTargeting(true, on: vm)
        surfaceEntered(fileURLs, from: standIn)
        try? await Task.sleep(for: .milliseconds(300))
        if let frame = tileFrames[.shelf] {
            surfaceMoved(to: CGPoint(x: frame.midX, y: frame.maxY - 12))
        }
        surfaceDropped(fileURLs)
        surfaceConcluded()
        try? await Task.sleep(for: .milliseconds(250))
        let shelfClean = handoff?.tile == .shelf && handoff?.lobbyActive == false && handoff?.tokenHeld == false
            && !vm.isAutoCloseSuppressed && !isActive && islandBack()
        debugDispatchSink = nil
        lines.append("⑥ 对照·松手在「放进暂存」的下半：交给的是" + (handoff?.tile.title ?? "没接手，错")
            + "，执行方接手那一刻令牌" + (handoff?.tokenHeld == false ? "已经还了" : "还在手上，错") + "，之后"
            + (shelfClean ? "收干净了，对" : "没收干净，错"))
        allPass = allPass && shelfClean

        lines.append(allPass ? "会话自测：通过" : "会话自测：不通过")
        return lines
    }
    #endif
}
