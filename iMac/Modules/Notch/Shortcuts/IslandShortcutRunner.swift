import Defaults
import Foundation

extension Defaults.Keys {
    /// 主页「快捷指令」组件上两行放哪两个快捷指令的名字（固定两个槽位，空串 = 未选择）
    static let islandShortcutNames = Key<[String]>("islandShortcutNames", default: ["", ""])
}

/// 快捷指令的读取与运行（对标 NookX 的快捷指令组件）：走系统的 `/usr/bin/shortcuts` 命令行。
/// 主页卡片上最多放两个，点一下就运行，结果显示在刘海下方（统一通知的胶囊）
@MainActor
final class IslandShortcutRunner: ObservableObject {
    static let shared = IslandShortcutRunner()

    /// `shortcuts list` 读到的名字
    @Published private(set) var available: [String] = []
    /// 正在运行的那几个（卡片上显示小菊花）
    @Published private(set) var runningNames: Set<String> = []
    /// 列表读过没有（设置页据此说「正在读取」）
    @Published private(set) var hasRefreshed = false
    /// 上一次读列表失败了（命令跑不起来 / 退出码不是 0）：列表保留上次读到的，设置页多一句说明
    @Published private(set) var loadFailed = false

    private var lastRefreshed: Date?
    private var isRefreshing = false

    /// 读列表最多等这么久；快捷指令本身可能跑得久，给 5 分钟
    private nonisolated static let listTimeout: TimeInterval = 15
    private nonisolated static let runTimeout: TimeInterval = 300

    private nonisolated static let executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")

    /// 读一遍系统里的快捷指令（一分钟内读过就不再问）。`force` 是设置页的「刷新」
    func refresh(force: Bool = false) {
        let now = Date()
        if !force, lastRefreshed != nil, now.timeIntervalSince(lastRefreshed!) < 60 { return }
        if isRefreshing { return }
        isRefreshing = true
        let executable = Self.executableURL
        Task.detached(priority: .utility) { [weak self] in
            let names = Self.listShortcuts(executable: executable)
            await MainActor.run {
                guard let self else { return }
                self.isRefreshing = false
                self.hasRefreshed = true
                if let names {
                    self.loadFailed = false
                    self.lastRefreshed = Date()
                    if self.available != names { self.available = names }
                } else {
                    // 读失败：不盖掉上次读到的列表，也不记「刚读过」，下次进来还能再试
                    self.loadFailed = true
                }
            }
        }
    }

    func isRunning(_ name: String) -> Bool { runningNames.contains(name) }

    /// 运行一个快捷指令：跑完（成功 / 失败 / 超时）往统一通知里发一条胶囊
    func run(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !runningNames.contains(trimmed) else { return }
        runningNames.insert(trimmed)
        let executable = Self.executableURL
        Task.detached(priority: .userInitiated) {
            let success = Self.runShortcut(executable: executable, name: trimmed)
            await MainActor.run { [weak self] in
                self?.runningNames.remove(trimmed)
                self?.announce(name: trimmed, success: success)
            }
        }
    }

    private func announce(name: String, success: Bool) {
        let notification = IslandNotification(
            category: .system,
            title: success ? "快捷指令已完成" : "快捷指令运行失败",
            body: "「\(name)」",
            symbolName: "bolt.fill",
            presentation: .capsule,
            sound: IslandNotification.Sound.none
        )
        _ = IslandNotificationCenter.shared.post(notification)
    }

    // MARK: 子进程

    nonisolated private static func listShortcuts(executable: URL) -> [String]? {
        guard let data = runProcess(executable: executable, arguments: ["list"], timeout: listTimeout) else { return nil }
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    nonisolated private static func runShortcut(executable: URL, name: String) -> Bool {
        runProcess(executable: executable, arguments: ["run", name], timeout: runTimeout) != nil
    }

    /// 跑一个子进程把它的标准输出读回来；退出码不是 0 或超时算失败（返回 nil）。
    /// 超时会把子进程掐掉：快捷指令弹了输入框会一直等着
    nonisolated private static func runProcess(executable: URL, arguments: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        if process.isRunning {
            if exited.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                _ = exited.wait(timeout: .now() + 2)
                // 不管掐没掐死都算失败；没退的话也不能去读 terminationStatus（会抛异常）
                return nil
            }
        }
        let handle = output.fileHandleForReading
        var data = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        return process.terminationStatus == 0 ? data : nil
    }
}
