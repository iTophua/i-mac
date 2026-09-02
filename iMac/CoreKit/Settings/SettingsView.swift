import AppKit
import SwiftUI

/// 统一设置窗口（SwiftUI）：侧栏分页 = 通用 / 权限 / 模块。
/// 各功能模块的专属设置页后续在「模块」页内以子页形式挂载。
/// 设置窗口（Atoll 式分组侧栏：核心/媒体与显示/系统/生产力/实用工具/开发者/信息）
@MainActor
struct SettingsView: View {
    enum Page: String, Hashable, CaseIterable {
        case general, appearance, notch
        case media, battery, stats
        case clipboard, colorPicker, shortcuts
        case terminal, notes
        case permissions, modules

        var group: String {
            switch self {
            case .general, .appearance: return "核心"
            case .notch, .media: return "媒体与显示"
            case .battery, .stats: return "系统"
            case .clipboard, .colorPicker, .shortcuts: return "实用工具"
            case .terminal, .notes: return "开发者"
            case .permissions, .modules: return "信息"
            }
        }

        var title: String {
            switch self {
            case .general: return "通用"
            case .appearance: return "外观"
            case .notch: return "灵动岛"
            case .media: return "媒体"
            case .battery: return "电池"
            case .stats: return "统计"
            case .clipboard: return "剪贴板"
            case .colorPicker: return "取色器"
            case .shortcuts: return "快捷键"
            case .terminal: return "终端"
            case .notes: return "备注"
            case .permissions: return "权限"
            case .modules: return "模块"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .appearance: return "paintbrush"
            case .notch: return "rectangle.topthird.inset.filled"
            case .media: return "music.note"
            case .battery: return "battery.100"
            case .stats: return "chart.bar"
            case .clipboard: return "doc.on.clipboard"
            case .colorPicker: return "paintpalette"
            case .shortcuts: return "keyboard"
            case .terminal: return "terminal"
            case .notes: return "note.text"
            case .permissions: return "lock.shield"
            case .modules: return "puzzlepiece.extension"
            }
        }

        /// 是否已提供（未提供的页面隐藏，随功能移植逐页开放）
        var isAvailable: Bool {
            switch self {
            case .general, .notch, .clipboard, .terminal, .permissions, .modules:
                return true
            default:
                return false
            }
        }
    }

    @ObservedObject private var registry: ModuleRegistry
    @ObservedObject private var permissions: PermissionManager
    @State private var selection: Page? = .general

    init(
        registry: ModuleRegistry? = nil,
        permissions: PermissionManager? = nil
    ) {
        self.registry = registry ?? ModuleRegistry.shared
        self.permissions = permissions ?? PermissionManager.shared
    }

    private var availablePages: [Page] {
        Page.allCases.filter(\.isAvailable)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                let grouped = Dictionary(grouping: availablePages, by: \.group)
                ForEach(["核心", "媒体与显示", "系统", "实用工具", "开发者", "信息"], id: \.self) { group in
                    if let pages = grouped[group] {
                        Section(group) {
                            ForEach(pages, id: \.self) { page in
                                Label(page.title, systemImage: page.symbol)
                                    .tag(Optional(page))
                            }
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            switch selection {
            case .general:
                GeneralSettingsPageView()
            case .notch:
                NotchSettingsPage()
            case .clipboard:
                ClipboardSettingsView()
            case .shortcuts:
                ShortcutsSettingsPage()
            case .terminal:
                TerminalSettingsView()
            case .permissions:
                PermissionsSettingsPage(permissions: permissions)
            case .modules:
                ModulesSettingsPage(registry: registry)
            default:
                Text("选择一个分页")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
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
