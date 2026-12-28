import AppKit
import Combine
import Defaults
import Foundation
@preconcurrency import Network
import SwiftUI

// AI Agent 的偏好键（键名一律不带点，见需求文档 §3.8.14）
extension Defaults.Keys {
    /// 启用 AI Agent：本机 127.0.0.1 桥接服务 + 岛上显示
    static let islandAgentEnabled = Key<Bool>("islandAgentEnabled", default: false)
    /// 在灵动岛上显示 Agent 状态（收起态两侧翅膀）
    static let islandAgentShowOnIsland = Key<Bool>("islandAgentShowOnIsland", default: true)
    /// 需要审批时自动展开灵动岛
    static let islandAgentAutoExpand = Key<Bool>("islandAgentAutoExpand", default: true)
    /// Agent 提示音（审批 / 完成 / 出错）
    static let islandAgentSound = Key<Bool>("islandAgentSound", default: true)
}

enum IslandAgentKind: String, Codable, CaseIterable, Identifiable {
    case claude
    case codex
    case zcode
    case generic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .zcode: return "ZCode"
        case .generic: return "Agent"
        }
    }

    var symbolName: String {
        switch self {
        case .claude: return "sparkles"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .zcode: return "cpu"
        case .generic: return "cpu"
        }
    }

    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.95, green: 0.62, blue: 0.45)
        case .codex: return Color(red: 0.55, green: 0.80, blue: 1.0)
        case .zcode: return Color(red: 0.65, green: 0.58, blue: 1.0)
        case .generic: return Color(red: 0.65, green: 0.75, blue: 0.85)
        }
    }

    init(raw: String?) {
        switch raw?.lowercased() ?? "" {
        case "claude", "claude-code", "claude_code": self = .claude
        case "codex", "openai-codex": self = .codex
        case "zcode", "z-code": self = .zcode
        default: self = .generic
        }
    }
}

enum IslandAgentSessionStatus: String, Codable, Equatable, Hashable {
    case running
    case needsApproval
    case completed
    case failed

    var title: String {
        switch self {
        case .running: return "运行中"
        case .needsApproval: return "待审批"
        case .completed: return "已完成"
        case .failed: return "出错"
        }
    }
}

struct IslandAgentSession: Identifiable, Equatable {
    let id: String
    var agent: IslandAgentKind
    var status: IslandAgentSessionStatus
    var title: String
    var detail: String
    var usage: String?
    var updatedAt: Date
    var pendingRequestID: String?
    var pendingTool: String?
}

/// 收起态两侧显示的 Agent 状态（由 `IslandAgentBridge` 交给 `IslandWings`）
struct IslandAgentWing: Equatable {
    let sessionID: String
    let status: IslandAgentSessionStatus
    let title: String
    let symbolName: String
    let tint: Color
    let trailingText: String
    let detail: String
    let reserveText: String
}

/// AI Agent 桥接：本机 127.0.0.1 上的小型 HTTP 服务，接收 Agent Hook / 外部脚本发来的事件——
/// 会话状态、权限请求（阻塞等「允许一次 / 拒绝」）、用量。令牌和端口写在
/// `~/Library/Application Support/iMac/agent-bridge.json`，Hook 脚本 / `--agent-hook` 命令行读它
@MainActor
final class IslandAgentBridge: ObservableObject {
    static let shared = IslandAgentBridge()

