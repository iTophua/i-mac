import AppKit
import Defaults
import SwiftUI

/// AI Agent 页：开关、本机桥接状态、Claude Code Hook 安装、Codex / ZCode 接入命令、会话状态与用量。
/// 对标 NookX 的 AI Agent 页；桥接只监听本机 127.0.0.1
struct IslandAgentPage: View {
    @ObservedObject private var bridge = IslandAgentBridge.shared
    @Default(.islandAgentEnabled) private var enabled
    @Default(.islandAgentShowOnIsland) private var showOnIsland
    @Default(.islandAgentAutoExpand) private var autoExpand
    @Default(.islandAgentSound) private var sound
    @State private var claudeHookInstalled = IslandAgentBridge.claudeHookInstalled()
    @State private var hookMessage: String?
    @State private var copiedCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            mainSection
            connectionsSection
            sessionsSection
        }
        .onAppear {
            claudeHookInstalled = IslandAgentBridge.claudeHookInstalled()
        }
    }

    // MARK: 开关

    private var mainSection: some View {
        IslandSection("AI Agent", icon: "cpu", reset: IslandReset([
            .init(.islandAgentEnabled), .init(.islandAgentShowOnIsland),
            .init(.islandAgentAutoExpand), .init(.islandAgentSound),
        ])) {
            IslandIconRow(
                tile: IslandTile("cpu", tint: .sky, size: 26, radius: 7),
                title: "启用 AI Agent",
                subtitle: "开启后在本机 127.0.0.1 起一个桥接服务，接收 Agent 发来的会话状态和审批请求"
            ) {
                IslandToggle(isOn: $enabled, label: "启用 AI Agent")
            }
            IslandToggleRow(
                title: "在灵动岛上显示 Agent 状态",
                info: "收起时两侧显示运行中 / 待审批的会话",
                isOn: $showOnIsland,
                enabled: enabled
            )
            IslandToggleRow(
                title: "需要审批时自动展开灵动岛",
                info: "Agent 请求权限时把岛展开，方便直接点允许或拒绝",
                isOn: $autoExpand,
                enabled: enabled
            )
            IslandToggleRow(
                title: "Agent 提示音",
                info: "审批、完成、出错时响一声",
                isOn: $sound,
                enabled: enabled
            )
            IslandInlineRow(
                title: "桥接服务",
                info: "只监听本机 127.0.0.1；端口和访问令牌在 ~/Library/Application Support/iMac/agent-bridge.json"
            ) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(bridge.isRunning ? IslandTheme.Status.ok : IslandTheme.Palette.secondaryText)
                        .frame(width: 6, height: 6)
                    Text(bridge.isRunning ? "运行中 · 端口 \(bridge.port)" : (enabled ? "未启动" : "未启用"))
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                }
            }
            IslandInlineRow(
                title: "复制 Hook 命令",
                info: "把这条命令填进 Agent 的 Hook 配置；Claude Code 可以直接用下面的「安装 Hook」"
            ) {
                IslandPillButton(title: copiedCommand ? "已复制" : "复制命令", style: .gray) {
                    copyHookCommand()
                }
            }
            footnote(
                "Agent 通过本机 HTTP 接口接入：POST http://127.0.0.1:<端口>/v1/event，JSON 字段 event（started / running / approval / completed / error / idle）、agent（claude / codex / zcode / generic）、sessionID、title、detail、tool、usage；"
                    + "令牌放在 X-iMac-Agent-Token 头或 body 的 token 字段（见 agent-bridge.json）。approval 会阻塞等你在岛上点「允许一次 / 拒绝」，返回 {\"decision\":\"allow\"|\"deny\"}；两分钟没人理按拒绝。"
                    + "Hook 命令是 `iMac --agent-hook claude`，读 stdin 的 Hook JSON。"
            )
        }
    }

    // MARK: 接入

    private var connectionsSection: some View {
        IslandSection("Agent 接入", icon: "link") {
            IslandIconRow(
                tile: IslandTile("sparkles", tint: .coral, size: 26, radius: 7),
                title: "Claude Code",
                subtitle: claudeHookInstalled
                    ? "Hook 已安装：会话开始 / 工具调用 / 通知 / 结束都会发到岛上"
                    : (IslandAgentBridge.claudeSettingsExists()
                        ? "检测到 ~/.claude/settings.json，还没安装 Hook"
                        : "还没检测到 Claude Code 配置；安装会创建 ~/.claude/settings.json")
            ) {
                if claudeHookInstalled {
                    IslandPillButton(title: "移除 Hook", style: .gray) {
                        IslandAgentBridge.removeClaudeHook()
                        claudeHookInstalled = false
                        hookMessage = "已移除 Claude Code Hook"
                    }
                } else {
                    IslandPillButton(title: "安装 Hook", style: .gray, enabled: enabled) {
                        if let error = IslandAgentBridge.installClaudeHook() {
                            hookMessage = "安装失败：\(error)"
                        } else {
                            claudeHookInstalled = true
                            hookMessage = "已安装 Claude Code Hook；重启 Claude Code 会话后生效"
                        }
                    }
                }
            }
            IslandIconRow(
                tile: IslandTile("chevron.left.forwardslash.chevron.right", tint: .sky, size: 26, radius: 7),
                title: "Codex",
                subtitle: "通过 Hook 命令或本地 HTTP 接口接入；安装后重启会话"
            ) {
                IslandPillButton(title: "复制命令", style: .gray) {
                    copyHookCommand()
                }
            }
            IslandIconRow(
                tile: IslandTile("cpu", tint: .indigo, size: 26, radius: 7),
                title: "ZCode",
                subtitle: "通过 Hook 命令或本地 HTTP 接口接入；安装后重启会话"
            ) {
                IslandPillButton(title: "复制命令", style: .gray) {
                    copyHookCommand()
                }
            }
            if let hookMessage {
                Text(hookMessage)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(hookMessage.hasPrefix("安装失败") ? IslandTheme.Status.warn : IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                    .padding(.bottom, 10)
            }
        }
    }

    // MARK: 会话

    private var sessionsSection: some View {
        IslandSection("会话状态", icon: "list.bullet") {
            IslandInlineRow(title: "当前会话", info: "最近收到的 Agent 会话") {
                Text(bridge.sessions.isEmpty ? "暂无" : "\(bridge.sessions.count) 个")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
            ForEach(bridge.sessions) { session in
                IslandIconRow(
                    tile: IslandTile(session.agent.symbolName, tint: tileTint(for: session.agent), size: 26, radius: 7),
                    title: session.title,
                    subtitle: sessionSubtitle(session)
                ) {
                    Text(session.status.title)
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(session.status == .needsApproval ? IslandTheme.Status.warn : IslandTheme.Palette.secondaryText)
                }
            }
            IslandInlineRow(title: "清空会话", info: "只清掉设置页里的会话列表，不影响 Agent 本身") {
                IslandPillButton(title: "清空", style: .gray, enabled: !bridge.sessions.isEmpty) {
                    bridge.clearSessions()
                }
            }
        }
    }

    private func sessionSubtitle(_ session: IslandAgentSession) -> String {
        var parts = [session.agent.title, session.status.title]
        if !session.detail.isEmpty { parts.append(session.detail) }
        if let usage = session.usage, !usage.isEmpty { parts.append("用量 \(usage)") }
        return parts.joined(separator: " · ")
    }

    private func tileTint(for agent: IslandAgentKind) -> IslandTile.Tint {
        switch agent {
        case .claude: return .coral
        case .codex: return .sky
        case .zcode: return .indigo
        case .generic: return .steel
        }
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
            .padding(.bottom, 16)
    }

    private func copyHookCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(IslandAgentBridge.hookCommand, forType: .string)
        copiedCommand = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            copiedCommand = false
        }
    }
}
