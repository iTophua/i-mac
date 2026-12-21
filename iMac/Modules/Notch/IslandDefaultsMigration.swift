import Defaults
import Foundation

/// 灵动岛偏好键的一次性迁移：带点的旧键名 → 不带点的驼峰键名。
///
/// 为什么键名不能带点：Defaults 靠 KVO 监听 UserDefaults，`addObserver(forKeyPath:)` 会把
/// `island.care.water.enabled` 这种名字当「键路径」逐级拆开，于是进程里写入后不发通知——
/// `@Default` 绑的开关不翻面、`Defaults.publisher` / `observe` / `updates` 不发射（带点的键
/// 写进去读出来都对，只是没人知道它变了）。所以灵动岛的键一律写成 `islandCareWaterEnabled`。
///
/// 搬家规则：旧键有值、新键还没有用户值时把旧值原样搬到新键；**不论搬没搬都删旧键**。
/// 删掉是为了只搬这一次：用户后来在新键上「恢复默认」之后，不该下次启动又被旧值盖回去。
/// 必须在本进程任何读取这些键之前跑（入口在 `iMacMain.main()` 的第一行）。
enum IslandDefaultsMigration {
    /// 旧键名 → 新键名。Defaults 键用 `name` 取新名，和定义处不会走样；
    /// 最后四个是直接走 UserDefaults 的裸键（不经过 Defaults），新名写死
    static let renamed: [(old: String, new: String)] = [
        // 关怀提醒
        ("island.care.water.enabled", Defaults.Keys.careWaterEnabled.name),
        ("island.care.water.interval", Defaults.Keys.careWaterInterval.name),
        ("island.care.water.start", Defaults.Keys.careWaterStart.name),
        ("island.care.water.end", Defaults.Keys.careWaterEnd.name),
        ("island.care.sedentary.enabled", Defaults.Keys.careSedentaryEnabled.name),
        ("island.care.sedentary.minutes", Defaults.Keys.careSedentaryMinutes.name),
        ("island.care.sleep.enabled", Defaults.Keys.careSleepEnabled.name),
        ("island.care.sleep.time", Defaults.Keys.careSleepTime.name),
        ("island.care.offwork.enabled", Defaults.Keys.careOffWorkEnabled.name),
        ("island.care.offwork.time", Defaults.Keys.careOffWorkTime.name),
        // 统一通知与免打扰
        ("island.notifications.enabled", Defaults.Keys.islandNotificationsEnabled.name),
        ("island.notifications.presentation", Defaults.Keys.islandNotificationPresentation.name),
        ("island.notifications.duration", Defaults.Keys.islandNotificationDuration.name),
        ("island.notifications.sound", Defaults.Keys.islandNotificationSound.name),
        ("island.notifications.volume", Defaults.Keys.islandNotificationVolume.name),
        ("island.dnd.manual", Defaults.Keys.islandDoNotDisturbManual.name),
        ("island.dnd.scheduleEnabled", Defaults.Keys.islandDoNotDisturbScheduleEnabled.name),
        ("island.dnd.start", Defaults.Keys.islandDoNotDisturbStart.name),
        ("island.dnd.end", Defaults.Keys.islandDoNotDisturbEnd.name),
        ("island.dnd.includesTimers", Defaults.Keys.islandDoNotDisturbIncludesTimers.name),
        // 设置页
        ("island.settings.route", Defaults.Keys.islandSettingsRoute.name),
        ("island.settings.sidebarCollapsed", Defaults.Keys.islandSettingsSidebarCollapsed.name),
        ("island.settings.previewExpanded", Defaults.Keys.islandSettingsPreviewExpanded.name),
        // 投放大厅
        ("island.shelf.dropExpands", Defaults.Keys.islandShelfDropExpands.name),
        ("island.shelf.dropQuickActions", Defaults.Keys.islandShelfDropQuickActions.name),
        // 小组件板
        ("island.keepExpanded", Defaults.Keys.islandKeepExpanded.name),
        ("island.showsLockButton", Defaults.Keys.islandShowsLockButton.name),
        ("notch.widgets.order", IslandWidgetRegistry.orderKey),
        ("notch.widgets.enabled", IslandWidgetRegistry.enabledKey),
        // 翅膀
        ("island.residentIcon.leading", Defaults.Keys.islandResidentIconLeading.name),
        ("island.residentIcon.trailing", Defaults.Keys.islandResidentIconTrailing.name),
        ("island.wing.lyrics", Defaults.Keys.islandWingLyrics.name),
        ("island.residentIcons.enabled", Defaults.Keys.islandResidentIconsEnabled.name),
        ("island.wing.lyric.side", Defaults.Keys.islandWingLyricSide.name),
        ("island.clickToExpand", Defaults.Keys.islandClickToExpand.name),
        ("island.frontAppLink", Defaults.Keys.islandFrontAppLink.name),
        // 关怀提醒当天记数的裸键
        ("island.care.water.log", CareReminderScheduler.waterLogKey),
        ("island.care.fired", CareReminderScheduler.firedLogKey),
    ]

    /// 跑一遍迁移，返回搬了几条（自测用；正常启动不看返回值）
    ///
    /// 「新键有没有用户值」不能问 `object(forKey:)`：Defaults 给每个键都在注册域里登记了默认值，
    /// `object(forKey:)` / `dictionaryRepresentation()` 都会把登记的默认值当成「有值」读出来。
    /// 只有 `persistentDomain(forName:)` 里的是用户真写过的
    @discardableResult
    static func run(defaults: UserDefaults = .standard, domain: String = Bundle.main.bundleIdentifier ?? "") -> Int {
        // 域都拿不到就别搬：这时「新键有没有用户值」判断不了，搬会盖掉用户已经设过的值
        guard !domain.isEmpty else { return 0 }
        let stored = Set((defaults.persistentDomain(forName: domain) ?? [:]).keys)
        var moved = 0
        for (old, new) in renamed {
            // 旧键没值 = 没用过旧版，或者已经搬过（搬完就删），什么都不做
            guard let value = defaults.object(forKey: old) else { continue }
            // 新键已经有用户值就不盖：两边都有说明用户在新版上动过，以新键为准
            if !stored.contains(new) {
                defaults.set(value, forKey: new)
                moved += 1
            }
            defaults.removeObject(forKey: old)
        }
        return moved
    }
}
