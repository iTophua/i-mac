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
///   notch.tab + name=home|shelf|timer|notes|llmUsage|sound              展开并切页签
///   notch.shelf + name=lobby|lobby:shelf|lobby:airdrop|lobby:compress|lobby:convert|lobby:quiet|lobby:off   投放大厅的自测预览（强制摆出来 / 当成指针停在某一块 / 关掉快捷动作 / 收回）
///   notch.shelf + name=lobbytest|<目录>|<文件>                         拿目录里的东西把大厅松手后的四个入口各写一遍报告（不放进暂存、不发送、不弹菜单），带上不用真拖的坐标换算和会话收场自测，写进文件
///   notch.close                                                          收起
///   notch.audio + name=<文件>                                             把 16 个频带的能量追加写进文件
///   notch.widgets + name=+<id>,-<id>                                   打开 / 关闭主页小组件（写偏好，测完要恢复）
///   notch.music + name=on|off|paused                                      假的「正在播放」曲目（核对播放器卡片排版）
///   notch.sound + name=<动作,动作…> / file=<文件>                           声音与设备页签的自测：devices:<n> 摆假设备、none 没有、real 看系统的、active:<n>、hover:<n>、vol:<0-100>、muted、unmuted、tap:<n>；setting:off|on 拨「在灵动岛显示」（写偏好，测完恢复）；不带动作只写一行报告（不碰系统的音量和输出设备）
///   notch.board + name=edit|lock|expand|expand:<组件>|collapse|foldring    编辑模式 / 小锁 / 日历卡片放大 / 放大指定组件 / 番茄钟大圆环收成卡片
///   notch.board + name=hover:<组件>|hover 清空                            让哪张卡片当成「鼠标正停在它上面」（截悬停才出的放大钮）
///   notch.board + name=date:<yyyy-MM-dd>|date                            日历天气卡片把这一天当成「今天」（截四行 / 六行的月份）
///   notch.board + name=menu | menu:<root|volume|timer>                    弹出页眉的 ⋯ 菜单（或直接弹到那一页）
///   notch.board + name=events                                            走一遍放大 → 编辑 → 完成的状态流转，结果写进日志
///   notch.board + name=lockcheck|<文件>                                   小锁圆钮在不在岛的悬停判定里，结果写进文件
///   notch.mascot + name=selftest|state|rope|hide|tap|nudge + file=<文件>   吉祥物：selftest 跑像素画 / 散步轨迹 / 频率规则（写 /tmp/imac_debug_mascot_selftest.txt）；state 配 file 写状态 JSON；rope 立刻垂一次吊绳吉祥物；hide 收起；tap 单击让它缩回去探头；nudge 拨一下
///   notch.device + name=selftest|state|low|full|storage|offline|online|thermal|cpu|input|offlineTimer|offlineDone|batteryLife|batteryLifeOff + file=<文件>   设备状态：selftest 只跑纯规则（写 /tmp/imac_debug_device_selftest.txt）；state 配 file 写监控状态 JSON；low…cpu 发一条样例通知；input 闪一下输入法；offlineTimer / offlineDone 模拟断网计时（默认从 10 秒前断起）/ 结束并出恢复通知；batteryLife 摆一个电池续航状态 / batteryLifeOff 清掉
///   notch.weather + name=selftest|refresh|state|<文件>                 天气：selftest 只跑纯判断规则（写 /tmp/imac_debug_weather_selftest.txt）；refresh 立刻重取天气；state 配 file=<文件> 把天气提醒状态写成 JSON；name=<文件> 写天气管理器的请求 / 蓝牙刷新计数
///   notch.theme + name=selftest|state|set:<id>|seasonal:<0|1> + file=<文件>   岛体主题：selftest 只跑随时令 / 时间分段 / 每日一色规则（写 /tmp/imac_debug_theme_selftest.txt）；state 配 file 写状态 JSON；set:<id> 手动选主题并关随时令；seasonal:<0|1> 开关随时令
///   notch.home + name=selftest|state|swap                              主页细分设置：selftest 只跑纯规则（显示策略 / 教学引导 / 联动信息 / 内容留白 / 水平拖动 / 空闲隐藏 / 音乐与 Agent 同时进行，写 /tmp/imac_debug_home_selftest.txt）；state [file=] 报同时进行归属与翅膀内容；swap 交换主岛归属
///   notch.ai + name=selftest|state|clear + file=<文件>                  智能协作：selftest 跑对话仓库自测（写 /tmp/imac_debug_ai_selftest.txt）；state 配 file 写状态 JSON；clear 清空对话
///   notch.agent + name=selftest|state|simulate|complete|fail|clear + file=<文件>      AI Agent：selftest 跑会话 / 翅膀规则自测（写 /tmp/imac_debug_agent_selftest.txt）；state 配 file 写状态 JSON；simulate 模拟一条运行中会话；complete / fail 把模拟会话收成完成 / 出错；clear 清空会话
///   notch.board + name=<文件>                                             把板子的布局数据（宽度、要的宽高）追加写进文件
///   notch.board + name=dragtest|<文件>                                   跑一遍拖动排序的落点 / 让位算法，结果追加写进文件
///   notch.notify + name=capsule|card|actions|repeat|timer|clear         往统一通知中心发一条样例通知（clear 清空）
///     ↳ 翅膀呈现（E2）：name=wings[act][drop][<秒>][r] 发一条「刘海两侧」的样例（不出声；秒数默认 8，0 = 留到被点，r = 重复提醒）；name=wingtap 当作点了翅膀上那条；name=winghover 切换「鼠标停在翅膀通知上」。notch.wings name=dump 的输出里带 notification（id / title / presence / remaining / paused / queued）
///   notch.pomodoro + name=start|pause|resume|skip|stop|mute|advance:<秒>|state|selftest|<文件>   番茄钟（干跑，不出声：name=start 起一轮前先把提示音关掉不写偏好，直接当作静音）；
///     ↳ advance:<秒> 把这一段的结束时刻往前拨这么多秒（不用真等 25 分钟）；state 把会话状态写进日志；selftest 跑一遍状态机与统计（隔开的空偏好，不碰真实数据）；name=<文件> 把状态追加写进文件
///   notch.todo + name=selftest|state|seed|clear                            待办：selftest 拿隔开的空偏好走一遍增删改查（写 /tmp/imac_debug_todo_selftest.txt）；state 报条目数；seed / clear 往真实库里塞两条样例 / 清空（测完要清掉）
///   notch.live + name=selftest|url|start|update|end|clear|dump + file=<文件>   实时活动开放接口：selftest 拿隔开的空偏好跑一遍 URL 与开始 / 更新 / 结束（写 /tmp/imac_debug_live_selftest.txt）；url=<链接> 走一遍链接路由；start / update 带 identifier / title / detail / progress / seconds / value / color；end / clear 结束一条 / 全清；dump 时 file=<文件> 把状态和两侧翅膀内容写进文件
///   notch.schedule + name=selftest|refresh|state|quiet|endquiet + file=<文件>   日程与提醒：selftest 只跑纯判断规则（写 /tmp/imac_debug_schedule_selftest.txt）；refresh 立刻重取日程 / 提醒；state 时 file=<文件> 把状态（授权、翅膀、免打扰）写进文件；quiet 模拟加入会议开 10 分钟免打扰 / endquiet 结束
///   notch.care + name=water|sedentary|sleep|offworkSoon|offwork             立刻发一条关怀提醒
///   notch.care + name=report + file=<文件>                                   只读：关怀提醒此刻开着没有、计时器在不在跑、喝水开关的值，写进文件
///   notch.prefs + name=dump + file=<文件>                                    只读：灵动岛带点旧键 → 驼峰新键的迁移对照逐条报「旧键在不在 / 新键在不在 / 新键的值」
///   notch.prefs + name=set + key=<新键名> value=<JSON 值>                     在本进程里写一个灵动岛偏好键（走 Defaults，等同设置页里点开关；测完要恢复）
///   notch.prefs + name=delete + key=<键名>                                   删一个偏好键（等同 defaults delete）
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
///   settings.appearance + name=light|dark|system                             自测：把设置窗口临时定成浅色 / 深色 / 跟随系统（浅色深色各截一张图）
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
            // 翅膀主动作的凭证文件一并清掉，免得下一轮误判成「执行过」
            try? FileManager.default.removeItem(atPath: "/tmp/imac_debug_wingaction.txt")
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
        case "wingtap":
            // 当作点了翅膀上那条通知：走的是翅膀视图点击的同一条路（真点击要真鼠标，自测里做不了）
            center.activateWingNotification()
        case "winghover":
            // 切换「鼠标停在翅膀通知上」：停着时它的停留计时不走（核对暂停逻辑用）
            center.setWingPausedByHover(!center.isWingPausedByHover)
        case _ where kind.hasPrefix("wings"):
            // 「刘海两侧」的样例：wings 铃铛图标；+act 带一个主动作；+drop 水滴图标；
            // +数字 = 停留秒数（默认 8，0 = 留到被点）；结尾 r = 到点没理会时隔 4 秒再来、重复 2 次。不出声
            var name = String(kind.dropFirst("wings".count))
            let hasAction = name.hasPrefix("act")
            if hasAction { name.removeFirst(3) }
            let isDrop = name.hasPrefix("drop")
            if isDrop { name.removeFirst(4) }
            let repeats = name.hasSuffix("r")
            if repeats { name.removeLast() }
            center.post(IslandNotification(
                category: isDrop ? .care : .system,
                title: isDrop ? "该喝水了，今天是第 3 杯" : "这是一条翅膀通知",
                body: "贴在刘海两侧，停一会儿收回；鼠标停上去看这一行，点一下收走",
                symbolName: isDrop ? "drop" : nil,
                presentation: .wings,
                duration: Double(name) ?? 8,
                sound: IslandNotification.Sound.none,
                repeatInterval: repeats ? 4 : nil,
                repeatCount: repeats ? 2 : 0,
                actions: hasAction
                    ? [IslandNotification.Action(id: "ok", title: "知道了") {
                        // 主动作执行过的凭证写进这个文件（自测脚本删掉旧的后发、再看它出没出来）
                        Self.writeDebugOutput(Data("ran\n".utf8), to: "/tmp/imac_debug_wingaction.txt")
                        NSLog("[iMac][debugcmd] 翅膀通知：主动作执行了")
                    }]
                    : []
            ))
        default:
            center.post(IslandNotification(
                category: .system, title: "这是一条测试通知", body: "从岛的下边缘掉出来，停 8 秒后收回", duration: 8
            ))
        }
    }

    /// 自测投放大厅：强制摆出来（并当成指针停在某一块上），或者拿一个目录里的东西把松手后的四个入口各写一遍报告。
    /// 后一种只走到「要调上游入口」的前一步：不放暂存、不发送、不弹菜单，什么用户数据都不碰
    ///（压缩是真的压，核对这些包确实在临时目录里之后当场删掉）
    private func debugShelfLobby(_ name: String) {
        let lobby = IslandDropLobby.shared
        switch name {
        case "lobby":
            lobby.debugPreview(tile: nil, quickActions: true)
        case "lobby:shelf":
            lobby.debugPreview(tile: .shelf, quickActions: true)
        case "lobby:airdrop":
            lobby.debugPreview(tile: .airDrop, quickActions: true)
        case "lobby:compress":
            lobby.debugPreview(tile: .compress, quickActions: true)
        case "lobby:convert":
            lobby.debugPreview(tile: .convert, quickActions: true)
        case "lobby:quiet":
            lobby.debugPreview(tile: nil, quickActions: false)
        case "lobby:off":
            lobby.debugEndPreview()
        case let value where value.hasPrefix("lobbytest|"):
            let parts = value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else {
                NSLog("[iMac][debugcmd] lobbytest 要写成 lobbytest|<目录>|<文件>")
                break
            }
            let directory = URL(fileURLWithPath: parts[1])
            let output = parts[2]
            Task { @MainActor in
                let lines = await Self.debugRunLobbyActions(in: directory)
                Self.writeDebugOutput(Data((lines.joined(separator: "\n") + "\n").utf8), to: output)
            }
        default:
            break
        }
    }

    /// `lobbytest`：目录里的每一样（按名字排）当成拖进来的东西，让四个入口各写一遍「松手会做什么」，
    /// 再带上不用真拖的两段自测：坐标换算（窗口坐标 → SwiftUI 全局坐标 → 落在哪一块）和会话收场
    ///（自己拖自己不开大厅、拖放面被拆 / 拖动离开之后收干净）。后两段要大厅摆出来才量得到，所以先把岛开到
    /// 暂存页、把大厅摆出来，排好了再量，量完收回。岛得一直是展开的（脚本先用 notch.board name=lock 锁上）
    @MainActor
    private static func debugRunLobbyActions(in directory: URL) async -> [String] {
        var urls: [URL]
        if let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            urls = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else {
            urls = []
        }
        guard !urls.isEmpty else { return ["lobbytest：\(directory.path) 里没有东西"] }
        let lobby = IslandDropLobby.shared
        NotchModule.shared.debugOpenTab(named: "shelf")
        lobby.debugPreview(tile: nil, quickActions: true)
        // 等大厅摆出来、各块把自己的位置报上来
        try? await Task.sleep(for: .milliseconds(700))
        var lines = await IslandLobbyActionRunner.dryRunReport(for: urls, lobby: lobby)
        lobby.debugEndPreview()
        try? await Task.sleep(for: .milliseconds(300))
        lines += await lobby.debugSessionReport(fileURLs: urls)
        return lines
    }

    /// 关怀提醒的只读报告：有没有开着任何一种、20 秒计时器在不在跑、喝水开关的值
    private func debugCareReport(_ object: [String: String]) {
        let care = CareReminderScheduler.shared
        var report: [String: Any] = [
            "hasEnabledReminder": care.hasEnabledReminder,
            "tickActive": care.debugTickActive,
            "waterEnabled": Defaults[.careWaterEnabled],
        ]
        #if DEBUG
        // 自测用的偏好键此刻在不在（只报名字，不带别的键）
        let defaults = UserDefaults.standard
        report["prefs"] = [
            Defaults.Keys.careWaterEnabled.name: (defaults.object(forKey: Defaults.Keys.careWaterEnabled.name) as? Bool) ?? false,
        ]
        #endif
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) else { return }
        if let path = object["file"] {
            Self.writeDebugOutput(data, to: path)
        } else {
            NSLog("[iMac][debugcmd] care report: %@", String(decoding: data, as: UTF8.self))
        }
    }

    /// 灵动岛偏好键的自测入口：dump / set / delete
    private func debugIslandPrefs(_ object: [String: String]) {
        let defaults = UserDefaults.standard
        switch object["name"] {
        case "dump":
            // 每对键报：旧键在不在、新键在不在、新键此刻读到的值。全是灵动岛自己的设置项，没有密钥
            var rows: [[String: Any]] = []
            // 「在不在」只看持久域：Defaults 把每个键的默认值都登记在注册域里，object(forKey:) 会读出来
            let stored = Set((defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]).keys)
            for (old, new) in IslandDefaultsMigration.renamed {
                var row: [String: Any] = [
                    "old": old, "oldPresent": stored.contains(old),
                    "new": new, "newPresent": stored.contains(new),
                ]
                if let value = defaults.object(forKey: new) {
                    row["value"] = value is String ? value : String(describing: value)
                }
                rows.append(row)
            }
            let report: [String: Any] = ["dottedLeft": defaults.dictionaryRepresentation().keys.filter { Self.isDottedIslandKey($0) }.sorted(),
                                         "rows": rows]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                if let path = object["file"] {
                    Self.writeDebugOutput(data, to: path)
                }
            }
        case "set":
            // key=<新键名> value=<JSON>：按键名找到 Defaults 键，按它的类型写（等同设置页里拨动）
            guard let key = object["key"], let raw = object["value"] else { return }
            Self.setIslandPref(key: key, json: raw)
        case "delete":
            // 只让删迁移表里的键（新旧名都行）：这个通道本机任何进程都写得进来
            let known = Set(IslandDefaultsMigration.renamed.flatMap { [$0.0, $0.1] })
            if let key = object["key"], known.contains(key) { defaults.removeObject(forKey: key) }
        default:
            break
        }
    }

    /// 偏好里还剩哪些带点的灵动岛旧键（迁移跑完应该是空的）
    private static func isDottedIslandKey(_ name: String) -> Bool {
        IslandDefaultsMigration.renamed.contains { $0.old == name }
    }

    /// `notch.prefs name=set` 的写入口：只认灵动岛这几个键，按类型解析 JSON
    private static func setIslandPref(key: String, json: String) {
        let decoder = JSONDecoder()
        func decoded<T: Decodable>(_ type: T.Type) -> T? {
            try? decoder.decode(T.self, from: Data(json.utf8))
        }
        func set<Value: Defaults.Serializable>(_ keys: Defaults.Keys.Key<Value>, _ value: Value) -> Bool {
            guard keys.name == key else { return false }
            Defaults[keys] = value
            return true
        }
        let bool: [Defaults.Keys.Key<Bool>] = [
            .careWaterEnabled, .careSedentaryEnabled, .careSleepEnabled, .careOffWorkEnabled,
            .islandNotificationsEnabled, .islandDoNotDisturbManual, .islandDoNotDisturbScheduleEnabled,
            .islandDoNotDisturbIncludesTimers, .islandSettingsSidebarCollapsed, .islandSettingsPreviewExpanded,
            .islandShelfDropExpands, .islandShelfDropQuickActions, .islandKeepExpanded, .islandShowsLockButton,
            .islandWingLyrics, .islandResidentIconsEnabled, .islandClickToExpand, .islandFrontAppLink,
            .islandPomodoroAutoStartNext, .islandPomodoroSoundEnabled, .islandPomodoroWingEnabled,
            .islandExpandWidthFollowsContent,
            .islandWidthSymmetricWings, .islandWeatherCloudAnimation, .islandDisplayBuiltInOnly,
            .islandAllowHorizontalDrag, .islandHideWhenIdle,
            .islandCompactCoexistPausedYields, .islandCompactCoexistHidePausedMusic,
            .islandCompactCoexistSongChangeAlert, .islandCompactShowSongName,
            .islandThemeEnabled, .islandThemeFollowSeason, .islandThemePointerInteraction,
            .islandThemeEdgeDecorations,
            .islandDeviceStatusLowBatteryEnabled, .islandDeviceStatusChargeFullEnabled,
            .islandDeviceStatusStorageEnabled, .islandDeviceStatusNetworkEnabled,
            .islandDeviceStatusThermalEnabled, .islandDeviceStatusCPUEnabled,
            .islandDeviceStatusOfflineTimerEnabled, .islandDeviceStatusBatteryLifeEnabled,
            .islandDeviceStatusInputSourceEnabled,
            .islandMascotStrollEnabled, .islandMascotRopeEnabled,
        ]
        let int: [Defaults.Keys.Key<Int>] = [
            .careWaterInterval, .careWaterStart, .careWaterEnd, .careSedentaryMinutes, .careSleepTime,
            .careOffWorkTime, .islandDoNotDisturbStart, .islandDoNotDisturbEnd,
            .islandPomodoroFocusMinutes, .islandPomodoroShortBreakMinutes, .islandPomodoroLongBreakMinutes,
            .islandPomodoroLongBreakInterval, .islandThemeDensity,
            .islandSizeWidthOffset, .islandSizeHeightOffset,
            .islandDeviceStatusLowBatteryThreshold, .islandDeviceStatusChargeFullThreshold,
            .islandDeviceStatusStorageThresholdGB, .islandDeviceStatusCPUThreshold,
            .islandDeviceStatusBatteryLifeThreshold,
        ]
        let double: [Defaults.Keys.Key<Double>] = [
            .islandNotificationDuration, .islandNotificationVolume, .notchAnimationSpeed,
            .islandWidthSlack, .islandFrontAppInfoDuration,
            .islandCompactCoexistHold, .islandMascotAnimationSpeed,
        ]
        let cgFloat: [Defaults.Keys.Key<CGFloat>] = [.openNotchWidth, .closedNotchWidth]
        let string: [Defaults.Keys.Key<String>] = [
            .islandNotificationSound, .islandSettingsRoute, .islandResidentIconLeading,
            .islandResidentIconTrailing, .islandWingLyricSide, .islandThemeID,
            .islandMascotStrollCharacter, .islandMascotRopeCharacter,
        ]
        if let value = decoded(Bool.self), bool.contains(where: { set($0, value) }) { return }
        if let value = decoded(Int.self), int.contains(where: { set($0, value) }) { return }
        if let value = decoded([String: Double].self), Defaults.Keys.islandHorizontalOffsets.name == key {
            Defaults[.islandHorizontalOffsets] = value
            return
        }
        if let value = decoded(Double.self), double.contains(where: { set($0, value) }) { return }
        if let value = decoded(Double.self), cgFloat.contains(where: { set($0, CGFloat(value)) }) { return }
        if let value = decoded(String.self), string.contains(where: { set($0, value) }) { return }
        if let value = decoded(String.self), Defaults.Keys.islandNotchBounce.name == key,
           let bounce = IslandNotchBounce(rawValue: value) {
            Defaults[.islandNotchBounce] = bounce
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandThemeArtStyle.name == key,
           let style = IslandThemeArtStyle(rawValue: value) {
            Defaults[.islandThemeArtStyle] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandThemeDaylight.name == key,
           let daylight = IslandThemeDaylight(rawValue: value) {
            Defaults[.islandThemeDaylight] = daylight
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandBackgroundStyle.name == key,
           let style = IslandBackgroundStyle(rawValue: value) {
            Defaults[.islandBackgroundStyle] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandTeachingHintMode.name == key,
           let mode = IslandTeachingHintMode(rawValue: value) {
            Defaults[.islandTeachingHintMode] = mode
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandFrontAppInfoKind.name == key,
           let kind = IslandFrontAppInfoKind(rawValue: value) {
            Defaults[.islandFrontAppInfoKind] = kind
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandMascotRopeFrequency.name == key,
           let frequency = IslandMascotRopeFrequency(rawValue: value) {
            Defaults[.islandMascotRopeFrequency] = frequency
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandDeviceStatusPresentation.name == key,
           let style = IslandDeviceStatusPresentation(rawValue: value) {
            Defaults[.islandDeviceStatusPresentation] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandPhotoStyle.name == key,
           let style = IslandPhotoStyle(rawValue: value) {
            Defaults[.islandPhotoStyle] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandSystemPanelStyle.name == key,
           let style = IslandSystemPanelStyle(rawValue: value) {
            Defaults[.islandSystemPanelStyle] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandCompactCoexistPolicy.name == key,
           let policy = IslandCompactCoexistPolicy(rawValue: value) {
            Defaults[.islandCompactCoexistPolicy] = policy
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandCompactCoexistStyle.name == key,
           let style = IslandCompactCoexistStyle(rawValue: value) {
            Defaults[.islandCompactCoexistStyle] = style
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandCompactCoexistSide.name == key,
           let side = IslandCompactCoexistSide(rawValue: value) {
            Defaults[.islandCompactCoexistSide] = side
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandCompactCoexistTap.name == key,
           let tap = IslandCompactCoexistTap(rawValue: value) {
            Defaults[.islandCompactCoexistTap] = tap
            return
        }
        if let value = decoded(String.self), Defaults.Keys.islandCompactMusicTextPlacement.name == key,
           let placement = IslandCompactMusicTextPlacement(rawValue: value) {
            Defaults[.islandCompactMusicTextPlacement] = placement
            return
        }
        NSLog("[iMac][debugcmd] notch.prefs set：不认识的键或值类型不对：%@", key)
    }

    /// 自测番茄钟（干跑）：`start` 起一轮、`pause` / `resume` / `skip` / `stop` 各是卡片上那几颗钮，
    /// `mute` 临时静音（进程内的覆盖，不写偏好；再发一次恢复），`advance:<秒>` 把时间往前拨，
    /// `state` / `file` 报状态，`selftest` 跑状态机自测。测试里不该出声：`start` 自己先静音
    private func debugPomodoro(_ rawName: String?) {
        let manager = PomodoroManager.shared
        let name = rawName ?? "state"
        if name.hasPrefix("advance:") {
            if let seconds = Double(name.dropFirst("advance:".count)) {
                manager.debugAdvance(seconds: seconds)
            }
            return
        }
        if name.hasPrefix("/") {
            let line = manager.debugState + "\n"
            if let handle = FileHandle(forWritingAtPath: name) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: URL(fileURLWithPath: name))
            }
            return
        }
        switch name {
        // 先静音再起一轮：不然自测真等到点会出声。静音是进程内的覆盖，不写偏好，`mute` 再切
        case "start":
            manager.debugForceMuted()
            manager.startSession()
        case "pause": manager.pause()
        case "resume": manager.resume()
        case "skip": manager.skip()
        case "stop": manager.abandon()
        case "mute": manager.debugToggleMuted()
        case "selftest":
            let suite = UserDefaults(suiteName: "iMac.debug.pomodoroSelfTest") ?? .standard
            let failures = PomodoroStats.debugSelfTest(defaults: suite)
            // NSLog 的动态内容在统一日志里是 <private>，结果另写一份文件给脚本读
            let report = (failures.isEmpty ? "番茄钟状态机自测全过" : "番茄钟状态机自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_pomodoro_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        default:
            NSLog("[iMac][debugcmd] 番茄钟：%@", manager.debugState)
        }
    }

    /// 自测待办：`selftest` 拿一份独立偏好走一遍增删改查；`state` 报条目数；`seed` / `clear` 往真实库里塞样例 / 清空
    private func debugTodo(_ object: [String: String]) {
        switch object["name"] ?? "selftest" {
        case "selftest":
            let suite = UserDefaults(suiteName: "iMac.debug.todoSelfTest") ?? .standard
            let failures = IslandTodoStore.debugSelfTest(defaults: suite)
            let report = (failures.isEmpty ? "待办自测全过" : "待办自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_todo_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "state":
            let store = IslandTodoStore.shared
            NSLog("[iMac][debugcmd] 待办：%d 条，已完成 %d 条", store.items.count, store.completedCount)
        case "seed":
            let store = IslandTodoStore.shared
            store.add(title: "写周报")
            store.add(title: "买咖啡豆", important: true)
        case "clear":
            let store = IslandTodoStore.shared
            for item in store.items { store.remove(item.id) }
        default:
            NSLog("[iMac][debugcmd] 待办：未知动作 %@", object["name"] ?? "")
        }
    }

    /// 自测实时活动开放接口：selftest 走隔开的空偏好跑一遍（写 /tmp/imac_debug_live_selftest.txt）；
    /// url / start / update / end 直接喂真实的那一份（测完用 clear 清掉）；dump 把状态和翅膀内容写进文件
    private func debugLive(_ object: [String: String]) {
        let center = IslandLiveActivityCenter.shared
        switch object["name"] ?? "dump" {
        case "selftest":
            let suite = UserDefaults(suiteName: "iMac.debug.liveSelfTest") ?? .standard
            let failures = IslandLiveActivityCenter.debugSelfTest(defaults: suite)
            let report = (failures.isEmpty ? "实时活动自测全过" : "实时活动自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_live_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "url":
            guard let raw = object["url"], let url = URL(string: raw) else { return }
            let handled = center.handle(url: url)
            NSLog("[iMac][debugcmd] 实时活动链接 %@：%@", handled ? "已处理" : "未处理", raw)
        case "start":
            _ = center.start(
                identifier: object["identifier"] ?? "default",
                title: object["title"] ?? "iMac 实时活动",
                detail: object["detail"],
                progress: object["progress"].flatMap(Double.init),
                seconds: object["seconds"].flatMap(Double.init),
                value: object["value"],
                color: object["color"].flatMap(IslandLiveActivityColor.named)
            )
        case "update":
            _ = center.update(
                identifier: object["identifier"] ?? "default",
                title: object["title"],
                detail: object["detail"],
                progress: object["progress"].flatMap(Double.init),
                seconds: object["seconds"].flatMap(Double.init),
                value: object["value"]
            )
        case "end":
            _ = center.end(identifier: object["identifier"] ?? "default")
        case "clear":
            center.endAll()
        case "dump":
            guard let path = object["file"] else { return }
            let now = Date()
            let items: [[String: Any]] = center.activities.map { activity in
                var item: [String: Any] = [
                    "identifier": activity.identifier,
                    "title": activity.title,
                    "detail": activity.detail,
                    "value": activity.value,
                    "color": activity.color.rawValue,
                    "hasCountdown": activity.hasCountdown,
                ]
                if let progress = activity.progress { item["progress"] = progress }
                if let deadline = activity.deadline { item["deadline"] = deadline.timeIntervalSince1970 }
                if let remaining = activity.remaining(at: now) { item["remaining"] = remaining }
                if let trailing = activity.trailing(at: now) {
                    item["trailingText"] = trailing.text
                    item["trailingSymbol"] = trailing.symbolName
                }
                return item
            }
            let wings = IslandWings.shared
            func describe(_ content: IslandWingContent?) -> [String: Any] {
                guard let content else { return ["shown": false] }
                return [
                    "shown": true, "symbol": content.symbolName, "text": content.text,
                    "detail": content.detail, "reserve": content.reserveText ?? "",
                ]
            }
            var report: [String: Any] = [
                "enabled": center.isEnabled,
                "activities": items,
                "leading": describe(wings.leading),
                "trailing": describe(wings.trailing),
            ]
            if let display = center.displayActivity { report["display"] = display.identifier }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            }
        default:
            NSLog("[iMac][debugcmd] 实时活动：未知动作 %@", object["name"] ?? "")
        }
    }

    /// 自测天气提醒：selftest 只跑纯规则；state 把状态写进文件；refresh 立刻重取天气；
    /// 其余 `name` 当成文件路径，写天气管理器的请求 / 蓝牙刷新计数（原来的用法）

    /// 设备状态通知：selftest 只跑纯规则；state 把监控状态写进文件；
    /// 其余 name=low|full|storage|offline|online|thermal 立刻发一条对应状态的样例

    /// 吉祥物：selftest 跑像素画 / 散步轨迹 / 频率规则；state 配 file 写状态；
    /// rope 立刻垂一次吊绳吉祥物；hide 收起
    private func debugMascot(_ object: [String: String]) {
        switch object["name"] ?? "state" {
        case "selftest":
            let failures = IslandMascotSelfTest.run()
            let report = (failures.isEmpty ? "吉祥物自测全过" : "吉祥物自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_mascot_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "rope":
            IslandMascotRopeController.shared.triggerNow()
        case "hide":
            IslandMascotRopeController.shared.cancel()
        case "tap":
            IslandMascotRopeController.shared.tapHide()
        case "nudge":
            IslandMascotRopeController.shared.nudge(1)
        case "state":
            var state: [String: Any] = [
                "strollEnabled": Defaults[.islandMascotStrollEnabled],
                "strollCharacter": Defaults[.islandMascotStrollCharacter],
                "ropeEnabled": Defaults[.islandMascotRopeEnabled],
                "ropeCharacter": Defaults[.islandMascotRopeCharacter],
                "frequency": Defaults[.islandMascotRopeFrequency].rawValue,
                "speed": Defaults[.islandMascotAnimationSpeed],
            ]
            state["rope"] = IslandMascotRopeController.shared.debugState
            if let path = object["file"], let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            } else {
                NSLog("[iMac][debugcmd] 吉祥物：%@", String(describing: state))
            }
        default:
            break
        }
    }

    private func debugDevice(_ object: [String: String]) {
        let monitor = IslandDeviceStatusMonitor.shared
        switch object["name"] {
        case "selftest":
            let failures = IslandDeviceStatusMonitor.debugSelfTest()
            let report = (failures.isEmpty ? "设备状态自测全过" : "设备状态自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_device_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "state":
            if let path = object["file"],
               let data = try? JSONSerialization.data(withJSONObject: monitor.debugState, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            } else {
                NSLog("[iMac][debugcmd] 设备状态：%@", String(describing: monitor.debugState))
            }
        case "input":
            monitor.debugFlashInputSource(name: object["title"] ?? "拼音", language: object["detail"] ?? "简体中文")
        case "offlineTimer":
            let seconds = object["seconds"].flatMap(Double.init) ?? 10
            monitor.debugStartOffline(secondsAgo: seconds)
        case "offlineDone":
            monitor.debugEndOffline()
        case "batteryLife":
            let minutes = object["minutes"].flatMap(Int.init) ?? 135
            let level = object["level"].flatMap(Int.init) ?? 32
            monitor.debugSetBatteryLife(minutes: minutes, level: level, lowPowerMode: object["lowPower"] == "1")
        case "batteryLifeOff":
            monitor.debugClearBatteryLife()
        case let kind?:
            monitor.debugPost(kind)
        default:
            NSLog("[iMac][debugcmd] 设备状态：%@", String(describing: monitor.debugState))
        }
    }

    private func debugWeather(_ object: [String: String]) {
        switch object["name"] {
        case "selftest":
            let failures = IslandWeatherMonitor.debugSelfTest()
            let report = (failures.isEmpty ? "天气提醒自测全过" : "天气提醒自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_weather_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "refresh":
            IslandWeatherMonitor.shared.debugRefresh()
        case "state":
            let monitor = IslandWeatherMonitor.shared
            guard let path = object["file"] else {
                NSLog("[iMac][debugcmd] 天气提醒：wing=%@ 已记=%d", monitor.wing?.title ?? "无", monitor.debugState["notifiedCount"] as? Int ?? 0)
                return
            }
            if let data = try? JSONSerialization.data(withJSONObject: monitor.debugState, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            }
        default:
            // name=<文件>：把这一回运行里天气这条线的计数追加写进文件——管理器建了几次、刷新几次（其中日历卡片
            // 要的几次）、真发了几次请求、刷了几次蓝牙耳机电量。日历天气卡片「闸门关着不发请求、要的刷新
            // 不带锁屏的连带动作」靠它证（读的是静态计数，不会把管理器建出来）
            guard let path = object["name"] else {
                NSLog("[iMac][debugcmd] 天气：未知动作（可写 selftest / refresh / state|<文件>）")
                return
            }
            let counters = LockScreenWeatherManager.debugCounters
            // 第一行保持原样（老的脚本按这一行核对日历天气卡片的计数），天气提醒的闸门另起一行
            let line = "天气：别处要不要=\(LockScreenWeatherManager.isWantedElsewhere ? "要" : "不要")；"
                + "管理器建了 \(counters.instantiations) 次；刷新请求 \(counters.refreshRequests) 次"
                + "（其中日历卡片要的 \(counters.cardRefreshRequests) 次）；"
                + "真发了 \(counters.fetches) 次请求；刷蓝牙耳机电量 \(counters.bluetoothRefreshes) 次\n"
                + "天气提醒要不要=\(LockScreenWeatherManager.isWeatherReminderEnabled ? "要" : "不要")；"
                + "天气提醒监控建了 \(IslandWeatherMonitor.debugInstantiations) 次\n"
            if let handle = FileHandle(forWritingAtPath: path) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
            }
        }
    }

    /// 自测 AI Agent：selftest 跑会话 / 翅膀规则；state 写状态；simulate 模拟运行中会话；clear 清空
    private func debugAgent(_ object: [String: String]) {
        switch object["name"] ?? "state" {
        case "selftest":
            let failures = IslandAgentBridge.debugSelfTest()
            let report = (failures.isEmpty ? "AI Agent 自测全过" : "AI Agent 自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_agent_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "simulate":
            IslandAgentBridge.shared.debugSimulateRunning()
        case "complete":
            IslandAgentBridge.shared.debugSimulateFinish(success: true)
        case "fail":
            IslandAgentBridge.shared.debugSimulateFinish(success: false)
        case "clear":
            IslandAgentBridge.shared.clearSessions()
        case "state":
            let bridge = IslandAgentBridge.shared
            if let path = object["file"] {
                if let data = try? JSONSerialization.data(withJSONObject: bridge.debugState, options: [.prettyPrinted, .sortedKeys]) {
                    Self.writeDebugOutput(data, to: path)
                }
            } else {
                NSLog("[iMac][debugcmd] AI Agent：运行=%d 端口=%d 会话=%d", bridge.isRunning ? 1 : 0, bridge.port, bridge.sessions.count)
            }
        default:
            break
        }
    }

    /// 自测智能协作：selftest 跑对话仓库自测；state 写状态；clear 清空对话
    private func debugAI(_ object: [String: String]) {
        switch object["name"] ?? "state" {
        case "selftest":
            let failures = IslandAIChatStore.debugSelfTest()
            let report = (failures.isEmpty ? "智能协作自测全过" : "智能协作自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_ai_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "clear":
            IslandAIChatStore.shared.clearAll()
        case "state":
            let store = IslandAIChatStore.shared
            let state: [String: Any] = [
                "conversations": store.conversations.count,
                "currentTitle": store.currentConversation?.title ?? "",
                "messages": store.currentConversation?.messages.count ?? 0,
                "streaming": store.isStreaming,
                "configured": store.isConfigured,
            ]
            if let path = object["file"] {
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                    Self.writeDebugOutput(data, to: path)
                }
            } else {
                NSLog("[iMac][debugcmd] 智能协作：对话=%d 当前=%@", store.conversations.count, store.currentConversation?.title ?? "无")
            }
        default:
            break
        }
    }

    /// 自测岛体主题：selftest 只跑纯规则；state 把状态写进文件；set:<id> / seasonal:<0|1> 改主题
    private func debugTheme(_ object: [String: String]) {
        switch object["name"] ?? "state" {
        case "selftest":
            let failures = IslandThemeManager.debugSelfTest()
            let report = (failures.isEmpty ? "岛体主题自测全过" : "岛体主题自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_theme_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "state":
            let manager = IslandThemeManager.shared
            guard let path = object["file"] else {
                NSLog("[iMac][debugcmd] 岛体主题：当前=%@ 随时令=%d", manager.activeTheme.name, Defaults[.islandThemeFollowSeason] ? 1 : 0)
                return
            }
            if let data = try? JSONSerialization.data(withJSONObject: manager.debugState, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            }
        default:
            guard let name = object["name"] else { return }
            if name.hasPrefix("set:") {
                Defaults[.islandThemeID] = String(name.dropFirst(4))
                Defaults[.islandThemeFollowSeason] = false
                Defaults[.islandThemeEnabled] = true
                IslandThemeManager.shared.refresh()
            } else if name.hasPrefix("seasonal:") {
                Defaults[.islandThemeFollowSeason] = name.hasSuffix("1")
                IslandThemeManager.shared.refresh()
            }
        }
    }

    /// 自测主页细分设置（纯规则）：selftest 跑显示策略 / 教学引导 / 联动信息 / 内容留白算式
    ///（结果写 /tmp/imac_debug_home_selftest.txt，不碰真实偏好）
    private func debugHome(_ object: [String: String]) {
        switch object["name"] ?? "selftest" {
        case "selftest":
            let failures = IslandHomeSettingsSelfTest.run()
            let report = (failures.isEmpty ? "主页细分设置自测全过" : "主页细分设置自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_home_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "state":
            // 音乐与 Agent 同时进行的当前归属 / 翅膀内容（只读；配 file=<文件> 写 JSON）
            let snap = IslandCompactCoexistence.shared.snapshot
            let wings = IslandWings.shared
            let state: [String: Any] = [
                "bothActive": snap.bothActive,
                "owner": snap.owner?.rawValue ?? "",
                "secondary": snap.secondary?.rawValue ?? "",
                "secondaryVisible": snap.secondaryVisible,
                "style": snap.style.rawValue,
                "side": snap.side.rawValue,
                "tap": snap.tap.rawValue,
                "musicPaused": snap.musicPaused,
                "musicTitle": snap.musicTitle,
                "agentTitle": snap.agentTitle,
                "agentStatus": snap.agentStatusText,
                "agentIsAlert": snap.agentIsAlert,
                "wingsLeading": wings.leading?.text ?? "",
                "wingsTrailing": wings.trailing?.text ?? "",
            ]
            if let path = object["file"], let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            } else {
                NSLog("[iMac][debugcmd] 同时进行：both=%d owner=%@ secondary=%@ visible=%d wings=%@ / %@",
                      snap.bothActive ? 1 : 0, snap.owner?.rawValue ?? "-", snap.secondary?.rawValue ?? "-",
                      snap.secondaryVisible ? 1 : 0, wings.leading?.text ?? "-", wings.trailing?.text ?? "-")
            }
        case "swap":
            IslandCompactCoexistence.shared.swapOwners()
        default:
            NSLog("[iMac][debugcmd] 主页：未知动作（可写 selftest / state / swap）")
        }
    }

    /// 自测日程与提醒：selftest 只跑纯规则；state 把状态写进文件；quiet / endquiet 模拟加入会议 / 结束
    private func debugSchedule(_ object: [String: String]) {
        let monitor = IslandScheduleMonitor.shared
        switch object["name"] ?? "state" {
        case "selftest":
            let failures = IslandScheduleMonitor.debugSelfTest()
            let report = (failures.isEmpty ? "日程与提醒自测全过" : "日程与提醒自测未通过：" + failures.joined(separator: "；")) + "\n"
            try? Data(report.utf8).write(to: URL(fileURLWithPath: "/tmp/imac_debug_schedule_selftest.txt"))
            NSLog("[iMac][debugcmd] %@", report)
        case "refresh":
            monitor.debugRefresh()
        case "quiet":
            let minutes = object["minutes"].flatMap(Int.init) ?? 10
            monitor.debugStartQuiet(eventID: object["event"] ?? "debug-meeting", minutes: minutes)
        case "endquiet":
            monitor.debugEndQuiet()
        case "state":
            guard let path = object["file"] else {
                NSLog("[iMac][debugcmd] 日程与提醒：wing=%@ quiet=%d", monitor.wing?.title ?? "无", monitor.debugState["quietActive"] as? Bool ?? false)
                return
            }
            if let data = try? JSONSerialization.data(withJSONObject: monitor.debugState, options: [.prettyPrinted, .sortedKeys]) {
                Self.writeDebugOutput(data, to: path)
            }
        default:
            NSLog("[iMac][debugcmd] 日程与提醒：未知动作 %@", object["name"] ?? "")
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
            // 偏好订阅触发的次数：写键前后各 dump 一次，涨了就是订阅收到了
            report["refreshCount"] = wings.debugRefreshCount
            report["prefs"] = [
                "residentIconsEnabled": Defaults[.islandResidentIconsEnabled],
                "residentIconLeading": Defaults[.islandResidentIconLeading],
                "residentIconTrailing": Defaults[.islandResidentIconTrailing],
                "wingLyrics": Defaults[.islandWingLyrics],
            ] as [String: Any]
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
            // 翅膀上此刻承载着通知时带上：id、标题、在岛上的处境、还剩几秒、悬停暂停、翅膀里排着几条
            if let notification = wings.notification {
                let state = IslandNotificationCenter.shared.debugWingState
                var info: [String: Any] = [
                    "id": notification.id, "title": notification.title,
                    "presence": "\(wings.notificationPresence?.presence ?? .pending)",
                    "paused": IslandNotificationCenter.shared.isWingPausedByHover,
                    "queued": state.queued,
                    "panel": "\(IslandNotificationCenter.shared.debugPanelState.visible)/\(IslandNotificationCenter.shared.debugPanelState.queued)",
                ]
                if let remaining = state.remaining { info["remaining"] = String(format: "%.2f", remaining) }
                report["notification"] = info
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

    /// 自测：小锁圆钮露在面板外面的那一半也算「在岛上」吗。圆的上缘、圆心、下缘三个屏幕坐标逐个代进
    /// 悬停判定用的同一套逻辑——ContentView 每回重算 body 时留下来的调用入口：矩形复查（复查悬停和
    /// 每 100ms 的轮询用的都是它）和悬停判定形状（onHover 和点击按它）。三个点、两项都判「在里面」才算过。
    /// 岛展开着、小锁正显示的时候问才有意义
    @MainActor
    private static func debugLockCheck() -> String {
        let state = IslandBoardState.shared
        let screens = state.debugLockFrames.keys.sorted()
        guard !screens.isEmpty else {
            return "lockcheck：没量到小锁（岛没展开，或者小锁此刻不显示）——不通过"
        }
        var lines: [String] = []
        var allInside = true
        for screen in screens {
            guard let frame = state.debugLockFrames[screen], frame != .zero else { continue }
            let hoverProbe = state.debugHoverProbes[screen]
            let shapeProbe = state.debugHitShapeProbes[screen]
            // 对照点：圆的下缘再往下 6pt，已经在圆外面了，应该判「不在里面」——不然这项自检就是恒真的
            let points: [(name: String, point: NSPoint)] = [
                ("上缘", NSPoint(x: frame.midX, y: frame.maxY)),
                ("圆心", NSPoint(x: frame.midX, y: frame.midY)),
                ("下缘", NSPoint(x: frame.midX, y: frame.minY)),
                ("对照·圆外（下缘再往下 6pt）", NSPoint(x: frame.midX, y: frame.minY - 6)),
            ]
            lines.append("[\(screen)] 小锁圆钮在屏幕上 x \(Int(frame.minX))…\(Int(frame.maxX))、"
                + "y \(Int(frame.minY))…\(Int(frame.maxY))（\(Int(frame.width))×\(Int(frame.height))pt）")
            if let window = state.debugWindowFrames[screen] {
                lines.append("  所在窗口 x \(Int(window.minX))…\(Int(window.maxX))、y \(Int(window.minY))…\(Int(window.maxY))："
                    + "圆的下缘离窗口底边 \(Int(frame.minY - window.minY))pt，圆的右缘离窗口右边 \(Int(window.maxX - frame.maxX))pt")
            }
            for (name, point) in points {
                let isControl = name.hasPrefix("对照")
                let inHitArea = hoverProbe?(point) ?? false
                let inShape = shapeProbe?(point) ?? false
                let inside = inHitArea && inShape
                if isControl {
                    // 对照点在圆外面，但可能还落在上游那个矩形里（它比面板底边还低一点）——只要形状不收它就算对
                    allInside = allInside && !inShape
                } else {
                    allInside = allInside && inside
                }
                lines.append("  \(name) (\(Int(point.x)), \(Int(point.y)))："
                    + "矩形复查\(inHitArea ? "在里面" : "不在里面")、"
                    + "悬停判定形状\(inShape ? "在里面" : "不在里面") → \(inside ? "在里面" : "不在里面")")
            }
        }
        lines.append(allInside
            ? "lockcheck：通过（圆的上缘、圆心、下缘在两项判定里都算在岛上，对照点不在悬停判定形状里）"
            : "lockcheck：不通过")
        return lines.joined(separator: "\n")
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
        case "notch.shelf":
            // name=lobby | lobby:shelf | lobby:airdrop | lobby:compress | lobby:convert：投放大厅的自测预览。
            // 真拖动在自测里做不了（不许注入鼠标事件），这里把大厅强制摆出来——拖着文件进岛时暂存页签
            // 换成的那一屏——并当成指针停在某一块上（lobby 和 lobby:shelf 是默认目标高亮）。
            // 先 notch.board name=lock 再 notch.tab name=shelf，最后发它。lobby:quiet 关掉快捷动作只剩一块，
            // lobby:off 收回。name=lobbytest|<目录>|<文件>：把松手后的四个入口各写一遍报告，外加不用真拖的
            // 坐标换算和会话收场两段自测，见 debugShelfLobby
            debugShelfLobby(object["name"] ?? "")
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
            // 的排版（本机没法替用户放歌）。off 恢复占位值。name=paused：同一首但处于暂停、
            // 歌名很长——核对暂停态和截字
            let music = MusicManager.shared
            if object["name"] == "paused" {
                music.songTitle = "夜空中最亮的星（Live 不可命名专场 · 十周年纪念重制版）"
                music.artistName = "逃跑计划"
                music.album = "世界"
                music.songDuration = 252
                music.elapsedTime = 68
                music.isPlaying = false
            } else if object["name"] == "on" {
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
        case "notch.sound":
            // 声音与设备页签的自测（见 IslandSoundTabDebug.apply）：摆几台假设备 / 假音量来截各种样子，
            // 真的音量和输出设备都不碰。不带动作只写一行报告：停在哪页、几台设备、算出来多高、岛实际多高
            let report = IslandSoundTabDebug.shared.apply(object["name"] ?? "")
            NSLog("[iMac][debugcmd] %@", report)
            if let path = object["file"] {
                Self.writeDebugOutput(Data((report + "\n").utf8), to: path)
            }
        case "notch.board":
            // name=edit / lock / expand / collapse：切换小组件板的编辑模式、小锁、
            // 日历卡片的放大态（name=expand:<组件 id> 放大指定的那一张）。name=hover:<组件 id>：让这张卡片
            // 当成鼠标正停在它上面（截悬停才出的那颗放大钮），name=hover 清掉。name=events：日历天气卡片里
            // 放 / 拿掉几条示例日程（不依赖本机的日历授权和真实日程）。
            // name=lockcheck|<文件>：小锁圆钮的上缘、圆心、下缘三个屏幕坐标逐个代进「鼠标在不在岛上」的
            // 判定，结果追加写进文件（见 debugLockCheck）。name=menu：让页眉的 ⋯ 菜单弹出 / 收起
            //（截它展开后的样子）。
            // name=<文件>：把板子的布局数据追加写进文件（卡片区宽度、要的宽高，核对尺寸计算用）
            switch object["name"] {
            case "edit": IslandBoardState.shared.isEditing.toggle()
            case "lock": IslandBoardState.shared.keepExpanded.toggle()
            case "expand": IslandBoardState.shared.expandedID = IslandWidgets.calendar.id
            case "collapse": IslandBoardState.shared.expandedID = nil
            // name=foldring：番茄钟的大圆环收成卡片 / 再展开（等同点它下沿那颗圆钮）
            case "foldring": IslandBoardState.shared.collapsesPomodoro.toggle()
            case "menu":
                IslandBoardState.shared.debugHeaderMenuPage = nil
                IslandBoardState.shared.debugHeaderMenuOpen.toggle()
                IslandBoardState.shared.objectWillChange.send()
            case .some(let name) where name.hasPrefix("menu:"):
                let page = String(name.dropFirst("menu:".count))
                guard ["root", "volume", "timer"].contains(page) else { break }
                IslandBoardState.shared.debugHeaderMenuPage = page == "root" ? nil : page
                IslandBoardState.shared.debugHeaderMenuOpen = true
                IslandBoardState.shared.objectWillChange.send()
            case .some(let name) where name.hasPrefix("lockcheck|"):
                if let path = name.split(separator: "|", maxSplits: 1).last.map(String.init) {
                    let line = Self.debugLockCheck() + "\n"
                    if let handle = FileHandle(forWritingAtPath: path) {
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: Data(line.utf8))
                        try? handle.close()
                    } else {
                        try? Data(line.utf8).write(to: URL(fileURLWithPath: path))
                    }
                }
            case .some(let name) where name.hasPrefix("expand:"):
                IslandBoardState.shared.expandedID = String(name.dropFirst("expand:".count))
            case "events":
                IslandMonthEventStore.shared.debugSampleEnabled.toggle()
                NotificationCenter.default.post(name: .iMacDebugCalendarSampleChanged, object: nil)
            case "hover":
                IslandBoardState.shared.debugHoverID = nil
                IslandBoardState.shared.objectWillChange.send()
            case .some(let name) where name.hasPrefix("hover:"):
                IslandBoardState.shared.debugHoverID = String(name.dropFirst("hover:".count))
                IslandBoardState.shared.objectWillChange.send()
            case "date":
                IslandBoardState.shared.debugCalendarDate = nil
                IslandBoardState.shared.objectWillChange.send()
            case .some(let name) where name.hasPrefix("date:"):
                // name=date:<yyyy-MM-dd>：日历天气卡片把这一天当成「今天」（截四行 / 六行的月份）
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd"
                IslandBoardState.shared.debugCalendarDate = formatter.date(from: String(name.dropFirst("date:".count)))
                IslandBoardState.shared.objectWillChange.send()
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
        case "notch.weather":
            debugWeather(object)
        case "notch.device":
            debugDevice(object)
        case "notch.mascot":
            debugMascot(object)
        case "notch.theme":
            debugTheme(object)
        case "notch.home":
            debugHome(object)
        case "notch.ai":
            debugAI(object)
        case "notch.agent":
            debugAgent(object)
        case "notch.notify":
            // name=capsule|card|actions|repeat|timer|clear：往统一通知中心发一条样例（或清空），
            // 用来核对通知面板的位置、样式、计时与免打扰
            postSampleNotification(object["name"] ?? "capsule")
        case "notch.pomodoro":
            debugPomodoro(object["name"] ?? "state")
        case "notch.todo":
            debugTodo(object)
        case "notch.live":
            debugLive(object)
        case "notch.schedule":
            debugSchedule(object)
        case "notch.care":
            // name=water|sedentary|sleep|offworkSoon|offwork：当成到点了，立刻发某一种关怀提醒；
            // name=report + file=<文件>：只读，报计时器在不在跑（写进文件，不发通知）
            if object["name"] == "report" {
                debugCareReport(object)
            } else {
                CareReminderScheduler.shared.debugFire(object["name"] ?? "water")
            }
        case "notch.prefs":
            // 灵动岛偏好键的自测：dump 看迁移对照，set 在进程里写键，delete 删键（见文件头）
            debugIslandPrefs(object)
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
        case "settings.appearance":
            // name=light|dark|system：自测浅色 / 深色两套配色各截一张图用，临时改窗口外观（不写偏好）
            if let name = object["name"], let window = SettingsWindowController.shared.window {
                switch name {
                case "light": window.appearance = NSAppearance(named: .aqua)
                case "dark": window.appearance = NSAppearance(named: .darkAqua)
                default: window.appearance = nil
                }
            }
        case "settings.close":
            // 窗口是进程级单例：先还原 grow 拉高的尺寸、清掉自测临时改的外观，再关
            if let window = SettingsWindowController.shared.window {
                window.appearance = nil
                if let frame = settingsFrameBeforeGrow {
                    window.setFrame(frame, display: false)
                }
            }
            settingsFrameBeforeGrow = nil
            SettingsWindowController.shared.window?.close()
        case "app.quit":
            try? FileManager.default.removeItem(atPath: "/tmp/imac_debug_wingaction.txt")
            NSApp.terminate(nil)
        default:
            break
        }
    }
}
#endif
