import AppKit
import Defaults
import SwiftUI

// MARK: - 页面

/// 「功能增强 › 屏幕助手」整页：总开关、Gemini API 密钥、显示模式、附件与录制。
/// 行来自上游的 `ScreenAssistantSettings`，开关关着时下面几段都不出（和上游一致）
struct IslandScreenAssistantSections: View {
    @Default(.enableScreenAssistant) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandScreenAssistantMainSection()
            if enabled {
                IslandScreenAssistantConfigurationSection()
                IslandScreenAssistantFilesSection()
            }
        }
    }
}

// MARK: - 共用的小件

/// 状态用的两个颜色（上游用的是系统的绿 / 红）
private enum ScreenAssistantStatusColor {
    static let ok = Color(islandHex: 0x34C759)
    static let bad = Color(islandHex: 0xFF453A)
}

/// 行右边带圆点的状态小字
private struct ScreenAssistantStatusText: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(text)
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .lineLimit(1)
        }
    }
}

// MARK: - AI 助手

/// 屏幕助手的总开关
private struct IslandScreenAssistantMainSection: View {
    @Default(.enableScreenAssistant) private var enabled

    var body: some View {
        IslandSection("AI 助手", icon: "sparkles", reset: IslandReset([.init(.enableScreenAssistant)])) {
            IslandIconRow(
                tile: IslandTile("bubble.left.and.text.bubble.right.fill", tint: .aqua, size: 26, radius: 7),
                title: "启用屏幕助手",
                subtitle: "AI 驱动的助手，可以分析文件和图像、对话式问答；默认按 ⌘⇧A 打开，快捷键在「快捷键与手势」里改"
            ) {
                IslandToggle(isOn: $enabled, label: "启用屏幕助手")
            }
        }
    }
}

// MARK: - 配置

/// Gemini API 密钥和显示模式（屏幕助手开着时才出）
private struct IslandScreenAssistantConfigurationSection: View {
    @Default(.screenAssistantDisplayMode) private var displayMode
    @Default(.geminiApiKey) private var geminiApiKey
    @State private var apiKeyText = ""
    @State private var showingApiKey = false

    private var trimmedKeyText: String {
        apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        // API 密钥是用户的凭据，不进重置（上游本来也没有重置）；只经下面的「设置 / 更改」来改
        IslandSection("配置", icon: "key.fill", reset: IslandReset([
            .init(.screenAssistantDisplayMode),
        ])) {
            IslandInlineRow(title: "Gemini API 密钥", info: "屏幕助手调用 Gemini 用的密钥，在 Google AI Studio 里可以免费申请") {
                ScreenAssistantStatusText(
                    text: geminiApiKey.isEmpty ? "未设置" : "已设置",
                    color: geminiApiKey.isEmpty ? ScreenAssistantStatusColor.bad : ScreenAssistantStatusColor.ok
                )
                IslandPillButton(title: showingApiKey ? "隐藏" : (geminiApiKey.isEmpty ? "设置" : "更改"), style: .gray) {
                    if showingApiKey {
                        // 收起时输入框里有内容就先存下来（上游的逻辑）
                        showingApiKey = false
                        if !trimmedKeyText.isEmpty {
                            Defaults[.geminiApiKey] = apiKeyText
                        }
                        apiKeyText = ""
                    } else {
                        showingApiKey = true
                        apiKeyText = geminiApiKey
                    }
                }
            }
            if showingApiKey {
                IslandStackedRow(title: "输入 Gemini API 密钥", info: "从 Google AI Studio 获取免费 API 密钥") {
                    VStack(alignment: .leading, spacing: 10) {
                        SecureField("输入您的 Gemini API 密钥", text: $apiKeyText)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 8) {
                            IslandPillButton(title: "打开 Google AI Studio", systemImage: "arrow.up.forward.app", style: .gray) {
                                NSWorkspace.shared.open(URL(string: "https://aistudio.google.com/app/apikey")!)
                            }
                            Spacer(minLength: 0)
                            IslandPillButton(title: "保存", style: .gray, enabled: !trimmedKeyText.isEmpty) {
                                Defaults[.geminiApiKey] = apiKeyText
                                showingApiKey = false
                                apiKeyText = ""
                            }
                        }
                    }
                }
            }
            IslandSegmentRow(
                title: "显示模式",
                info: "弹出窗口是贴着 AI 按钮的下拉菜单，面板是刘海边上的浮动窗口",
                selection: $displayMode,
                options: ScreenAssistantDisplayMode.allCases,
                titles: \.displayName
            )
        }
    }
}

// MARK: - 附件与录制

/// 已经附上的文件、录制状态、一键清除（没有可重置的键；屏幕助手开着时才出）
private struct IslandScreenAssistantFilesSection: View {
    @ObservedObject private var screenAssistantManager = ScreenAssistantManager.shared

    var body: some View {
        IslandLabeledSection("paperclip", "附件与录制") {
            IslandCard {
                IslandInlineRow(title: "附件", info: "屏幕助手里已经附上的文件和录音") {
                    Text("\(screenAssistantManager.attachedFiles.count) 个")
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .padding(.trailing, 4)
                }
                IslandInlineRow(title: "录制状态", info: "此刻有没有在给屏幕助手录音") {
                    ScreenAssistantStatusText(
                        text: screenAssistantManager.isRecording ? "录制中" : "就绪",
                        color: screenAssistantManager.isRecording ? ScreenAssistantStatusColor.bad : IslandTheme.Palette.secondaryText
                    )
                }
                ForEach(screenAssistantManager.attachedFiles) { file in
                    fileRow(file)
                }
                IslandInlineRow(title: "清除所有文件", info: "移除所有附件和音频录制，此操作不可撤销") {
                    IslandPillButton(
                        title: "清除所有文件",
                        systemImage: "trash",
                        style: .gray,
                        enabled: !screenAssistantManager.attachedFiles.isEmpty
                    ) {
                        screenAssistantManager.clearAllFiles()
                    }
                }
            }
        }
    }

    /// 一个附件一行：磁贴是文件类型的图标，副标题是类型和多久以前加的
    private func fileRow(_ file: ScreenAssistantFile) -> some View {
        IslandIconRow(
            tile: IslandTile(file.type.iconName, tint: .blue, size: 26, radius: 7),
            title: file.name,
            subtitle: "\(file.type.displayName) · \(Self.timeAgo(file.timestamp))"
        ) {
            EmptyView()
        }
    }

    /// 上游的 timeAgoString，写成中文
    private static func timeAgo(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 {
            return "刚刚"
        }
        if interval < 3600 {
            return "\(Int(interval / 60)) 分钟前"
        }
        if interval < 86400 {
            return "\(Int(interval / 3600)) 小时前"
        }
        return "\(Int(interval / 86400)) 天前"
    }
}

// MARK: - 搜索

extension IslandScreenAssistantSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        (title: "启用屏幕助手", keywords: ["屏幕助手", "ai", "助手"]),
        (title: "Gemini API 密钥", keywords: ["屏幕助手", "gemini", "api", "密钥", "key"]),
        (title: "输入 Gemini API 密钥", keywords: ["屏幕助手", "gemini", "api", "密钥"]),
        (title: "显示模式", keywords: ["屏幕助手", "弹出窗口", "面板", "popover"]),
        (title: "附件", keywords: ["屏幕助手", "文件", "附件"]),
        (title: "录制状态", keywords: ["屏幕助手", "录音", "录制"]),
        (title: "清除所有文件", keywords: ["屏幕助手", "清除", "附件", "录音"]),
    ]
}
