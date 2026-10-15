import AppKit
import ApplicationServices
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

/// macOS 27 菜单栏引擎（评估模式断言）。
///
/// 设计对齐原 Ice/Thaw 分区模型——**按应用逐个设定显示/隐藏，持久生效**：
/// - 「隐藏集」= 用户关掉的应用图标，常态隐藏（断言持续在身）
/// - 未配置/新出现的应用默认显示（允许集 = 已知应用全集 − 隐藏集）
/// - ⌥H/菜单「临时显示全部」= 释放断言短暂全显，再按恢复布局
///
/// 应用目录来源 = 辅助功能枚举（各 app 的 AXExtrasMenuBar，Thaw 3 同源；
/// 布局表 plist 受 macl 保护，app 进程不可直读——已实测）。扫描结果
/// 持久累积，应用启停时增量补扫，防新图标被误隐藏。
///
/// 系统限制（macOS 27）：系统项（时钟/控制中心/Siri 等）恒保留；
/// 不支持拖拽重排。断言进程持有：iMac 退出/崩溃系统自动复原。
@MainActor
final class MenuBarEngine {
    static let shared = MenuBarEngine()

    private var assertion: UnsafeMutableRawPointer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var rescanTask: Task<Void, Never>?
    /// 首轮扫描完成前不挂断言（允许集为空会隐藏一切）
    private(set) var hasInitialScan = false

    /// 临时全显态（会话级；true = 断言已释放、全部可见）
    private(set) var isRevealed = false

    /// 引擎是否可用（仅 macOS 27+ 且辅助功能已授权）
    var isAvailable: Bool {
        c_mbengineAvailable() && PermissionManager.shared.accessibilityGranted
    }

    // MARK: - 偏好