    nonisolated static let bridgeFilePath: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("iMac/agent-bridge.json")
    }()

    @Published private(set) var sessions: [IslandAgentSession] = []
    @Published private(set) var wing: IslandAgentWing?
    @Published private(set) var isRunning = false
    @Published private(set) var port: Int = 0
    @Published private(set) var lastError: String?

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "com.itophua.imac.agent-bridge")
    private var token = ""
    private var cancellables = Set<AnyCancellable>()
    private var isModuleRunning = false
    private var pendingApprovals: [String: PendingApproval] = [:]

    private struct PendingApproval {
        let sessionID: String
        let continuation: CheckedContinuation<String, Never>
    }

    init() {}

    // MARK: 起停

    /// 跟着灵动岛模块启停
    func start() {
        guard !isModuleRunning else { return }
        isModuleRunning = true
        Defaults.publisher(.islandAgentEnabled, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] change in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if change.newValue { self.startListenerIfNeeded() } else { self.stopListener() }
                    self.refreshWing()
                }
            }
            .store(in: &cancellables)
        Defaults.publisher(.islandAgentShowOnIsland, options: [])
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshWing() }
            }
            .store(in: &cancellables)
        if Defaults[.islandAgentEnabled] { startListenerIfNeeded() }
    }

    func stop() {
        isModuleRunning = false
        cancellables.removeAll()
        stopListener()
    }

    private func startListenerIfNeeded() {
        guard isModuleRunning, listener == nil else { return }
        token = Self.loadOrCreateToken()
        do {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener else { return }
                    switch state {
                    case .ready:
                        if let raw = listener.port?.rawValue {
                            self.port = Int(raw)
                            self.isRunning = true
                            self.lastError = nil
                            self.writeBridgeFile()
                        }
                    case .failed(let error):
                        self.lastError = error.localizedDescription
                        self.isRunning = false
                        self.listener?.cancel()
                        self.listener = nil
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            listener.start(queue: listenerQueue)
            self.listener = listener
        } catch {
            lastError = error.localizedDescription
            isRunning = false
        }
    }

    private func stopListener() {
        // 还没回的审批一律按拒绝回给 Agent，别让 Hook 一直挂着
        let pending = pendingApprovals
        pendingApprovals.removeAll()
        for (requestID, item) in pending {
            item.continuation.resume(returning: "deny")
            IslandNotificationCenter.shared.dismiss(id: "agent-approval-\(requestID)")
        }
        listener?.cancel()
        listener = nil
        isRunning = false
        port = 0
        sessions.removeAll()
        wing = nil
        // 桥接文件只在服务活着时有效：停掉就删，Hook 读不到会退回 Agent 自己的权限流程
        try? FileManager.default.removeItem(at: Self.bridgeFilePath)
    }

    // MARK: 本机令牌 / 桥接文件

    private static func loadOrCreateToken() -> String {
        let file = bridgeFilePath
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let token = json["token"] as? String, !token.isEmpty {
            return token
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    private func writeBridgeFile() {
        let file = Self.bridgeFilePath
        let json: [String: Any] = [
            "port": port,
            "token": token,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) else { return }
        // 先以 0600 写临时文件再挪过去：不会出现「先 0644 再 chmod」的窗口
        let temp = file.deletingLastPathComponent().appendingPathComponent(".agent-bridge-\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.moveItem(at: temp, to: file)
    }

    // MARK: 连接处理

    private func accept(_ connection: NWConnection) {
        connection.start(queue: listenerQueue)
        Task { [weak self] in
            guard let self else { connection.cancel(); return }
            guard let request = await AgentHTTPRequest.read(from: connection) else {
                connection.cancel()
                return
            }
            await self.route(request, on: connection)
        }
    }

    private func route(_ request: AgentHTTPRequest, on connection: NWConnection) async {
        if request.method == "GET", request.path == "/v1/health" {
            sendJSON(["ok": true, "app": "iMac"], on: connection)
            return
        }
        guard request.method == "POST", request.path == "/v1/event" else {
            sendJSON(["error": "not found"], status: 404, on: connection)
            return
        }
        guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] else {
            sendJSON(["error": "invalid json"], status: 400, on: connection)
            return
        }
        let supplied = request.headers["x-imac-agent-token"] ?? (json["token"] as? String) ?? ""
        guard !token.isEmpty, supplied == token else {
            sendJSON(["error": "unauthorized"], status: 403, on: connection)
            return
        }
        let event = (json["event"] as? String ?? "running").lowercased()
        let agent = IslandAgentKind(raw: json["agent"] as? String)
        let sessionID = json["sessionID"] as? String ?? json["session_id"] as? String ?? "default"
        let title = json["title"] as? String ?? ""
        let detail = json["detail"] as? String ?? ""
        let tool = json["tool"] as? String ?? ""
        let usage = json["usage"] as? String ?? ""

        if event == "approval" || event == "needsapproval" || event == "permission" {
            let requestID = json["requestID"] as? String ?? json["request_id"] as? String ?? UUID().uuidString
            let decision = await requestApproval(
                requestID: requestID, sessionID: sessionID, agent: agent,
                title: title, detail: detail, tool: tool
            )
            sendJSON(["decision": decision], on: connection)
        } else {
            applyEvent(agent: agent, sessionID: sessionID, event: event, title: title, detail: detail, tool: tool, usage: usage)
            sendJSON(["ok": true], on: connection)
        }
    }

    private func sendJSON(_ object: [String: Any], status: Int = 200, on connection: NWConnection) {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : (status == 403 ? "Forbidden" : (status == 404 ? "Not Found" : "Bad Request"))
        var data = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: 事件

    private func applyEvent(
        agent: IslandAgentKind, sessionID: String, event: String,
        title: String, detail: String, tool: String, usage: String
    ) {
        switch event {
        case "started", "start", "running", "progress":
            upsertSession(
                id: sessionID, agent: agent, status: .running, title: title, detail: detail,
                usage: usage.isEmpty ? nil : usage, requestID: nil, tool: tool.isEmpty ? nil : tool
            )
        case "completed", "done", "stop", "finished":
            resolvePendingApprovals(for: sessionID)
            upsertSession(
                id: sessionID, agent: agent, status: .completed, title: title, detail: detail,
                usage: usage.isEmpty ? nil : usage, requestID: nil, tool: nil
            )
            postStatusNotification(agent: agent, title: title, detail: detail, success: true)
        case "error", "failed":
            resolvePendingApprovals(for: sessionID)
            upsertSession(
                id: sessionID, agent: agent, status: .failed, title: title, detail: detail,
                usage: usage.isEmpty ? nil : usage, requestID: nil, tool: nil
            )
            postStatusNotification(agent: agent, title: title, detail: detail, success: false)
        case "idle", "cleared":
            resolvePendingApprovals(for: sessionID)
            sessions.removeAll { $0.id == sessionID }
        default:
            upsertSession(
                id: sessionID, agent: agent, status: .running, title: title, detail: detail,
                usage: usage.isEmpty ? nil : usage, requestID: nil, tool: tool.isEmpty ? nil : tool
            )
        }
        refreshWing()
    }

    private func upsertSession(
        id: String, agent: IslandAgentKind, status: IslandAgentSessionStatus,
        title: String, detail: String, usage: String?, requestID: String?, tool: String?
    ) {
        if let index = sessions.firstIndex(where: { $0.id == id }) {
            var session = sessions[index]
            session.agent = agent
            session.status = status
            if !title.isEmpty { session.title = title }
            if !detail.isEmpty { session.detail = detail }
            if let usage { session.usage = usage }
            session.updatedAt = Date()
            session.pendingRequestID = requestID
            session.pendingTool = tool
            sessions[index] = session
        } else {
            sessions.insert(IslandAgentSession(
                id: id, agent: agent, status: status,
                title: title.isEmpty ? agent.title : title,
                detail: detail, usage: usage,
                updatedAt: Date(), pendingRequestID: requestID, pendingTool: tool
            ), at: 0)
        }
        // 最多留 20 条会话
        if sessions.count > 20 { sessions.removeLast(sessions.count - 20) }
    }

    private func postStatusNotification(agent: IslandAgentKind, title: String, detail: String, success: Bool) {
        guard Defaults[.islandAgentShowOnIsland] else { return }
        let body = [title, detail].filter { !$0.isEmpty }.joined(separator: " · ")
        let notification = IslandNotification(
            id: "agent-status-\(agent.rawValue)-\(UUID().uuidString)",
            category: .agent,
            title: success ? "\(agent.title) 已完成" : "\(agent.title) 出错",
            body: body.isEmpty ? (success ? "任务完成了" : "任务出错了") : body,
            symbolName: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            presentation: nil,
            duration: 6,
            sound: Defaults[.islandAgentSound] ? nil : IslandNotification.Sound.none
        )
        IslandNotificationCenter.shared.post(notification)
    }

    // MARK: 审批

    private func requestApproval(
        requestID: String, sessionID: String, agent: IslandAgentKind,
        title: String, detail: String, tool: String
    ) async -> String {
        if pendingApprovals[requestID] != nil { return "deny" }
        upsertSession(
            id: sessionID, agent: agent, status: .needsApproval,
            title: title, detail: detail, usage: nil, requestID: requestID,
            tool: tool.isEmpty ? nil : tool
        )
        refreshWing()
        let parts = [tool.isEmpty ? nil : tool, detail.isEmpty ? nil : detail].compactMap { $0 }
        let notification = IslandNotification(
            id: "agent-approval-\(requestID)",
            category: .agent,
            title: "\(agent.title) 请求权限",
            body: parts.isEmpty ? "点「允许一次」继续，或「拒绝」停下" : parts.joined(separator: " · "),
            symbolName: "hand.raised.fill",
            presentation: .card,
            duration: 0,
            sound: Defaults[.islandAgentSound] ? nil : IslandNotification.Sound.none,
            breaksThroughDoNotDisturb: true,
            autoPromotesFirstAction: false,
            actions: [
                IslandNotification.Action(id: "deny", title: "拒绝") { [weak self] in
                    self?.resolveApproval(requestID: requestID, decision: "deny")
                },
                IslandNotification.Action(id: "allow", title: "允许一次") { [weak self] in
                    self?.resolveApproval(requestID: requestID, decision: "allow")
                },
            ]
        )
        let posted = IslandNotificationCenter.shared.post(notification)
        // 通知总开关关着 / 面板起不来：没有地方点允许，直接按拒绝回给 Agent，别让 Hook 干等两分钟
        guard posted else { return "deny" }
        if Defaults[.islandAgentAutoExpand] {
            expandIslandIfClosed()
        }
        return await withCheckedContinuation { continuation in
            pendingApprovals[requestID] = PendingApproval(sessionID: sessionID, continuation: continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(120))
                // 两分钟没人理按拒绝回给 Agent，别让 Hook 一直挂着
                self?.resolveApproval(requestID: requestID, decision: "deny")
            }
        }
    }

    func resolveApproval(requestID: String, decision: String) {
        guard let pending = pendingApprovals.removeValue(forKey: requestID) else { return }
        pending.continuation.resume(returning: decision == "allow" ? "allow" : "deny")
        IslandNotificationCenter.shared.dismiss(id: "agent-approval-\(requestID)")
        if let index = sessions.firstIndex(where: { $0.id == pending.sessionID }) {
            var session = sessions[index]
            let tool = session.pendingTool ?? ""
            // 会话已经结束 / 出错：别把终态改回运行中
            if session.status != .completed, session.status != .failed {
                session.status = .running
                session.detail = decision == "allow" ? "已允许一次\(tool.isEmpty ? "" : "：\(tool)")" : "已拒绝\(tool.isEmpty ? "" : "：\(tool)")"
            }
            session.pendingRequestID = nil
            session.pendingTool = nil
            session.updatedAt = Date()
            sessions[index] = session
        }
        refreshWing()
    }

    private func resolvePendingApprovals(for sessionID: String, decision: String = "deny") {
        let ids = pendingApprovals.filter { $0.value.sessionID == sessionID }.map(\.key)
        for id in ids {
            resolveApproval(requestID: id, decision: decision)
        }
    }

    private func expandIslandIfClosed() {
        // 不能拿 delegate.vm：开了「在所有显示器上显示」时窗口挂在 viewModels[screen] 上，
        // vm 没绑窗口，调它是空操作；审批时岛不会展开（实屏验证抓到）。
        // 取通知面板挂靠的那块屏（NSScreen.main 那套）真正展开
        guard let viewModel = IslandNotchAccess.primaryViewModel(),
              viewModel.notchState == .closed else { return }
        // 注意不是 togglePopover：那个只是 orderOut / orderFront 窗口，收起态窗口本来就可见，会反过来把岛藏掉
        viewModel.open()
    }

    /// 清掉设置页里的会话列表（不影响 Agent 本身）
    func clearSessions() {
        sessions.removeAll()
        refreshWing()
    }

    // MARK: 翅膀

    private func refreshWing() {
        #if DEBUG
        if !debugForceWing {
            guard Defaults[.islandAgentShowOnIsland], Defaults[.islandAgentEnabled] else {
                wing = nil
                return
            }
        }
        #else
        guard Defaults[.islandAgentShowOnIsland], Defaults[.islandAgentEnabled] else {
            wing = nil
            return
        }
        #endif
        let active = sessions.filter { $0.status == .needsApproval || $0.status == .running }
        guard let chosen = active.first(where: { $0.status == .needsApproval })
            ?? active.sorted(by: { $0.updatedAt > $1.updatedAt }).first else {
            wing = nil
            return
        }
        let others = active.count - 1
        var detailParts: [String] = [chosen.agent.title]
        if chosen.status == .needsApproval {
            if let tool = chosen.pendingTool, !tool.isEmpty { detailParts.append(tool) }
            if !chosen.detail.isEmpty { detailParts.append(chosen.detail) }
            detailParts.append("等待允许一次或拒绝")
        } else {
            if !chosen.detail.isEmpty { detailParts.append(chosen.detail) }
            if let usage = chosen.usage, !usage.isEmpty { detailParts.append("用量 \(usage)") }
        }
        if others > 0 { detailParts.append("另有 \(others) 个会话") }
        let title = chosen.title.isEmpty ? chosen.agent.title : chosen.title
        wing = IslandAgentWing(
            sessionID: chosen.id,
            status: chosen.status,
            title: title == chosen.agent.title ? title : "\(chosen.agent.title) · \(title)",
            symbolName: chosen.status == .needsApproval ? "hand.raised.fill" : chosen.agent.symbolName,
            tint: chosen.status == .needsApproval ? Color(red: 1.0, green: 0.72, blue: 0.32) : chosen.agent.tint,
            trailingText: chosen.status == .needsApproval ? "待审批" : "运行中",
            detail: detailParts.joined(separator: " · "),
            reserveText: "待审批"
        )
    }

    // MARK: Hook 安装（Claude Code）

    static var hookCommand: String {
        let path = Bundle.main.executablePath ?? "/Applications/iMac.app/Contents/MacOS/iMac"
        let quoted = path.contains(" ") ? "'\(path.replacingOccurrences(of: "'", with: "'\\''"))'" : path
        return "\(quoted) --agent-hook claude"
    }

    private static var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    static func claudeSettingsExists() -> Bool {
        FileManager.default.fileExists(atPath: claudeSettingsURL.path)
    }

    static func claudeHookInstalled() -> Bool {
        guard let data = try? Data(contentsOf: claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any] else { return false }
        for (_, value) in hooks {
            guard let entries = value as? [[String: Any]] else { continue }
            for entry in entries {
                let commands = entry["hooks"] as? [[String: Any]] ?? []
                if commands.contains(where: { ($0["command"] as? String)?.contains("--agent-hook") == true }) {
                    return true
                }
            }
        }
        return false
    }

    @discardableResult
    static func installClaudeHook() -> String? {
        let url = claudeSettingsURL
        var settings: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let existing = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "~/.claude/settings.json 不是有效的 JSON 对象，未改动"
            }
            settings = existing
        }
        var hooks: [String: Any]
        if let existingHooks = settings["hooks"] {
            guard let dict = existingHooks as? [String: Any] else {
                return "~/.claude/settings.json 的 hooks 不是对象，未改动"
            }
            hooks = dict
        } else {
            hooks = [:]
        }
        let events = ["SessionStart", "PreToolUse", "PostToolUse", "Notification", "Stop"]
        let command = hookCommand
        for event in events {
            var entries = hooks[event] as? [[String: Any]] ?? []
            let exists = entries.contains { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains("--agent-hook") == true }
            }
            if !exists {
                var entry: [String: Any] = ["hooks": [["type": "command", "command": command]]]
                if event == "PreToolUse" || event == "PostToolUse" {
                    entry["matcher"] = "*"
                }
                entries.append(entry)
                hooks[event] = entries
            }
        }
        settings["hooks"] = hooks
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func removeClaudeHook() {
        let url = claudeSettingsURL
        guard let data = try? Data(contentsOf: url),
              var settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var hooks = settings["hooks"] as? [String: Any] else { return }
        for (event, value) in hooks {
            guard var entries = value as? [[String: Any]] else { continue }
            entries.removeAll { entry in
                (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains("--agent-hook") == true }
            }
            if entries.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = entries }
        }
        if hooks.isEmpty { settings.removeValue(forKey: "hooks") } else { settings["hooks"] = hooks }
        if let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: 调试

    #if DEBUG
    /// 自测用：不看偏好里的开关，直接算翅膀（不碰真实偏好，免得把正在跑的桥接开关拨了）
    var debugForceWing = false

    var debugState: [String: Any] {
        [
            "running": isRunning,
            "port": port,
            "enabled": Defaults[.islandAgentEnabled],
            "showOnIsland": Defaults[.islandAgentShowOnIsland],
            "sessionCount": sessions.count,
            "wing": wing?.title ?? "",
            "pendingApprovals": pendingApprovals.count,
            "claudeHookInstalled": Self.claudeHookInstalled(),
        ]
    }

    func debugSimulateRunning() {
        applyEvent(
            agent: .claude, sessionID: "debug-session", event: "running",
            title: "i-mac", detail: "正在修改 IslandAgentBridge.swift", tool: "", usage: "12.3k tokens"
        )
        refreshWing()
    }

    func debugSimulateFinish(success: Bool) {
        applyEvent(
            agent: .claude, sessionID: "debug-session",
            event: success ? "completed" : "error",
            title: "i-mac",
            detail: success ? "模拟完成" : "模拟出错",
            tool: "", usage: ""
        )
        refreshWing()
    }

    func debugClearSessions() {
        clearSessions()
    }

    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        let bridge = IslandAgentBridge()
        bridge.debugForceWing = true
        bridge.debugClearSessions()
        bridge.debugSimulateRunning()
        check(bridge.sessions.count == 1, "模拟运行事件应该建出一条会话")
        check(bridge.sessions.first?.status == .running, "状态应该是运行中")
        check(bridge.wing?.trailingText == "运行中", "运行中应该有翅膀")
        bridge.debugClearSessions()
        check(bridge.wing == nil, "清空会话后翅膀应该收起")
        check(IslandAgentKind(raw: "claude-code") == .claude, "claude-code 应该认成 Claude")
        check(IslandAgentKind(raw: "unknown") == .generic, "不认识的名字回退 Agent")
        check(hookCommand.contains("--agent-hook claude"), "Hook 命令要带 --agent-hook claude")
        return failures
    }
    #endif
}

