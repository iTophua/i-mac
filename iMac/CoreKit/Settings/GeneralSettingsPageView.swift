import AppKit
import SwiftUI
import ServiceManagement

/// 通用设置页：开机启动（SMAppService）+ 应用信息
struct GeneralSettingsPageView: View {
    @State private var launchAtLogin = false
    @State private var statusText = ""

    var body: some View {
        Form {
            Section("启动") {
                Toggle("登录时启动 iMac", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        setLaunchAtLogin(newValue)
                    }
                if !statusText.isEmpty {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("提示") {
                    Text("开机启动可让菜单栏分隔标记先于其他应用创建，隐藏覆盖率最佳")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("关于") {
                LabeledContent("应用") {
                    Text("iMac 0.1.0")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("模块数") {
                    Text("\(ModuleRegistry.shared.modules.count) 个")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("通用")
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            statusText = ""
        } catch {
            statusText = "设置失败：\(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
