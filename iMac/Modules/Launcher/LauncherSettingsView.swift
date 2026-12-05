import SwiftUI

/// 启动台设置页（设置中心 → 启动台）：快捷键 + 使用说明。
/// 外观主题是全 app 一套（墨纸底 + 模块色晕），没有模块级开关；
/// 动效强度在「通用 → 动态效果」
struct LauncherSettingsView: View {
    var body: some View {
        Form {
            ModuleHotkeySection(moduleID: "launcher", entries: ModuleHotkeys.entries(for: "launcher"))
            Section("使用说明") {
                Text("用上方的快捷键呼出；默认显示 2 行最近使用，悬停底栏展开全部（可滚动），输入即搜索（支持拼音/首字母/文件/命令/网页）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("启动台")
    }
}
