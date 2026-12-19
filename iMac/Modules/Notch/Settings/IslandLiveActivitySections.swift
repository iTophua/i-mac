import Defaults
import SwiftUI

// MARK: - 页面

/// 「实时活动 › 更多 › 实时活动卡片」点进来的页面：上游 `LiveActivitiesSettings` 那张旧式表单换成的行。
/// 六段和上游一一对应；键、禁用条件、状态行都照上游。每段一个结构体，免得整页的泛型嵌套太深
struct IslandLiveActivitySections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandLiveRecordingSection()
            IslandLiveFocusSection()
            IslandLiveCapsLockSection()
            IslandLivePrivacySection()
            IslandLiveMediaSection()
            IslandLiveReminderSection()
        }
    }
}

// MARK: - 屏幕录制

private struct IslandLiveRecordingSection: View {
    @Default(.enableScreenRecordingDetection) private var detectionEnabled
    @Default(.showRecordingIndicator) private var showIndicator
    @Default(.recordingControlMode) private var controlMode
    @Default(.recordingHoverStyle) private var hoverStyle
    @ObservedObject private var recordingManager = ScreenRecordingManager.shared

    var body: some View {
        IslandSection("屏幕录制", icon: "record.circle", reset: IslandReset([
            .init(.enableScreenRecordingDetection), .init(.showRecordingIndicator),
            .init(.recordingControlMode), .init(.recordingHoverStyle),
        ])) {
            IslandIconRow(
                tile: IslandTile("record.circle", tint: .tomato, size: 26, radius: 7),
                title: "启用屏幕录制检测",
                subtitle: "录屏时在刘海上亮一个红色提示",
                info: "靠系统的私有接口实时发现录屏，不用一直轮询"
            ) {
                IslandToggle(isOn: $detectionEnabled, label: "启用屏幕录制检测")
            }
            IslandToggleRow(title: "显示录制指示器", isOn: $showIndicator, enabled: detectionEnabled)
            IslandSegmentRow(
                title: "录制控件",
                info: "「仅指示器」让录制实时活动保持被动显示；「带停止按钮」则启用原生录制控制",
                selection: $controlMode,
                options: RecordingControlMode.allCases,
                titles: \.title,
                enabled: detectionEnabled
            )
            IslandSegmentRow(
                title: "录制悬浮样式",
                info: "默认使用展开的录制悬浮面板；内嵌则把停止按钮留在刘海高度内",
                selection: $hoverStyle,
                options: RecordingHoverStyle.allCases,
                titles: \.title,
                enabled: detectionEnabled && showIndicator && controlMode == .withStopButton
            )
            // 状态行：开始监听以后才出来
            if recordingManager.isMonitoring {
                IslandInlineRow(title: "检测状态") {
                    IslandLiveStatusText(
                        text: recordingManager.isRecording ? "检测到录制" : "活跃 - 未录制",
                        tint: recordingManager.isRecording ? IslandLiveStatusColor.red : IslandLiveStatusColor.green
                    )
                }
            }
        }
    }
}

// MARK: - 专注模式

/// 上游的段名叫 Do Not Disturb，行里说的都是「专注模式」，这里就叫专注模式
private struct IslandLiveFocusSection: View {
    @Default(.enableDoNotDisturbDetection) private var detectionEnabled
    @Default(.showDoNotDisturbIndicator) private var showIndicator
    @Default(.showDoNotDisturbLabel) private var showLabel
    @Default(.focusIndicatorNonPersistent) private var nonPersistent
    @ObservedObject private var doNotDisturbManager = DoNotDisturbManager.shared
    @ObservedObject private var fullDiskAccess = FullDiskAccessPermissionStore.shared

