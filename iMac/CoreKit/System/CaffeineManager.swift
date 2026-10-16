import Defaults
import Foundation
import IOKit
import IOKit.pwr_mgt

/// 防休眠（KeepingYouAwake 式咖啡因）：
/// IOPMAssertion 阻止系统空闲睡眠；「屏幕常亮」档改用阻止显示熄灭的
/// 断言（显示不灭蕴含系统不休眠）。断言随进程退出自动释放，无需清理；
/// 手动合盖/睡眠菜单不受影响（仅阻止"空闲"睡眠）。
@MainActor
final class CaffeineManager: ObservableObject {
    static let shared = CaffeineManager()

    @Published private(set) var isActive = false

    private enum AssertionKind: Equatable {
        case none
        case system   // 仅防系统睡眠（屏幕可熄灭）
        case display  // 屏幕常亮（含系统）
    }

    private var kind: AssertionKind = .none
    private var assertionID: IOPMAssertionID = 0
    // 创建失败的重试（powerd 短暂不可用等）：间隔 5 秒、连续失败最多 5 次，
    // 达上限后放弃等下一次开关变化；外部 refresh() 会重置失败计数
    private var retryTask: Task<Void, Never>?
    private var failureCount = 0
    private static let retryDelay: TimeInterval = 5
    private static let retryLimit = 5

    private init() {}

    /// 按 Defaults 当前值（重）建断言：设置页开关切换与 App 启动恢复共用。
    /// 目标档与当前档一致时不动作（幂等）。
    func refresh() {
        retryTask?.cancel()
        retryTask = nil
        failureCount = 0
        apply()
    }

    private func apply() {
        let desired: AssertionKind
        if Defaults[.keepAwakeEnabled] {
            desired = Defaults[.keepAwakeAlsoDisplay] ? .display : .system
        } else {
            desired = .none
        }
        guard desired != kind else { return }

        // 先建新、后释旧：档位切换全程有断言在身（无空窗）；创建失败时
        // 旧档原样保持，不会出现"开关显示开启、实际断言已丢"的脱钩
        var newID: IOPMAssertionID = 0
        let created: Bool
        switch desired {
        case .none:
            created = true
        case .system:
            created = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "iMac 防休眠（KeepingYouAwake）" as CFString,
                &newID
            ) == kIOReturnSuccess
        case .display:
            created = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "iMac 防休眠·屏幕常亮（KeepingYouAwake）" as CFString,
                &newID
            ) == kIOReturnSuccess
        }

        if created {
            if kind != .none {
                IOPMAssertionRelease(assertionID)
            }
            assertionID = newID
            kind = desired
            failureCount = 0
        } else {
            failureCount += 1
            scheduleRetry()
        }
        isActive = kind != .none
    }

    /// 期望档与当前档仍不一致时延迟重试。重试按最新 Defaults 重算期望档
    /// （期间用户改开关会先走 refresh()：取消挂起重试并重置计数）。
    private func scheduleRetry() {
        guard failureCount < Self.retryLimit, retryTask == nil else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.retryDelay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            self?.apply()
        }
    }
}
