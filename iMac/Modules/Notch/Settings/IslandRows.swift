import Defaults
import SwiftUI

// MARK: - 重置

/// 一组设置里的一个可重置项：多半是一个偏好键，也可以是一段自定义状态（比如主页「展开态组件」的顺序和开关）。
/// 「改过没有」由 `isDefault` 现算，不另存快照
struct IslandResetKey: Equatable {
    let name: String
    let isDefault: () -> Bool
    let reset: () -> Void
    /// 写回默认值之后要补做的事（发个通知让窗口层重排之类）。连带动作跟着键走，
    /// 这样页头用一页的键重新拼出来的「重置」也不会漏掉它
    let afterReset: (() -> Void)?
    /// 是偏好键的话留着，用来订阅变化
    let observed: Defaults._AnyKey?

    init<Value: Defaults.Serializable & Equatable>(_ key: Defaults.Key<Value>, afterReset: (() -> Void)? = nil) {
        name = key.name
        observed = key
        isDefault = { Defaults[key] == key.defaultValue }
        reset = { key.reset() }
        self.afterReset = afterReset
    }

    init(name: String, isDefault: @escaping () -> Bool, reset: @escaping () -> Void, afterReset: (() -> Void)? = nil) {
        self.name = name
        self.isDefault = isDefault
        self.reset = reset
        self.afterReset = afterReset
        observed = nil
    }

    static func == (lhs: IslandResetKey, rhs: IslandResetKey) -> Bool {
        lhs.name == rhs.name
    }
}

/// 一个段落（或一整页）的「恢复默认」：逐项写回，再补做连带动作。
/// 段落标题右边的「重置」在每一项都是默认值时是灰的
struct IslandReset {
    var keys: [IslandResetKey]
    var afterReset: (() -> Void)?

    init(_ keys: [IslandResetKey], afterReset: (() -> Void)? = nil) {
        self.keys = keys
        self.afterReset = afterReset
    }

    var isModified: Bool {
        keys.contains { !$0.isDefault() }
    }

    func reset() {
        for key in keys where !key.isDefault() {
            key.reset()
        }
        for key in keys {
            key.afterReset?()
        }
        afterReset?()
    }
}

/// 段落往上报自己管着哪些键，页头的「重置」据此知道这一页有没有改过的东西
struct IslandSectionKeysKey: PreferenceKey {
    static var defaultValue: [IslandResetKey] = []

    static func reduce(value: inout [IslandResetKey], nextValue: () -> [IslandResetKey]) {
        for key in nextValue() where !value.contains(where: { $0.name == key.name }) {
            value.append(key)
        }
    }
}

/// 「↺ 重置」：订阅这些键的变化，改过才亮。段落标题右边是小字（`.small`），页头右上角是胶囊按钮（`.pill`），
/// 主页页头是只有图标的圆钮（`.icon`）
struct IslandResetButton: View {
    enum Style {
        case small, pill, icon
    }

    let reset: IslandReset
    var style: Style = .small
    @State private var modified = false

    var body: some View {
        Group {
            switch style {
            case .small:
                IslandSmallButton(title: "重置", systemImage: "arrow.counterclockwise", enabled: modified) {
                    reset.reset()
                    modified = reset.isModified
                }
            case .pill:
                IslandPillButton(title: "重置", systemImage: "arrow.counterclockwise", style: .chrome, enabled: modified) {
                    reset.reset()
                    modified = reset.isModified
                }
            case .icon:
                IslandChromeButton(systemImage: "arrow.counterclockwise", help: "恢复灵动岛默认设置", enabled: modified) {
                    reset.reset()
                    modified = reset.isModified
                }
            }
        }
        .help(modified ? "恢复成默认设置" : "都是默认值")
        // 每次重绘都对一遍：自定义状态（展开态组件的顺序和开关）没有键可订阅，只能这样跟着变
        .onChange(of: reset.isModified, initial: true) { _, isModified in
            modified = isModified
        }
        .task(id: reset.keys) {
            modified = reset.isModified
            guard !reset.keys.isEmpty else { return }
            for await _ in Defaults.updates(reset.keys.compactMap(\.observed)) {
                modified = reset.isModified
            }
        }
        // 自定义状态的键（展开态组件的顺序、协调器上的 @AppStorage）没有可订阅的：盯着 UserDefaults 的变更通知
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            if reset.keys.contains(where: { $0.observed == nil }) {
                modified = reset.isModified
            }
        }
    }
}

