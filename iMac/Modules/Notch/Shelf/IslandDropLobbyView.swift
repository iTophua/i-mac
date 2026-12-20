import SwiftUI

/// 投放大厅（对标 NookX 真机实拍，2026-12-20）：暂存页签在拖着文件进来时的那一屏。
///
/// 页眉还是暂存页签自己的那一条（徽标纯文字、文件夹页签高亮、右边齿轮——ContentView 按当前页签画的，
/// 这里不管）。下面一行靠左的灰字提示，再下面一排四块：左边一块大的默认目标「放进暂存」，右边三块
/// 虚线框的快捷动作。指针停在哪一块，哪一块变成实底加白描边，别的是虚线；没停在块上时默认目标高亮。
///
/// 拖放本身不在这个视图里：盖在岛前面的是 `IslandDropLobbySurface`，它把指针位置报给 `IslandDropLobby`，
/// 这里只负责把状态画出来。尺寸和取色都在 `IslandLobbyStyle`
struct IslandDropLobbyView: View {
    @ObservedObject private var lobby = IslandDropLobby.shared
    @ObservedObject private var shelf = ShelfStateViewModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(lobby.showsQuickActions ? "松手放进暂存，或放到右边直接处理" : "松手放进暂存")
                .font(IslandLobbyStyle.hintFont)
                .foregroundStyle(IslandLobbyStyle.hintTint)
                .lineLimit(1)
                .frame(height: IslandLobbyStyle.hintHeight, alignment: .leading)
                .padding(.top, IslandLobbyStyle.topInset)

            HStack(spacing: IslandLobbyStyle.spacing) {
                // 有右边三块时大块吃掉剩下的地方（面板正好放得下时就是实拍的 330）；只剩它一块时
                // 就钉死在这个宽度——里面的块自己是能撑多宽撑多宽的，这里不封顶它会拉成一整行
                primaryTile
                    .frame(minWidth: IslandLobbyStyle.primaryMinWidth,
                           maxWidth: lobby.showsQuickActions ? .infinity : IslandLobbyStyle.primaryMinWidth)
                if lobby.showsQuickActions {
                    quickTile(.airDrop)
                    quickTile(.compress)
                    quickTile(.convert)
                }
            }
            .frame(height: IslandLobbyStyle.tileHeight)
            .padding(.top, IslandLobbyStyle.hintToTiles)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, IslandLobbyStyle.horizontalInset)
        .padding(.bottom, IslandLobbyStyle.bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.12), value: lobby.hovered)
        // 鼠标事件归盖在前面的拖放面，这里只画
        .allowsHitTesting(false)
    }

    /// 默认目标：托盘图标、「放进暂存」、「现有 → 松手后的数量」
    private var primaryTile: some View {
        IslandLobbyTileView(
            tile: .shelf,
            subtitle: Self.countLine(existing: shelf.items, incoming: lobby.incomingURLs),
            isPrimary: true,
            isHighlighted: lobby.highlightedTile == .shelf,
            isEnabled: true
        )
    }

    private func quickTile(_ tile: IslandLobbyTile) -> some View {
        IslandLobbyTileView(
            tile: tile,
            subtitle: tile.subtitle,
            isPrimary: false,
            isHighlighted: lobby.highlightedTile == tile,
            isEnabled: lobby.isAvailable(tile)
        )
        .frame(width: IslandLobbyStyle.quickWidth)
    }

    /// 「0 → 1 项」：前一个数是暂存区里现有的，后一个是松手之后的（已经在暂存里的不算进来，上游放进来的
    /// 时候也会把它们去掉）。还不知道拖进来几项时只报现有的
    private static func countLine(existing: [ShelfItem], incoming: [URL]) -> String {
        guard !incoming.isEmpty else { return "现有 \(existing.count) 项" }
        let existingPaths = Set(existing.compactMap { $0.fileURL?.standardizedFileURL.path })
        let fresh = incoming.filter { !existingPaths.contains($0.standardizedFileURL.path) }.count
        return "\(existing.count) → \(existing.count + fresh) 项"
    }
}

/// 大厅里的一块：图标、标题、副标题三行。高亮 = 实底加白描边；平时 = 没有底色的虚线框；用不上 = 整块压暗。
/// 三行从块顶往下排，在四块里齐平（实拍：图标、标题、副标题的中心离块顶 33、57、75pt）。
/// 不居中而是从顶上排，是因为「转换格式」那一块的副标题要排两行：居中的话它的头两行会跟着往上挪，
/// 和别的块就对不齐了
struct IslandLobbyTileView: View {
    let tile: IslandLobbyTile
    /// 默认目标上是数量那一行，右边三块上是各自的副标题（带换行的排两行）
    let subtitle: String
    let isPrimary: Bool
    let isHighlighted: Bool
    let isEnabled: Bool

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: IslandLobbyStyle.cornerRadius, style: .continuous)
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: tile.symbol)
                .font(.system(size: isPrimary ? IslandLobbyStyle.primarySymbolSize : IslandLobbyStyle.quickSymbolSize,
                              weight: .medium))
                .foregroundStyle(isHighlighted ? IslandLobbyStyle.activeTitleTint : IslandLobbyStyle.idleTitleTint)
                .frame(height: 24)
            Text(tile.title)
                .font(isPrimary ? IslandLobbyStyle.titleFont : IslandLobbyStyle.quickTitleFont)
                .foregroundStyle(isHighlighted ? IslandLobbyStyle.activeTitleTint : IslandLobbyStyle.idleTitleTint)
                .lineLimit(1)
                .padding(.top, 5)
                .frame(height: 23)
            Text(subtitle)
                .font(isPrimary ? IslandLobbyStyle.countFont : IslandLobbyStyle.subtitleFont)
                .foregroundStyle(isHighlighted ? IslandLobbyStyle.activeSubtitleTint : IslandLobbyStyle.hintTint)
                .lineLimit(subtitle.contains("\n") ? 2 : 1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
                .padding(.top, 1)
                .frame(minHeight: 15, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, IslandLobbyStyle.tileContentTop)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background {
            shape
                .fill(IslandLobbyStyle.targetFill)
                .opacity(isHighlighted ? 1 : 0)
        }
        .overlay {
            // 虚线和实线是两种描边，没法从一种过渡到另一种：各画一层，按高亮轮流显隐
            shape
                .stroke(IslandLobbyStyle.dashStroke,
                        style: StrokeStyle(lineWidth: IslandLobbyStyle.dashLineWidth, lineCap: .round,
                                           dash: IslandLobbyStyle.dashPattern))
                .opacity(isHighlighted ? 0 : 1)
            shape
                .stroke(IslandLobbyStyle.targetStroke, lineWidth: IslandLobbyStyle.targetLineWidth)
                .opacity(isHighlighted ? 1 : 0)
        }
        .opacity(isEnabled ? 1 : IslandLobbyStyle.disabledOpacity)
        // 把自己在窗口里的位置报给会话：拖放面拿它判断指针停在哪一块
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.frame(in: .global), initial: true) { _, frame in
                        IslandDropLobby.shared.tileFrames[tile] = frame
                    }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(subtitle.isEmpty
                            ? tile.title
                            : tile.title + "，" + subtitle.replacingOccurrences(of: "\n", with: "、"))
        .accessibilityAddTraits(.isButton)
    }
}