// MARK: - 极简 HTTP 请求解析

struct AgentHTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    static func read(from connection: NWConnection) async -> AgentHTTPRequest? {
        var buffer = Data()
        var headerEnd: Range<Data.Index>?
        var expectedLength: Int?

        while true {
            let chunk: Data? = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, _ in
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(returning: Data())
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            guard let chunk else { return nil }
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if headerEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = range
                let headerText = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
                let lines = headerText.components(separatedBy: "\r\n")
                if let line = lines.first(where: { $0.lowercased().hasPrefix("content-length:") }),
                   let value = Int(line.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? "") {
                    expectedLength = max(0, value)
                } else {
                    expectedLength = 0
                }
            }
            if let headerEnd, let expectedLength, buffer.count - headerEnd.upperBound >= expectedLength { break }
            if buffer.count > 1024 * 1024 { break }
        }
        guard let headerEnd else { return nil }
        let headerText = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        // 不支持 chunked；请求体没收全（超限被截断）也当无效请求
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true { return nil }
        let available = buffer.count - headerEnd.upperBound
        if let expectedLength, available < expectedLength { return nil }
        let end = min(buffer.endIndex, headerEnd.upperBound + (expectedLength ?? 0))
        let body = Data(buffer[headerEnd.upperBound..<end])
        return AgentHTTPRequest(method: String(parts[0]), path: String(parts[1]), headers: headers, body: body)
    }
}

