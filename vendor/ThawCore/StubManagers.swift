//
// iMac 移植桩：Thaw 的更新器（Ifrit）。
// iMac 用 Atoll 的 Sparkle 更新通道；用户通知管理器已由上游完整实现
// 替换（UserNotifications/ 目录），此处仅保留更新器接口形状。
//

import Foundation

@MainActor
final class UpdatesManager {
    func performSetup(with appState: AppState) {}
    func startUpdaterIfNeeded() {}
    func checkForUpdates() {}
}
