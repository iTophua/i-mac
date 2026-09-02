import AppKit
import SwiftUI

/// 灵动岛设置页（Atoll Appearance 分区同构）：
/// 尺寸/圆角/动画/悬停行为实时生效。
struct NotchSettingsPage: View {
    @State private var openWidth: Double = NotchSettings.openWidth
    @State private var extraClosedWidth: Double = NotchSettings.extraClosedWidth
    @State private var cornerRadius: Double = NotchSettings.bottomCornerRadius
    @State private var animationDuration: Double = NotchSettings.animationDuration
    @State private var hoverDelay: Double = NotchSettings.hoverOpenDelay
    @State private var closeDelay: Double = NotchSettings.closeDelay
    @State private var hoverToOpen: Bool = NotchSettings.hoverToOpen
    @State private var enableShadow: Bool = NotchSettings.enableShadow
    @State private var defaultTab: String = NotchSettings.defaultTab
    @State private var sneakPeekEnabled: Bool = UserDefaults.standard.object(forKey: "notch.sneakPeek") == nil ? true : UserDefaults.standard.bool(forKey: "notch.sneakPeek")

    var body: some View {
        Form {
            Section("行为") {
                Picker("默认展开", selection: $defaultTab) {
                    Text("媒体").tag("media")
                    Text("监控").tag("stats")
                    Text("剪贴板").tag("clipboard")
                }
                Toggle("悬停展开", isOn: $hoverToOpen)
                Toggle("展开阴影", isOn: $enableShadow)
                Toggle("换歌自动预览", isOn: $sneakPeekEnabled)
            }

            Section("尺寸") {
                LabeledContent("展开宽度") {
                    HStack {
                        Slider(value: $openWidth, in: 480...1200, step: 20)
                        Text("\(Int(openWidth)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                LabeledContent("闭合额外宽度") {
                    HStack {
                        Slider(value: $extraClosedWidth, in: 0...200, step: 10)
                        Text("\(Int(extraClosedWidth)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                LabeledContent("展开圆角") {
                    HStack {
                        Slider(value: $cornerRadius, in: 8...36, step: 2)
                        Text("\(Int(cornerRadius)) pt")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
            }

            Section("动画") {
                LabeledContent("开合动画时长") {
                    HStack {
                        Slider(value: $animationDuration, in: 0...0.8, step: 0.02)
                        Text(String(format: "%.2fs", animationDuration))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                LabeledContent("动画关闭") {
                    Text(animationDuration == 0 ? "是（即时开合）" : "否")
                        .foregroundStyle(.secondary)
                }
            }

            Section("悬停行为") {
                LabeledContent("展开延时") {
                    HStack {
                        Slider(value: $hoverDelay, in: 0...1, step: 0.05)
                        Text(String(format: "%.2fs", hoverDelay))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
                LabeledContent("收起延时") {
                    HStack {
                        Slider(value: $closeDelay, in: 0.2...2, step: 0.1)
                        Text(String(format: "%.1fs", closeDelay))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 60, alignment: .trailing)
                    }
                }
            }

            Section("说明") {
                Text("修改立即生效，可直接把鼠标移到刘海上试手感。\n完整外观设置（主题/药丸模式/刘海最小高度等）随后续版本陆续补充。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("灵动岛")
        .onChange(of: openWidth) { _, newValue in NotchSettings.openWidth = newValue }
        .onChange(of: extraClosedWidth) { _, newValue in NotchSettings.extraClosedWidth = newValue }
        .onChange(of: cornerRadius) { _, newValue in NotchSettings.bottomCornerRadius = newValue }
        .onChange(of: animationDuration) { _, newValue in NotchSettings.animationDuration = newValue }
        .onChange(of: hoverDelay) { _, newValue in NotchSettings.hoverOpenDelay = newValue }
        .onChange(of: closeDelay) { _, newValue in NotchSettings.closeDelay = newValue }
        .onChange(of: hoverToOpen) { _, newValue in NotchSettings.hoverToOpen = newValue }
        .onChange(of: enableShadow) { _, newValue in NotchSettings.enableShadow = newValue }
        .onChange(of: defaultTab) { _, newValue in NotchSettings.defaultTab = newValue }
        .onChange(of: sneakPeekEnabled) { _, newValue in UserDefaults.standard.set(newValue, forKey: "notch.sneakPeek") }
    }
}
