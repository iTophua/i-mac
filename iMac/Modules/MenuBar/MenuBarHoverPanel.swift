import AppKit
import ApplicationServices
import SwiftUI

/// 悬停面板（原版 Thaw Bar / IceBar 的等价物）：
/// 悬停菜单栏控制图标 « 时，在其正下方浮出隐藏段/始终隐藏段的应用图标，
/// 点击图标直接打开该应用的原生菜单（AXPress，图标无需先回到菜单栏）。
/// 仅在收起态（层级 0）显示——展开态图标已在栏上，面板无意义。
@MainActor
final class MenuBarHoverPanelController {
    static let shared = MenuBarHoverPanelController()

    private var panel: NSPanel?
    private var hideTask: DispatchWorkItem?
    /// 悬停面板开关（设置页「悬停显示隐藏图标」）
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "menubar.hoverPanelEnabled") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "menubar.hoverPanelEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "menubar.hoverPanelEnabled") }
    }

    // MARK: - 显示/隐藏（带 0.5s 离开宽限，鼠标在按钮↔面板间移动不断链）

    func showIfNeeded() {
        let engine = MenuBarEngine.shared
        guard isEnabled, engine.isAvailable, engine.revealTier == 0,
              engine.hasHiddenItems,
              let anchor = engine.controlItemScreenFrame
        else { return }
        cancelHide()

        let items = MenuBarEngine.menuBarApps().filter {
            engine.hiddenBundles.contains($0.bundleID) || engine.alwaysHiddenBundles.contains($0.bundleID)
        }
        guard !items.isEmpty else { return }

        if panel == nil {
            let p = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false
            )
            p.isFloatingPanel = true
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.isReleasedWhenClosed = false
            panel = p
        }
        guard let panel else { return }

        let hidden = items.filter { engine.hiddenBundles.contains($0.bundleID) }
        let always = items.filter { engine.alwaysHiddenBundles.contains($0.bundleID) }
        panel.contentView = NSHostingView(
            rootView: HoverPanelContent(
                hidden: hidden,
                alwaysHidden: always,
                onDismiss: { [weak self] in self?.hide() }
            ) { bundleID in
                MenuBarEngine.shared.pressMenuBarItem(of: bundleID)
                self.hide()
            }
        )
        panel.contentView?.wantsLayer = true

        // 尺寸随内容（fittingSize 前先挂 contentView）
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: 400, height: 100)
        let screen = NSScreen.main?.visibleFrame ?? .zero
        // 锚点：控制图标正下方，右缘不越屏
        let origin = NSPoint(
            x: min(max(anchor.minX - 14, screen.minX + 8), screen.maxX - fitting.width - 8),
            y: anchor.minY - fitting.height - 8
        )
        panel.setFrame(NSRect(origin: origin, size: fitting), display: false)
        panel.orderFrontRegardless()
    }

    func scheduleHide() {
        cancelHide()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            // 宽限期到点时鼠标已进面板则不藏（HoverTracker 已取消 hideTask）
            panel.orderOut(nil)
        }
        hideTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func cancelHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    func hide() {
        cancelHide()
        panel?.orderOut(nil)
    }
}

// MARK: - 面板内容：隐藏图标横排（隐藏段 + 始终隐藏段分组）

private struct HoverPanelContent: View {
    let hidden: [(bundleID: String, name: String, icon: NSImage)]
    let alwaysHidden: [(bundleID: String, name: String, icon: NSImage)]
    let onDismiss: () -> Void
    let onPress: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !hidden.isEmpty {
                iconRow("隐藏", hidden)
            }
            if !alwaysHidden.isEmpty {
                Divider().opacity(hidden.isEmpty ? 0 : 0.4)
                iconRow("始终隐藏", alwaysHidden)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .panelChrome(compact: true)
        // 投影余量（面板同样是无边框透明窗）
        .padding(DS.compactShadow.margin)
        .background(Color.clear)
        .onHover { hovering in
            if hovering {
                MenuBarHoverPanelController.shared.cancelHide()
            } else {
                MenuBarHoverPanelController.shared.scheduleHide()
            }
        }
    }

    @ViewBuilder
    private func iconRow(_ label: String, _ items: [(bundleID: String, name: String, icon: NSImage)]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.isEmpty ? "" : label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                ForEach(items, id: \.bundleID) { app in
                    IconButton(icon: app.icon, name: app.name) {
                        onPress(app.bundleID)
                    }
                }
            }
        }
    }
}

private struct IconButton: View {
    let icon: NSImage
    let name: String
    let action: () -> Void

    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 30, height: 30)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(hover ? Color.primary.opacity(0.1) : Color.clear)
                )
                .scaleEffect(hover ? 1.12 : 1.0)
                .animation(.spring(response: 0.2, dampingFraction: 0.7), value: hover)
        }
        .buttonStyle(.plain)
        .onHover { hovering in hover = hovering }
        .help("\(name) · 点击打开它的菜单")
    }
}