// MARK: - 行

/// 卡片里一个行内行的框。`alwaysSeparatedBelow` 的是图标行 / 导航行：它们下面一定有一条点线，
/// 哪怕紧挨着的下一行是叠放行
struct IslandRowAnchor: Identifiable {
    let id = UUID()
    let alwaysSeparatedBelow: Bool
    let anchor: Anchor<CGRect>
}

/// 行内行往上报自己的框。卡片拿到后，在上下紧挨着的两个行内行之间画点状分隔线
struct IslandRowAnchorKey: PreferenceKey {
    static var defaultValue: [IslandRowAnchor] = []

    static func reduce(value: inout [IslandRowAnchor], nextValue: () -> [IslandRowAnchor]) {
        value.append(contentsOf: nextValue())
    }
}

/// 一行标签：13pt 文字，后面可以跟一个 ⓘ
struct IslandRowLabel: View {
    let title: String
    var info: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)
            if let info {
                IslandInfoBadge(text: info)
            }
        }
        .font(IslandTheme.Typography.row)
        .foregroundStyle(IslandTheme.Palette.text)
        .frame(height: IslandTheme.Metric.labelHeight)
    }
}

/// 行内行：左边标签，右边控件，高 44（标签框 16，上下各留 14）
struct IslandInlineRow<Trailing: View>: View {
    let title: String
    var info: String?
    var enabled = true
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            IslandRowLabel(title: title, info: info)
            Spacer(minLength: 12)
            trailing()
        }
        .frame(height: IslandTheme.Metric.rowPadding * 2 + IslandTheme.Metric.labelHeight)
        .opacity(enabled ? 1 : 0.55)
        .disabled(!enabled)
        .islandRowAnchor()
        .islandSearchable(title)
    }
}

/// 开关行
struct IslandToggleRow: View {
    let title: String
    var info: String?
    @Binding var isOn: Bool
    var enabled = true

    var body: some View {
        IslandInlineRow(title: title, info: info, enabled: enabled) {
            IslandToggle(isOn: $isOn, label: title)
        }
    }
}

/// 弹出选择行
struct IslandPopupRow<Option: Hashable>: View {
    let title: String
    var info: String?
    @Binding var selection: Option
    let options: [Option]
    let titles: (Option) -> String
    var enabled = true
    var width: CGFloat = IslandTheme.Metric.popupWidth

    var body: some View {
        IslandInlineRow(title: title, info: info, enabled: enabled) {
            IslandMenuPicker(title: title, selection: $selection, options: options, label: titles, width: width)
        }
    }
}

/// 叠放行：标签在上（右边可以带当前值），控件在下面撑满一行
struct IslandStackedRow<Control: View>: View {
    let title: String
    var info: String?
    var valueText: String?
    var enabled = true
    @ViewBuilder let control: () -> Control

    var body: some View {
        VStack(alignment: .leading, spacing: IslandTheme.Metric.stackedGap) {
            HStack(spacing: 6) {
                IslandRowLabel(title: title, info: info)
                Spacer(minLength: 12)
                if let valueText {
                    Text(valueText)
                        .font(IslandTheme.Typography.rowStrong)
                        .foregroundStyle(IslandTheme.Palette.text)
                        .frame(height: IslandTheme.Metric.labelHeight)
                }
            }
            control()
                .padding(.horizontal, 3)
                .padding(.bottom, IslandTheme.Metric.stackedBottom)
        }
        .padding(.top, IslandTheme.Metric.rowPadding)
        .opacity(enabled ? 1 : 0.55)
        .disabled(!enabled)
        .islandSearchable(title)
    }
}