// MARK: - --agent-hook 命令行（Hook 脚本调到当前 app 的可执行文件）

/// 由 Agent Hook 调用：`iMac --agent-hook claude`。读 stdin 的 JSON，转发给本机桥接，按协议输出决策
enum IslandAgentHookCLI {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flagIndex = args.firstIndex(of: "--agent-hook") else { return false }
        let agentArg: String? = args.indices.contains(flagIndex + 1) ? args[flagIndex + 1] : nil
        // 先看桥接文件：没启用 / app 没跑就立刻输出 {} 退回 Agent 自己的权限流程，不读 stdin 也不发请求
        guard let bridge = readBridgeFile() else {
            print("{}")
            return true
        }
        let stdinData: Data
        if isatty(STDIN_FILENO) != 0 {
            stdinData = Data()
        } else {
            stdinData = FileHandle.standardInput.readDataToEndOfFile()
        }
        let payload = (try? JSONSerialization.jsonObject(with: stdinData)) as? [String: Any] ?? [:]
        let eventName = payload["hook_event_name"] as? String ?? ""
        let agent = IslandAgentKind(raw: agentArg ?? "claude")
        let sessionID = payload["session_id"] as? String ?? "default"
        let cwd = payload["cwd"] as? String ?? ""
        let title = cwd.isEmpty ? agent.title : (cwd as NSString).lastPathComponent