    /// 用户设定隐藏的应用（bundle id 集；空 = 无隐藏、断言不挂）
    var hiddenBundles: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "menubar.hiddenBundles") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "menubar.hiddenBundles") }
    }

    /// 见过的带图标应用全集（AX 扫描累积持久：保证"重新显示"永远可还原，
    /// 且短暂退出重进的应用不因当下不在跑而丢名单）
    var knownBundles: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "menubar.knownBundles") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "menubar.knownBundles") }
    }

    /// 布局生效中（有隐藏项且未在临时全显）
    var isRestricting: Bool {
        !hiddenBundles.isEmpty && !isRevealed
    }

    // MARK: - 布局应用

    /// 当前允许集 = 已知应用 − 隐藏集
    private var allowedBundles: [String] {
        let allowed = knownBundles.subtracting(hiddenBundles).sorted()
        // 空数组语义未验证（可能等同 nil=不限制）：全隐藏时用不存在
        // bundle 兜底，表达"全部隐藏"
        return allowed.isEmpty ? ["com.__imac__.none"] : allowed
    }

    /// 应用/恢复当前布局（隐藏集非空且未全显 → 断言；否则释放）
    func applyLayout() {
        guard isAvailable else { return }
        guard hasInitialScan else {
            mbLog("applyLayout：首轮扫描未完成，跳过（防全隐藏）")
            return
        }
        if isRestricting {
            let allowed = allowedBundles
            mbLog("applyLayout：断言，允许 \(allowed.count) 项（隐藏 \(hiddenBundles.count)：\(hiddenBundles.sorted().joined(separator: ", "))）")
            swapAssertion(allowedBundles: allowed)
        } else {
            mbLog("applyLayout：释放（隐藏集空=\(hiddenBundles.isEmpty) 全显=\(isRevealed)）")
            releaseAssertion()
        }
    }

    /// 设置单个应用的显示/隐藏并立即生效
    func setApp(_ bundleID: String, hidden: Bool) {
        var hiddenSet = hiddenBundles
        if hidden {
            hiddenSet.insert(bundleID)
        } else {
            hiddenSet.remove(bundleID)
        }
        hiddenBundles = hiddenSet
        isRevealed = false // 显式调整 = 回到布局态
        applyLayout()
    }

    /// ⌥H：临时显示全部 ↔ 恢复布局
    func toggleReveal() {
        guard !hiddenBundles.isEmpty else {
            mbLog("toggleReveal：无隐藏项，忽略")
            return
        }
        isRevealed.toggle()
        mbLog("toggleReveal → 全显=\(isRevealed)")
        applyLayout()
    }

    // MARK: - 生命周期

    /// 模块启用：首轮扫描 → 挂启停观察 → 按配置恢复布局
    func start() {
        guard isAvailable else {
            mbLog("start：引擎不可用（系统<27 或辅助功能未授权）")
            return
        }
        installWorkspaceObservers()
        Task { await rescan(initial: true) }
    }

    /// 模块停用：释放断言（图标全部复原）+ 移除观察；偏好保留
    func stop() {
        releaseAssertion()
        isRevealed = false
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        rescanTask?.cancel()
    }

    // MARK: - AX 扫描（应用目录来源）

    /// 扫描运行中应用：读各自的 AXExtrasMenuBar 判定是否带菜单栏图标。
    /// 在并发池跑（单 app 卡死不冻结 UI）；0.3s 超时兜底
    private func rescan(initial: Bool) async {
        let found: Set<String> = await Task.detached(priority: .userInitiated) {
            await Self.scanMenuBarBundles()
        }.value
        var known = knownBundles
        known.formUnion(found)
        let added = found.subtracting(knownBundles)
        knownBundles = known
        hasInitialScan = true
        mbLog("rescan(initial=\(initial))：在跑带图标 \(found.count) 项，新增 \(added.count)\(added.isEmpty ? "" : "：" + added.sorted().joined(separator: ", "))")
        if isRestricting || !added.isEmpty {
            applyLayout()
        }
    }

    /// AX 枚举：每个运行中 app 的 AXExtrasMenuBar 有子元素 = 有图标
    nonisolated private static func scanMenuBarBundles() async -> Set<String> {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier != nil }
        // 并发池逐 app 查询（Thaw 同款思路：挂起的 app 不拖死全场）
        return await withTaskGroup(of: String?.self) { group in
            for app in apps {
                guard let bundleID = app.bundleIdentifier,
                      // 系统 agent/进程不纳入三方管理（评估模式对 Apple 项
                      // 本就不生效，混入只会污染设置列表）
                      !bundleID.hasPrefix("com.apple.")
                else { continue }
                group.addTask {
                    let axApp = AXUIElementCreateApplication(app.processIdentifier)
                    // 0.3s 超时：无响应 app 不拖慢整轮
                    AXUIElementSetMessagingTimeout(axApp, 0.3)
                    var bar: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(axApp, "AXExtrasMenuBar" as CFString, &bar) == .success,
                          let value = bar,
                          CFGetTypeID(value) == AXUIElementGetTypeID(),
                          let count = (value as! AXUIElement).childrenCount(), count > 0
                    else { return nil }
                    return bundleID
                }
            }
            var bundles = Set<String>()
            for await bundleID in group {
                if let bundleID { bundles.insert(bundleID) }
            }
            return bundles
        }
    }

    /// 应用启停 → 防抖补扫（新应用图标默认显示进允许集）
    private func installWorkspaceObservers() {
        guard workspaceObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleRescan()
                }
            })
        }
    }

    private func scheduleRescan() {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            await self?.rescan(initial: false)
        }
    }

    // MARK: - 断言交换（先立新再放旧，避免全显闪烁）

    private func swapAssertion(allowedBundles: [String]) {
        let next = c_mbengineActivate(
            allowedBundles: allowedBundles as CFArray,
            allowedSystemItems: nil
        )
        let old = assertion
        assertion = next
        if let old {
            c_mbengineDeactivate(old) // invalidate 立即发、对象延迟析构（桥内处理）
        }
    }

    private func releaseAssertion() {
        guard assertion != nil else { return }
        c_mbengineDeactivate(assertion)
        assertion = nil
    }

    /// 设置页「刷新列表」：增量扫描（新装/新开应用补进目录）
    func refreshFromSettings() async {
        guard isAvailable else { return }
        await rescan(initial: false)
    }

    // MARK: - 应用目录（设置页数据源）

    /// 带图标应用目录（bundle id + 应用名，按名排序；已知全集里滤掉
    /// 已卸载项），并触发一轮增量扫描补新
    nonisolated static func menuBarApps() -> [(bundleID: String, name: String)] {
        let bundles = Set(UserDefaults.standard.stringArray(forKey: "menubar.knownBundles") ?? [])
        let workspace = NSWorkspace.shared
        return bundles
            .compactMap { bundleID -> (String, String)? in
                guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
                    return nil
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

// MARK: - AXUIElement 便捷（子元素计数）

private extension AXUIElement {
    /// kAXChildrenAttribute 数量；无子元素/读失败返回 nil
    func childrenCount() -> Int? {
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, kAXChildrenAttribute as CFString, &children) == .success,
              let kids = children as? [AXUIElement]
        else { return nil }
        return kids.count
    }
}
