//
//  MenuBarItemServiceConnection.swift
//  Project: Thaw
//
//  Copyright (Ice) © 2023–2025 Jordan Baird
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import os.lock
import XPC

// MARK: - MenuBarItemService.Connection

extension MenuBarItemService {
    /// A connection to the `MenuBarItemService` XPC service.
    final class Connection: Sendable {
        /// The shared connection.
        static let shared = Connection()

        /// The connection's underlying session.
        private let session: Session

        /// The connection's diagnostic logger.
        private let diagLog: DiagLog

        /// Creates a new connection.
        private init() {
            let queue = DispatchQueue.targetingGlobal(
                label: "MenuBarItemService.Connection.queue",
                qos: .userInteractive,
                attributes: .concurrent
            )
            let diagLog = DiagLog(category: "MenuBarItemService.Connection")
            self.session = Session(queue: queue, diagLog: diagLog)
            self.diagLog = diagLog
        }

        /// Starts the connection.
        func start() async {
            diagLog.debug("Starting MenuBarItemService connection")

            // If the main app already has a diagnostic log file open,
            // hand its path to the XPC service so both processes append
            // to the same file. Sent before the start request so the
            // XPC service is logging to disk by the time it handles any
            // subsequent traffic. When file logging is off in the main
            // app currentLogFile is nil and the XPC service simply logs
            // to OSLog only, matching the prior release-build behaviour.
            if let logFile = DiagnosticLogger.shared.currentLogFile {
                let response = await session.sendAsync(request: .configureLogging(filePath: logFile.path))
                if response == nil {
                    diagLog.error("configureLogging request returned nil")
                } else if case .configureLogging = response {
                    // success
                } else {
                    diagLog.error("configureLogging request returned invalid response \(String(describing: response))")
                }
            }

            let response = await session.sendAsync(request: .start)
            guard let response else {
                diagLog.error("Start request returned nil")
                return
            }
            if case .start = response {
                // success
            } else {
                diagLog.error("Start request returned invalid response \(String(describing: response))")
            }
        }

        /// Returns the source process identifiers for the given windows in a
        /// single batch XPC request, avoiding concurrent thread explosion
        /// in the XPC service.
        func sourcePIDs(for windows: [WindowInfo]) async -> [pid_t?] {
            let response = await session.sendAsync(request: .sourcePIDs(windows))
            guard let response else {
                diagLog.error("Source PIDs batch request returned nil")
                // iMac 层回退：XPC helper（Thaw 独立 target）未随 app 打包，
                // 服务缺失时改在进程内解析源 PID，否则布局编辑器等依赖
                // 源 PID 的路径拿不到任何图标。
                return await Self.resolveSourcePIDsInProcess(for: windows)
            }
            if case let .sourcePIDs(pids) = response {
                return pids
            } else {
                diagLog.error("Source PIDs batch request returned invalid response \(String(describing: response))")
                return await Self.resolveSourcePIDsInProcess(for: windows)
            }
        }

        /// 进程内解析缓存（上游 SourcePIDCache 的简化版）。
        /// sourcePIDs 每个枚举周期都会调用，AX 快照（≤500ms）只允许在
        /// 缓存未命中时发生；解析失败的窗口 30s 内不重试。
        nonisolated private enum InProcessCache {
            static let resolved = OSAllocatedUnfairLock<[CGWindowID: pid_t]>(initialState: [:])
            static let axFailedAt = OSAllocatedUnfairLock<[CGWindowID: Date]>(initialState: [:])
            static let axRetryInterval: TimeInterval = 30
        }

