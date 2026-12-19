/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Foundation
import AppKit
import os

class SystemOSDManager {
    private init() {}

    // Tracks the PID we most recently suspended. macOS jetsam-exits OSDUIHelper
    // when idle and launchd respawns it on the next media-key press as a fresh
    // process, so we need to re-SIGSTOP every new incarnation.
    private struct SuppressionState {
        var task: Task<Void, Never>?
        var lastSuspendedPID: Int32 = -1
        // True while suppressing the native OSD (between disable/enableSystemHUD).
        var active = false
        // True while the Mac is asleep — watcher pauses, not cancelled.
        var systemSleeping = false
        // Invalidates asynchronous enable/disable work left over from an older
        // settings state. HUD style switches update several Defaults in quick
        // succession, so those transitions must not race each other.
        var transitionGeneration: UInt64 = 0
        // Coalesces immediate suppression requests from a key event and its
        // resulting system-value notification.
        var immediateSuppressionInFlight = false
        // Set once `crashWatchdogInput` has been created.
        var crashWatchdogStarted = false
    }
    private static let suppressionState = OSAllocatedUnfairLock(initialState: SuppressionState())

    /// Call once at startup to register sleep/wake observers.
    /// Safe to call multiple times — observers are registered only once.
    private static let sleepWakeSetupOnce: Void = {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            handleSystemSleep()
        }
        nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { _ in
            handleSystemWake()
        }
    }()

    // MARK: - Sleep / Wake

    private static func handleSystemSleep() {
        // Mark as sleeping so the watcher loop exits its current poll immediately.
        suppressionState.withLock { $0.systemSleeping = true }
        // Stop the watcher task — no more pgrep spawns while sleeping.
        stopSuppressionWatcher()
    }

    private static func handleSystemWake() {
        suppressionState.withLock { $0.systemSleeping = false }
        // If suppression was still active when we went to sleep, restart the watcher.
        let active = suppressionState.withLock { $0.active }
        if active {
            // Reset the last-suspended PID so the watcher immediately re-suspends
            // the fresh OSDUIHelper that launchd may have spawned during wake.
            suppressionState.withLock { $0.lastSuspendedPID = -1 }
            startSuppressionWatcher()
        }
    }

    // MARK: - Public API

    /// Re-enables the system HUD by restarting OSDUIHelper
    public static func enableSystemHUD() {
        let generation = suppressionState.withLock { state -> UInt64 in
            state.active = false
            state.transitionGeneration &+= 1
            return state.transitionGeneration
        }
        stopSuppressionWatcher()
        Task.detached(priority: .background) {
            await enableSystemHUDAsync(generation: generation)
        }
    }
    
    private static func enableSystemHUDAsync(generation: UInt64) async {
        guard isCurrentTransition(generation, active: false) else { return }

        do {
            // First, stop any existing OSDUIHelper process
            let stopTask = Process()
            stopTask.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            stopTask.arguments = ["-9", "OSDUIHelper"]
            stopTask.standardError = Pipe() // silence "no such process" stderr
            try stopTask.run()
            stopTask.waitUntilExit()

            guard isCurrentTransition(generation, active: false) else { return }
            
            // Small delay to ensure process is fully stopped
            try await Task.sleep(nanoseconds: 200_000_000) // 200ms
            guard isCurrentTransition(generation, active: false) else { return }
            
            // Then kickstart it again to ensure it's running properly
            let kickstart = Process()
            kickstart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            kickstart.arguments = ["kickstart", "gui/\(getuid())/com.apple.OSDUIHelper"]
            try kickstart.run()
            kickstart.waitUntilExit()

            // A replacement HUD may have been selected while launchctl was
            // running. In that case the current suppression transition owns the
            // helper; stop this stale restoration immediately.
            guard isCurrentTransition(generation, active: false) else {
                suppressNativeOSDNow()
                return
            }
            
            // Additional delay to ensure service is fully started
            try await Task.sleep(nanoseconds: 300_000_000) // 300ms
            guard isCurrentTransition(generation, active: false) else { return }
            
            await MainActor.run {
                print("✅ System HUD re-enabled")
            }
        } catch {
            guard isCurrentTransition(generation, active: false) else { return }
            await MainActor.run {
                NSLog("❌ Error while trying to re-enable OSDUIHelper: \(error)")
            }
            
            // Fallback: Try to restart the service using launchctl load
            do {
                let fallbackTask = Process()
                fallbackTask.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                fallbackTask.arguments = ["load", "-w", "/System/Library/LaunchAgents/com.apple.OSDUIHelper.plist"]
                try fallbackTask.run()
                fallbackTask.waitUntilExit()

                guard isCurrentTransition(generation, active: false) else {
                    suppressNativeOSDNow()
                    return
                }
                
                await MainActor.run {
                    print("✅ System HUD re-enabled via fallback method")
                }
            } catch {
                await MainActor.run {
                    NSLog("❌ Fallback method also failed: \(error)")
                }
            }
        }
    }

    /// Synchronously resumes OSDUIHelper for app termination.
    ///
    /// `enableSystemHUD()` restarts the helper on a detached background `Task`,
    /// which never runs to completion when the process is already terminating —
    /// so a SIGSTOP-frozen OSDUIHelper stays frozen after Atoll quits, breaking
    /// every native OSD Atoll does not replace (keyboard backlight,
    /// external-display brightness, …) and leaving a stuck HUD on screen. This
    /// acts inline and blocks until it lands, guaranteeing the helper is usable
    /// before Atoll exits. Idempotent; safe to call from a termination handler.
    ///
    /// A helper that was being suppressed is killed rather than resumed.
    /// Resuming one that has been frozen for hours let it replay HUD requests
    /// queued while it was stopped and draw them with display geometry from
    /// before it froze -- the native HUD then showed up in the top-left corner
    /// of the screen, or not at all (#803). launchd starts a fresh helper on
    /// the next key press, and any HUD frozen on screen goes with the old one.
    public static func resumeOSDUIHelperForTermination() {
        let wasSuppressing = suppressionState.withLock { state -> Bool in
            let wasActive = state.active
            state.active = false
            state.transitionGeneration &+= 1
            return wasActive
        }
        // This path cleans up itself; tell the crash watchdog to stand down.
        disarmCrashWatchdog()

        // Cancel the watcher and wait for it to fully exit before resuming. A
        // bare cancel is cooperative, so an in-flight suspendOSDUIHelper() could
        // otherwise land its SIGSTOP after our SIGCONT and re-freeze the helper.
        // Bridge the async drain to this synchronous path with a bounded wait.
        if let watcher = stopSuppressionWatcher() {
            let drained = DispatchSemaphore(value: 0)
            Task { await watcher.value; drained.signal() }
            _ = drained.wait(timeout: .now() + 1.0)
        }

        let resume = Process()
        resume.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        // SIGCONT when not suppressing still undoes a stray stop from a stale
        // transition, without disturbing a helper that is working normally.
        resume.arguments = [wasSuppressing ? "-KILL" : "-CONT", "OSDUIHelper"]
        resume.standardError = Pipe() // silence "no such process" stderr
        do {
            try resume.run()
            resume.waitUntilExit()
        } catch {
            NSLog("Failed to restore OSDUIHelper on termination: \(error)")
        }
    }

    /// Disables the system HUD by stopping OSDUIHelper, and starts a
    /// background watcher that re-suspends any future incarnation launchd
    /// spawns (macOS auto-exits OSDUIHelper on idle).
    public static func disableSystemHUD() {
        // Ensure sleep/wake observers are registered.
        _ = sleepWakeSetupOnce
        _ = crashWatchdogInput
        suppressionState.withLock { $0.crashWatchdogStarted = true }
        let generation = suppressionState.withLock { state -> UInt64 in
            state.active = true
            state.transitionGeneration &+= 1
            return state.transitionGeneration
        }
        Task.detached(priority: .background) {
            await disableSystemHUDAsync(generation: generation)
        }
        startSuppressionWatcher()
    }

    /// Immediately SIGSTOPs OSDUIHelper, bypassing the 150ms watcher poll. The
    /// CoreAudio volume write wakes/respawns the helper to draw the native OSD
    /// (brightness's private APIs never do), and the watcher can lose that race.
    /// No-op unless suppression is active.
    public static func suppressNativeOSDNow() {
        let generation = suppressionState.withLock { state -> UInt64? in
            guard state.active, !state.immediateSuppressionInFlight else { return nil }
            state.immediateSuppressionInFlight = true
            return state.transitionGeneration
        }
        guard let generation else { return }

        Task.detached(priority: .userInitiated) {
            defer {
                suppressionState.withLock { $0.immediateSuppressionInFlight = false }
            }

            guard isCurrentTransition(generation, active: true) else { return }
            let currentPID = osduiHelperPID()
            if let pid = currentPID {
                let lastPID = suppressionState.withLock { $0.lastSuspendedPID }
                if pid == lastPID {
                    return
                }
            }

            guard isCurrentTransition(generation, active: true) else { return }
            // Nothing could be frozen: nothing to record, and the next
            // instance is examined afresh.
            guard await freezeOSDUIHelper(pid: currentPID) else { return }

            // If this transition went stale while the SIGSTOP was in flight,
            // hand the helper over rather than assuming it should be resumed.
            guard isCurrentTransition(generation, active: true) else {
                relinquishStaleSuspension()
                return
            }

            if let pid = osduiHelperPID() {
                suppressionState.withLock { $0.lastSuspendedPID = pid }
            }
        }
    }
    
    private static func disableSystemHUDAsync(generation: UInt64) async {
        guard isCurrentTransition(generation, active: true) else { return }

        do {
            // Freeze whatever is already running, first and synchronously.
            //
            // `launchctl kickstart -k` kills the current helper and starts a
            // live replacement — and every millisecond between the two is a
            // window where the native HUD draws. A helper that is already
            // SIGSTOPped needs no replacing; freezing it in place closes the
            // window entirely, and the watcher still catches any process macOS
            // swaps in later.
            // One that is showing a HUD is replaced by a fresh, idle one that
            // is frozen instead.
            if let existing = osduiHelperPID(), await freezeOSDUIHelper(pid: existing) {
                guard isCurrentTransition(generation, active: true) else {
                    relinquishStaleSuspension()
                    return
                }
                let frozen = osduiHelperPID() ?? existing
                suppressionState.withLock { $0.lastSuspendedPID = frozen }
                await MainActor.run {
                    print("✅ System HUD disabled (suspended running helper \(frozen))")
                }
                return
            }

            let kickstart = Process()
            kickstart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            // No helper running — ask launchd for one so there is something to
            // freeze before the next media key arrives.
            kickstart.arguments = ["kickstart", "gui/\(getuid())/com.apple.OSDUIHelper"]
            try kickstart.run()
            kickstart.waitUntilExit()

            guard isCurrentTransition(generation, active: true) else { return }

            // launchctl kickstart returns once the request is queued, not after
            // OSDUIHelper has actually forked. At cold boot the helper can take
            // a while to appear — a fixed sleep races and the SIGSTOP misses,
            // letting the native OSD render on the first volume/brightness key.
            // Poll for the PID up to ~5s, then suspend, and retry if launchd
            // respawned a fresh copy between kickstart and SIGSTOP.
            var attempts = 0
            while attempts < 3 {
                guard isCurrentTransition(generation, active: true) else { return }
                let appeared = await waitForOSDUIHelper(timeoutMillis: 5000)
                guard isCurrentTransition(generation, active: true) else { return }
                if !appeared {
                    await MainActor.run {
                        NSLog("⚠️ OSDUIHelper did not appear within timeout; retrying SIGSTOP anyway")
                    }
                }

                suspendOSDUIHelper()

                // Settle, then confirm a process is actually present (and thus
                // suspended). If none is running, launchd hasn't spawned it yet
                // or the prior STOP raced — loop and try again.
                try await Task.sleep(nanoseconds: 250_000_000) // 250ms
                guard isCurrentTransition(generation, active: true) else { return }
                if let pid = osduiHelperPID() {
                    suppressionState.withLock { $0.lastSuspendedPID = pid }
                    break
                }
                attempts += 1
            }

            if isCurrentTransition(generation, active: true) {
                await MainActor.run {
                    print("✅ System HUD disabled")
                }
            }
        } catch {
            guard isCurrentTransition(generation, active: true) else { return }
            await MainActor.run {
                NSLog("❌ Error while trying to hide OSDUIHelper: \(error)")
            }
        }
    }

    /// Polls for an OSDUIHelper process, returning true as soon as one appears
    /// or false if `timeoutMillis` elapses with no match.
    private static func waitForOSDUIHelper(timeoutMillis: Int) async -> Bool {
        let pollIntervalNanos: UInt64 = 200_000_000 // 200ms
        let maxAttempts = max(1, timeoutMillis / 200)
        for _ in 0..<maxAttempts {
            if isOSDUIHelperRunning() {
                return true
            }
            try? await Task.sleep(nanoseconds: pollIntervalNanos)
        }
        return isOSDUIHelperRunning()
    }

    private static func isCurrentTransition(_ generation: UInt64, active: Bool) -> Bool {
        suppressionState.withLock {
            $0.transitionGeneration == generation && $0.active == active
        }
    }

    /// Background loop that catches OSDUIHelper respawns. macOS exits the
    /// helper after a short idle period (JETSAM_REASON_MEMORY_IDLE_EXIT) and
    /// launchd spins up a brand-new process on the next volume/brightness
    /// keypress — that fresh PID renders the native OSD before any one-shot
    /// SIGSTOP can hit it. Polls at 150ms while catching a new PID, then backs
    /// off when the helper stays suspended（上游 #641：稳态从 ~6.7 次/秒降到 1 次/秒）.
    ///
    /// The loop exits immediately when the Mac sleeps (systemSleeping == true)
    /// and is restarted by handleSystemWake() when the machine wakes up again.
    /// This prevents the ~192,000 pgrep subprocess spawns that would otherwise
    /// accumulate over an 8-hour sleep and exhaust the process table / fd limits.
    private static func startSuppressionWatcher() {
        let newTask = Task.detached(priority: .background) {
            var stableChecks = 0
            while !Task.isCancelled {
                // Pause the watcher entirely while the system is asleep.
                // handleSystemWake() will cancel this task and spawn a fresh one.
                let sleeping = suppressionState.withLock { $0.systemSleeping }
                if sleeping {
                    // Sleep in larger chunks so we respond to cancellation promptly.
                    try? await Task.sleep(nanoseconds: 1_000_000_000) // 1s
                    continue
                }

                let currentPID = osduiHelperPID()
                let lastPID = suppressionState.withLock { $0.lastSuspendedPID }

                if let pid = currentPID, pid != lastPID {
                    if await freezeOSDUIHelper(pid: pid) {
                        let frozen = osduiHelperPID() ?? pid
                        suppressionState.withLock { $0.lastSuspendedPID = frozen }
                    }
                    stableChecks = 0
                    try? await Task.sleep(nanoseconds: 150_000_000) // 150ms
                    continue
                }

                stableChecks += 1
                let intervalNs: UInt64
                if currentPID == nil {
                    intervalNs = 1_000_000_000 // 1s — helper not running
                } else if stableChecks < 5 {
                    intervalNs = 150_000_000 // 150ms — confirm suspend stuck
                } else if stableChecks < 20 {
                    intervalNs = 500_000_000 // 500ms
                } else {
                    intervalNs = 1_000_000_000 // 1s — steady state
                }
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }

        let previous = suppressionState.withLock { state -> Task<Void, Never>? in
            let prior = state.task
            state.task = newTask
            return prior
        }
        previous?.cancel()
    }

    /// Cancels the suppression watcher. Returns the cancelled task so callers
    /// that must not race it (e.g. termination) can wait for it to fully exit.
    @discardableResult
    private static func stopSuppressionWatcher() -> Task<Void, Never>? {
        let previous = suppressionState.withLock { state -> Task<Void, Never>? in
            let prior = state.task
            state.task = nil
            state.lastSuspendedPID = -1
            return prior
        }
        previous?.cancel()
        return previous
    }

    /// Returns the newest OSDUIHelper PID, or nil if none.
    ///
    /// 演进史：pgrep 子进程（150ms 一次 fork+exec ≈ 10ms CPU）→ 进程内
    /// proc_listpids + 逐 pid proc_pidpath（全表重量级调用）→ 逐 pid
    /// proc_pidinfo 预筛。现改为 sysctl(KERN_PROC_ALL) 一次批量取全表
    /// kinfo_proc（1 次系统调用），字节级比较 p_comm 匹配后取最大 pid
    /// （= 最新进程，同 pgrep -n 语义，不依赖返回顺序），命中才用
    /// proc_pidpath 验证完整路径防同名误杀；验证失败的匹配继续尝试更旧
    /// 者，与逐 pid 扫描行为一致。
    /// 注意 Swift 侧实现陷阱（实测崩溃/变慢过）：p_comm 是 16 字节定长
    /// 数组且内核不保证 NUL 结尾——禁止 String(cString:)（无终止符直接
    /// trap）；也不得每次调用新建 [kinfo_proc] 数组（~1100 进程 ≈ 780KB
    /// 零填 + 拷贝，稳态每 150ms 一次反而比逐 pid 查询更贵）——复用
    /// 缓冲 + 字节比较后单次 ≈ 0.2ms。
    private static let osdNameBytes: [UInt8] = Array("OSDUIHelper".utf8)
    private static let procTableLock = NSLock()
    private static var procTable: UnsafeMutablePointer<kinfo_proc>?
    private static var procTableCapacity = 0

    private static func osduiHelperPID() -> Int32? {
        procTableLock.lock()
        defer { procTableLock.unlock() }

        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        let count = size / MemoryLayout<kinfo_proc>.stride
        if procTable == nil || procTableCapacity < count {
            procTable?.deallocate()
            procTable = UnsafeMutablePointer<kinfo_proc>.allocate(capacity: count)
            procTableCapacity = count
        }
        guard let buffer = procTable,
              sysctl(&mib, 3, buffer, &size, nil, 0) == 0
        else { return nil }
        let actual = size / MemoryLayout<kinfo_proc>.stride
        let nameLen = osdNameBytes.count

        var newestMatch: Int32 = 0
        for index in 0..<actual {
            // 字节级精确匹配（闭包内完成，无分配、无逃逸）：全名字节相等
            // 且其后一位为 NUL——防 "OSDUIHelperX" 类前缀误匹配；名字恰
            // 占满 16 字节无 NUL 的情况也不等于目标名，天然排除
            let matched = withUnsafeBytes(of: buffer[index].kp_proc.p_comm) { raw in
                guard raw.count > nameLen else { return false }
                for i in 0..<nameLen where raw[i] != osdNameBytes[i] { return false }
                return raw[nameLen] == 0
            }
            if matched {
                newestMatch = max(newestMatch, buffer[index].kp_proc.p_pid)
            }
        }
        guard newestMatch > 0 else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(newestMatch, &path, UInt32(MAXPATHLEN)) > 0,
              String(cString: path).hasSuffix("/OSDUIHelper.app/Contents/MacOS/OSDUIHelper")
        else { return nil }
        return newestMatch
    }

    /// Freezes the helper, replacing it first if it is showing a HUD at this moment.
    ///
    /// SIGSTOP freezes the helper's windows exactly as they are, so a helper
    /// caught mid-display -- a key that reached macOS before the tap, a HUD
    /// drawn on the lock screen just before unlocking, a respawn the watcher
    /// had not caught yet -- left its HUD stuck on the desktop for as long as
    /// suppression lasted (#593). Such a helper is killed instead, taking its
    /// window with it. Killing alone left no helper at all, so launchd spawned
    /// a live one on the next key press that drew the native HUD next to
    /// Atoll's, was killed again, and so on for every key burst. A fresh,
    /// idle replacement is therefore started and frozen right away, as
    /// `disableSystemHUDAsync` does. An idle helper owns no windows at all, so
    /// the check only costs a window list when a new helper is about to be
    /// frozen. Returns true when a helper was left frozen.
    @discardableResult
    private static func freezeOSDUIHelper(pid: Int32?) async -> Bool {
        guard let pid, isShowingHUD(pid: pid) else {
            suspendOSDUIHelper()
            return true
        }

        var showingPID = pid
        for _ in 0..<2 {
            guard killOSDUIHelper() else { break }
            guard let replacement = await startReplacementHelper(excluding: showingPID) else { return false }
            if isShowingHUD(pid: replacement) {
                showingPID = replacement
                continue
            }
            // Suppression may have ended while the replacement was starting;
            // never leave the native HUD frozen once Atoll stops drawing its own.
            guard suppressionState.withLock({ $0.active }) else { return false }
            suspendOSDUIHelper()
            guard suppressionState.withLock({ $0.active }) else {
                resumeOSDUIHelperProcess()
                return false
            }
            return true
        }
        return false
    }

    private static func killOSDUIHelper() -> Bool {
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        kill.arguments = ["-KILL", "OSDUIHelper"]
        kill.standardError = Pipe()
        do {
            try kill.run()
            kill.waitUntilExit()
            return true
        } catch {
            NSLog("Failed to kill OSDUIHelper showing a HUD: \(error)")
            return false
        }
    }

    /// Asks launchd for a new helper and returns its PID once it is running,
    /// or nil if none appears within ~2s or suppression ends meanwhile.
    private static func startReplacementHelper(excluding oldPID: Int32) async -> Int32? {
        let kickstart = Process()
        kickstart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        kickstart.arguments = ["kickstart", "gui/\(getuid())/com.apple.OSDUIHelper"]
        kickstart.standardError = Pipe()
        do {
            try kickstart.run()
            kickstart.waitUntilExit()
        } catch {
            NSLog("Failed to restart OSDUIHelper: \(error)")
            return nil
        }
        for _ in 0..<20 {
            guard suppressionState.withLock({ $0.active }) else { return nil }
            if let pid = osduiHelperPID(), pid != oldPID {
                return pid
            }
            try? await Task.sleep(nanoseconds: 100_000_000) // 100ms
        }
        return nil
    }

    private static func isShowingHUD(pid: Int32) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return windows.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid else { return false }
            return ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0
        }
    }

    /// Sends SIGSTOP to all OSDUIHelper processes. Idempotent.
    private static func suspendOSDUIHelper() {
        let stop = Process()
        stop.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        stop.arguments = ["-STOP", "OSDUIHelper"]
        stop.standardError = Pipe() // silence "no such process" stderr
        do {
            try stop.run()
            stop.waitUntilExit()
        } catch {
            NSLog("Suppression watcher: failed to SIGSTOP OSDUIHelper: \(error)")
        }
    }

    /// Undoes a SIGSTOP this transition just issued, having discovered it is
    /// stale.
    ///
    /// A failed `isCurrentTransition(_, active: true)` means one of two very
    /// different things: suppression was cancelled, or a *newer* suppression
    /// transition took ownership. Only the first calls for SIGCONT. Resuming in
    /// the second case hands the native HUD back while suppression is still
    /// active, and the watcher will not undo it — the helper's PID already
    /// matches `lastSuspendedPID`, so it is skipped as already handled. Clear
    /// that PID instead, so the watcher re-examines the helper on its next poll.
    private static func relinquishStaleSuspension() {
        let supersededBySuppression = suppressionState.withLock { state -> Bool in
            guard state.active else { return false }
            state.lastSuspendedPID = -1
            return true
        }
        guard !supersededBySuppression else { return }
        resumeOSDUIHelperProcess()
    }

    private static func resumeOSDUIHelperProcess() {
        let resume = Process()
        resume.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        resume.arguments = ["-CONT", "OSDUIHelper"]
        resume.standardError = Pipe()
        do {
            try resume.run()
            resume.waitUntilExit()
        } catch {
            NSLog("Failed to resume OSDUIHelper after stale suppression: \(error)")
        }
    }

    // MARK: - Crash watchdog

    /// Write end of a pipe whose read end is the stdin of a tiny `/bin/sh`
    /// child, created the first time suppression starts.
    ///
    /// The termination handler only runs on a normal quit. If Atoll crashes,
    /// is force quit or is killed, OSDUIHelper stayed SIGSTOPped and the
    /// native HUD was dead -- or frozen on screen -- until the next login
    /// (#908). The kernel closes this write end however the process ends; the
    /// child, blocked in `read` at no cost, then sees EOF and kills the helper
    /// so launchd starts a fresh one on the next key press. A normal quit
    /// writes `q` first, and the child exits without touching anything.
    private static let crashWatchdogInput: FileHandle? = {
        let pipe = Pipe()
        let writeFD = pipe.fileHandleForWriting.fileDescriptor
        // Keep the write end out of every child process, the watchdog
        // included, or EOF would never arrive; and never let a write to a
        // vanished watchdog raise SIGPIPE in this process.
        _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)

        let watchdog = Process()
        watchdog.executableURL = URL(fileURLWithPath: "/bin/sh")
        watchdog.arguments = [
            "-c",
            "trap '' HUP INT TERM; read -r line; [ \"$line\" = q ] || /usr/bin/killall -9 OSDUIHelper"
        ]
        watchdog.standardInput = pipe
        watchdog.standardOutput = FileHandle.nullDevice
        watchdog.standardError = FileHandle.nullDevice
        do {
            try watchdog.run()
        } catch {
            NSLog("⚠️ Could not start the OSDUIHelper crash watchdog: \(error)")
            return nil
        }
        return pipe.fileHandleForWriting
    }()

    private static func disarmCrashWatchdog() {
        // Only if it was ever started; this must not spawn it at quit.
        guard suppressionState.withLock({ $0.crashWatchdogStarted }) else { return }
        try? crashWatchdogInput?.write(contentsOf: Data("q\n".utf8))
    }

    /// Check if OSDUIHelper is currently running
    /// （上游 #767：不再 fork pgrep——osduiHelperPID 直接问内核）
    public static func isOSDUIHelperRunning() -> Bool {
        osduiHelperPID() != nil
    }
    
    /// Async version of status checking to avoid main thread blocking
    public static func isOSDUIHelperRunningAsync() async -> Bool {
        return await withCheckedContinuation { continuation in
            Task.detached(priority: .background) {
                let result = isOSDUIHelperRunning()
                continuation.resume(returning: result)
            }
        }
    }
}
