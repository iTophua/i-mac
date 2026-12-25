import Defaults
import SwiftUI

// MARK: - 快捷指令

/// 快捷指令页（对标 NookX 的快捷指令页）：两个槽位，从系统的「快捷指令」App 里选（最多 2 个），
/// 主页的快捷指令组件上点按键就运行，结果显示在刘海下方。列表走 `/usr/bin/shortcuts list`
struct IslandShortcutsPage: View {
    @ObservedObject private var runner = IslandShortcutRunner.shared
    @Default(.islandShortcutNames) private var names

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("快捷指令", icon: "bolt.fill", reset: IslandReset([.init(.islandShortcutNames)])) {
                IslandPopupRow(title: "第一个快捷指令",
                               selection: slotBinding(0),
                               options: options(for: 0),
                               titles: Self.label, width: 180)
                IslandPopupRow(title: "第二个快捷指令",
                               selection: slotBinding(1),
                               options: options(for: 1),
                               titles: Self.label, width: 180)
                IslandInlineRow(title: "快捷指令列表",
                                info: "从系统的「快捷指令」App 里读；最多放两个，点按键就运行，结果显示在刘海下方") {
                    IslandPillButton(title: "刷新", systemImage: "arrow.clockwise", style: .gray) {
                        runner.refresh(force: true)
                    }
                }
            }
            if let notice {
                Text(notice)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 6)
            }
        }
        .onAppear { runner.refresh() }
    }

    /// 页底的一句说明：还没读到列表、或系统里一个快捷指令都没有 / 选的被删了
    private var notice: String? {
        if !runner.hasRefreshed { return "正在读取系统里的快捷指令…" }
        if runner.loadFailed, runner.available.isEmpty {
            return "读取系统的快捷指令失败了，点上面的「刷新」再试一次。"
        }
        if runner.available.isEmpty {
            return "还没有快捷指令：先在系统的「快捷指令」App 里创建一个，再点上面的「刷新」。"
        }
        let missing = (0..<2).map { name(at: $0) }.filter { !$0.isEmpty && !runner.available.contains($0) }
        if !missing.isEmpty {
            return "「\(missing.joined(separator: "」「"))」在系统的快捷指令里没找到，可能已经被删掉或改名了。"
        }
        return nil
    }

    private static func label(_ name: String) -> String {
        name.isEmpty ? "未选择" : name
    }

    private func name(at index: Int) -> String {
        guard names.indices.contains(index) else { return "" }
        return names[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 一个槽位的候选：最前面是「未选择」，然后是系统里的快捷指令（另一个槽位已经在用的不列），
    /// 现在设的这个即使不在系统列表里也留着，不然选不回去
    private func options(for index: Int) -> [String] {
        let current = name(at: index)
        let other = name(at: index == 0 ? 1 : 0)
        var list = [""]
        for candidate in runner.available where candidate != other && !list.contains(candidate) {
            list.append(candidate)
        }
        if !current.isEmpty && !list.contains(current) {
            list.append(current)
        }
        return list
    }

    private func slotBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { name(at: index) },
            set: { newValue in
                var updated = names
                while updated.count < 2 { updated.append("") }
                updated[index] = newValue
                names = updated
            }
        )
    }
}