        /// 进程内源 PID 解析（XPC helper 未随包时的回退）。
        /// 镜像上游 MenuBarItemService/SourcePIDCache 的语义：
        /// 1. CC 托管的泛型 Item-N 槽位绝不记到 Control Center 头上——
        ///    那会让 isTransientControlCenterItem 为真，条目被当成临时
        ///    Live Activity 从布局缓存里过滤掉，且 identity 退化为不可
        ///    拖拽的占位符。改为 AX 空间关联（CC 的 AX 子项携带真实应用
        ///    的 bundle ID 标识）解析归属。
        /// 2. 窗口标题即运行中应用的 bundle ID → 直接归属（exact-title）。
        /// 3. 其余取 CG owner PID。
        /// 4. AX 仍解析不出的泛型图标走 MarkerPairResolver 宽度配对兜底。
        nonisolated private static func resolveSourcePIDsInProcess(for windows: [WindowInfo]) async -> [pid_t?] {
            let ccBundleID = "com.apple.controlcenter"
            let ownBundleID = Bundle.main.bundleIdentifier ?? "com.itophua.imac"

            let allInfo = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
            var pidByWindowID = [CGWindowID: pid_t]()
            var markerInputs = [(windowID: CGWindowID, title: String?, size: CGSize, owningPID: pid_t?)]()
            for entry in allInfo {
                guard
                    let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
                    let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                    (entry[kCGWindowLayer as String] as? Int) == 25
                else { continue }
                pidByWindowID[windowID] = pid
                let boundsDict = entry[kCGWindowBounds as String] as? [String: Any]
                let width = CGFloat((boundsDict?["Width"] as? NSNumber)?.doubleValue ?? 0)
                markerInputs.append((
                    windowID: windowID,
                    title: entry[kCGWindowName as String] as? String,
                    size: CGSize(width: width, height: 0),
                    owningPID: pid
                ))
            }

            var result = [pid_t?](repeating: nil, count: windows.count)
            var needsAXResolution = false
            for (index, window) in windows.enumerated() {
                if let cached = InProcessCache.resolved.withLock({ $0[window.windowID] }) {
                    result[index] = cached
                    continue
                }
                let ownerBundle = NSRunningApplication(processIdentifier: window.ownerPID)?.bundleIdentifier
                if MarkerPairResolver.isCCHostedGenericSlot(
                    appBundleID: ownerBundle,
                    windowTitle: window.title,
                    ccBundleID: ccBundleID
                ) {
                    // 留给 AX 空间关联 / marker 配对；30s 内失败过的不再重试 AX
                    let failedRecently = InProcessCache.axFailedAt.withLock { dict in
                        guard let at = dict[window.windowID] else { return false }
                        return Date().timeIntervalSince(at) < InProcessCache.axRetryInterval
                    }
                    if !failedRecently {
                        needsAXResolution = true
                    }
                    continue
                }
                if let title = window.title,
                   let pid = NSRunningApplication.runningApplications(withBundleIdentifier: title).first?.processIdentifier {
                    result[index] = pid
                    InProcessCache.resolved.withLock { $0[window.windowID] = pid }
                    continue
                }
                let pid = pidByWindowID[window.windowID] ?? window.ownerPID
                result[index] = pid
                InProcessCache.resolved.withLock { $0[window.windowID] = pid }
            }

            // AX 空间关联：CC/SystemUIServer 的 extras 菜单栏 AX 子项带
            /// 真实应用的 bundle ID（上游 XPC 服务的 spatial pass）
            if needsAXResolution {
                let snapshot: [AXIdentityCatalog.AXItemIdentity] = await MainActor.run {
                    let hosts = ["com.apple.controlcenter", "com.apple.systemuiserver"]
                        .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
                    guard !hosts.isEmpty else { return [] }
                    return AXIdentityCatalog.snapshot(hosts: hosts)
                }
                let hostBundleIDs: Set<String> = ["com.apple.controlcenter", "com.apple.systemuiserver"]
                for (index, window) in windows.enumerated() where result[index] == nil {
                    guard let identity = AXIdentityCatalog.identity(for: window.bounds, in: snapshot),
                          let bundleID = UnresolvedPlaceholderAlias.appBundleID(
                              from: identity,
                              excluding: hostBundleIDs,
                              thawBundleID: ownBundleID
                          ),
                          let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
                    else {
                        InProcessCache.axFailedAt.withLock { $0[window.windowID] = Date() }
                        continue
                    }
                    result[index] = pid
                    InProcessCache.resolved.withLock { $0[window.windowID] = pid }
                    InProcessCache.axFailedAt.withLock { $0.removeValue(forKey: window.windowID) }
                }
            }

            // Marker 配对兜底（宽度唯一双向匹配；bundle-ID 命名的 marker 窗口
            // 可能在另一台显示器上，故扫全量 layer-25 窗口）
            let unresolved = windows.enumerated().compactMap { index, window -> (Int, MarkerPairResolver.UnresolvedIcon)? in
                guard result[index] == nil else { return nil }
                return (index, MarkerPairResolver.UnresolvedIcon(
                    windowID: window.windowID,
                    title: window.title,
                    size: window.bounds.size
                ))
            }
            guard !unresolved.isEmpty else { return result }

            let markers = MarkerPairResolver.extractMarkers(
                from: markerInputs,
                thawControlItemPrefix: "Thaw.ControlItem.",
                thawBundleID: ownBundleID
            )
            let resolutions = MarkerPairResolver.resolve(
                unresolvedIcons: unresolved.map { $0.1 },
                markers: markers,
                thawBundleID: ownBundleID,
                ccBundleID: ccBundleID,
                pidToBundleID: { pid in NSRunningApplication(processIdentifier: pid)?.bundleIdentifier },
                bundleIDToPID: { bundleID in
                    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
                }
            )
            guard !resolutions.isEmpty else { return result }
            let pidByIcon = [CGWindowID: pid_t](
                resolutions.map { ($0.iconWindowID, $0.resolvedPID) },
                uniquingKeysWith: { first, _ in first }
            )
            for (index, window) in windows.enumerated() where result[index] == nil {
                if let pid = pidByIcon[window.windowID] {
                    result[index] = pid
                    InProcessCache.resolved.withLock { $0[window.windowID] = pid }
                }
            }
            return result
        }
    }
}

