import Foundation

/// 灵动岛「引擎被模块开关压住」的线程安全镜像。
///
/// `AppDelegate.notchSuppressed` 是主线程上的属性，但有个别管理器在后台队列上需要
/// 读它（比如系统时钟计时器镜像的日志流重启逻辑）：在后台队列上直接读主线程对象
/// 是数据竞争，同步切回主线程读又可能和停止流程里的等待互锁。这里用锁保护的
/// Bool 做一份只读镜像，由 AppDelegate 在 `notchSuppressed` 变化时写入。
final class IslandEngineState: @unchecked Sendable {
    static let shared = IslandEngineState()

    private let lock = NSLock()
    private var suppressed = false

    private init() {}

    /// 任何线程都可安全读取
    var isSuppressed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return suppressed
    }

    func setSuppressed(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        suppressed = value
    }
}
