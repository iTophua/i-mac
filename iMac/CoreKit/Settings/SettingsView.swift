import AppKit
import SwiftUI

/// 统一设置窗口（SwiftUI）：侧栏分页 = 通用 / 权限 / 模块。
/// 各功能模块的专属设置页后续在「模块」页内以子页形式挂载。
@MainActor
struct SettingsView: View {
    enum Page: Hashable {
        case general
        case permissions
        case modules
        /// 模块专属设置页（module id）
        case moduleSettings(String)
    }

    @ObservedObject private var registry: ModuleRegistry
    @ObservedObject private var permissions: PermissionManager
    @State private var selection: Page?

    /// 提供专属设置页的模块
    private var settingsModules: [AppModule] {
        registry.modules.filter { $0.settingsView != nil }
    }

    init(
        registry: ModuleRegistry? = nil,
        permissions: PermissionManager? = nil
    ) {
        // 默认参数不能引用 MainActor 单例（非隔离上下文），故用 nil 默认值在隔离体内兜底
        self.registry = registry ?? ModuleRegistry.shared
        self.permissions = permissions ?? PermissionManager.shared
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("通用", systemImage: "gearshape")
                    .tag(Page.general)
                Label("权限", systemImage: "lock.shield")
                    .tag(Page.permissions)
                Label("模块", systemImage: "puzzlepiece.extension")
                    .tag(Page.modules)

                if !settingsModules.isEmpty {
                    Section("模块设置") {
                        ForEach(settingsModules, id: \.id) { module in
                            Label(module.displayName, systemImage: module.symbolName)
                                .tag(Page.moduleSettings(module.id))
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        } detail: {
            switch selection {
            case .general:
                GeneralSettingsPage()
            case .permissions:
                PermissionsSettingsPage(permissions: permissions)
            case .modules:
                ModulesSettingsPage(registry: registry)
            case .moduleSettings(let id):
                ModuleRegistry.shared.module(id: id)?.settingsView
                    ?? AnyView(ContentUnavailableView("模块未启用", systemImage: "puzzlepiece"))
            case nil:
                Text("选择一个分页")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 680, minHeight: 440)
    }
}

// MARK: - 通用（占位，后续：开机启动/语言/数据路径）

private struct GeneralSettingsPage: View {
    var body: some View {
        Form {
            LabeledContent("应用") {
                Text("iMac 0.1.0")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("通用")
    }
}

// MARK: - 权限

private struct PermissionsSettingsPage: View {
    @ObservedObject var permissions: PermissionManager

    var body: some View {
        Form {
            ForEach(PermissionManager.Permission.allCases, id: \.rawValue) { permission in
                LabeledContent(permission.rawValue) {
                    HStack(spacing: 12) {
                        if isGranted(permission) {
                            Label("已授权", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .labelStyle(.titleAndIcon)
                        } else {
                            Button("授权…") {
                                request(permission)
                            }
                            Text("未授权")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("权限")
        .onAppear { permissions.refresh() }
    }

    private func isGranted(_ permission: PermissionManager.Permission) -> Bool {
        switch permission {
        case .accessibility: permissions.accessibilityGranted
        case .screenRecording: permissions.screenRecordingGranted
        }
    }

    private func request(_ permission: PermissionManager.Permission) {
        switch permission {
        case .accessibility: permissions.requestAccessibility()
        case .screenRecording: permissions.requestScreenRecording()
        }
    }
}

// MARK: - 模块

private struct ModulesSettingsPage: View {
    @ObservedObject var registry: ModuleRegistry

    var body: some View {
        Group {
            if registry.modules.isEmpty {
                ContentUnavailableView(
                    "暂无已注册模块",
                    systemImage: "puzzlepiece",
                    description: Text("功能模块将在后续版本陆续注册启用")
                )
            } else {
                List {
                    ForEach(registry.modules, id: \.id) { module in
                        HStack {
                            Label(module.displayName, systemImage: module.symbolName)
                            Spacer()
                            Toggle("", isOn: binding(for: module))
                                .labelsHidden()
                        }
                    }
                }
            }
        }
        .navigationTitle("模块")
    }

    private func binding(for module: AppModule) -> Binding<Bool> {
        Binding(
            get: { registry.isEnabled(module.id) },
            set: { registry.setEnabled(module.id, $0) }
        )
    }
}
