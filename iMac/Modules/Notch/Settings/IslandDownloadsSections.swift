import Defaults
import SwiftUI

// MARK: - 下载进度

/// 「下载进度」页：上游的 `Downloads`（SettingsView.swift）换装成新式的行。上游只有一段
struct IslandDownloadsSections: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandDownloadDetectionSection()
        }
    }
}

/// 下载检测：盯着「下载」文件夹，下载时在灵动岛上显示实时活动；岛上显示的进度样式也在这里挑
private struct IslandDownloadDetectionSection: View {
    @Default(.enableDownloadListener) private var enableListener
    @Default(.selectedDownloadIndicatorStyle) private var indicatorStyle

    var body: some View {
        IslandSection("下载检测", icon: "arrow.down.circle", reset: IslandReset([
            .init(.enableDownloadListener), .init(.selectedDownloadIndicatorStyle),
        ])) {
            IslandToggleRow(
                title: "启用下载检测",
                info: "盯着「下载」文件夹里浏览器没下完的文件（.crdownload），下载时在灵动岛上显示实时活动",
                isOn: $enableListener
            )
            // 样式卡是上游自己画的（Downloads.DownloadStyleButton），原样装进来。
            // 检测关着时它自己会变灰、不响应点击，所以行上不再叠一层禁用态
            IslandStackedRow(title: "下载指示器样式", info: "下载时刘海右侧显示进度条还是转圈的图标") {
                HStack(spacing: 16) {
                    Downloads.DownloadStyleButton(
                        style: .progress,
                        isSelected: indicatorStyle == .progress,
                        disabled: !enableListener
                    ) {
                        indicatorStyle = .progress
                    }

                    Downloads.DownloadStyleButton(
                        style: .circle,
                        isSelected: indicatorStyle == .circle,
                        disabled: !enableListener
                    ) {
                        indicatorStyle = .circle
                    }
                }
            }
        }
    }
}

// MARK: - 搜索索引

extension IslandDownloadsSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        ("启用下载检测", ["下载", "检测", "下载文件夹", "实时活动", "浏览器"]),
        ("下载指示器样式", ["下载", "指示器", "样式", "进度条", "转圈"]),
    ]
}
