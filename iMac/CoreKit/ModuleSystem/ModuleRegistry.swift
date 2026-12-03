import AppKit
import Combine

/// 模块注册中心：管理所有 AppModule 的生命周期，并向菜单栏/设置/命令面板提供查询。
@MainActor
final class ModuleRegistry: ObservableObject {
    static let shared = ModuleRegistry()

    /// 已注册模块（按注册顺序）
    @Published private(set) var modules: [AppModule] = []

    /// 模块启用状态（id -> enabled），持久化到 UserDefaults。
    /// 值兼容布尔与 0/1 整数：CLI `defaults write -dict key 0` 写入的是
    /// 整数，若直接 `as? [String: Bool]` 会整字典强转失败回退空字典，
    /// 表现为"所有模块被当作默认启用"，且下次任一开关切换会把
    /// 兄弟键挤掉——这里逐值归一化
    private var enabledStates: [String: Bool] {
        get {
            guard let raw = UserDefaults.standard.dictionary(forKey: "ModuleRegistry.enabledStates") else {
                return [:]
            }
            return raw.mapValues { value in
                if let bool = value as? Bool { return bool }
                if let number = value as? NSNumber { return number.boolValue }
                return true
            }
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "ModuleRegistry.enabledStates")
        }
    }

    func isEnabled(_ id: String) -> Bool {
        enabledStates[id] ?? true
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        var states = enabledStates
        states[id] = enabled
        enabledStates = states
        if enabled {
            module(id: id)?.activate()
        } else {
            module(id: id)?.deactivate()
        }
        objectWillChange.send()
    }

    /// 注册模块（默认激活；被用户禁用的模块注册后立即执行 deactivate，
    /// 保证"启动即禁用"与"运行中关闭"走同一条资源释放路径——
    /// 例如灵动岛：窗口由 Atoll 启动时创建，必须靠 deactivate 隐藏）
    func register(_ newModule: AppModule) {
        guard module(id: newModule.id) == nil else {
            assertionFailure("模块重复注册: \(newModule.id)")
            return
        }
        modules.append(newModule)
        if isEnabled(newModule.id) {
            newModule.activate()
        } else {
            newModule.deactivate()
        }
    }

    func module(id: String) -> AppModule? {
        modules.first { $0.id == id }
    }

    /// 菜单栏右键菜单用：已启用模块按模块分组的菜单项（模块 → 它的菜单项），
    /// 没有菜单项的模块不出现。menuItems() 每个模块只调一次——清理模块靠
    /// 这一次调用顺带节流刷新废纸篓大小
    var activeMenuGroups: [(module: AppModule, items: [NSMenuItem])] {
        modules.compactMap { module in
            guard isEnabled(module.id) else { return nil }
            let items = module.menuItems()
            return items.isEmpty ? nil : (module, items)
        }
    }
}
