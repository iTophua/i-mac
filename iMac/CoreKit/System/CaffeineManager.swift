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

    private init() {}

    /// 按 Defaults 当前值（重）建断言：设置页开关切换与 App 启动恢复共用。
    /// 目标档与当前档一致时不动作（幂等）。
    func refresh() {
        let desired: AssertionKind
        if Defaults[.keepAwakeEnabled] {
            desired = Defaults[.keepAwakeAlsoDisplay] ? .display : .system
        } else {
            desired = .none
        }
        guard desired != kind else { return }

        if kind != .none {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
            kind = .none
        }

        let created: Bool
        switch desired {
        case .none:
            created = true
        case .system:
            created = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "iMac 防休眠（KeepingYouAwake）" as CFString,
                &assertionID
            ) == kIOReturnSuccess
        case .display:
            created = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "iMac 防休眠·屏幕常亮（KeepingYouAwake）" as CFString,
                &assertionID
            ) == kIOReturnSuccess
        }
        if created {
            kind = desired
        }
        isActive = kind != .none
    }
}
