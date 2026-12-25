import AppKit
import Defaults
import SwiftUI

// MARK: - 快捷指令卡片

/// 主页上的快捷指令小组件（对标 NookX 的快捷指令卡）：两行药丸按钮，点一下就运行那个快捷指令，
/// 结果显示在刘海下方（统一通知的胶囊）。还没选的时候是两行「未选择快捷指令」的占位；
/// 底部一颗小钮去设置里选（最多 2 个）
struct IslandShortcutsCard: View {
    @ObservedObject private var runner = IslandShortcutRunner.shared
    @Default(.islandShortcutNames) private var names

    /// 固定两个槽位（空串 = 没选，画占位）
    private var slots: [String] {
        (0..<2).map { index in
            guard names.indices.contains(index) else { return "" }
            return names[index].trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, name in
                if name.isEmpty {
                    placeholder
                } else {
                    pill(name)
                }
            }
            Spacer(minLength: 0)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { runner.refresh() }
    }

    private func pill(_ name: String) -> some View {
        Button {
            runner.run(name)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if runner.isRunning(name) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.7)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(runner.isRunning(name))
        .help("运行快捷指令「\(name)」")
        .accessibilityLabel("运行快捷指令「\(name)」")
    }

    private var placeholder: some View {
        Button {
            openSettings()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                Text("未选择快捷指令")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.04))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("在设置里选一个快捷指令")
        .accessibilityLabel("未选择快捷指令，去设置里选")
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text("快捷指令")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
            Spacer(minLength: 0)
            Button {
                openSettings()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.1)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("在设置里选要放的快捷指令")
            .accessibilityLabel("选择快捷指令")
        }
        .frame(height: 16)
    }

    private func openSettings() {
        IslandSettingsRouter.shared.go(to: .page(.shortcuts))
        ModuleSettingsShortcut.open(moduleID: "notch")
    }
}
