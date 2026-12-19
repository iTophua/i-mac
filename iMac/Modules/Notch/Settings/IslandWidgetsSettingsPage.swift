import SwiftUI

/// 小组件 › 主页小组件：灵动岛展开后的主页上有哪几张卡、开不开、怎么排
/// （卡片本体在岛上的编辑模式里拖，这里是对应的设置页，对标 NookX 主页页的「小组件库」）
@MainActor
struct IslandWidgetsSettingsPage: View {
    @ObservedObject private var registry = IslandWidgetRegistry.shared

    /// 按板子上的顺序列出来
    private var ordered: [IslandWidgetDescriptor] {
        registry.order.compactMap { registry.descriptor(id: $0) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(ordered) { descriptor in
                    row(descriptor)
                }
            } header: {
                Text("主页小组件")
            } footer: {
                Text("开着的小组件排在灵动岛展开后的主页上。顺序用右边的箭头调，也可以在岛上点右上角的编辑按钮拖动卡片。取不到数的组件（比如没授权的日历）会写明原因，打开了也不显示。")
            }

            Section {
                Button("恢复默认的小组件和顺序") {
                    registry.reset()
                }
            } footer: {
                Text("恢复成刚装上时的样子：默认开着哪几张、按什么顺序排。")
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ descriptor: IslandWidgetDescriptor) -> some View {
        let available = descriptor.isAvailable()
        let enabled = descriptor.isEnabled(in: registry)
        let index = registry.order.firstIndex(of: descriptor.id)
        return HStack(spacing: 10) {
            Image(systemName: descriptor.symbolName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled && available ? Color.primary : Color.secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.title)
                if !available {
                    Text(descriptor.unavailableHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            // 顺序：和顺序表里的上一张 / 下一张换（表里还有没开着的卡，所以是对全表说的）
            Button {
                registry.move(id: descriptor.id, offset: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(index == 0)
            .help("上移")

            Button {
                registry.move(id: descriptor.id, offset: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(index == nil || index == registry.order.count - 1)
            .help("下移")

            Toggle("显示\(descriptor.title)", isOn: Binding(
                get: { enabled },
                set: { registry.setEnabled(id: descriptor.id, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .disabled(!available)
            .help(available ? "显示或隐藏\(descriptor.title)" : descriptor.unavailableHint)
        }
    }
}