        var event = "running"
        var isApproval = false
        var tool = ""
        var detail = ""
        switch eventName {
        case "PreToolUse":
            isApproval = true
            event = "approval"
            tool = payload["tool_name"] as? String ?? ""
            detail = summarize(payload["tool_input"])
        case "PostToolUse":
            event = "running"
            tool = payload["tool_name"] as? String ?? ""
            detail = "工具已完成：\(tool)"
        case "SessionStart":
            event = "started"
            detail = payload["source"] as? String ?? ""
        case "SessionEnd", "Stop":
            event = "completed"
        case "Notification":
            event = "running"
            detail = payload["message"] as? String ?? ""
        default:
            event = "running"
            detail = eventName.isEmpty ? "运行中" : eventName
        }

        var body: [String: Any] = [
            "agent": agent.rawValue,
            "sessionID": sessionID,
            "event": event,
            "title": title,
            "detail": detail,
            "tool": tool,
            "token": bridge.token,
        ]
        if isApproval { body["requestID"] = UUID().uuidString }

        let response = send(body: body, to: bridge, timeout: isApproval ? 130 : 10)
        if isApproval {
            // 只有服务端明确给了 allow / deny 才输出决策；连不上 / 超时 / 没带 decision 一律 {}，
            // 让 Claude Code 走它自己的权限流程，绝不能默认拒绝把工具全拦了
            guard let decision = response?["decision"] as? String,
                  decision == "allow" || decision == "deny" else {
                print("{}")
                return true
            }
            let output: [String: Any] = [
                "hookSpecificOutput": [
                    "hookEventName": "PreToolUse",
                    "permissionDecision": decision,
                    "permissionDecisionReason": decision == "allow" ? "iMac 灵动岛：允许一次" : "iMac 灵动岛：拒绝",
                ],
            ]
            if let data = try? JSONSerialization.data(withJSONObject: output), let text = String(data: data, encoding: .utf8) {
                print(text)
            } else {
                print("{}")
            }
        } else {
            print("{}")
        }
        return true
    }

    private struct BridgeFile {
        let port: Int
        let token: String
    }

    private static func readBridgeFile() -> BridgeFile? {
        guard let data = try? Data(contentsOf: IslandAgentBridge.bridgeFilePath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let port = json["port"] as? Int, let token = json["token"] as? String else { return nil }
        return BridgeFile(port: port, token: token)
    }

    private final class ResultBox {
        private let lock = NSLock()
        private var value: [String: Any]?
        func set(_ newValue: [String: Any]?) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
        func get() -> [String: Any]? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    private static func send(body: [String: Any], to bridge: BridgeFile, timeout: TimeInterval) -> [String: Any]? {
        guard let url = URL(string: "http://127.0.0.1:\(bridge.port)/v1/event"),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(bridge.token, forHTTPHeaderField: "X-iMac-Agent-Token")
        request.httpBody = data
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let task = URLSession.shared.dataTask(with: request) { responseData, _, _ in
            if let responseData {
                box.set((try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any])
            }
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 5)
        return box.get()
    }

    private static func summarize(_ value: Any?) -> String {
        guard let value else { return "" }
        if let string = value as? String { return String(string.prefix(300)) }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: []),
           let text = String(data: data, encoding: .utf8) {
            return String(text.prefix(300))
        }
        return String(describing: value).prefix(300).description
    }
}
