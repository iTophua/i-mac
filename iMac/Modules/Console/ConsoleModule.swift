import AppKit
import SwiftUI

import AppKit
import SwiftUI

/// 主控制台窗口的当前页与透镜定位请求。模块持有、跨视图重建存活
/// （命令定位写这里，视图跟着走）
@MainActor
final class ConsoleRouter: ObservableObject {
    struct LensRequest: Equatable {
        let id = UUID()
        let url: URL
    }

    @Published var page: ConsoleView.Page = .dashboard
    /// 「用磁盘可视化查看」带来的目录；空间透镜出现时消费
    @Published var lensRequest: LensRequest?
}

/// 主控制台模块：侧栏导航主窗口（仪表盘/智能扫描/卸载器/磁盘可视化）。
/// 窗口打开期间 Dock 显示（DockPolicyManager 计数）。
@MainActor
final class ConsoleModule: NSObject, AppModule {
    static let shared = ConsoleModule()

    let id = "console"
    let displayName = "主控制台"
    let symbolName = "square.layout.3x3"

    private var window: NSWindow?
    /// 窗口可见期间是否已计入 Dock 引用计数（重复打开不重复计数）
    private var dockCounted = false
    /// 窗口可见期间是否持有采样消费者（仪表盘要 2s 高频数据）
    private var collectorCounted = false
    private let router = ConsoleRouter()

    private override init() {
        super.init()
    }

    func activate() {
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "console.open",
                title: "打开主控制台",
                subtitle: "仪表盘 · 智能扫描 · 卸载器 · 磁盘可视化",
                symbolName: "square.layout.3x3",
                keywords: ["console", "zkzt", "控制台", "dashboard", "uninstall", "卸载", "lens"]
            ) { [weak self] in
                self?.openConsole()
            }
        )
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://console-debugclose / console-debugstate
        for (id, title, action) in [
            ("console.debugclose", "主控制台自检·关窗", { [weak self] in self?.window?.close() }),
            ("console.debugstate", "主控制台自检·状态", { [weak self] in self?.debugLogState() }),
        ] {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: id,
                    title: title,
                    subtitle: "主控制台 · 开发自测",
                    symbolName: "square.layout.3x3",
                    keywords: ["debug", "控制台自检"]
                ) { action() }
            )
        }
        #endif
    }

    func deactivate() {
        window?.close()
        CommandRegistry.shared.unregister(id: "console.open")
        #if DEBUG
        CommandRegistry.shared.unregister(id: "console.debugclose")
        CommandRegistry.shared.unregister(id: "console.debugstate")
        #endif
    }

    #if DEBUG
    /// -console.debugStateLog <路径> 指定文件时同时追加到文件
    private func debugLogState() {
        let frame = window.map { "\(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "-"
        let line = "[console-debug] page=\(router.page.rawValue) visible=\((window?.isVisible ?? false) ? 1 : 0) frame=\(frame) dockCounted=\(dockCounted ? 1 : 0) collectorCounted=\(collectorCounted ? 1 : 0) policy=\(NSApp.activationPolicy().rawValue) appActive=\(NSApp.isActive ? 1 : 0) windows=\(NSApp.windows.count)"
        NSLog("[iMac]%@", line)
        if let path = UserDefaults.standard.string(forKey: "console.debugStateLog"),
           let data = (Date().formatted(date: .omitted, time: .standard) + " " + line + "\n").data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(data)
                handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: path, contents: data)
            }
        }
    }
    #endif

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(
            title: "打开主控制台…",
            action: #selector(openConsoleFromMenu),
            keyEquivalent: ""
        )
        item.target = self
        return [item]
    }

    // MARK: - 窗口

    @objc private func openConsoleFromMenu() {
        openConsole()
    }

    func openConsole() {
        openConsole(page: .dashboard, lensRoot: nil)
    }

    /// 定位打开：page 指定侧栏页；lensRoot 指定空间透镜要扫描的目录
    ///（清理中心大文件"用磁盘可视化查看"入口用）
    func openConsole(page: ConsoleView.Page, lensRoot: URL?) {
        if window == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 980, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "iMac 控制台"
            window.contentView = NSHostingView(rootView: ConsoleView(router: router))
            window.setFrameAutosaveName("iMacConsoleWindow")
            window.delegate = self
            window.isReleasedWhenClosed = false
            self.window = window
        }
        // 定位写进路由，视图跟着切——不重建根视图，各页的结果与滚动位置都还在
        router.page = page
        if let lensRoot {
            router.lensRequest = ConsoleRouter.LensRequest(url: lensRoot)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if !dockCounted {
            DockPolicyManager.shared.push()
            dockCounted = true
        }
        if !collectorCounted {
            MetricsCollector.shared.addConsumer()
            collectorCounted = true
        }
    }
}

// MARK: - 窗口关闭 → Dock 计数 / 采样消费者归还
// 仪表盘的 onDisappear 在窗口关闭时不会触发，采样的启停挂在这里按窗口配对

extension ConsoleModule: NSWindowDelegate {
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            if dockCounted {
                DockPolicyManager.shared.pop()
                dockCounted = false
            }
            if collectorCounted {
                MetricsCollector.shared.removeConsumer()
                collectorCounted = false
            }
        }
    }
}
