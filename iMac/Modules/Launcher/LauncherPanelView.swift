import AppKit
import SwiftUI

/// 启动台面板：居中上部、uTools 式横向卡片流（图标+名称，左到右换行）。
struct LauncherPanelView: View {
    @ObservedObject var viewModel: LauncherViewModel
    @ObservedObject private var appIndex: AppIndex
    @FocusState private var searchFocused: Bool

    init(viewModel: LauncherViewModel) {
        self.viewModel = viewModel
        self.appIndex = AppIndex.shared
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider().opacity(0.5)
            cardGrid
            Divider().opacity(0.5)
            footerBar
        }
        .frame(width: 640)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .onAppear {
            viewModel.refresh()
            searchFocused = true
        }
        .onChange(of: viewModel.query) { _, _ in
            viewModel.refresh()
        }
    }

    // MARK: - 搜索框（键盘路由同剪贴板面板）

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索应用或命令…", text: $viewModel.query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onKeyPress { press in
                    handleKeyPress(press)
                }
            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        let hasCommand = press.modifiers.contains(.command)

        switch press.key {
        case .rightArrow:
            viewModel.move(1)
            return .handled
        case .leftArrow:
            viewModel.move(-1)
            return .handled
        case .downArrow:
            viewModel.moveVertically(1)
            return .handled
        case .upArrow:
            viewModel.moveVertically(-1)
            return .handled
        case .return:
            viewModel.handleEnter(command: hasCommand)
            return .handled
        default:
            break
        }

        if hasCommand {
            if let digit = press.characters.first?.wholeNumberValue, (1...9).contains(digit) {
                viewModel.selectedIndex = min(digit - 1, viewModel.results.count - 1)
                viewModel.openSelected()
                return .handled
            }
        }
        return .ignored // 可打印字符进入搜索框
    }

    // MARK: - 卡片流（自适应列网格 = 自动从左到右换行）

    private var cardGrid: some View {
        Group {
            if viewModel.results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的应用或命令")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 44)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(.flexible(), spacing: 8),
                                count: LauncherViewModel.columnsPerRow
                            ),
                            spacing: 10
                        ) {
                            ForEach(Array(viewModel.results.enumerated()), id: \.element.id) { index, item in
                                LauncherCardView(
                                    item: item,
                                    isSelected: index == viewModel.selectedIndex
                                )
                                .id(item.id)
                                .onTapGesture {
                                    viewModel.selectedIndex = index
                                    viewModel.openSelected()
                                }
                                .contextMenu {
                                    if case .app(let entry) = item {
                                        Button("在 Finder 中显示") {
                                            viewModel.selectedIndex = index
                                            viewModel.revealSelectedInFinder()
                                        }
                                        Button("显示简介") {
                                            NSWorkspace.shared.activateFileViewerSelecting([entry.url])
                                        }
                                    }
                                }
                            }
                        }
                        .padding(14)
                    }
                    .frame(maxHeight: 320)
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        guard viewModel.results.indices.contains(newIndex) else { return }
                        proxy.scrollTo(viewModel.results[newIndex].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Text("←→↑↓ 移动  ⏎ 打开  ⌘⏎ Finder显示  ⌘1-9 快开  Esc 关闭")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            Text("\(viewModel.results.count) 个结果")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

// MARK: - 卡片（图标 + 名称，两样而已）

struct LauncherCardView: View {
    let item: LauncherViewModel.Item
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            iconView
                .frame(width: 52, height: 52)
            Text(item.title)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.primary.opacity(isSelected ? 0.08 : 0))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isSelected ? Color.primary.opacity(0.4) : Color.clear,
                    lineWidth: 1.5
                )
        }
        .scaleEffect(isSelected ? 1.03 : 1.0)
        .animation(.spring(duration: 0.18), value: isSelected)
    }

    @ViewBuilder
    private var iconView: some View {
        switch item {
        case .app(let entry):
            if let icon = AppIndex.icon(for: entry) {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "app.dashed")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        case .command(let command):
            Image(systemName: command.symbolName)
                .font(.system(size: 28))
                .foregroundStyle(.tint)
        }
    }
}