// MARK: - MenuBarItemService.Session

extension MenuBarItemService {
    /// A wrapper around an XPC session.
    private final nonisolated class Session: Sendable {
        /// A session's underlying storage.
        ///
        /// Self-locking: every access to the stored session, including the
        /// invalidation fired by the XPC cancellation handler on an
        /// arbitrary thread, goes through `sessionLock`. The cancellation
        /// handler previously wrote `session = nil` outside the lock that
        /// guarded every other access, racing `getSession`, and a stale
        /// handler could nil out a newer session created after the one it
        /// belonged to.
        private final nonisolated class Storage: @unchecked Sendable {
            private let name = MenuBarItemService.name
            private let sessionLock = OSAllocatedUnfairLock<XPCSession?>(initialState: nil)
            private let queue: DispatchQueue
            private let diagLog: DiagLog

            /// iMac 内嵌版熔断：XPC 服务未随 app 打包，mach lookup 永远失败
            /// （上游发行版服务总在）。不熔断的话每个枚举周期（~0.5s）都做
            /// 一次注定失败的连接尝试 + 两条错误日志，既刷日志也在启动恢复
            /// 抢主线程时添乱。连续失败达阈值后停试一段时间，期间调用方
            /// 直接走进程内回退。
            private let failureLock = OSAllocatedUnfairLock<(count: Int, retryAfter: ContinuousClock.Instant?)>(initialState: (0, nil))
            private static let breakerThreshold = 5
            private static let breakerDuration: Duration = .seconds(600)

            init(queue: DispatchQueue, diagLog: DiagLog) {
                self.queue = queue
                self.diagLog = diagLog
            }

            /// 熔断是否生效（生效期静默返回 nil，不打日志——调用方有回退）。
            func isInBreaker() -> Bool {
                failureLock.withLock { state in
                    guard let retryAfter = state.retryAfter else { return false }
                    if ContinuousClock.now >= retryAfter {
                        state.retryAfter = nil
                        return false
                    }
                    return true
                }
            }

            /// 记录一次连接失败；返回 true 表示本次失败恰好触发熔断。
            func recordConnectionFailure() -> Bool {
                failureLock.withLock { state in
                    state.count += 1
                    guard state.count >= Self.breakerThreshold, state.retryAfter == nil else {
                        return false
                    }
                    state.retryAfter = ContinuousClock.now.advanced(by: Self.breakerDuration)
                    return true
                }
            }

            func resetFailureBreaker() {
                failureLock.withLock { $0.count = 0 }
            }

            func getSession() throws -> XPCSession {
                try sessionLock.withLock { session in
                    if let session {
                        return session
                    }
                    diagLog.debug("getOrCreateSession: creating new XPC session for service '\(self.name)'")
                    // Box so the cancellation handler can identify the session
                    // it belongs to: the handler is passed to the initializer,
                    // before the created instance exists to capture.
                    let createdSession = OSAllocatedUnfairLock<XPCSession?>(initialState: nil)
                    let newSession = try XPCSession(xpcService: name, options: .inactive) { [weak self] error in
                        self?.handleCancellation(error, of: createdSession)
                    }
                    // Same-team peer validation can never pass in a build signed
                    // without a team identifier (ad-hoc/personal builds) — every
                    // send would fail with "Peer forbidden (code signing)".
                    // Mirrors the teamless fallback in the service's Listener.
                    if CodeSigningInfo.processTeamIdentifier != nil {
                        newSession.setPeerRequirement(.isFromSameTeam())
                    } else {
                        diagLog.notice("getOrCreateSession: no team identifier (ad-hoc build), skipping peer requirement")
                    }
                    newSession.setTargetQueue(queue)
                    // Populated before activate(): a session cancelled right
                    // after activation would otherwise race the box write,
                    // find it empty, and leave the dead session stored. If
                    // activate() throws, the handler firing against the
                    // populated box is a no-op — nothing was stored to drop.
                    createdSession.withLock { $0 = newSession }
                    try newSession.activate()
                    diagLog.debug("getOrCreateSession: XPC session activated successfully")
                    session = newSession
                    return newSession
                }
            }

            /// Handles the XPC cancellation callback for the session stored
            /// in `sessionBox`. Arrives on an arbitrary thread.
            private func handleCancellation(
                _ error: XPCRichError,
                of sessionBox: OSAllocatedUnfairLock<XPCSession?>
            ) {
                diagLog.warning("Session was cancelled with error \(error.localizedDescription)")
                invalidate(sessionBox.withLock { $0 })
            }

            /// Drops the stored session if it is the one the cancellation
            /// handler fired for; a session created afterwards stays.
            private func invalidate(_ cancelledSession: XPCSession?) {
                guard let cancelledSession else {
                    return
                }
                sessionLock.withLock { session in
                    if session === cancelledSession {
                        session = nil
                    }
                }
            }

            func cancel(reason: String) {
                guard let session = sessionLock.withLock({ $0.take() }) else {
                    return
                }
                session.cancel(reason: reason)
            }
        }

        /// The underlying XPC session storage, which synchronizes internally.
        private let storage: Storage

        /// The session's diagnostic logger.
        private let diagLog: DiagLog

        /// Creates a new session.
        init(queue: DispatchQueue, diagLog: DiagLog) {
            self.storage = Storage(queue: queue, diagLog: diagLog)
            self.diagLog = diagLog
        }

        deinit {
            cancel(reason: "Session deinitialized")
        }

        /// Cancels the session.
        func cancel(reason: String) {
            storage.cancel(reason: reason)
        }

        /// Sends the given request to the service asynchronously and returns the response.
        ///
        /// Uses the non-blocking `XPCSession.send(_:replyHandler:)` API so that Swift
        /// cooperative-thread-pool threads are never stranded on a blocking C call.
        /// The continuation is protected by a shared `OSAllocatedUnfairLock`-guarded
        /// box so that exactly one of (reply handler) or (cancellation handler) resumes
        /// it. This lets upstream `Task` cancellation (e.g. from `Task.withTimeout`)
        /// unblock the caller immediately without stranding a thread.
        func sendAsync(request: Request) async -> Response? {
            // 熔断期静默快速失败：调用方（sourcePIDs 等）已有进程内回退
            if storage.isInBreaker() {
                return nil
            }
            let xpcSession: XPCSession
            do {
                xpcSession = try storage.getSession()
                storage.resetFailureBreaker()
            } catch {
                diagLog.error("Failed to get or create XPC session: \(error)")
                if storage.recordConnectionFailure() {
                    diagLog.notice(
                        "XPC service unavailable after consecutive failures; using in-process fallback for 10 minutes"
                    )
                }
                return nil
            }

            // Shared mutable box: holds the continuation until one of the two
            // racing paths (reply handler vs. cancellation handler) claims it.
            // Setting the stored value to nil is the "claim" — whichever path
            // wins claims it and resumes; the other path sees nil and does nothing.
            typealias Cont = CheckedContinuation<Response?, Never>
            let box = OSAllocatedUnfairLock<Cont?>(initialState: nil)

            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: Cont) in
                    performXPCSend(xpcSession, request: request, box: box, continuation: continuation)
                }
            } onCancel: {
                // Fired on an arbitrary thread when the enclosing Task is cancelled.
                // Claim the continuation and resume it immediately so the caller is
                // unblocked. The XPC reply handler will see the box is empty and no-op.
                if let cont = box.withLock({ $0.take() }) {
                    cont.resume(returning: nil)
                }
            }
        }

        private func performXPCSend(
            _ xpcSession: XPCSession,
            request: Request,
            box: OSAllocatedUnfairLock<CheckedContinuation<Response?, Never>?>,
            continuation: CheckedContinuation<Response?, Never>
        ) {
            // Store the continuation so the cancellation handler can reach it.
            box.withLock { $0 = continuation }

            // Fast path: task was cancelled after we stored the continuation.
            // The onCancel handler may have already claimed it, so try to claim
            // here; if we succeed, resume immediately to avoid starting the XPC send.
            if Task.isCancelled {
                if let cont = box.withLock({ $0.take() }) {
                    cont.resume(returning: nil)
                }
                return
            }

            do {
                try xpcSession.send(request) { (result: Result<XPCReceivedMessage, XPCRichError>) in
                    guard let cont = box.withLock({ $0.take() }) else { return }
                    switch result {
                    case let .success(message):
                        do {
                            let decoded = try message.decode(as: Response.self)
                            cont.resume(returning: decoded)
                        } catch {
                            self.diagLog.error(
                                "XPC reply decode failed for request \(String(describing: request)): \(error)"
                            )
                            cont.resume(returning: nil)
                        }
                    case let .failure(error):
                        self.diagLog.error(
                            "XPC session send failed for request \(String(describing: request)): \(error)"
                        )
                        cont.resume(returning: nil)
                    }
                }
            } catch {
                diagLog.error(
                    "XPC session send failed for request \(String(describing: request)): \(error)"
                )
                if let cont = box.withLock({ $0.take() }) {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}
