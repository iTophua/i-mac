import AppKit
import Defaults
import SwiftUI

// MARK: - 页面

/// 「功能增强 › 第三方扩展」子页：第三方扩展的全局开关和各应用的权限（来自上游的 `ExtensionsSettingsView`）。
/// 外接屏工具的联动和按键步长在「HUD 与屏幕提示」子页里，这里不重复
struct IslandExtensionsSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandExtensionsGlobalSection()
            IslandExtensionsAppsSection()
        }
    }
}


// MARK: - 共用的小件

/// 状态用的三个颜色（上游用的是系统的绿 / 橙 / 灰 / 红）
private enum ExtensionsStatusColor {
    static let ok = Color(islandHex: 0x34C759)
    static let warn = Color(islandHex: 0xFF9F0A)
    static let bad = Color(islandHex: 0xFF453A)
}

/// 卡片里的说明小字：跟在相关的那一行下面。按 Markdown 解析，说明里的链接（BetterDisplay / Lunar 的主页）能点
private struct ExtensionsNote: View {
    let text: String

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
            .padding(.bottom, IslandTheme.Metric.rowPadding)
    }
}

// MARK: - 第三方扩展

/// 第三方应用（走 AtollExtensionKit）能往灵动岛上放什么。上游分区的标题是「全局设置」，
/// 放在这一页里叫「扩展」更清楚
private struct IslandExtensionsGlobalSection: View {
    @Default(.enableThirdPartyExtensions) private var extensionsEnabled
    @Default(.enableExtensionLiveActivities) private var liveActivities
    @Default(.enableExtensionLockScreenWidgets) private var lockScreenWidgets
    @Default(.enableExtensionNotchExperiences) private var notchExperiences
    @Default(.enableExtensionNotchTabs) private var notchTabs
    @Default(.enableExtensionNotchMinimalisticOverrides) private var minimalisticOverrides
    @Default(.enableExtensionNotchInteractiveWebViews) private var interactiveWebViews
    @Default(.extensionDiagnosticsLoggingEnabled) private var diagnosticsLogging

    var body: some View {
        IslandSection("第三方扩展", icon: "puzzlepiece.extension", reset: IslandReset([
            .init(.enableThirdPartyExtensions),
            .init(.enableExtensionLiveActivities),
            .init(.enableExtensionLockScreenWidgets),
            .init(.enableExtensionNotchExperiences),
            .init(.enableExtensionNotchTabs),
            .init(.enableExtensionNotchMinimalisticOverrides),
            .init(.enableExtensionNotchInteractiveWebViews),
            .init(.extensionDiagnosticsLoggingEnabled),
        ])) {
            IslandIconRow(
                tile: IslandTile("puzzlepiece.extension", tint: .steel, size: 26, radius: 7),
                title: "启用第三方扩展",
                subtitle: "开了以后，用 AtollExtensionKit 的应用可以在灵动岛上显示实时活动、锁屏小组件和自己的专属页面；具体放什么在下面开关，单个应用的权限在最下面"
            ) {
                IslandToggle(isOn: $extensionsEnabled, label: "启用第三方扩展")
            }
            if extensionsEnabled {
                IslandToggleRow(title: "允许扩展实时活动", info: "扩展可以往灵动岛上发实时活动", isOn: $liveActivities)
                IslandToggleRow(title: "允许扩展锁屏小组件", info: "扩展可以往锁屏上放小组件", isOn: $lockScreenWidgets)
                IslandToggleRow(title: "允许扩展刘海体验", info: "扩展可以在灵动岛里放一个自己的专属页面", isOn: $notchExperiences)
                // 下面三项是「刘海体验」的子项，它开着才出（和上游一致）
                if notchExperiences {
                    IslandToggleRow(title: "显示扩展标签页", info: "给每个扩展页面在页签栏里留一格", isOn: $notchTabs)
                    IslandToggleRow(title: "允许扩展切到极简界面", info: "扩展可以自己把灵动岛换成极简界面", isOn: $minimalisticOverrides)
                    IslandToggleRow(title: "允许交互式网页内容", info: "扩展的页面里可以放能点的网页", isOn: $interactiveWebViews)
                }
                IslandToggleRow(title: "启用扩展诊断日志", isOn: $diagnosticsLogging)
            }
        }
    }
}

