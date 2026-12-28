import Defaults
import SwiftUI

// MARK: - 待办

/// 待办页（对标 NookX 的待办页）。iMac 的待办是本机自己记的（`IslandTodoStore`），不和系统「提醒事项」同步——
/// NookX 的「与提醒事项同步待办」那段这里不做假开关；段照 iMac 有的来：待办（排序方式、显示已完成的）→
/// 整理（今天的计数、清空已完成的）→ 怎么用。待办是主页上的小组件，开没开在主页「展开态组件」里管
struct IslandTodoPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandTodoSettingsSection()
            IslandTodoSummarySection()
            IslandTodoHelpSection()
            Text("待办只记在这台 Mac 上，还没有和系统「提醒事项」同步。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .padding(.leading, 6)
        }
    }
}

/// 「待办」：排序方式、显示已完成的
private struct IslandTodoSettingsSection: View {
    @Default(.islandTodoSort) private var sortMode
    @Default(.islandTodoShowsCompleted) private var showsCompleted

    var body: some View {
        IslandSection("待办", icon: "checklist", reset: IslandReset([
            .init(.islandTodoSort), .init(.islandTodoShowsCompleted),
        ])) {
            IslandPopupRow(title: "排序方式",
                           info: "主页的待办组件里，所选那一天的待办按这个顺序排",
                           selection: $sortMode, options: IslandTodoSort.allCases,
                           titles: { $0.title }, width: 120)
            IslandToggleRow(title: "显示已完成的待办",
                            info: "打勾的留在列表里（划掉），不会消失",
                            isOn: $showsCompleted)
        }
    }
}

/// 「整理」：今天有几项 / 完成几项（只读），加一个清空已完成（点了先确认）
private struct IslandTodoSummarySection: View {
    @ObservedObject private var store = IslandTodoStore.shared
    @State private var confirmsClear = false

    var body: some View {
        let today = store.counts(on: Date())
        let completed = store.completedCount
        IslandLabeledSection("chart.bar.fill", "整理") {
            IslandCard {
                IslandIconRow(tile: IslandTile("checkmark.circle.fill", tint: .amber, size: 26, radius: 7),
                              title: "今天的待办",
                              subtitle: today.total == 0
                                  ? "今天还没有待办"
                                  : "\(today.total) 项 · 已完成 \(today.done) 项") {
                    EmptyView()
                }
                IslandIconRow(tile: IslandTile("trash.fill", tint: .tomato, size: 26, radius: 7),
                              title: "清空已完成的待办",
                              subtitle: completed == 0
                                  ? "没有已完成的待办"
                                  : "一共 \(completed) 项，清掉就找不回来了",
                              enabled: completed > 0) {
                    IslandPillButton(title: "清空", style: .gray, enabled: completed > 0) {
                        confirmsClear = true
                    }
                }
            }
        }
        .confirmationDialog("清空已完成的待办？", isPresented: $confirmsClear, titleVisibility: .visible) {
            Button("清空", role: .destructive) { store.clearCompleted() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("一共 \(completed) 项已完成的待办会被删掉，找不回来。")
        }
    }
}

/// 「怎么用」：主页卡片上能做的两件事（照 NookX 的说明句改的）
private struct IslandTodoHelpSection: View {
    var body: some View {
        IslandLabeledSection("lightbulb.fill", "怎么用") {
            IslandCard {
                IslandIconRow(tile: IslandTile("plus", tint: .amber, size: 26, radius: 7),
                              title: "记一条待办",
                              subtitle: "在主页的待办组件点日期选到哪一天，再点「…」→ 新增待办，回车保存") {
                    EmptyView()
                }
                IslandIconRow(tile: IslandTile("checkmark", tint: .green, size: 26, radius: 7),
                              title: "完成一条",
                              subtitle: "点前面的方框打勾；右键一条能标为重要或删除") {
                    EmptyView()
                }
                IslandIconRow(tile: IslandTile("arrow.up.left.and.arrow.down.right", tint: .indigo, size: 26, radius: 7),
                              title: "打开完整页",
                              subtitle: "悬停待办卡片点下沿的放大钮：看板按截止日分栏、日历点一天看当天、筛选按状态 / 重要 / 日期筛全部") {
                    EmptyView()
                }
            }
        }
    }
}
