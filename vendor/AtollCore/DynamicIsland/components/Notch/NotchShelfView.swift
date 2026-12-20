/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import SwiftUI

struct NotchShelfView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel

    // iMac：投放大厅——拖着文件进来时暂存页签换成大厅（对标 NookX），拖动结束换回原来的暂存视图
    @ObservedObject private var islandDropLobby = IslandDropLobby.shared

    var body: some View {
        // iMac：大厅不是单独的页签，是暂存页签在拖动会话里的一副样子，所以页眉、页签高亮、宽度
        // 都还是暂存页签自己的；要的高度宽度在 `notchTabContentSize` 里按它算
        Group {
            if islandDropLobby.isActive {
                IslandDropLobbyView()
                    .transition(.opacity)
            } else {
                ShelfView()
                    .environmentObject(vm)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: islandDropLobby.isActive)
    }
}