// MARK: - 应用权限

/// 已经请求过权限的应用，每个一行（上游的扩展条目行，原样装进来，点开能授权 / 撤销 / 移除）。
/// 扩展总开关关着时不出（和上游一致；这里没有可重置的键）
private struct IslandExtensionsAppsSection: View {
    @Default(.enableThirdPartyExtensions) private var extensionsEnabled
    @ObservedObject private var authManager = ExtensionAuthorizationManager.shared
    @State private var searchText = ""
    @State private var selectedEntry: ExtensionAuthorizationEntry?
    @State private var showingRemoveConfirmation = false

    /// 上游的 filteredEntries：按应用名或 bundle id 搜
    private var filteredEntries: [ExtensionAuthorizationEntry] {
        guard !searchText.isEmpty else { return authManager.entries }
        let query = searchText.lowercased()
        return authManager.entries.filter {
            $0.bundleIdentifier.lowercased().contains(query) || $0.appName.lowercased().contains(query)
        }
    }

    var body: some View {
        if extensionsEnabled {
            IslandLabeledSection("lock.shield", "应用权限") {
                IslandCard {
                    if authManager.entries.isEmpty {
                        emptyState
                    } else {
                        // 超过三个应用才出搜索框（和上游一致）
                        if authManager.entries.count > 3 {
                            IslandStackedRow(title: "搜索扩展", valueText: "\(authManager.entries.count) 个应用") {
                                TextField("搜索扩展...", text: $searchText)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        ForEach(filteredEntries) { entry in
                            ExtensionEntryRow(entry: entry) {
                                selectedEntry = entry
                                showingRemoveConfirmation = true
                            }
                        }
                        statusLegend
                    }
                }
                .alert("移除扩展", isPresented: $showingRemoveConfirmation, presenting: selectedEntry) { entry in
                    Button("取消", role: .cancel) { }
                    Button("移除", role: .destructive) {
                        authManager.removeEntry(bundleIdentifier: entry.bundleIdentifier)
                        selectedEntry = nil
                    }
                } message: { entry in
                    Text("要把 \(entry.appName) 从已授权的扩展里移除吗？这会关掉它正在显示的所有实时活动、锁屏小组件和刘海体验。")
                }
            }
        }
    }

    /// 还没有应用来请求过权限时的空状态
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(IslandTheme.Palette.secondaryText)
            Text("暂无扩展")
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
            Text("用 AtollExtensionKit 的应用来请求权限后，会出现在这里")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    /// 状态图标和颜色的对照（上游这一段的小字说明）
    private var statusLegend: some View {
        HStack(spacing: 16) {
            legendItem("checkmark.circle.fill", color: ExtensionsStatusColor.ok, title: "已授权")
            legendItem("clock.fill", color: ExtensionsStatusColor.warn, title: "待处理")
            legendItem("xmark.circle.fill", color: ExtensionsStatusColor.bad, title: "已拒绝 / 已撤销")
        }
        .padding(.top, 10)
        .padding(.bottom, IslandTheme.Metric.rowPadding)
    }

    private func legendItem(_ symbol: String, color: Color, title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
        }
    }
}

// MARK: - 搜索

extension IslandExtensionsSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 外接屏联动和按键步长在「HUD 与屏幕提示」子页里（上游这段也只在 HUD 页签里），这里不重复
(title: "启用第三方扩展", keywords: ["扩展", "第三方", "extension"]),
        (title: "允许扩展实时活动", keywords: ["扩展", "实时活动"]),
        (title: "允许扩展锁屏小组件", keywords: ["扩展", "锁屏", "小组件"]),
        (title: "允许扩展刘海体验", keywords: ["扩展", "刘海体验", "灵动岛"]),
        (title: "显示扩展标签页", keywords: ["扩展", "标签页", "页签"]),
        (title: "允许扩展切到极简界面", keywords: ["扩展", "极简", "界面"]),
        (title: "允许交互式网页内容", keywords: ["扩展", "网页", "交互"]),
        (title: "启用扩展诊断日志", keywords: ["扩展", "诊断", "日志"]),
        // 应用权限
        (title: "搜索扩展", keywords: ["扩展", "搜索", "应用权限", "授权"]),
    ]
}
