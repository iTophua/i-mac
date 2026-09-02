import AppKit
import SwiftUI

/// 菜单栏管理面板入口
@MainActor
extension MenuBarModule {
    func showManagementPanel() {
        MenuBarManagementPanelController.shared.show(module: self)
    }
}

/// 管理面板控制器
@MainActor
final class MenuBarManagementPanelController: NSObject, NSPopoverDelegate {
    static let shared = MenuBarManagementPanelController()

    private let popover = NSPopover()
    private var rehideTimer: Timer?

    private override init() {
        super.init()
    }

    func show(module: MenuBarModule) {
        popover.contentViewController = NSHostingController(
            rootView: MenuBarManagementPanel(module: module)
        )
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = CGSize(width: 360, height: 460)

        guard let button = module.dividerButtonForPanel else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        startRehideTimer(module: module)
    }

    // MARK: - 面板关闭后的重隐藏策略

    enum RehideStrategy: String, CaseIterable {
        case none = "不自动隐藏"
        case timed = "定时（10 秒）"
        case smart = "智能（切 App 后 3 秒）"
    }

    static var strategy: RehideStrategy {
        RehideStrategy(rawValue: UserDefaults.standard.string(forKey: "menubar.rehide") ?? "") ?? .timed
    }

    static func setStrategy(_ strategy: RehideStrategy) {
        UserDefaults.standard.set(strategy.rawValue, forKey: "menubar.rehide")
    }

    private func startRehideTimer(module: MenuBarModule) {
        rehideTimer?.invalidate()

        switch Self.strategy {
        case .none:
            break
        case .timed:
            let timer = Timer(timeInterval: 10, repeats: false) { [weak module] _ in
                MainActor.assumeIsolated {
                    module?.collapseAll()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rehideTimer = timer
        case .smart:
            let timer = Timer(timeInterval: 3, repeats: false) { [weak module] _ in
                MainActor.assumeIsolated {
                    let front = NSWorkspace.shared.frontmostApplication
                    if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
                        module?.collapseAll()
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            rehideTimer = timer
        }
    }
}

/// 管理面板：真实菜单栏项枚举（按三段分组）+ 分段控制 + 重隐藏策略
struct MenuBarManagementPanel: View {
    weak var module: MenuBarModule?

    @State private var rehide: MenuBarManagementPanelController.RehideStrategy = MenuBarManagementPanelController.strategy
    @State private var items: [MenuBarItemsScanner.Item] = []
    @State private var hiddenShown = false
    @State private var alwaysHiddenShown = false

    private var grouped: [(MenuBarItemsScanner.Item.Section, [MenuBarItemsScanner.Item])] {
        MenuBarItemsScanner.Item.Section.allCases.map { section in
            (section, items.filter { $0.section == section })
        }
    }

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            // 三段控制
            HStack(spacing: DS.Space.s2) {
                segmentControl(
                    title: "隐藏区",
                    icon: "eye.slash",
                    shown: hiddenShown
                ) { module?.toggleHidden() }

                segmentControl(
                    title: "始终隐藏",
                    icon: "eye.slash.fill",
                    shown: alwaysHiddenShown
                ) { module?.toggleAlwaysHidden() }
            }

            Divider()

            // 真实菜单栏项（按段分组）
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.s3) {
                    if items.isEmpty {
                        Text("未检测到其他应用的菜单栏图标")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, DS.Space.s3)
                    }
                    ForEach(grouped, id: \.0) { section, sectionItems in
                        sectionList(section, items: sectionItems)
                    }
                }
                .padding(.horizontal, DS.Space.s1)
            }

            Divider()

            // 重隐藏策略
            Picker("面板关闭后", selection: $rehide) {
                ForEach(MenuBarManagementPanelController.RehideStrategy.allCases, id: \.self) { strategy in
                    Text(strategy.rawValue).tag(strategy)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: rehide) { _, newValue in
                MenuBarManagementPanelController.setStrategy(newValue)
            }
        }
        .padding(DS.Space.s3)
        .frame(width: 360, height: 460)
        .onAppear { refresh() }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            refresh()
        }
    }

    private func refresh() {
        items = module?.scanItems() ?? []
        hiddenShown = module?.hiddenShown ?? false
        alwaysHiddenShown = module?.alwaysHiddenShown ?? false
    }

    private func segmentControl(
        title: String,
        icon: String,
        shown: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                Text(shown ? "收起\(title)" : "展开\(title)")
                    .font(.callout.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .fill(shown ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05))
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sectionList(
        _ section: MenuBarItemsScanner.Item.Section,
        items sectionItems: [MenuBarItemsScanner.Item]
    ) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            Text("\(section.rawValue) · \(sectionItems.count)")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            if sectionItems.isEmpty {
                Text("（空）")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: DS.Space.s1)], spacing: DS.Space.s1) {
                    ForEach(sectionItems) { item in
                        HStack(spacing: 5) {
                            if let icon = item.icon {
                                Image(nsImage: icon)
                            } else {
                                Image(systemName: "questionmark.square")
                                    .foregroundStyle(.tertiary)
                            }
                            Text(item.appName)
                                .font(.caption2)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .help(item.bundleID ?? item.appName)
                    }
                }
            }
        }
    }
}
