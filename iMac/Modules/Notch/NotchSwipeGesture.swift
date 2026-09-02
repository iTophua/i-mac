import AppKit
import Foundation

/// 刘海横滑切歌手势（Atoll enableHorizontalMusicGestures 同款交互，NSEvent scrollWheel 实现）：
/// 鼠标位于刘海区域时，双指左右滑 → 上一曲/下一曲（闭合态与展开态均可用）。
@MainActor
final class NotchSwipeGesture {
    static let shared = NotchSwipeGesture()

    /// 触发阈值（累计像素位移）
    private let threshold: CGFloat = 42
    /// 触发后冷却（防连触）
    private var cooldownUntil: Date?
    private var accumulatorX: CGFloat = 0

    private var localMonitor: Any?
    private var globalMonitor: Any?

    /// 刘海区域判定（由控制器更新）
    var activeFrame: CGRect?

    var onSwipeLeft: (() -> Void)?
    var onSwipeRight: (() -> Void)?

    private init() {}

    func start() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                if self?.handle(event) == true { nil } else { event }
            }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            Task { @MainActor in
                _ = self?.handle(event)
            }
        }
    }

    func stop() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        localMonitor = nil
        globalMonitor = nil
        accumulatorX = 0
    }

    private func handle(_ event: NSEvent) -> Bool {
        // 仅精确触控板滚动
        guard event.phase != [] || event.momentumPhase != [] else { return false }
        guard let frame = activeFrame else { return false }
        let mouse = NSEvent.mouseLocation
        // 命中区域：刘海矩形外扩 10pt
        guard frame.insetBy(dx: -10, dy: -10).contains(mouse) else {
            accumulatorX = 0
            return false
        }
        guard Date() > (cooldownUntil ?? .distantPast) else { return false }

        // 横向位移（左滑为负？scrollWheel deltaX：手指向左滑动 = deltaX 负）
        accumulatorX += event.scrollingDeltaX
        // 同时要求纵向分量小（避免斜向误触）
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) * 1.5 {
            accumulatorX = 0
            return false
        }

        if accumulatorX <= -threshold {
            accumulatorX = 0
            cooldownUntil = Date().addingTimeInterval(0.35)
            onSwipeLeft?()
            return true
        }
        if accumulatorX >= threshold {
            accumulatorX = 0
            cooldownUntil = Date().addingTimeInterval(0.35)
            onSwipeRight?()
            return true
        }
        return false
    }
}