/// 分段行：标签 + 通栏的分段控件
struct IslandSegmentRow<Option: Hashable>: View {
    let title: String
    var info: String?
    @Binding var selection: Option
    let options: [Option]
    let titles: (Option) -> String
    var enabled = true

    var body: some View {
        IslandStackedRow(title: title, info: info, enabled: enabled) {
            IslandSegmented(selection: $selection, options: options, titles: titles)
        }
    }
}

/// 滑杆行：标签，右边是当前值，下面是通栏滑杆
struct IslandSliderRow: View {
    let title: String
    var info: String?
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double?
    var enabled = true
    let format: (Double) -> String

    var body: some View {
        IslandStackedRow(title: title, info: info, valueText: format(value), enabled: enabled) {
            IslandSlider(value: $value, range: range, step: step, label: title, accessibilityText: format(value))
        }
    }
}

/// 带磁贴的行：彩色磁贴 + 标题（+ 副标题），右边是控件；高 55。
/// 给了 `action` 的话整行能点（列表里跳转用的那种），右端画一个 ›
struct IslandIconRow<Trailing: View>: View {
    let tile: IslandTile
    let title: String
    var subtitle: String?
    var info: String?
    var enabled = true
    var action: (() -> Void)?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        Group {
            if let action {
                Button(action: action) { content }
                    .buttonStyle(IslandPressStyle())
            } else {
                content
            }
        }
        .opacity(enabled ? 1 : 0.55)
        .disabled(!enabled)
        // 能点的行（列表里跳转用的）停上来垫一层底，看得出点得动
        .islandHoverHighlight(active: action != nil && enabled)
        .islandRowAnchor(alwaysSeparatedBelow: true)
        .islandSearchable(title)
    }

    private var content: some View {
        HStack(spacing: 13) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(IslandTheme.Typography.rowStrong)
                        .foregroundStyle(IslandTheme.Palette.text)
                        .lineLimit(1)
                    if let info {
                        IslandInfoBadge(text: info)
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.leading, 1)
        // 能点的行（列表里跳转用的）比普通行高 1：行和行之间留一条缝给点线
        .frame(minHeight: IslandTheme.Metric.iconRowHeight + (action == nil ? 0 : 1))
        .contentShape(Rectangle())
    }
}

/// 列表里跳转用的行：磁贴 + 标题 + 副标题 + ›
struct IslandNavRow: View {
    let tile: IslandTile
    let title: String
    var subtitle: String?
    let action: () -> Void

    var body: some View {
        IslandIconRow(tile: tile, title: title, subtitle: subtitle, action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IslandTheme.Palette.secondaryText)
        }
    }
}

// MARK: - 卡片与段落

/// 设置卡片：圆角 12，比内容列每边宽 4。上下紧挨着的两个行内行之间自动画点状分隔线
struct IslandCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        // 显式的零间距：不包一层的话 SwiftUI 会给各行之间塞默认间距，卡片就散成一行一张了
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .padding(.horizontal, IslandTheme.Metric.cardPadding)
            .background(
                RoundedRectangle(cornerRadius: IslandTheme.Metric.cardRadius, style: .continuous)
                    .fill(IslandTheme.Palette.card)
            )
            .padding(.horizontal, -IslandTheme.Metric.cardBleed)
            .overlayPreferenceValue(IslandRowAnchorKey.self) { rows in
                GeometryReader { proxy in
                    let rects = rows
                        .map { (rect: proxy[$0.anchor], below: $0.alwaysSeparatedBelow) }
                        .sorted { $0.rect.minY < $1.rect.minY }
                    ForEach(Array(rects.enumerated()), id: \.offset) { index, item in
                        // 上一行是图标行 / 导航行，或者上下两个都是行内行：中间一条
                        if index > 0, abs(rects[index - 1].rect.maxY - item.rect.minY) < 3.5,
                           rects[index - 1].below || !item.below {
                            dottedLine(at: item.rect.minY, midX: item.rect.midX)
                        }
                    }
                }
            }
    }

    /// 一条点状分隔线：离卡片左右边 16，画在 y 处
    private func dottedLine(at y: CGFloat, midX: CGFloat) -> some View {
        IslandDottedLine()
            .padding(.horizontal, IslandTheme.Metric.cardPadding + IslandTheme.Metric.cardBleed)
            .frame(height: 1)
            .position(x: midX, y: y)
    }
}

