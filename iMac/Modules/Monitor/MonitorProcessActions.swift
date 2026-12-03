import AppKit
import Darwin

/// 监控中心里对进程的操作：退出 / 强制退出 / 在 Finder 中显示。
///
/// 只动**当前用户**的进程：root 进程 kill 也是 EPERM，系统守护进程被 TERM
/// 会导致注销 / 系统异常——行业工具同样不允许直接杀系统进程。iMac 自己的
/// 进程组不给退出：绕过退出流程，历史来不及落盘。应用走 NSRunningApplication
/// 的温和退出（可以弹保存框、也可以拒绝），后台进程才发信号，且先确认
@MainActor
enum MonitorProcessActions {
    enum QuitAccess {
        /// 应用：温和退出
        case app
        /// 当前用户的后台进程：确认后发 TERM
        case userProcess
        /// 不提供退出：iMac 自己，或别的用户的进程
        case unavailable
    }

    static func quitAccess(for entry: ProcessEntry) -> QuitAccess {
        if entry.bundlePath == Bundle.main.bundlePath || entry.pids.contains(getpid()) {
            return .unavailable
        }
        guard let main = entry.pids.first, let uid = uid(of: main) else { return .unavailable }
        guard uid == getuid() else { return .unavailable }
        return entry.isApp ? .app : .userProcess
    }

    static func quit(_ entry: ProcessEntry) {
        let access = quitAccess(for: entry)
        let pids = livePIDs(for: entry)
        guard !pids.isEmpty, access != .unavailable else { return }
        switch access {
        case .app:
            for pid in pids {
                NSRunningApplication(processIdentifier: pid)?.terminate()
            }
        case .userProcess:
            guard confirm(
                title: "退出「\(entry.name)」？",
                message: "这是一个后台进程，退出后相关功能可能暂时不可用，系统通常会自动重新启动它。",
                button: "退出",
                destructive: false
            ) else { return }
            for pid in pids { kill(pid, SIGTERM) }
        case .unavailable:
            break
        }
    }

    static func forceQuit(_ entry: ProcessEntry) {
        guard quitAccess(for: entry) != .unavailable else { return }
        let pids = livePIDs(for: entry)
        guard !pids.isEmpty else { return }
        guard confirm(
            title: "强制退出「\(entry.name)」？",
            message: "进程不会有机会保存未存储的更改。",
            button: "强制退出",
            destructive: true
        ) else { return }
        for pid in pids { kill(pid, SIGKILL) }
    }

    static func revealInFinder(_ entry: ProcessEntry) {
        let path = entry.bundlePath ?? entry.executablePath
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - pid 核对

    /// 组里还在、而且确实是这个程序的 pid。pid 会被复用，发信号前按可执行
    /// 路径核对一遍：同一路径，或同一 .app 包内，或（品牌归并的组）可执行名
    /// 互为词边界前缀——与采样时的归并规则一致
    static func livePIDs(for entry: ProcessEntry) -> [Int32] {
        let anchor = entry.executablePath
        let bundlePrefix = entry.bundlePath.map { $0 + "/" }
        let anchorName = anchor.split(separator: "/").last.map(String.init) ?? anchor
        return entry.pids.filter { pid in
            guard let path = executablePath(of: pid) else { return false }
            if path == anchor || bundlePrefix.map({ path.hasPrefix($0) }) == true { return true }
            let name = path.split(separator: "/").last.map(String.init) ?? path
            return Self.sameBrand(anchorName, name)
        }
    }

    /// 走 proc_pidpath 而不是 proc_pidinfo(PROC_PIDPATHINFO)：后者在这台
    /// 系统（macOS 27.2.1）上对任何 pid 都返回 EPERM，核对等于永远不通过
    nonisolated static func executablePath(of pid: Int32) -> String? {
        // 4 × MAXPATHLEN（PROC_PIDPATHINFO_MAXSIZE 是 C 宏，Swift 里直接写出来）
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// 与 MetricsCollector.brandTokenMerge 相同的规范化 + 词边界前缀判定
    nonisolated static func sameBrand(_ lhs: String, _ rhs: String) -> Bool {
        func normalize(_ name: String) -> String {
            let mapped = name.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : "-" }
            return String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        let a = normalize(lhs)
        let b = normalize(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        return long == short || long.hasPrefix(short + "-")
    }

    nonisolated private static func uid(of pid: Int32) -> uid_t? {
        var info = proc_bsdinfo()
        let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size > 0 else { return nil }
        return info.pbi_uid
    }

    private static func confirm(title: String, message: String, button: String, destructive: Bool) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "取消")
        if destructive {
            alert.buttons[0].hasDestructiveAction = true
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
