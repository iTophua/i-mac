/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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
import AppKit

private struct ShelfBackgroundClickCatcher: NSViewRepresentable {
    let onClick: () -> Void

    func makeNSView(context: Context) -> BackgroundClickView {
        let view = BackgroundClickView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: BackgroundClickView, context: Context) {
        nsView.onClick = onClick
    }

    final class BackgroundClickView: NSView {
        var onClick: (() -> Void)?

        override func mouseUp(with event: NSEvent) {
            onClick?()
        }
    }
}

private struct ShelfViewportSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

struct ShelfView: View {
    @EnvironmentObject var vm: DynamicIslandViewModel
    @StateObject var tvm = ShelfStateViewModel.shared
    @StateObject var selection = ShelfSelectionModel.shared
    @StateObject private var quickLookService = QuickLookService()
    @State private var autoCloseToken = UUID()
    @State private var viewportSize: CGSize = .zero
    private let spacing: CGFloat = 8

    var body: some View {
        // iMac：空的时候换成 NookX 那样的居中三件（`IslandShelfEmptyState`），上游并排的两个虚线框
        //（左边「快捷共享」的投递区、右边「Drop files here」）不再出现。整块仍是拖放目标，
        // 松手的处理（`handleDrop`）和绑定给描边的那个旗标都没变；有文件时照旧
        Group {
            if tvm.isEmpty {
                IslandShelfEmptyState(isTargeted: vm.dragDetectorTargeting)
                    .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
                        handleDrop(providers: providers)
                    }
            } else {
                HStack(spacing: 12) {
                    FileShareView()
                        .aspectRatio(1, contentMode: .fit)
                        .environmentObject(vm)
                    panel
                        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
                            handleDrop(providers: providers)
                        }
                }
            }
        }
        // 上游「清一遍失效的项」原本挂在 content 外面，空的和不空的都跑（不空的时候才是真要用它：
        // 文件被删了、盘没了的项得从暂存区里去掉）。上面把空态挪出了 content，这里挂回两种情况共用的这一层
        .onAppear {
            ShelfStateViewModel.shared.cleanupInvalidItems()
        }
        // Bind Quick Look to shelf selection. Skipped mid-marquee so a sweep
        // doesn't spawn a resolve Task per intermediate selection.
        .onChange(of: selection.selectedIDs) {
            guard !selection.isMarqueeSelecting else { return }
            updateQuickLookSelection()
        }
        .onChange(of: selection.isMarqueeSelecting) { _, active in
            if !active { updateQuickLookSelection() }
        }
        .onDisappear {
            vm.setAutoCloseSuppression(false, token: autoCloseToken)
        }
        .quickLookPresenter(using: quickLookService)
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !selection.isDragging, !selection.isMarqueeSelecting else { return false }
        vm.dropEvent = true
        ShelfStateViewModel.shared.load(providers)
        return true
    }
    
    private func updateQuickLookSelection() {
        guard quickLookService.isQuickLookOpen && !selection.selectedIDs.isEmpty else { return }

        let selectedItems = selection.selectedItems(in: tvm.items)
        let capturedIDs = selection.selectedIDs

        Task {
            var urls: [URL] = []
            for item in selectedItems {
                if let fileURL = await ShelfStateViewModel.shared.resolveFileURLAsync(for: item) {
                    urls.append(fileURL)
                } else if case .link(let url) = item.kind {
                    urls.append(url)
                }
            }

            if !urls.isEmpty {
                await MainActor.run {
                    // Only update if selection hasn't changed since we started resolving
                    if selection.selectedIDs == capturedIDs {
                        quickLookService.updateSelection(urls: urls)
                    }
                }
            }
        }
    }

    var panel: some View {
        RoundedRectangle(cornerRadius: 16)
            .stroke(
                vm.dragDetectorTargeting
                    ? Color.accentColor.opacity(0.9)
                    : Color.white.opacity(0.1),
                style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10])
            )
            .overlay {
                ZStack {
                    // Covers the ring between the padded content and the panel
                    // edge, plus the whole panel when the shelf is empty. The
                    // marquee overlay only spans the ScrollView's content.
                    ShelfBackgroundClickCatcher {
                        guard !selection.isDragging, !selection.isMarqueeSelecting else { return }
                        selection.clear()
                    }

                    content
                        .padding()
                }
            }
            .transaction { transaction in
                transaction.animation = vm.animation
            }
            .contentShape(Rectangle())
    }

    var content: some View {
        // iMac：空态（上游是图标加「Drop files here」）挪到 body 里换成了 IslandShelfEmptyState，
        // 这里只剩有文件时的内容
        ScrollView(.horizontal) {
            // The shelf can retain many items. An eager HStack creates
            // every cell at once, which starts bookmark resolution,
            // icon/thumbnail loading and drag-preview work for items
            // that are still off-screen. Keep that work scoped to the
            // visible cells as the user scrolls.
            LazyHStack(spacing: spacing) {
                ForEach(tvm.items) { item in
                    ShelfItemView(item: item)
                        .environmentObject(quickLookService)
                }
            }
            // Stretch the content to at least the viewport so the
            // marquee overlay also covers the gap right of the last item
            // — that gap is where a rubber-band selection usually starts.
            .frame(
                minWidth: viewportSize.width,
                minHeight: viewportSize.height,
                alignment: .leading
            )
            .overlay {
                ShelfMarqueeSelectionView(
                    onBackgroundClick: {
                        guard !selection.isDragging else { return }
                        selection.clear()
                    },
                    onActiveChange: { active in
                        vm.setAutoCloseSuppression(active, token: autoCloseToken)
                    }
                )
            }
        }
        .padding(-spacing)
        .scrollIndicators(.never)
        // Measures the ScrollView itself (the viewport), not its
        // content, so this only fires when the panel resizes.
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ShelfViewportSizeKey.self, value: proxy.size)
            }
        )
        .onPreferenceChange(ShelfViewportSizeKey.self) { viewportSize = $0 }
        .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data], isTargeted: $vm.dragDetectorTargeting) { providers in
            handleDrop(providers: providers)
        }
    }
}