/// 一个设置段落：灰字小标题（带小图标）+ 右侧「↺ 重置」，下面一张卡片。
///
/// 两处可选的改动（都是给主页「展开态组件」那一段开的口子，别处用不到）：
/// - `accessory`：接在标题后面、占满到「重置」之前的一段（那一段的小页签和提示）；
/// - `unwrapped`：内容自己带卡片底色（并排的两张卡）时外面不再套卡片，只保留每边宽出去的 4
struct IslandSection<Content: View>: View {
    var icon: String?
    let title: String
    var reset: IslandReset?
    /// 标题后面、占满到「重置」之前的那一段。存成 AnyView：段落到处在用，类型上不再多套一层泛型
    var accessory: (() -> AnyView)?
    var unwrapped = false
    @ViewBuilder let content: () -> Content

    init(_ title: String, icon: String? = nil, reset: IslandReset? = nil, unwrapped: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.icon = icon
        self.title = title
        self.reset = reset
        self.unwrapped = unwrapped
        self.content = content
    }

    /// 带挂件的：`accessory` 用 ViewBuilder 写，调用处不用自己包 AnyView
    init<Accessory: View>(
        _ title: String, icon: String? = nil, reset: IslandReset? = nil, unwrapped: Bool = false,
        @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title, icon: icon, reset: reset, unwrapped: unwrapped, content: content)
        self.accessory = { AnyView(accessory()) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 标题给了空串：不画标题行（上面的挂件和段级的「重置」也跟着不画），上一张卡片下面直接是这一张；
            // 段里的键照旧往上报，页头的「重置」管得到
            if !title.isEmpty {
                header
            }
            if unwrapped {
                content()
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, -IslandTheme.Metric.cardBleed)
            } else {
                IslandCard(content: content)
            }
        }
        .preference(key: IslandSectionKeysKey.self, value: reset?.keys ?? [])
    }

    /// 标题行：小图标 + 标题 + 挂件 + 「重置」
    private var header: some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(IslandTheme.Palette.sectionTitle)
                    .frame(width: 18)
            }
            Text(title)
                .font(IslandTheme.Typography.sectionTitle)
                .foregroundStyle(IslandTheme.Palette.sectionTitle)
                .lineLimit(1)
            if let accessory {
                // 占满剩下的一行：挂件里的 Spacer 和外面的「重置」才靠得住右边
                accessory()
                    .frame(maxWidth: .infinity)
            }
            Spacer(minLength: 8)
            if let reset {
                IslandResetButton(reset: reset)
                    .padding(.trailing, 1)
            }
        }
        .frame(height: IslandTheme.Metric.labelHeight)
        .padding(.leading, icon == nil ? 10 : 0)
    }
}

/// 带磁贴的段落标题（「灵动岛」「打开方式」那种没有重置的段落）
struct IslandLabeledSection<Content: View>: View {
    let icon: String
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ icon: String, _ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.icon = icon
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandTheme.Palette.sectionTitle)
                Text(title)
                    .font(IslandTheme.Typography.sectionTitle)
                    .foregroundStyle(IslandTheme.Palette.sectionTitle)
                Spacer(minLength: 8)
            }
            .frame(minHeight: IslandTheme.Metric.labelHeight)
            content()
        }
    }
}

extension View {
    func islandRowAnchor(alwaysSeparatedBelow: Bool = false) -> some View {
        anchorPreference(key: IslandRowAnchorKey.self, value: .bounds) {
            [IslandRowAnchor(alwaysSeparatedBelow: alwaysSeparatedBelow, anchor: $0)]
        }
    }
}
