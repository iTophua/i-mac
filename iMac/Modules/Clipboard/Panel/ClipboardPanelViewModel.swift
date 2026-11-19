import AppKit
import Combine
import Foundation
import SwiftUI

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

    // OCR 状态（按条目）：识别中/完成（字数），驱动按钮转圈与提示
    enum OcrStatus: Equatable {
        case running
        case done(Int)
    }
    @Published private(set) var ocrStatuses: [Int64: OcrStatus] = [:]
    /// 面板浮层提示（识别结果等），自动消失
    @Published private(set) var toastText: String?
    private var toastTask: Task<Void, Never>?

    // 面板关闭回调（回贴完成后调用）
    var onDismiss: (() -> Void)?

    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private var cancellables: Set<AnyCancellable> = []
    private var reloadTask: Task<Void, Never>?
    /// 打开面板后的首次载入只定位一次（见 applyReload）；面板每次打开都
    /// 新建 ViewModel，这个标志随实例生命周期走
    private var didFocusLatestOnOpen = false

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
            self?.applyReload(result)
        }
    }

    private func applyReload(_ result: [iMacClipboardItem]) {
        items = result
        if !didFocusLatestOnOpen {
            // 打开面板定位到最新一条：列表是「收藏置顶 + 最新在前」，不定位
            // 的话每次打开都停在开头的收藏区，刚复制的内容要滚半天才能看到
            didFocusLatestOnOpen = true
            let target = result.firstIndex(where: { !$0.pinned }) ?? 0
            selectedIndex = min(target, max(result.count - 1, 0))
        } else {
            selectedIndex = min(selectedIndex, max(result.count - 1, 0))
        }
        pruneMultiSelection(to: result)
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

    /// ↑↓：逐行移动（列表为垂直单列，等价于左右循环移动 index）
    func moveVertically(_ delta: Int) {
        move(delta)
    }

    func quickSelect(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        enter(plain: false)
    }

    /// 回车：多选模式拼接粘贴；普通模式回贴传入条目（键盘路径传 nil，
    /// 用当前选中项）。点击路径必须显式带条目——列表异步刷新的瞬间
    /// 下标会整体漂移（新条目插到最前，后面卡片下标 +1），用下标回贴
    /// 会"点 A 贴 B"（用户反馈）。
    func enter(plain: Bool, item: iMacClipboardItem? = nil) {
        if isMultiSelecting {
            let selected = multiSelection.compactMap { id in items.first { $0.id == id } }
            PasteService.pasteJoined(selected)
        } else if let target = item ?? selectedItem {
            PasteService.paste(target, plainTextOnly: plain, blobStore: blobStoreInstance)
        } else {
            return
        }
        onDismiss?()
    }

    /// 把选中态同步到被点击的条目：按 id 在当前数组里找新下标。
    /// 数组刷新（新条目插入/收藏重排）后渲染下标可能已漂移，高亮必须
    /// 跟着 id 走而不是跟着旧下标走。
    func syncSelection(to item: iMacClipboardItem) {
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            selectedIndex = index
        }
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

    /// 清空历史（保留收藏，与单条删除一致的口径——收藏是用户显式保存的
    /// 内容）。toast 里把「保留了几条收藏」说明白，行为不藏着
    func clearAll() {
        let before = store.totalCount()
        store.clearAll(keepPinned: true)
        multiSelection.removeAll()
        ocrStatuses.removeAll()
        reload()
        monitor.refreshCapturedCount()
        let after = store.totalCount()
        let removed = before - after
        if removed > 0 {
            showToast(after > 0 ? "已清空 \(removed) 条，保留 \(after) 条收藏" : "已清空 \(removed) 条")
        } else {
            showToast("没有可清空的记录")
        }
    }

    // MARK: - OCR（图片识别文字并复制）

    func runOCR(for item: iMacClipboardItem) {
        guard ocrStatuses[item.id] != .running else { return }
        ocrStatuses[item.id] = .running
        Task { [weak self] in
            guard let self else { return }
            let text: String? = await Task.detached(priority: .utility) { () -> String? in
                guard let path = item.imagePath,
                      let data = ClipboardBlobStore.shared.load(path) else { return nil }
                return await OCRService.recognizeText(in: data)
            }.value
            guard let text, !text.isEmpty else {
                self.ocrStatuses[item.id] = nil
                self.showToast("未能识别出文字")
                return
            }
            ClipboardMonitor.shared.performProgrammaticWrite {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            // 回写数据库，进搜索索引（与自动 OCR 同一入口）
            ClipboardStore.shared.updateOCR(id: item.id, text: text)
            self.ocrStatuses[item.id] = .done(text.count)
            self.showToast("已识别 \(text.count) 字并复制")
            try? await Task.sleep(for: .seconds(3))
            guard self.ocrStatuses[item.id] == .done(text.count) else { return }
            self.ocrStatuses[item.id] = nil
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.18)) { toastText = text }
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { self.toastText = nil }
        }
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
