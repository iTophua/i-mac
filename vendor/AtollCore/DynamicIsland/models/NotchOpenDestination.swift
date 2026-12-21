import Foundation

/// Stable preference identifiers; independent of the displayed tab labels.
enum NotchOpenDestination: String, CaseIterable {
    // iMac：stats / terminal / clipboard 页签已删（监控、终端、剪贴板各有自己的模块）；
    // sound 是 iMac 加的「声音与设备」页签（对标 NookX）
    case automatic, lastUsed, home, shelf, timer, llmUsage, notes, sound

    var isFixed: Bool { self != .automatic && self != .lastUsed }

    static func selected(_ raw: String, rememberLast: Bool) -> Self {
        guard !raw.isEmpty else { return rememberLast ? .lastUsed : .automatic }
        return Self(rawValue: raw) ?? .automatic
    }

    /// Returns nil for the existing automatic and last-used paths.
    func resolved(available: [Self]) -> Self? {
        guard isFixed else { return nil }
        return available.contains(self) ? self : (available.contains(.home) ? .home : available.first)
    }
}

struct StandardNotchTabAvailability {
    var home: Bool
    var shelf: Bool
    var timer: Bool
    var llmUsage: Bool
    var notes: Bool
    /// iMac：「声音与设备」页签（设置里「在灵动岛显示」开着）
    var sound: Bool

    var available: [NotchOpenDestination] {
        let tabs: [(NotchOpenDestination, Bool)] = [(.home, home), (.shelf, shelf), (.timer, timer),
         (.llmUsage, llmUsage), (.notes, notes), (.sound, sound)]
        return tabs.compactMap { $0.1 ? $0.0 : nil }
    }
}
