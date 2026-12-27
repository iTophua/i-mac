import Defaults
import SwiftUI

// MARK: - 快捷指令

/// 快捷指令页（对标 NookX 的快捷指令页）：上面两个按键位置，下面的快捷指令库从系统的「快捷指令」App 里读
///（`/usr/bin/shortcuts list`），能搜、能直接点「添加」放进空着的位置；点在主页的快捷指令组件上就运行。
struct IslandShortcutsPage: View {
    @ObservedObject private var runner = IslandShortcutRunner.shared
    @Default(.islandShortcutNames) private var names
    @State private var query = ""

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
                if !runner.available.isEmpty {
                    IslandStackedRow(title: "搜索快捷指令", valueText: "\(filtered.count) / \(runner.available.count)") {
                        TextField("搜索快捷指令…", text: $query)
                            .textFieldStyle(.roundedBorder)
                    }
                    if filtered.isEmpty {
                        IslandInlineRow(title: "没有匹配的快捷指令") { EmptyView() }
                    } else {
                        ForEach(filtered, id: \.self) { name in
                            libraryRow(name)
                        }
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

    /// 快捷指令库里的一行：系统快捷指令的名字 + 右边「添加」/「已添加」
    private func libraryRow(_ name: String) -> some View {
        let slot = slotIndex(holding: name)
        let canAdd = hasEmptySlot
        return IslandIconRow(
            tile: IslandTile("bolt.fill", tint: .indigo, size: 26, radius: 7),
            title: name,
            subtitle: rowSubtitle(name, slot: slot),
            trailing: {
                IslandPillButton(
                    title: slot == nil ? "添加" : "已添加",
                    systemImage: slot == nil ? "plus" : nil,
                    style: .gray,
                    enabled: slot == nil && canAdd
                ) {
                    add(name)
                }
                .help(slot != nil ? "已经放在按键位置上了" : (canAdd ? "放进空着的按键位置" : "两个位置都满了，先把上面的一个改成「未选择」"))
            }
        )
    }

    private func rowSubtitle(_ name: String, slot: Int?) -> String? {
        if let slot { return "已放在\(slot == 0 ? "第一个" : "第二个")快捷指令" }
        if !hasEmptySlot { return "两个位置都满了，先把上面的一个改成「未选择」" }
        return nil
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

    private var filtered: [String] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return runner.available }
        return runner.available.filter { $0.lowercased().contains(text) }
    }

    private static func label(_ name: String) -> String {
        name.isEmpty ? "未选择" : name
    }

    private func name(at index: Int) -> String {
        guard names.indices.contains(index) else { return "" }
        return names[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func slotIndex(holding name: String) -> Int? {
        (0..<2).first { self.name(at: $0) == name }
    }

    private var hasEmptySlot: Bool {
        (0..<2).contains { name(at: $0).isEmpty }
    }

    /// 把快捷指令放进第一个空着的位置（两个都满了就不动）
    private func add(_ name: String) {
        guard slotIndex(holding: name) == nil else { return }
        var updated = names
        while updated.count < 2 { updated.append("") }
        let firstEmpty = updated[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? 0
            : (updated[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : nil)
        guard let index = firstEmpty else { return }
        updated[index] = name
        names = updated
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
