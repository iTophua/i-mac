import SwiftUI

// Sparkle 自定义更新 UI（简化版——完整版因 Sparkle 版本 API 差异暂缓）
struct UpdaterSettingsView: View {
    var updater: Any? = nil
    var body: some View {
        Text("更新设置（开发中）")
            .foregroundStyle(.secondary)
    }
}

struct CheckForUpdatesView: View {
    var updater: Any? = nil
    var body: some View {
        Text("检查更新（开发中）")
            .foregroundStyle(.secondary)
    }
}
