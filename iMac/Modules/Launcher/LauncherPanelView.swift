import AppKit
import SwiftUI

/// 启动台面板：居中上部、uTools 式横向卡片流（图标+名称，左到右换行）。
/// 视觉对标 Raycast：大字号居中搜索、squircle 图标、选中描边+浮起、kbd 键帽提示。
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
            searchBar
            Divider().opacity(0.35)
            cardGrid
            Divider().opacity(0.35)
            footerBar
        }
        .frame(width: 680)
        .panelChrome()
        .onAppear {
            viewModel.refresh()
            searchFocused = true
        }
        .onChange(of: viewModel.query) { _, _ in
            viewModel.refresh()
        }
    }

    // MARK: - 搜索区（Raycast 式大字号居中）

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.tertiary)
            TextField("搜索应用或命令…", text: $viewModel.query)
                .font(.system(size: 19, weight: .semibold))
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
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s3)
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

    // MARK: - 卡片流

    private var cardGrid: some View {
        Group {
            if viewModel.results.isEmpty {
                VStack(spacing: DS.Space.s2) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 30))
                        .foregroundStyle(.tertiary)
                    Text("没有匹配的应用或命令")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 48)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(
                                repeating: GridItem(.flexible(), spacing: DS.Space.s2),
                                count: LauncherViewModel.columnsPerRow
                            ),
                            spacing: DS.Space.s3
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
                                    if case .file(let hit) = item {
                                        Button("在 Finder 中显示") {
                                            viewModel.selectedIndex = index
                                            viewModel.revealSelectedInFinder()
                                        }
                                        Button("拷贝路径") {
                                            ClipboardMonitor.shared.performProgrammaticWrite {
                                                let pasteboard = NSPasteboard.general
                                                pasteboard.clearContents()
                                                pasteboard.setString(hit.path, forType: .string)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(DS.Space.s4)
                    }
                    .frame(maxHeight: 330)
                    .onChange(of: viewModel.selectedIndex) { _, newIndex in
                        guard viewModel.results.indices.contains(newIndex) else { return }
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            proxy.scrollTo(viewModel.results[newIndex].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 底部提示（kbd 键帽）

    private var footerBar: some View {
        HStack {
            HintRow(pairs: [
                ("←→↑↓", "移动"),
                ("⏎", "打开"),
                ("⌘⏎", "Finder"),
                ("⌘1-9", "快开"),
                ("esc", "关闭"),
            ])
            Spacer()
            Text("\(viewModel.results.count) 个结果")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DS.Space.s4)
        .padding(.vertical, DS.Space.s2)
    }
}

// MARK: - 卡片（图标 + 名称；选中描边+浮起+微投影）

struct LauncherCardView: View {
    let item: LauncherViewModel.Item
    let isSelected: Bool

    @State private var hover = false

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            iconView
                .frame(width: 56, height: 56)
            Text(item.title)
                .font(.caption)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, DS.Space.s3)
        .padding(.horizontal, DS.Space.s1)
        .cardChrome(selected: isSelected)
        .overlay {
            // 命令卡：所属模块微标
            if case .command(let command) = item {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(command.subtitle.components(separatedBy: " ·").first ?? "")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 3)
                    }
                }
                .padding(4)
            }
        }
        .scaleEffect(isSelected ? 1.04 : hover ? 1.02 : 1.0)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: isSelected)
        .animation(.easeInOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }

    @ViewBuilder
    private var iconView: some View {
        switch item {
        case .app(let entry):
            if let icon = AppIndex.icon(for: entry) {
                Image(nsImage: icon)
                    .resizable()
                    .scaledToFit()
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
            } else {
                Image(systemName: "app.dashed")
                    .font(.title)
                    .foregroundStyle(.secondary)
            }
        case .command(let command):
            GradientTile(
                systemImage: command.symbolName,
                colors: GradientTile.gradient(.indigo, .purple),
                size: 56
            )
        case .file(let hit):
            Image(nsImage: NSWorkspace.shared.icon(forFile: hit.path))
                .resizable()
                .scaledToFit()
                .frame(width: 46, height: 46)
        case .webSearch:
            GradientTile(
                systemImage: "safari",
                colors: GradientTile.gradient(.teal, .blue),
                size: 56
            )
        }
    }
}
