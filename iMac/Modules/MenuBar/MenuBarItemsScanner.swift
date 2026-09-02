import AppKit
import Combine

/// 菜单栏项扫描器（Thaw WindowInfo 同源机制）：
/// 枚举 status 层（layer 25）的在屏窗口 = 所有 app 的菜单栏图标，
/// 按与我们两个分隔符的 X 坐标关系归入 可见/隐藏/始终隐藏 三段。
@MainActor
final class MenuBarItemsScanner {
    struct Item: Identifiable {
        let id: Int
        let appName: String
        let bundleID: String?
        let icon: NSImage?
        let frame: CGRect
        var section: Section = .visible

        enum Section: String, CaseIterable {
            case visible = "可见区"
            case hidden = "隐藏区"
            case alwaysHidden = "始终隐藏区"
        }
    }

    /// 全量扫描（在屏、status 层、非本进程、非零宽）
    func scan(hiddenDividerX: CGFloat?, alwaysHiddenDividerX: CGFloat?) -> [Item] {
        let option: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo([option], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var items: [Item] = []

        for entry in list {
            guard let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == Int(CGWindowLevelForKey(.statusWindow)),
                  let pid = entry[kCGWindowOwnerPID as String] as? Int32,
                  pid != selfPID,
                  let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"],
                  w > 1, h > 8, h < 40
            else { continue }

            let app = NSRunningApplication(processIdentifier: pid)
            let name = app?.localizedName
                ?? (entry[kCGWindowOwnerName as String] as? String)
                ?? "未知"
            var icon = app?.icon
            icon?.size = NSSize(width: 18, height: 18)

            let frame = CGRect(x: x, y: y, width: w, height: h)
            var section = Item.Section.visible
            if let hx = hiddenDividerX, x >= hx {
                section = .hidden
            }
            if let ax = alwaysHiddenDividerX, x >= ax {
                section = .alwaysHidden
            }

            let winNumber = entry[kCGWindowNumber as String] as? Int32
            items.append(Item(
                id: winNumber.map(Int.init) ?? Int(pid),
                appName: name,
                bundleID: app?.bundleIdentifier,
                icon: icon,
                frame: frame,
                section: section
            ))
        }
        return items.sorted { $0.frame.minX < $1.frame.minX }
    }
}
