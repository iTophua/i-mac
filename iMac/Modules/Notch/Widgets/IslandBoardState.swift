import Combine
import Defaults
import Foundation
import SwiftUI

// 主页小组件板和它页眉的偏好键
extension Defaults.Keys {
    /// 展开后鼠标移走也不收起（等于小锁默认开着；对标 NookX 的「移出后保持展开」）
    static let islandKeepExpanded = Key<Bool>("islandKeepExpanded", default: false)
    /// 展开后面板右下角的外沿要不要显示小锁按钮（锁着的时候总会显示，不然没处解锁）
    static let islandShowsLockButton = Key<Bool>("islandShowsLockButton", default: true)
}

/// 灵动岛主页「小组件板」的会话级状态（不持久化：每次启动回到默认）
@MainActor
final class IslandBoardState: ObservableObject {
    static let shared = IslandBoardState()

    /// 编辑模式：卡片可整张拖动排序、可移除，底部出现「添加组件」栏
    @Published var isEditing = false

    /// 小锁：开着时鼠标移走也不收起，再点一次才解锁
    @Published var keepExpanded = false

    /// 放大查看的组件：整行只显示这一张卡片、换成它的完整版（日历的周 / 月视图）。
    /// 没有别的卡片时日历本来就独占一行，不算放大
    @Published var expandedID: String?

    /// 番茄钟一轮开始后用户把大圆环收成了紧凑的卡（大圆环下沿那颗圆钮）。收成卡之后这一轮里一直是卡，
    /// 下一轮开始时回到大圆环。只对进行中的一轮有意义，空闲时不算
    @Published var collapsesPomodoro = false

    /// 此刻番茄钟卡片是不是该显示成大圆环：一轮在进行中（含暂停着、等着点播放的），并且用户没把它收成卡
    var showsPomodoroBigRing: Bool {
        !collapsesPomodoro && PomodoroManager.shared.isActive
    }

    /// 番茄钟开始新的一轮：大圆环的「收起」清掉
    func pomodoroSessionStarted() {
        if collapsesPomodoro { collapsesPomodoro = false }
    }

    /// 有卡片正被拖着排序。拖动中指针会离开刘海，期间不能让岛自动收起
    @Published private(set) var isDraggingCard = false
    /// 到这个时间点之前不自动收起。移除卡片后刘海会跟着变窄，指针可能已经落在岛外，
    /// 给窗口一点时间收完再复查悬停，不然岛在卡片消失的动画中途就收了
    private var autoCloseSuppressedUntil = Date.distantPast

    /// 此刻正在显示组件板的那一份（每块屏各有一份）。板子消失时是异步清状态的，
    /// 靠它确认要清的还是自己那一份——切走又很快切回时，旧板的清理不能把新板打回去
    var presentingToken: UUID?

    #if DEBUG
    /// 自测用：小组件板的卡片区宽度，按所在的屏幕记（多屏时每块屏一份数，`notch.board` 命令读）
    var debugBoardWidths: [String: CGFloat] = [:]
    /// 自测用：卡片那一行在窗口里的位置和尺寸（核对它落在页眉下面多远、实际多高）
    var debugBoardFrame: CGRect = .zero
    /// 自测用：让哪张卡片当成「鼠标正停在它上面」（`notch.board` name=hover:<组件>，name=hover 清掉）。
    /// 真的鼠标自测里移不过去，悬停才出的那颗放大钮靠它截
    var debugHoverID: String?
    /// 自测用（`notch.board` name=lockcheck|<文件>）：小锁圆钮在屏幕上的位置、它所在窗口的位置、
    /// 悬停判定形状所在的框，都按屏幕名记；每块屏的 ContentView 重算 body 时留一份
    /// 「鼠标在不在展开的岛上」两个判定的调用入口（矩形复查、悬停判定形状）
    var debugLockFrames: [String: CGRect] = [:]
    var debugWindowFrames: [String: CGRect] = [:]
    var debugHitShapeFrames: [String: CGRect] = [:]
    var debugHoverProbes: [String: (NSPoint) -> Bool] = [:]
    var debugHitShapeProbes: [String: (NSPoint) -> Bool] = [:]
    /// 自测用：让页眉的 ⋯ 菜单弹出来（`notch.board` name=menu），截它展开后的样子；
    /// name=menu:<页>（root / volume / timer）直接弹到那一页
    var debugHeaderMenuOpen = false
    var debugHeaderMenuPage: String?
    /// 自测用：启动参数 `-imac.legacyHome` 让主页退回上游原来的固定一行，
    /// 用来和小组件板做对照
    var debugForceLegacy = false
    /// 自测用（`notch.board` name=date:<yyyy-MM-dd>，name=date 清掉）：日历天气卡片把这一天当成「今天」——
    /// 日期行和月历格按它画，时钟还是真实时间——用来截别的月份，四行的、六行的
    var debugCalendarDate: Date?
    #endif

    private init() {}

    /// 组件板出现了（每块屏各有一份，`token` 认是哪一份）。设置了「保持展开」的话，这次展开就先锁上
    func boardAppeared(token: UUID) {
        presentingToken = token
        if Defaults[.islandKeepExpanded] {
            // 小锁藏着的时候这一下会凭空多出一个按钮，带着动画出
            withAnimation(.smooth(duration: 0.25)) { keepExpanded = true }
        }
    }

    func setDraggingCard(_ dragging: Bool) {
        isDraggingCard = dragging
    }

    /// 此刻该不该拦住「鼠标移开就收起」：小锁开着、正在拖卡片、正在编辑，或者刚移除过卡片。
    /// 编辑模式是明牌的进 / 出：鼠标移开也不收，点「完成」才退——否则拖到边上、
    /// 或者移除卡片把刘海收窄之后，岛会自己关掉
    var preventsAutoClose: Bool {
        // 极简界面下不出小锁，锁上了没处解——那就干脆不算锁
        (keepExpanded && !Defaults[.enableMinimalisticUI]) || isDraggingCard || isEditing || autoCloseSuppressedUntil > Date()
    }

    func suppressAutoClose(for seconds: TimeInterval) {
        autoCloseSuppressedUntil = max(autoCloseSuppressedUntil, Date().addingTimeInterval(seconds))
    }

    /// 板子消失（切页签、收起）时由 `token` 那一份来结束编辑与放大。之后又有新的板子
    /// 显示出来的话，状态归新板子管，这一次就不动。小锁是用户明确要的「保持展开」，不在这里清
    func endTransientModes(ifPresented token: UUID) {
        guard presentingToken == token else { return }
        presentingToken = nil
        endTransientModes()
    }

    /// 结束编辑、放大与拖动。灵动岛窗口被整体拆掉时板子收不到消失回调，由模块那边兜底调
    func endTransientModes() {
        isEditing = false
        expandedID = nil
        presentingToken = nil
        autoCloseSuppressedUntil = .distantPast
        setDraggingCard(false)
    }
}
