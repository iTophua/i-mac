import Defaults
import SwiftUI

// MARK: - LocalSend

/// LocalSend 设备选择器的外观，接在「文件暂存」页的末尾（上游 `LocalSendSettingsSection`）。
/// 和上游一样：共享服务选了 LocalSend 才显示这一段。
/// 里面不是 `Form`，自己不会滚，由主窗口的内容面板带着滚
struct IslandLocalSendSections: View {
    @Default(.quickShareProvider) private var quickShareProvider

    var body: some View {
        // 上游：`if quickShareProvider == "LocalSend" { LocalSendSettingsSection(...) }`。
        // 判断放在最外层：不显示时这里什么都不画，接在别的段后面也不会多出一段间距
        if quickShareProvider == "LocalSend" {
            VStack(alignment: .leading, spacing: 25) {
                IslandLocalSendPickerSection()
            }
        }
    }
}

// MARK: 设备选择器

/// LocalSend 设备选择器：拖着文件去发的时候，弹出来选设备的那个小窗用什么外观
private struct IslandLocalSendPickerSection: View {
    @Default(.localSendDevicePickerGlassMode) private var glassMode
    @Default(.localSendDevicePickerLiquidGlassVariant) private var liquidGlassVariant

    var body: some View {
        IslandSection("LocalSend 设备选择器", icon: "wifi", reset: IslandReset([
            .init(.localSendDevicePickerGlassMode), .init(.localSendDevicePickerLiquidGlassVariant),
        ])) {
            IslandSegmentRow(
                title: "设备选择样式",
                info: "拖文件出去、选发给谁时弹出来的「选择设备」小窗长什么样",
                selection: $glassMode,
                options: LockScreenGlassCustomizationMode.allCases,
                titles: \.localSendTitle
            )
            // 上游：选了「自定义液态玻璃」才出来这一行
            if glassMode == .customLiquid {
                IslandPopupRow(
                    title: "液态玻璃变体",
                    info: "自定义液态玻璃有 20 种样子，苹果没说每一种长什么样，挑一个顺眼的",
                    selection: $liquidGlassVariant,
                    options: LiquidGlassVariant.allCases,
                    titles: \.localSendTitle
                )
            }
        }
    }
}

// MARK: - 上游枚举的中文标题（照上游译文；只给这一页用）

private extension LockScreenGlassCustomizationMode {
    var localSendTitle: String {
        switch self {
        case .standard: "标准"
        case .customLiquid: "自定义液态玻璃"
        }
    }
}

private extension LiquidGlassVariant {
    /// 上游的叫法就是「变体 0」…「变体 19」
    var localSendTitle: String {
        "变体 \(rawValue)"
    }
}

// MARK: - 搜索索引

extension IslandLocalSendSections {
    /// 搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词
    static let searchEntries: [(title: String, keywords: [String])] = [
        (title: "设备选择样式", keywords: ["文件暂存", "LocalSend", "共享", "设备选择", "设备", "样式", "弹窗", "玻璃"]),
        (title: "液态玻璃变体", keywords: ["文件暂存", "LocalSend", "共享", "设备选择", "液态玻璃", "变体", "自定义"]),
    ]
}
