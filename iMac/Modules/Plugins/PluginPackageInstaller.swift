import AppKit
import Foundation

/// 双击 .imacpkg 的安装流（AppDelegate 文件打开事件 → 这里）：
/// 解包 → NSAlert 权限确认 → 落盘。设置页内安装走同一套确认文案
@MainActor
enum PluginPackageInstaller {
    @discardableResult
    static func confirmAndInstall(_ archive: URL) -> Bool {
        let manifest: PluginManifest
        let dir: URL
        do {
            let staging = try PluginStore.unpackPackage(archive)
            guard let located = PluginStore.locatePluginDir(in: staging),
                  let loaded = PluginStore.loadManifest(at: located) else {
                throw PluginStore.PluginError.invalidManifest
            }
            manifest = loaded
            dir = located
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法安装插件包"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return false
        }

        guard manifest.apiVersion <= PluginAPI.current else {
            let alert = NSAlert()
            alert.messageText = "无法安装「\(manifest.name)」"
            alert.informativeText = PluginStore.PluginError.apiTooNew(manifest.apiVersion).localizedDescription
            alert.runModal()
            return false
        }

        let upgrading = PluginStore.shared.plugins.contains { $0.id == manifest.id }
        let alert = NSAlert()
        alert.messageText = upgrading
            ? "更新「\(manifest.name)」到 v\(manifest.version)？"
            : "安装「\(manifest.name)」v\(manifest.version)？"
        alert.informativeText = PluginSettingsView.installSummary(manifest)
        alert.alertStyle = .informational
        alert.addButton(withTitle: upgrading ? "更新" : "安装")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        do {
            try PluginStore.shared.installStaged(from: dir)
            return true
        } catch {
            let fail = NSAlert()
            fail.messageText = "安装失败"
            fail.informativeText = error.localizedDescription
            fail.runModal()
            return false
        }
    }
}
