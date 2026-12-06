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
    /// 提示的类型（决定图标）：结果 / 警告 / 说明
    @Published private(set) var toastKind: ToastKind = .notice
    private var toastTask: Task<Void, Never>?

    // 面板关闭回调（回贴完成后调用）
    var onDismiss: (() -> Void)?

    private let store: ClipboardStore
    private let monitor: ClipboardMonitor
    private var cancellables: Set<AnyCancellable> = []
    private var reloadTask: Task<Void, Never>?
    /// 打开面板后的首次载入只定位一次（见 applyReload）；`panelWillOpen()`
    /// 每次打开时复位。视图树常驻（关闭只是 orderOut），ViewModel 不随面板
    /// 重建，这个标志不能指望实例生命周期
    private var didFocusLatestOnOpen = false
    /// 变化时让卡片带滚到选中项。打开面板定位到最新一条时下标可能没变
    /// （上次关面板就停在那），只盯 selectedIndex 的 onChange 不会滚
    @Published private(set) var scrollToSelectionToken = 0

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

        // 面板开着时新复制进来的内容实时刷新列表；选中项跟着原来那条走
        monitor.$capturedCount
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reload(followSelection: true)
            }
            .store(in: &cancellables)
    }

    // MARK: - 查询

    /// 面板每次打开时由模块调用：定位到最新一条。视图树常驻（关闭只是
    /// orderOut），ViewModel 不随面板重建，这件事不能指望实例生命周期
    func panelWillOpen() {
        didFocusLatestOnOpen = false
        reload()
    }

    /// - Parameter followSelection: 列表因新内容入史而刷新时，选中项按 id 跟着
    ///   原来那条走——新条目插在最前，按下标留着会亮到相邻的卡上。收藏/删除
    ///   触发的刷新不跟：那条挪去收藏区了，留在原位才好接着处理相邻的卡片
    func reload(followSelection: Bool = false) {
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
            self?.applyReload(result, followSelection: followSelection)
        }
    }

    private func applyReload(_ result: [iMacClipboardItem], followSelection: Bool) {
        let previousID = selectedItem?.id
        items = result
        if !didFocusLatestOnOpen {
            // 打开面板定位到最新一条：列表是「收藏置顶 + 最新在前」，不定位
            // 的话每次打开都停在开头的收藏区，刚复制的内容要滚半天才能看到
            didFocusLatestOnOpen = true
            let target = result.firstIndex(where: { !$0.pinned }) ?? 0
            selectedIndex = min(target, max(result.count - 1, 0))
            scrollToSelectionToken += 1
        } else if followSelection, let previousID,
                  let index = result.firstIndex(where: { $0.id == previousID }) {
            selectedIndex = index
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
            guard PasteService.writeJoined(selected) else {
                showToast("选中的条目里没有可拼接的文本或链接", kind: .warning)
                return
            }
        } else if let target = item ?? selectedItem {
            guard PasteService.copy(target, plainTextOnly: plain, blobStore: blobStoreInstance) else {
                showToast("这条内容的数据已不在，无法回贴", kind: .warning)
                return
            }
        } else {
            return
        }
        finishPaste()
    }

    /// 内容写进剪贴板之后的收尾：有辅助功能权限就登记合成 ⌘V 并关面板；
    /// 没有权限合成不了，面板留着（关了提示就看不见），顺带拉起系统授权引导
    private func finishPaste() {
        guard PasteService.canSynthesizePaste else {
            showToast("没有辅助功能权限，无法自动粘贴；内容已复制，可手动 ⌘V", kind: .warning)
            // 系统授权引导只拉一次：没授权之前每次回贴都弹就成了纠缠
            if !Self.didRequestPastePermission {
                Self.didRequestPastePermission = true
                PermissionManager.shared.requestAccessibility()
            }
            return
        }
        PasteService.requestSynthesizedPaste()
        onDismiss?()
    }

    private static var didRequestPastePermission = false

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
        guard PasteService.copy(item, plainTextOnly: false, blobStore: blobStoreInstance) else {
            showToast("这条内容的数据已不在，无法复制", kind: .warning)
            return
        }
        onDismiss?()
    }

    /// 指定条目的复制（右键菜单用，与当前选中无关）
    func copy(item: iMacClipboardItem) {
        if !PasteService.copy(item, plainTextOnly: false, blobStore: blobStoreInstance) {
            showToast("这条内容的数据已不在，无法复制", kind: .warning)
        }
    }

    /// Tab：切换当前条目的多选状态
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
        delete(item: item)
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
        // 收藏条目受保护：清空、过期、容量清理都不会动它，单条删除同样不删。
        // 以前这里是静默无效（点了没反应），得把原因说出来
        guard !item.pinned else {
            showToast("收藏的条目先取消收藏才能删除", kind: .warning)
            return
        }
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
            showToast(
                after > 0 ? "已清空 \(removed) 条，保留 \(after) 条收藏" : "已清空 \(removed) 条",
                kind: .success
            )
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
            // 入史时的自动识别可能已经出结果了（列表里的 item 是载入时的
            // 快照）——先回库取一次，有就直接用，不重跑
            let stored = store.item(id: item.id)?.ocrText ?? ""
            let text: String
            if !stored.isEmpty {
                text = stored
            } else {
                guard let recognized = await ClipboardOCRProcessor.recognizeText(imagePath: item.imagePath),
                      !recognized.isEmpty
                else {
                    self.ocrStatuses[item.id] = nil
                    self.showToast("未能识别出文字", kind: .warning)
                    return
                }
                text = recognized
            }
            ClipboardMonitor.shared.performProgrammaticWrite {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            }
            // 回写数据库，进搜索索引（与自动 OCR 同一入口）
            ClipboardStore.shared.updateOCR(id: item.id, text: text)
            self.ocrStatuses[item.id] = .done(text.count)
            self.showToast("已识别 \(text.count) 字并复制", kind: .success)
            try? await Task.sleep(for: .seconds(3))
            guard self.ocrStatuses[item.id] == .done(text.count) else { return }
            self.ocrStatuses[item.id] = nil
        }
    }

    private func showToast(_ text: String, kind: ToastKind = .notice) {
        withAnimation(.easeOut(duration: 0.18)) {
            toastKind = kind
            toastText = text
        }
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