    var body: some View {
        IslandSection("专注模式", icon: "moon.fill", reset: IslandReset([
            .init(.enableDoNotDisturbDetection), .init(.showDoNotDisturbIndicator),
            .init(.showDoNotDisturbLabel), .init(.focusIndicatorNonPersistent),
        ])) {
            // 自定义的专注图标、颜色和标签要完全磁盘访问，普通的专注检测不需要（上游这里是一块权限提示）
            if !fullDiskAccess.isAuthorized {
                IslandInlineRow(
                    title: "需要「完全磁盘访问」权限",
                    info: "自定义的专注图标、颜色和标签要它；普通的专注模式检测不需要"
                ) {
                    IslandPillButton(title: "请求访问") {
                        fullDiskAccess.requestAccessPrompt()
                    }
                    IslandPillButton(title: "打开系统设置") {
                        fullDiskAccess.openSystemSettings()
                    }
                }
            }
            IslandIconRow(
                tile: IslandTile("moon.fill", tint: .indigo, size: 26, radius: 7),
                title: "启用专注模式检测",
                subtitle: "开了专注模式或勿扰时在岛上提示"
            ) {
                IslandToggle(isOn: $detectionEnabled, label: "启用专注模式检测")
            }
            IslandToggleRow(title: "显示专注指示器", isOn: $showIndicator, enabled: detectionEnabled)
            IslandToggleRow(
                title: "显示专注标签",
                info: nonPersistent
                    ? "启用简短提示模式时，标签将强制为紧凑开/关文本"
                    : "在指示器中显示活跃的专注模式名称",
                isOn: $showLabel,
                enabled: detectionEnabled && !nonPersistent
            )
            IslandToggleRow(
                title: "以简短提示显示专注模式",
                info: "启用时，专注模式短暂显示（开/关）后折叠而非保持可见",
                isOn: $nonPersistent,
                enabled: detectionEnabled
            )
            statusRow
        }
        .onAppear {
            fullDiskAccess.refreshStatus()
        }
    }

    /// 「专注状态」：上游一直显示这一行，没在监听时写「已禁用」
    @ViewBuilder
    private var statusRow: some View {
        IslandInlineRow(title: "专注状态") {
            if doNotDisturbManager.isMonitoring {
                if doNotDisturbManager.isDoNotDisturbActive {
                    IslandLiveStatusText(
                        text: doNotDisturbManager.currentFocusModeName.isEmpty ? "专注模式已开启" : doNotDisturbManager.currentFocusModeName,
                        tint: IslandLiveStatusColor.purple
                    )
                } else {
                    IslandLiveStatusText(text: "活跃 - 无专注模式", tint: IslandLiveStatusColor.green)
                }
            } else {
                IslandLiveStatusText(text: "已禁用", tint: nil)
            }
        }
    }
}

// MARK: - Caps Lock 指示器 / 隐私指示器

private struct IslandLiveCapsLockSection: View {
    @Default(.enableCapsLockIndicator) private var indicatorEnabled
    @Default(.showCapsLockLabel) private var showLabel
    @Default(.capsLockIndicatorTintMode) private var tintMode

    var body: some View {
        IslandSection("Caps Lock 指示器", icon: "capslock", reset: IslandReset([
            .init(.enableCapsLockIndicator), .init(.showCapsLockLabel), .init(.capsLockIndicatorTintMode),
        ])) {
            IslandIconRow(
                tile: IslandTile("capslock", tint: .amber, size: 26, radius: 7),
                title: "显示 Caps Lock 指示器",
                subtitle: "开启大写锁定时弹一个刘海提示，可以带标签、换颜色"
            ) {
                IslandToggle(isOn: $indicatorEnabled, label: "显示 Caps Lock 指示器")
            }
            IslandToggleRow(title: "显示 Caps Lock 标签", isOn: $showLabel, enabled: indicatorEnabled)
            IslandSegmentRow(
                title: "Caps Lock 颜色",
                selection: $tintMode,
                options: CapsLockIndicatorTintMode.allCases,
                titles: \.displayName,
                enabled: indicatorEnabled
            )
        }
    }
}

private struct IslandLivePrivacySection: View {
    @Default(.enableCameraDetection) private var cameraDetection
    @Default(.enableMicrophoneDetection) private var microphoneDetection
    @ObservedObject private var privacyManager = PrivacyIndicatorManager.shared

    var body: some View {
        IslandSection("隐私指示器", icon: "camera.fill", reset: IslandReset([
            .init(.enableCameraDetection), .init(.enableMicrophoneDetection),
        ])) {
            IslandIconRow(
                tile: IslandTile("camera.fill", tint: .green, size: 26, radius: 7),
                title: "启用相机检测",
                subtitle: "相机在用时岛上出绿色图标，麦克风在用时出黄色图标",
                info: "靠系统的事件回调发现，不用一直轮询"
            ) {
                IslandToggle(isOn: $cameraDetection, label: "启用相机检测")
            }
            IslandToggleRow(title: "启用麦克风检测", isOn: $microphoneDetection)
            // 状态行：开始监听以后才出来
            if privacyManager.isMonitoring {
                IslandInlineRow(title: "相机状态") {
                    if privacyManager.cameraActive {
                        IslandLiveStatusText(text: "相机已激活", tint: IslandLiveStatusColor.green)
                    } else {
                        IslandLiveStatusText(text: "不活跃", tint: nil)
                    }
                }
                IslandInlineRow(title: "麦克风状态") {
                    if privacyManager.microphoneActive {
                        IslandLiveStatusText(text: "麦克风已激活", tint: IslandLiveStatusColor.yellow)
                    } else {
                        IslandLiveStatusText(text: "不活跃", tint: nil)
                    }
                }
            }
        }
    }
}

