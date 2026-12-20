#if DEBUG
import AppKit
import ApplicationServices
import Defaults

/// Debug 自测的侧信道（发布构建里没有）。自测灵动岛时 Debug 实例和正式版同时在跑，
/// 同一个 `imac://` 深链会被投给哪一个不确定；Darwin 通知只送达监听它的进程，
/// 而只有 Debug 构建监听这里。
///
/// 用法（脚本里）：
///   echo '{"cmd":"notch.tab","name":"shelf"}' > /tmp/imac_debug_cmd.json
///   notifyutil -p com.itophua.imac.debugcmd
///
/// 支持的命令：
///   notch.tab + name=home|shelf|timer|notes|llmUsage                  展开并切页签
///   notch.close                                                          收起
///   notch.audio + name=<文件>                                             把 16 个频带的能量追加写进文件
///   notch.widgets + name=+<id>,-<id>                                   打开 / 关闭主页小组件（写偏好，测完要恢复）
///   notch.music + name=on|off                                             假的「正在播放」曲目（核对播放器卡片排版）
///   notch.board + name=edit|lock|expand|collapse                               编辑模式 / 小锁 / 日历卡片放大
///   notch.board + name=<文件>                                             把板子的布局数据（宽度、要的宽高）追加写进文件
///   notch.board + name=dragtest|<文件>                                   跑一遍拖动排序的落点 / 让位算法，结果追加写进文件
///   notch.notify + name=capsule|card|actions|repeat|timer|clear         往统一通知中心发一条样例通知（clear 清空）
///   notch.care + name=water|sedentary|sleep|offworkSoon|offwork             立刻发一条关怀提醒
///   notch.dnd                                                             切换通知免打扰的手动开关
///   notch.wings + name=off|dump / left=<图标> / right=<图标> / lyric=<一句词> / lyrics=0 / rooms=<左>,<右> / file=<文件>   收起态的翅膀（常驻图标 / 歌词；rooms 顶替真实菜单的两侧余量，inf = 没菜单，空 = 量真实菜单）
///   settings.open + module=notch|all + page=<页>                         设置中心开到灵动岛的模块页（默认，可直接落到某一页）/ 通用页
///   settings.page + name=<左栏页 id> 或 detail:<子页 id>                切到灵动岛设置的那一页（legacy:<上游页签> 是换装前的叫法，落到它现在的页）
///   settings.sidebar + name=collapse|expand                               收起 / 展开左栏
///   settings.close                                                       关设置窗口
///   settings.grow                                                        把设置窗口拉到整屏高（截靠下的设置行用）
///   settings.scroll + name=<0…1>                                         把窗口里最高的 NSScrollView 滚到该比例处（设置的内容区是 SwiftUI 的滚动视图，够不着；滚动用辅助功能按滚动条的翻页区）
///   settings.wid + file=<文件>                                             把设置窗口的窗口号写进文件（截图用；灵动岛自己的窗口和它同名）
///   settings.highlight + name=<页 id>|<行标题>                            切页并把该行滚到中央高亮（页 id 也可以写 detail:<子页 id>；换装前的叫法 legacy:<上游页签> 落到它现在所在的页）
///   settings.preview + name=closed|open / side=leading|trailing           主页岛预览的状态、正在编辑哪一侧
///   notch.snapshot + file=<png 前缀>                                         把每块屏的刘海窗口内容离屏画成图（锁屏时也能截）
///   settings.snapshot + file=<png>                                          把设置窗口内容离屏画成图（锁屏时也能截）
///   settings.search + name=<关键字> / settings.searchpick                   设置左栏的搜索框填字 / 选第一条结果
///   app.quit                                                             退出这个 Debug 实例
@MainActor
final class DebugCommandBridge {
    static let shared = DebugCommandBridge()
    static let notificationName = "com.itophua.imac.debugcmd" as CFString
    static let commandFile = "/tmp/imac_debug_cmd.json"

    private var installed = false
    /// `settings.grow` 之前设置窗口原来的位置和大小，关窗口时还原
    private var settingsFrameBeforeGrow: NSRect?

    private init() {}

