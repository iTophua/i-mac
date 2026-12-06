import AppKit
import Quartz

/// 系统快速预览（QuickLook）：给一组文件开 QLPreviewPanel，可以在组内翻页。
/// 截图历史（翻全库看大图）和磁盘可视化的清单（预览勾选的文件）共用
@MainActor
final class FileQuickLook: NSObject, QLPreviewPanelDataSource {
    static let shared = FileQuickLook()
    private var items: [URL] = []

    /// 从第 index 个开始预览
    func show(items: [URL], at index: Int = 0) {
        guard !items.isEmpty else { return }
        self.items = items
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.reloadData()
        panel.currentPreviewItemIndex = min(max(0, index), max(0, items.count - 1))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hide() {
        QLPreviewPanel.shared()?.close()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel) -> Int { MainActor.assumeIsolated { items.count } }

    nonisolated func previewPanel(_ panel: QLPreviewPanel, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { items[index] as NSURL }
    }
}