// MARK: - 媒体 / 提醒实时活动

private struct IslandLiveMediaSection: View {
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 协调器上的 @AppStorage 不发变更通知：段里自己观察同一个键，重置之后开关才跟着翻回去
    @AppStorage("musicLiveActivityEnabled") private var musicLiveActivityObserved = true

    var body: some View {
        IslandSection("媒体实时活动", icon: "music.note", reset: IslandReset([
            // 不是 Defaults 键，是协调器上的 @AppStorage：只能走自定义的重置项
            .init(
                name: "musicLiveActivityEnabled",
                isDefault: { coordinator.musicLiveActivityEnabled },
                reset: { coordinator.musicLiveActivityEnabled = true }
            ),
        ])) {
            IslandIconRow(
                tile: IslandTile("music.note", tint: .magenta, size: 26, radius: 7),
                title: "启用音乐实时活动",
                subtitle: "放着歌的时候刘海里是封面、歌名和频谱；速览和歌词在「流光声域」里设置"
            ) {
                // .animation() 照上游：拨开关时实时活动有过渡
                IslandToggle(isOn: $coordinator.musicLiveActivityEnabled.animation(), label: "启用音乐实时活动")
            }
        }
    }
}

private struct IslandLiveReminderSection: View {
    @Default(.enableReminderLiveActivity) private var enabled

    var body: some View {
        IslandSection("提醒实时活动", icon: "bell.badge", reset: IslandReset([.init(.enableReminderLiveActivity)])) {
            IslandIconRow(
                tile: IslandTile("bell.badge", tint: .coral, size: 26, radius: 7),
                title: "启用提醒实时活动",
                subtitle: "提醒快到点时，收起的刘海里出一张倒计时卡片；样式和锁屏小组件在「日历」里设置"
            ) {
                IslandToggle(isOn: $enabled, label: "启用提醒实时活动")
            }
        }
    }
}

// MARK: - 本页自己用的小零件

/// 状态文字用的几个系统色（主题里只有灰字，红黄绿紫这里自己定）
private enum IslandLiveStatusColor {
    static let green = Color(islandHex: 0x34C759)
    static let yellow = Color(islandHex: 0xFFD60A)
    static let red = Color(islandHex: 0xFF453A)
    static let purple = Color(islandHex: 0xBF5AF2)
}

/// 「现在怎么样」那一小段：一个圆点 + 一句状态，放在检测类功能的「xx 状态」行右边
private struct IslandLiveStatusText: View {
    let text: String
    /// 没有颜色就是灰字、不带点（没在监听、不活跃）
    var tint: Color?

    var body: some View {
        HStack(spacing: 5) {
            if let tint {
                Circle().fill(tint).frame(width: 6, height: 6)
            }
            Text(text)
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(tint ?? IslandTheme.Palette.secondaryText)
                .lineLimit(1)
        }
        .frame(height: IslandTheme.Metric.labelHeight)
    }
}

// MARK: - 搜索

extension IslandLiveActivitySections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        ("启用屏幕录制检测", ["录屏", "屏幕录制", "检测", "共享屏幕"]),
        ("显示录制指示器", ["录屏", "指示器", "红点"]),
        ("录制控件", ["录屏", "停止按钮", "控件"]),
        ("录制悬浮样式", ["录屏", "悬浮", "内嵌", "悬停"]),
        ("启用专注模式检测", ["专注", "专注模式", "勿扰", "免打扰"]),
        ("显示专注指示器", ["专注", "专注模式", "指示器", "勿扰"]),
        ("显示专注标签", ["专注", "专注模式", "标签", "名字"]),
        ("以简短提示显示专注模式", ["专注", "专注模式", "简短", "提示", "折叠"]),
        ("显示 Caps Lock 指示器", ["Caps Lock", "大写锁定", "指示器"]),
        ("显示 Caps Lock 标签", ["Caps Lock", "大写锁定", "标签"]),
        ("Caps Lock 颜色", ["Caps Lock", "大写锁定", "颜色"]),
        ("启用相机检测", ["相机", "摄像头", "隐私", "指示器"]),
        ("启用麦克风检测", ["麦克风", "隐私", "指示器"]),
        ("启用音乐实时活动", ["音乐", "实时活动", "播放", "媒体"]),
        ("启用提醒实时活动", ["提醒", "实时活动"]),
    ]
}
