import AppKit
import Foundation

/// C 桥接（MenuBarEngineBridge.m；@_silgen_name 免改 bridging header）
@_silgen_name("mbengine_available") private func c_mbengineAvailable() -> Bool
@_silgen_name("mbengine_activate")
private func c_mbengineActivate(
    allowedBundles: CFArray?,
    allowedSystemItems: CFArray?
) -> UnsafeMutableRawPointer?
@_silgen_name("mbengine_deactivate")
private func c_mbengineDeactivate(_ assertion: UnsafeMutableRawPointer?)

/// macOS 27 菜单栏引擎：评估模式断言驱动的一键隐藏/白名单保留。
///
/// 能力边界（系统私有 API 决定）：
/// - 隐藏全部第三方图标 + 白名单 app 保留 ✓
/// - 系统项（时钟/控制中心/Siri/WiFi/电池）恒保留（macOS 27 钉死）
/// - 不支持拖拽重排（那是 MenuBarAgent 布局表协议，另一条路线）
///
/// 安全性：断言进程持有——app 崩溃/退出时系统自动复原菜单栏（真机验证）。
@MainActor
final class MenuBarEngine {
    static let shared = MenuBarEngine()

    private var assertion: UnsafeMutableRawPointer?

    /// 当前隐藏态（断言在身 = true）
    private(set) var isHidden = false

    /// 引擎是否可用（仅 macOS 27+；框架缺失时优雅降级）
    var isAvailable: Bool { c_mbengineAvailable() }

    // MARK: - 偏好

    /// 隐藏时保留图标的白名单（bundle id；空 = 全部隐藏）
    var whitelist: [String] {
        get { UserDefaults.standard.stringArray(forKey: "menubar.visibleWhitelist") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "menubar.visibleWhitelist") }
    }

    /// 隐藏态偏好（跨启动：模块启用时按此恢复断言）
    var persistedHidden: Bool {
        get { UserDefaults.standard.bool(forKey: "menubar.iconsHidden") }
        set { UserDefaults.standard.set(newValue, forKey: "menubar.iconsHidden") }
    }

    // MARK: - 动作

    /// 切换隐藏/显示
    @discardableResult
    func toggle() -> Bool {
        setHidden(!isHidden)
    }

    /// 设置隐藏态。hidden=true 时白名单外的图标全部隐藏；
    /// false 完全复原。持久化偏好随行（模块重启后恢复）。
    @discardableResult
    func setHidden(_ hidden: Bool) -> Bool {
        guard isAvailable else { return false }
        mbLog("setHidden(\(hidden)) 进入：当前断言=\(assertion != nil)")
        if hidden {
            releaseAssertion()
            // 空→全藏：系统对 nil 的语义是"不限制"（实验证据），空数组如被
            // 同样对待则用不存在 bundle 兜底（白名单外全藏的自然结果）
            let allowed = whitelist.isEmpty ? ["com.__imac__.none"] : whitelist
            assertion = c_mbengineActivate(
                allowedBundles: allowed as CFArray,
                allowedSystemItems: nil
            )
            isHidden = (assertion != nil)
        } else {
            releaseAssertion()
            isHidden = false
        }
        persistedHidden = isHidden
        mbLog("setHidden(\(hidden)) 完成：断言=\(assertion != nil) isHidden=\(isHidden) pref=\(isHidden) 白名单=\(whitelist)")
        return isHidden == hidden
    }

    /// 白名单变化时若在隐藏态，重新断言使新名单立即生效
    func reassertIfHidden() {
        if isHidden {
            setHidden(true)
        }
    }

    /// 仅释放断言不改偏好（模块停用时调用：图标立即复原）
    func release() {
        releaseAssertion()
        isHidden = false
    }

    private func releaseAssertion() {
        c_mbengineDeactivate(assertion)
        assertion = nil
    }

    // MARK: - 菜单栏 app 目录（设置页白名单数据源）

    /// 布局表（com.apple.MenuBar.plist）里登记过图标的所有三方 app。
    /// key 形如 status:<bundleID>::<title>，bundle 解析得到名字；
    /// 已卸载/幽灵 bundle 自动过滤
    nonisolated static func menuBarApps() -> [(bundleID: String, name: String)] {
        let plist = URL(fileURLWithPath:
            NSHomeDirectory() + "/Library/Group Containers/com.apple.MenuBar/Library/Preferences/com.apple.MenuBar.plist"
        )
        guard let dict = NSDictionary(contentsOf: plist),
              let positions = dict["TrailingItemPreferredPositions"] as? [String: Any]
        else { return [] }
        var bundles = Set<String>()
        for key in positions.keys {
            guard key.hasPrefix("status:") else { continue }
            let parts = key.split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3, parts[1].contains("."), parts[1] != "iMac" else { continue }
            bundles.insert(parts[1])
        }
        let workspace = NSWorkspace.shared
        return bundles
            .compactMap { bundleID -> (String, String)? in
                guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
                    return nil // 已卸载的残留 key
                }
                let info = Bundle(url: url)?.infoDictionary
                let name = (info?["CFBundleDisplayName"] as? String)
                    ?? (info?["CFBundleName"] as? String)
                    ?? bundleID
                return (bundleID, name)
            }
            .sorted { $0.1 < $1.1 }
    }
}
