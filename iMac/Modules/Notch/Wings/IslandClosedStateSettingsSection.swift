import Defaults
import SwiftUI

/// 设置 → 灵动岛 → 外观 → 收起态：刘海两侧的常驻图标与歌词翅膀。
/// 挂在上游外观页 Form 的末尾（页签在 SettingsView 里）
struct IslandClosedStateSettingsSection: View {
    @Default(.islandResidentIconLeading) private var leading
    @Default(.islandResidentIconTrailing) private var trailing
    @Default(.islandWingLyrics) private var lyrics
    @Default(.enableLyrics) private var enableLyrics

    var body: some View {
        Section {
            Picker(selection: $leading) {
                Text("不显示").tag("")
                ForEach(IslandResidentIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon.rawValue)
                }
            } label: {
                Text("左侧常驻图标")
            }
            .settingsHighlight(id: "appearance-左侧常驻图标")

            Picker(selection: $trailing) {
                Text("不显示").tag("")
                ForEach(IslandResidentIcon.allCases) { icon in
                    Label(icon.title, systemImage: icon.symbolName).tag(icon.rawValue)
                }
            } label: {
                Text("右侧常驻图标")
            }
            .settingsHighlight(id: "appearance-右侧常驻图标")

            Toggle(isOn: $lyrics) {
                Text("播放时显示当前歌词")
            }
            // 没开歌词就没词可显示；设置 → 媒体里的「显示歌词」才是总开关
            .disabled(!enableLyrics)
            .settingsHighlight(id: "appearance-播放时显示当前歌词")
        } header: {
            Text("收起态")
        } footer: {
            Text("收起时刘海两侧会长出「翅膀」：平时一枚图标加一两个数，鼠标停上去换成一行详情，点一下展开灵动岛。放歌时右侧翅膀换成当前一句歌词（那一侧选了图标、左侧空着的话改长在左侧）。前台 app 的菜单挤过来时翅膀按剩下的地方截短，连最窄的样子都放不下才挪到另一侧或者不长，不挡菜单；没有辅助功能权限时不量菜单。下班倒计时按「提醒」里设的下班时间算")
        }
    }
}