    func install() {
        guard !installed else { return }
        installed = true
        let observer = Unmanaged.passUnretained(self)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer.toOpaque(),
            { _, observer, _, _, _ in
                // 回调跑在通知所在线程，命令都在主线程执行
                guard let observer else { return }
                let bridge = Unmanaged<DebugCommandBridge>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { bridge.performPendingCommand() }
            },
            Self.notificationName,
            nil,
            .deliverImmediately
        )
    }

    /// 自测样例：往统一通知中心发一条（clear 是清空），用来核对通知面板的位置、样式、计时与免打扰
    private func postSampleNotification(_ kind: String) {
        let center = IslandNotificationCenter.shared
        switch kind {
        case "clear":
            center.clearAll()
        case "card":
            center.post(IslandNotification(
                category: .schedule, title: "10:30 产品评审",
                body: "还有 15 分钟开始。会议链接已经准备好了，点「加入」直接进。",
                presentation: .card, duration: 0,
                actions: [
                    IslandNotification.Action(id: "join", title: "加入会议") { NSLog("[iMac][debugcmd] 样例通知：加入会议") },
                    IslandNotification.Action(id: "later", title: "稍后提醒", isPrimary: false) { NSLog("[iMac][debugcmd] 样例通知：稍后提醒") },
                ]
            ))
        case "actions":
            center.post(IslandNotification(
                category: .reminder, title: "取快递", body: "菜鸟驿站，下班顺路",
                duration: 0,
                actions: [IslandNotification.Action(id: "done", title: "完成") { NSLog("[iMac][debugcmd] 样例通知：完成") }]
            ))
        case "repeat":
            center.post(IslandNotification(
                category: .care, title: "该喝水了", symbolName: "drop",
                duration: 3, repeatInterval: 4, repeatCount: 2
            ))
        case "timer":
            center.post(IslandNotification(
                category: .timer, title: "专注 25:00 结束了", body: "休息一下吧",
                duration: 0, breaksThroughDoNotDisturb: true,
                actions: [IslandNotification.Action(id: "ok", title: "知道了") { NSLog("[iMac][debugcmd] 样例通知：知道了") }]
            ))
        default:
            center.post(IslandNotification(
                category: .system, title: "这是一条测试通知", body: "从岛的下边缘掉出来，停 8 秒后收回", duration: 8
            ))
        }
    }

    /// 自测收起态的翅膀：临时覆盖两侧的常驻图标和歌词，或把现状写进文件给脚本核对
    private func debugWings(_ object: [String: String]) {
        let wings = IslandWings.shared
        switch object["name"] {
        case "off":
            wings.debugClearOverrides()
        case "dump":
            // 落位相关的内部状态在 ContentView 里：发个通知让它写过来，下一轮再读
            NotificationCenter.default.post(name: .iMacDebugWingsReport, object: nil)
            guard let path = object["file"] else { return }
            func describe(_ content: IslandWingContent?) -> [String: Any] {
                guard let content else { return ["shown": false] }
                return [
                    "shown": true, "symbol": content.symbolName, "text": content.text,
                    "detail": content.detail, "reserve": content.reserveText ?? "",
                ]
            }
            var report: [String: Any] = [
                "leading": describe(wings.leading),
                "trailing": describe(wings.trailing),
            ]
            #if DEBUG
            // 两块屏各报一份（键是屏幕名）
            report["plan"] = wings.debugPlans
            #endif
            // 有没有辅助功能权限决定要不要给菜单让位（没有就不量菜单）
            report["accessibility"] = AXIsProcessTrusted()
            if let metrics = wings.debugMetrics {
                report["metrics"] = [
                    "cpu": metrics.cpuUsage,
                    "memUsed": metrics.memoryUsed,
                    "memTotal": metrics.memoryTotal,
                    "netDown": metrics.networkDownBytesPerSec,
                    "netUp": metrics.networkUpBytesPerSec,
                    "diskFree": metrics.diskFree,
                    "diskTotal": metrics.diskTotal,
                    "battery": metrics.batteryPercent,
                    "charging": metrics.batteryCharging,
                    "bluetooth": metrics.bluetoothBatteries,
                ] as [String: Any]
            }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            }
        default:
            var leading = wings.debugLeadingIcon
            var trailing = wings.debugTrailingIcon
            var lyric = wings.debugLyric
            var lyricsEnabled = wings.debugLyricsEnabled
            var rooms = wings.debugRooms
            if let left = object["left"] { leading = IslandResidentIcon.named(left) }
            if let right = object["right"] { trailing = IslandResidentIcon.named(right) }
            if let text = object["lyric"] { lyric = text.isEmpty ? nil : text }
            if let flag = object["lyrics"] { lyricsEnabled = flag == "1" }
            if let text = object["rooms"] {
                // "192,inf" / "600,32" / ""（清掉，回去量真实菜单）
                let parts = text.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                func side(_ raw: String) -> CGFloat? {
                    if raw == "inf" { return .infinity }
                    return Double(raw).map { CGFloat($0) }
                }
                rooms = parts.count == 2 ? side(parts[0]).flatMap { l in side(parts[1]).map { (l, $0) } } : nil
            }
            wings.debugOverride(leading: leading, trailing: trailing, lyric: lyric, lyricsEnabled: lyricsEnabled, rooms: rooms)
        }
    }

    /// 自测往外写文件的出口：只许写到 /tmp 下面（命令文件是谁都能往里塞的），写不进去打一行日志，
    /// 别让自测脚本以为写成了
    private static func writeDebugOutput(_ data: Data, to path: String) {
        let standardized = (path as NSString).standardizingPath
        guard standardized.hasPrefix("/tmp/") || standardized.hasPrefix("/private/tmp/") else {
            NSLog("[iMac][debugcmd] 自测只往 /tmp 下写文件，拒绝：%@", standardized)
            return
        }
        do {
            try data.write(to: URL(fileURLWithPath: standardized))
        } catch {
            NSLog("[iMac][debugcmd] 自测文件没写成（%@）：%@", standardized, String(describing: error))
        }
    }

    private func performPendingCommand() {
        let fileURL = URL(fileURLWithPath: Self.commandFile)
        // 先读后删：同一条命令只执行一次
        // 无论内容是否合法都先删掉：残留的命令文件会在下一次通知时被再执行一遍
        defer { try? FileManager.default.removeItem(at: fileURL) }
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let command = object["cmd"] else {
            NSLog("[iMac][debugcmd] 命令文件无法解析，已丢弃：%@", fileURL.path)
            return
        }
        switch command {
        case "notch.tab":
            if let name = object["name"] { NotchModule.shared.debugOpenTab(named: name) }
        case "notch.close":
            NotchModule.shared.debugClose()
        case "notch.audio":
            // 把音频 tap 的状态和 16 个频带的当前能量追加写进 name=<文件>（给脚本读，
            // 用来验证可视化真的在出数）
            if let path = object["name"] {
                let bands = AudioTap.shared.spectrumBands(16)
                let line = bands.map { String(format: "%.3f", $0) }.joined(separator: " ")
                    + "  max=\(String(format: "%.3f", bands.max() ?? 0))  \(AudioTap.shared.debugCaptureStatus)\n"
                if let handle = FileHandle(forWritingAtPath: path) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data(line.utf8))
                    try? handle.close()
                } else {
                    try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
                }
            }
        case "notch.widgets":
            // name=+timer,+notes / -timer,-notes：打开 / 关闭主页小组件（会写用户偏好，
            // 自测脚本负责在结束时恢复原值）
            for token in (object["name"] ?? "").split(separator: ",").map(String.init) {
                guard token.count > 1 else { continue }
                let id = String(token.dropFirst())
                guard IslandWidgetRegistry.shared.descriptor(id: id) != nil else { continue }
                IslandWidgetRegistry.shared.setEnabled(id: id, token.hasPrefix("+"))
            }
        case "notch.music":
            // name=on / off：往音乐管理器里塞一份假的「正在播放」曲目，用来核对播放器卡片
            // 的排版（本机没法替用户放歌）。off 恢复占位值
            let music = MusicManager.shared
            if object["name"] == "on" {
                music.songTitle = "夜空中最亮的星"
                music.artistName = "逃跑计划"
                music.album = "世界"
                music.songDuration = 252
                music.elapsedTime = 68
                music.isPlaying = true
            } else {
                // 占位歌名是 MusicManager 判断「没有在播」的依据之一（它内部有一份占位名单）
                music.songTitle = "I'm Handsome"
                music.artistName = "Me"
                music.album = "Self Love"
                music.songDuration = 0
                music.elapsedTime = 0
                music.isPlaying = false
            }
        case "notch.board":
            // name=edit / lock / expand / collapse：切换小组件板的编辑模式、小锁、
            // 日历卡片的放大态。name=<文件>：把板子的布局数据追加写进文件
            //（卡片区宽度、要的宽高，核对尺寸计算用）
            switch object["name"] {
            case "edit": IslandBoardState.shared.isEditing.toggle()
            case "lock": IslandBoardState.shared.keepExpanded.toggle()
            case "expand": IslandBoardState.shared.expandedID = IslandWidgets.calendar.id
            case "collapse": IslandBoardState.shared.expandedID = nil
            case .some(let name) where name.hasPrefix("dragtest|"):
                // name=dragtest|<文件>：跑一遍拖动排序的落点 / 让位算法，结果追加写进文件
                let failures = IslandCardDragState.debugSelfTest()
                let line = (failures.isEmpty ? "拖动算法自测 13 项全过" : "拖动算法自测未通过：\(failures.joined(separator: "；"))") + "\n"
                if let path = name.split(separator: "|", maxSplits: 1).last.map(String.init),
                   let handle = FileHandle(forWritingAtPath: path) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data(line.utf8))
                    try? handle.close()
                }
            case .some(let path) where path.hasPrefix("/"):
                let line = IslandWidgetBoard.debugDescription + "\n"
                if let handle = FileHandle(forWritingAtPath: path) {
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: Data(line.utf8))
                    try? handle.close()
                } else {
                    try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
                }
            default:
                break
            }
        case "notch.notify":
            // name=capsule|card|actions|repeat|timer|clear：往统一通知中心发一条样例（或清空），
            // 用来核对通知面板的位置、样式、计时与免打扰
            postSampleNotification(object["name"] ?? "capsule")
        case "notch.care":
            // name=water|sedentary|sleep|offworkSoon|offwork：当成到点了，立刻发某一种关怀提醒
            CareReminderScheduler.shared.debugFire(object["name"] ?? "water")
        case "notch.dnd":
            // 切换通知免打扰的手动开关
            Defaults[.islandDoNotDisturbManual].toggle()
        case "notch.wings":
            // 收起态的翅膀（不写偏好）：name=off 清掉自测覆盖；left=<图标> / right=<图标>（空 = 不显示）
            // 临时指定两侧的常驻图标，lyric=<一句词> 显示歌词翅膀，lyrics=0 关掉真实歌词；
            // name=dump + file=<文件> 把此刻两侧的内容和采样读数写进文件
            debugWings(object)
        case "settings.open":
            // module=notch（默认）：设置中心开到灵动岛的模块页，page=<页 id | detail:子页 id> 可直接落到某一页；
            // module=all 开到通用页
            if object["module"] == "all" {
                ModuleSettingsShortcut.open(moduleID: "imac.general")
            } else {
                if let name = object["page"], let route = IslandSettingsRouter.shared.route(named: name) {
                    IslandSettingsRouter.shared.go(to: route)
                }
                ModuleSettingsShortcut.open(moduleID: "notch")
            }
        case "settings.wid":
            // 自测截图用：把设置窗口的窗口号写进 file=<文件>（灵动岛自己的窗口也叫「灵动岛」，按名字找会混）
            if let path = object["file"], let window = SettingsWindowController.shared.window {
                Self.writeDebugOutput(Data("\(window.windowNumber)".utf8), to: path)
            }
        case "settings.frame":
            // name=<宽,高>：自测用，把设置窗口的正文设成这个尺寸（顶边不动，宽度居中），看小窗口下页面的排布
            if let name = object["name"], let window = SettingsWindowController.shared.window {
                let parts = name.split(separator: ",").compactMap { Double($0) }
                if parts.count == 2 {
                    var frame = window.frame
                    let content = window.contentRect(forFrameRect: frame)
                    frame.size = CGSize(
                        width: max(parts[0], window.minSize.width) + frame.width - content.width,
                        height: max(parts[1], window.minSize.height) + frame.height - content.height
                    )
                    frame.origin.y = window.frame.maxY - frame.height
                    frame.origin.x = window.frame.midX - frame.width / 2
                    window.setFrame(frame, display: true)
                }
            }
        case "settings.page":
            // name=<左栏页的 id>（dashboard / theme / fileShelf …）或 detail:<子页 id>（换装前的叫法 legacy:<上游页签> 也认）：切到那一页
            if let name = object["name"], let route = IslandSettingsRouter.shared.route(named: name) {
                IslandSettingsRouter.shared.go(to: route)
            }
        case "settings.sidebar":
            // name=collapse|expand：收起 / 展开左栏
            if let name = object["name"] {
                IslandSettingsRouter.shared.sidebarCollapsed = name == "collapse"
            }
        case "settings.grow":
            // 自测：把设置窗口拉到所在屏幕可见区域那么高，一屏就能截到靠下的设置行
            if let window = SettingsWindowController.shared.window, let screen = window.screen ?? NSScreen.main {
                if settingsFrameBeforeGrow == nil { settingsFrameBeforeGrow = window.frame }
                let visible = screen.visibleFrame
                var frame = window.frame
                frame.size.width = min(frame.width, visible.width)
                frame.size.height = visible.height
                frame.origin.y = visible.minY
                window.setFrame(frame, display: true)
            }
        case "settings.highlight":
            // name=<页 id>|<行标题>：切到该页，把这一行滚到视野中央并高亮两秒（截靠下的设置行用）
            if let target = object["name"], let separator = target.firstIndex(of: "|") {
                let pageID = String(target[..<separator])
                let rowTitle = String(target[target.index(after: separator)...])
                if let page = IslandPage(rawValue: pageID) {
                    IslandSettingsRouter.shared.go(to: .page(page))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        IslandHighlight.shared.highlight(owner: page, title: rowTitle)
                    }
                } else if let route = IslandSettingsRouter.shared.route(named: pageID) {
                    // detail:<子页 id>（换装前的叫法 legacy:<上游页签> 也认）：切过去再高亮
                    IslandSettingsRouter.shared.go(to: route)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        IslandHighlight.shared.highlight(owner: route.owner, title: rowTitle)
                    }
                }
            }
        case "notch.snapshot":
            // file=<png 前缀>：把每块屏的刘海窗口内容各离屏画成 <前缀>-<序号>.png（锁屏时 screencapture 出不来图）
            if let prefix = object["file"], let delegate = AppDelegate.shared {
                let windows = delegate.windows.sorted { $0.key.frame.minX < $1.key.frame.minX }.map(\.value) + [delegate.window].compactMap { $0 }
                for (index, window) in windows.enumerated() {
                    guard let content = window.contentView else { continue }
                    content.layoutSubtreeIfNeeded()
                    if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                        content.cacheDisplay(in: content.bounds, to: rep)
                        if let data = rep.representation(using: .png, properties: [:]) {
                            Self.writeDebugOutput(data, to: "\(prefix)-\(index).png")
                        }
                    }
                }
            }
        case "settings.snapshot":
            // file=<png 路径>：把设置窗口的内容离屏画成图。锁屏 / 显示器睡着时 screencapture 报
            // 「could not create image from window」，这个不经过屏幕合成，照样能截来核对
            if let path = object["file"], let window = SettingsWindowController.shared.window, let content = window.contentView {
                content.layoutSubtreeIfNeeded()
                if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: rep)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        Self.writeDebugOutput(data, to: path)
                    }
                }
            }
        case "settings.search":
            // name=<关键字>：往左栏的搜索框里填字（截搜索结果用）
            if let query = object["name"] {
                IslandSettingsRouter.shared.searchText = query
            }
        case "settings.searchpick":
            // 选搜索结果的第一条（截「跳到那一行并高亮」用）
            if let first = IslandSettingsRouter.shared.searchResults.first {
                ModuleSettingsShortcut.open(moduleID: "notch")
                IslandSettingsRouter.shared.open(entry: first)
            }
        case "settings.preview":
            // name=closed|open  side=leading|trailing：切主页岛预览的状态和正在编辑的那一侧（截图核对用）
            var info: [String: String] = [:]
            if let state = object["name"] { info["state"] = state }
            if let side = object["side"] { info["side"] = side }
            NotificationCenter.default.post(name: Notification.Name("iMac.debug.islandPreview"), object: nil, userInfo: info)
        case "settings.scroll":
            // name=<0…1 的比例>：把设置窗口里内容区最高的那个滚动视图滚到该处（截靠下的设置行用）
            if let fraction = Double(object["name"] ?? ""), let content = SettingsWindowController.shared.window?.contentView {
                func scrollViews(in view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap { scrollViews(in: $0) }
                }
                // 只看内容区那种宽的、确实有得滚的滚动视图（设置中心自己的侧栏列表不算）
                let candidates = scrollViews(in: content).filter {
                    $0.contentSize.width >= 200 && ($0.documentView?.bounds.height ?? 0) > $0.contentSize.height + 1
                }
                if let scroll = candidates.max(by: { $0.contentSize.height < $1.contentSize.height }) {
                    let maxY = max(0, scroll.contentView.bounds.height - scroll.contentSize.height)
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: maxY * min(max(fraction, 0), 1)))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        case "settings.close":
            // 窗口是进程级单例：先还原 grow 拉高的尺寸，再关
            if let frame = settingsFrameBeforeGrow, let window = SettingsWindowController.shared.window {
                window.setFrame(frame, display: false)
            }
            settingsFrameBeforeGrow = nil
            SettingsWindowController.shared.window?.close()
        case "app.quit":
            NSApp.terminate(nil)
        default:
            break
        }
    }
}
#endif
