import AppKit
import Foundation

/// 双击 .imacpkg 的安装流（AppDelegate 文件打开事件 → 这里）：
/// 解包 → NSAlert 权限确认 → 落盘。设置页内安装走同一套确认文案
@MainActor
enum PluginPackageInstaller {
    @discardableResult
    static func confirmAndInstall(_ archive: URL) -> Bool {
        // 暂存目录只活到这次安装结束：装没装成都清掉，不在临时目录里越积越多
        var staging: URL?
        defer {
            if let staging { PluginStore.discardStaging(staging) }
        }
        let manifest: PluginManifest
        let dir: URL
        do {
            let unpacked = try PluginStore.unpackPackage(archive)
            staging = unpacked
            guard let located = PluginStore.locatePluginDir(in: unpacked),
                  let loaded = PluginStore.loadManifest(at: located) else {
                throw PluginStore.PluginError.invalidManifest
            }
            // 版本、标识、入口文件都在弹确认框之前验完——不合法的包连「安装？」都不问
            try PluginStore.checkInstallable(loaded, in: located)
            manifest = loaded
            dir = located
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法安装插件包"
            alert.informativeText = error.localizedDescription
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
