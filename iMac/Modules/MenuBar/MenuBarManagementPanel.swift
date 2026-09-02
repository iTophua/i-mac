import AppKit
import SwiftUI

/// 菜单栏管理增强（WP36，Thaw 核心 UX 轻量版）：
/// 三段管理面板 + 定时自动隐藏 + 智能隐藏（App 切换后收起）。
/// 机制仍基于双分隔推出（WP18），此处补管理 UI 与重隐藏策略。
@MainActor
extension MenuBarModule {
    /// 展示菜单栏管理面板（菜单/命令入口）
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
        popover.contentSize = CGSize(width: 320, height: 380)

        guard let button = module.dividerButtonForPanel else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        startRehideTimer(module: module)
    }

    // MARK: - 重隐藏策略（Thaw rehide strategies 轻量版）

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
            // 监听前台 App 变化：非本 app 激活后 3 秒收起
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

/// 管理面板：三段状态可视化 + 展开/收起 + 重隐藏策略 + 说明
struct MenuBarManagementPanel: View {
    weak var module: MenuBarModule?

    @State private var rehide: MenuBarManagementPanelController.RehideStrategy = MenuBarManagementPanelController.strategy

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            // 三段示意
            VStack(spacing: DS.Space.s2) {
                sectionRow(
                    icon: "eye",
                    title: "可见区",
                    description: "始终显示的菜单栏图标",
                    isExpanded: true,
                    alwaysExpanded: true
                )
                sectionRow(
                    icon: "eye.slash",
                    title: "隐藏区",
                    description: "点击分隔符展开/收起",
                    isExpanded: module?.hiddenShown ?? false
                ) {
                    module?.toggleHidden()
                }
                sectionRow(
                    icon: "eye.slash.fill",
                    title: "始终隐藏区",
                    description: "最右侧的分隔符控制",
                    isExpanded: module?.alwaysHiddenShown ?? false
                ) {
                    module?.toggleAlwaysHidden()
                }
            }

            Divider()

            // 重隐藏策略
            VStack(alignment: .leading, spacing: DS.Space.s2) {
                Text("自动收起")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Picker("", selection: $rehide) {
                    ForEach(MenuBarManagementPanelController.RehideStrategy.allCases, id: \.self) { strategy in
                        Text(strategy.rawValue).tag(strategy)
                    }
                }
                .pickerStyle(.radioGroup)
                .onChange(of: rehide) { _, newValue in
                    MenuBarManagementPanelController.setStrategy(newValue)
                }
            }

            Divider()

            // 说明
            Text("分隔符由 iMac 启动时创建——之后启动的 app 图标会落在可隐藏区。\n点击菜单栏上的 ⇄ 图标可快速切换。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(DS.Space.s4)
        .frame(width: 320)
    }

    private func sectionRow(
        icon: String,
        title: String,
        description: String,
        isExpanded: Bool,
        alwaysExpanded: Bool = false,
        onTap: (() -> Void)? = nil
    ) -> some View {
        Button(action: { onTap?() }) {
            HStack(spacing: DS.Space.s3) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(isExpanded ? Color.green : Color.secondary)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(description)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if alwaysExpanded {
                    Text("常开")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text(isExpanded ? "已展开" : "已收起")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isExpanded ? Color.green : Color.secondary)
                }
            }
            .padding(DS.Space.s2)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.control)
                    .fill(isExpanded ? Color.green.opacity(0.06) : Color.primary.opacity(0.03))
            )
        }
        .buttonStyle(.plain)
        .disabled(alwaysExpanded)
    }
}
