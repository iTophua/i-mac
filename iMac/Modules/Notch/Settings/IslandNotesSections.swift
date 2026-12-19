import Defaults
import SwiftUI

// MARK: - 笔记

/// 「笔记」页：从「功能增强 › 笔记」点进来。上游 `NotesSettingsView` 的两节换成新式的行；
/// 笔记关着时只剩第一节（和上游一致）。里面不是 `Form`，自己不会滚，由主窗口的内容面板带着滚
struct IslandNotesSections: View {
    @Default(.enableNotes) private var enableNotes

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandNotesGeneralSection()
            if enableNotes {
                IslandNotesSyncSection()
            }
        }
    }
}

// MARK: 通用

/// 通用：总开关和笔记的几样小功能（固定、搜索、按颜色筛、从剪贴板建、字数）
private struct IslandNotesGeneralSection: View {
    @Default(.enableNotes) private var enableNotes
    @Default(.enableNotePinning) private var enableNotePinning
    @Default(.enableNoteSearch) private var enableNoteSearch
    @Default(.enableNoteColorFiltering) private var enableNoteColorFiltering
    @Default(.enableCreateFromClipboard) private var enableCreateFromClipboard
    @Default(.enableNoteCharCount) private var enableNoteCharCount

    var body: some View {
        IslandSection("通用", icon: "note.text", reset: IslandReset([
            .init(.enableNotes),
            .init(.enableNotePinning),
            .init(.enableNoteSearch),
            .init(.enableNoteColorFiltering),
            .init(.enableCreateFromClipboard),
            .init(.enableNoteCharCount),
        ])) {
            IslandIconRow(
                tile: IslandTile("note.text", tint: .amber, size: 26, radius: 7),
                title: "启用笔记",
                subtitle: "贴在岛上的笔记和清单；关掉后下面的设置都收起"
            ) {
                IslandToggle(isOn: $enableNotes, label: "启用笔记")
            }
            if enableNotes {
                IslandToggleRow(title: "启用笔记固定", info: "鼠标停在笔记上有一颗图钉，钉住的排在最前面", isOn: $enableNotePinning)
                IslandToggleRow(title: "启用笔记搜索", info: "笔记多的时候按关键词找", isOn: $enableNoteSearch)
                IslandToggleRow(title: "启用颜色过滤", info: "按笔记的颜色筛出要看的那几条", isOn: $enableNoteColorFiltering)
                IslandToggleRow(title: "启用从剪贴板创建", info: "多一颗按钮，点一下把剪贴板里的内容存成一条新笔记", isOn: $enableCreateFromClipboard)
                IslandToggleRow(title: "显示字符数", info: "写的时候右下角显示写了多少个字", isOn: $enableNoteCharCount)
            }
        }
    }
}

// MARK: Apple 备忘录

/// Apple 备忘录：和 macOS 的「备忘录」app 双向同步，同步的文件夹在系统里叫 Atoll
private struct IslandNotesSyncSection: View {
    @ObservedObject private var appleNotesSync = AppleNotesSyncManager.shared
    @Default(.enableAppleNotesSync) private var enableAppleNotesSync
    @Default(.appleNotesLastSyncDate) private var appleNotesLastSyncDate

    var body: some View {
        IslandSection("Apple 备忘录", icon: "arrow.triangle.2.circlepath", reset: IslandReset([.init(.enableAppleNotesSync)])) {
            IslandToggleRow(title: "与 Apple 备忘录同步", info: "和 macOS 的「备忘录」双向同步", isOn: $enableAppleNotesSync)
            if enableAppleNotesSync {
                caption("灵动岛里建的笔记会出现在「备忘录」的 Atoll 文件夹里，已有的 Apple 备忘录会导入灵动岛。第一次同步时系统会问要不要允许控制「备忘录」")
                // 同步进行中：右边转圈，按钮灰掉（和上游一致）
                IslandInlineRow(title: "立即同步", info: "把两边不一样的笔记对一遍") {
                    if appleNotesSync.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                    IslandPillButton(title: "立即同步", systemImage: "arrow.triangle.2.circlepath", style: .gray, enabled: !appleNotesSync.isSyncing) {
                        syncNow()
                    }
                }
                if let lastSync = appleNotesLastSyncDate {
                    IslandInlineRow(title: "上次同步") {
                        Text(lastSync, style: .relative)
                            .font(IslandTheme.Typography.rowStrong)
                            .foregroundStyle(IslandTheme.Palette.text)
                    }
                }
                if let error = appleNotesSync.lastError {
                    Text(error)
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 14)
                }
            }
        }
    }

    /// 和上游一样：拿本地的笔记去对一遍，对完了把合并的结果写回去
    private func syncNow() {
        Task {
            let notes = Defaults[.savedNotes]
            if let merged = await appleNotesSync.sync(localNotes: notes) {
                Defaults[.savedNotes] = merged
            }
        }
    }

    /// 开关下面贴着的一行说明小字
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, -6)
            .padding(.bottom, 6)
    }
}

// MARK: 搜索

extension IslandNotesSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 通用
        (title: "启用笔记", keywords: ["笔记", "清单", "启用", "开关", "notes"]),
        (title: "启用笔记固定", keywords: ["笔记", "固定", "置顶", "图钉", "pin"]),
        (title: "启用笔记搜索", keywords: ["笔记", "搜索", "查找", "search"]),
        (title: "启用颜色过滤", keywords: ["笔记", "颜色", "过滤", "筛选", "color"]),
        (title: "启用从剪贴板创建", keywords: ["笔记", "剪贴板", "创建", "新建", "clipboard"]),
        (title: "显示字符数", keywords: ["笔记", "字符数", "字数", "统计", "char"]),
        // Apple 备忘录
        (title: "与 Apple 备忘录同步", keywords: ["笔记", "备忘录", "同步", "Atoll", "Apple", "Notes", "sync"]),
        (title: "立即同步", keywords: ["笔记", "备忘录", "同步", "sync"]),
        (title: "上次同步", keywords: ["笔记", "备忘录", "同步", "时间"]),
    ]
}
