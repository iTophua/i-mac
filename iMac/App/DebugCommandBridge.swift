#if DEBUG
import AppKit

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
///   settings.open + module=<模块 id>                                     打开设置并直达模块页
///   settings.page + name=<灵动岛设置子页 id>                              切换嵌入式灵动岛设置的子页
///   settings.close                                                       关设置窗口
///   settings.grow                                                        把设置窗口拉到整屏高（截靠下的设置行用）
///   settings.scroll + name=<0…1>                                         把设置子页滚到该比例处
///   settings.highlight + name=<页 id>|<行标题>                            切页并把该行滚到中央高亮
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
        case "settings.open":
            // module=<模块 id>：打开设置窗口并直达该模块页
            if let moduleID = object["module"] { ModuleSettingsShortcut.open(moduleID: moduleID) }
        case "settings.page":
            // name=<灵动岛设置页的 id>（general / appearance / media / calendar / timer / shelf / lockScreen…）：
            // 切换嵌入式灵动岛设置当前显示的子页
            if let page = object["name"] {
                NotificationCenter.default.post(name: Notification.Name("iMac.selectSettingsTab"), object: page)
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
            // name=<页 id>|<行标题>：切到该子页，把这一行滚到视野中央并高亮两秒（截靠下的设置行用）
            if let target = object["name"], let separator = target.firstIndex(of: "|") {
                let page = String(target[..<separator])
                NotificationCenter.default.post(name: Notification.Name("iMac.selectSettingsTab"), object: page)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NotificationCenter.default.post(name: SettingsHighlightCoordinator.highlightRequestNotification, object: target)
                }
            }
        case "settings.scroll":
            // name=<0…1 的比例>：把设置窗口里内容区最高的那个滚动视图滚到该处（截靠下的设置行用）。
            // 窗口里有两层滚动（iMac 的详情栏、灵动岛设置的子页），取内容区最高的那个
            if let fraction = Double(object["name"] ?? ""), let content = SettingsWindowController.shared.window?.contentView {
                func scrollViews(in view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap { scrollViews(in: $0) }
                }
                if let scroll = scrollViews(in: content).max(by: { $0.contentSize.height < $1.contentSize.height }) {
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
