//
// iMac 移植桩：Thaw 的更新器（Ifrit）与通知管理器。
// iMac 用 Atoll 的 Sparkle 更新通道，用户通知走系统默认；保留接口形状使 Thaw 核心无改动。
//

import Foundation

@MainActor
final class UpdatesManager {
    func performSetup(with appState: AppState) {}
    func startUpdaterIfNeeded() {}
    func checkForUpdates() {}
}

@MainActor
final class UserNotificationManager {
    func performSetup(with appState: AppState) {}
}
