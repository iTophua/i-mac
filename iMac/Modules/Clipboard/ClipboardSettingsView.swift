import AppKit
import SwiftUI

/// 剪贴板模块设置页：容量/过期/黑名单 app/隐身模式/存储占用
struct ClipboardSettingsView: View {
    @ObservedObject private var monitor = ClipboardMonitor.shared
    @AppStorage("clipboard.maxItems") private var maxItems = 1000
    @AppStorage("clipboard.expiryDays") private var expiryDays = 90
    @AppStorage("clipboard.sourceBlacklist") private var blacklistRaw = ""

    @State private var storageText = "计算中…"

    private var blacklist: [String] {
        blacklistRaw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        Form {
            // 快捷键置于首项：与截图/翻译/终端等模块统一（全局约定）
            ModuleHotkeySection(moduleID: "clipboard", entries: ModuleHotkeys.entries(for: "clipboard"))

            Section("采集") {
                Toggle("暂停记录（隐身模式）", isOn: Binding(
                    get: { monitor.isPaused },
                    set: { monitor.setPaused($0) }
                ))
                LabeledContent("已采集") {
                    Text("\(monitor.capturedCount) 条")
                        .foregroundStyle(.secondary)
                }
            }

            Section("容量") {
                compactStepper("历史上限", value: $maxItems, range: 100...10000, step: 100, unit: "条")
                    .onChange(of: maxItems) { _, newValue in
                        ClipboardStore.shared.config.maxItems = newValue
                    }
                compactStepper("过期时间", value: $expiryDays, range: 7...365, step: 7, unit: "天")
                    .onChange(of: expiryDays) { _, newValue in
                        ClipboardStore.shared.config.expiryDays = newValue
                    }
                LabeledContent("当前占用") {
                    Text(storageText)
                        .foregroundStyle(.secondary)
                }
                Button("立即清理过期与超额条目") {
                    ClipboardStore.shared.trimNow()
                    refreshStorage()
                }
            }

            Section("来源 app 黑名单") {
                LabeledContent("说明") {
                    Text("黑名单 app 复制的内容不会被记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if blacklist.isEmpty {
                    Text("（空）")
                        .foregroundStyle(Ink.textDim.color)
                } else {
                    ForEach(blacklist, id: \.self) { bundleID in
                        HStack {
                            ClipboardSourceIcon(bundleID: bundleID)
                                .frame(width: 16, height: 16)
                            Text(bundleID)
                                .font(.system(.caption, design: .monospaced))
                            Spacer()
                            Button(role: .destructive) {
                                blacklistRaw = blacklist
                                    .filter { $0 != bundleID }
                                    .joined(separator: "\n")
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Button("添加 app…") {
                    addAppToBlacklist()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("剪贴板")
        .onAppear { refreshStorage() }
    }

    private func refreshStorage() {
        let size = ClipboardStore.shared.totalSizeBytes()
        storageText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    /// 紧凑步进器：小号 -/+ 按钮 + 数值，替代 form grouped 默认的大号 Stepper
    private func compactStepper(_ title: String, value: Binding<Int>,
                                range: ClosedRange<Int>, step: Int, unit: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                stepperButton(icon: "minus") {
                    value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                }
                Text("\(value.wrappedValue) \(unit)")
                    .font(.callout.monospacedDigit())
                    .frame(minWidth: 64, alignment: .center)
                stepperButton(icon: "plus") {
                    value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                }
            }
        }
    }

    private func stepperButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 20, height: 20)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
    }

    private func addAppToBlacklist() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else { return }
        var list = blacklist
        guard !list.contains(bundleID) else { return }
        list.append(bundleID)
        blacklistRaw = list.joined(separator: "\n")
    }
}
