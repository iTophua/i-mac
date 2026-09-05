import AppKit
import Combine
import Foundation

/// 剪贴板面板视图模型：查询/选择/多选/回贴/收藏/删除，以及键盘动作入口。
@MainActor
final class ClipboardPanelViewModel: ObservableObject {
    // 查询状态
    @Published var searchText = ""
    @Published var typeFilter: iMacClipboardItemType?
    @Published var pinnedOnly = false
    @Published private(set) var items: [iMacClipboardItem] = []

    // 选择状态
    @Published var selectedIndex = 0
    /// 多选条目 id（保持勾选顺序，拼接粘贴用）
    @Published private(set) var multiSelection: [Int64] = []
    var isMultiSelecting: Bool { !multiSelection.isEmpty }

    // 面板关闭回调（回贴完成后调用）
    var onDismiss: (() -> Void)?

    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private var cancellables: Set<AnyCancellable> = []
    private var reloadTask: Task<Void, Never>?

    init(store: ClipboardStore = .shared, monitor: ClipboardMonitor = .shared) {
        self.store = store
        self.monitor = monitor

        // 搜索词/筛选变化 → 防抖重查
        Publishers.CombineLatest3(
            $searchText.removeDuplicates(),
            $typeFilter.removeDuplicates(),
            $pinnedOnly.removeDuplicates()
        )
        .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.reload()
        }
        .store(in: &cancellables)

        // 面板开着时新复制进来的内容实时刷新列表
        monitor.$capturedCount
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reload()
            }
            .store(in: &cancellables)
    }

    // MARK: - 查询

    func reload() {
        reloadTask?.cancel()
        let filter = ClipboardStore.QueryFilter(
            type: typeFilter,
            searchText: searchText.isEmpty ? nil : searchText,
            pinnedOnly: pinnedOnly,
            limit: 200
        )
        let store = store
        reloadTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                store.fetch(filter)
            }.value
            guard !Task.isCancelled else { return }
            self?.items = result
            self?.selectedIndex = min(self?.selectedIndex ?? 0, max(result.count - 1, 0))
            self?.pruneMultiSelection(to: result)
        }
    }

    private func pruneMultiSelection(to items: [iMacClipboardItem]) {
        let valid = Set(items.map(\.id))
        multiSelection.removeAll { !valid.contains($0) }
    }

    var selectedItem: iMacClipboardItem? {
        guard items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    // MARK: - 键盘动作（由视图 onKeyPress 路由）

    func move(_ delta: Int) {
        guard !items.isEmpty else { return }
        selectedIndex = (selectedIndex + delta + items.count) % items.count
    }

    /// ↑↓：单行卡片带下与 ←→ 同义（沿行循环移动）
    func moveVertically(_ delta: Int) {
        move(delta)
    }

    func quickSelect(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        enter(plain: false)
    }

    /// 回车：多选模式拼接粘贴；普通模式回贴当前条目
    func enter(plain: Bool) {
        if isMultiSelecting {
            let selected = multiSelection.compactMap { id in items.first { $0.id == id } }
            PasteService.pasteJoined(selected)
        } else if let item = selectedItem {
            PasteService.paste(item, plainTextOnly: plain, blobStore: blobStoreInstance)
        } else {
            return
        }
        onDismiss?()
    }

    /// ⌘回车：仅复制不粘贴
    func copyOnly() {
        guard let item = selectedItem else { return }
        PasteService.copy(item, plainTextOnly: false, blobStore: blobStoreInstance)
        onDismiss?()
    }

    /// 指定条目的复制（右键菜单用，与当前选中无关）
    func copy(item: iMacClipboardItem) {
        PasteService.copy(item, plainTextOnly: false, blobStore: blobStoreInstance)
    }

    /// Space：切换当前条目的多选状态
    func toggleMultiSelect() {
        guard let item = selectedItem else { return }
        if let offset = multiSelection.firstIndex(of: item.id) {
            multiSelection.remove(at: offset)
        } else {
            multiSelection.append(item.id)
        }
    }

    /// 删除键：搜索词为空时删除当前条目，否则让输入框正常退格
    func deleteSelectedIfSearchEmpty() -> Bool {
        guard searchText.isEmpty, let item = selectedItem else { return false }
        store.delete(id: item.id)
        multiSelection.removeAll { $0 == item.id }
        reload()
        return true
    }

    func togglePin() {
        guard let item = selectedItem else { return }
        store.setPinned(id: item.id, !item.pinned)
        reload()
    }

    /// 指定条目的收藏切换（卡片悬浮按钮/右键菜单用，避免操作到别的选中项）
    func togglePin(item: iMacClipboardItem) {
        store.setPinned(id: item.id, !item.pinned)
        reload()
    }

    func delete(item: iMacClipboardItem) {
        store.delete(id: item.id)
        multiSelection.removeAll { $0 == item.id }
        reload()
    }

    // blob 仓共享实例（图片预览/回贴读取）
    private var blobStoreInstance: ClipboardBlobStore { ClipboardBlobStore.shared }

    var footerCountText: String {
        if isMultiSelecting {
            return "已选 \(multiSelection.count) 条"
        }
        return "共 \(monitor.capturedCount) 条"
    }
}
