import AppKit
import SwiftUI

/// 翻译模块：⌥D 划词 / ⌥S 截图翻译 / ⌥A 输入翻译 / ⌥H 翻译历史 + 设置。
@MainActor
final class TranslateModule: AppModule {
    static let shared = TranslateModule()

    let id = "translate"
    let displayName = "翻译"
    let symbolName = "character.book.closed"
    var requiresAccessibility: Bool { true } // 划词取词
    var requiresScreenRecording: Bool { true } // 截图翻译

    private var hotkeyIDs: [UInt32] = []
    private let selectionController = SelectionController()
    /// 历史抽屉只建一次（面板视图树常驻，关闭只是 orderOut）。此前每点一次
    /// 菜单都新建一个控制器，旧的既不关也不放，屏幕上能叠出好几个
    private var historyDrawer: BottomDrawerController?
    private let historyViewModel = TranslateHistoryViewModel()

    private init() {}

    /// 当前生效的键位（用户可在设置里改；菜单每次弹出都重建，动态显示——
    /// 写死默认键位曾让人以为热键失灵）
    private static func hotkey(_ key: String, _ keyCode: UInt32) -> KeyCombo {
        HotkeyCenter.resolveCombo(key: key, default: KeyCombo(keyCode: keyCode, modifiers: [.option]))
    }

    func activate() {
        var ids: [UInt32] = []
        ids.append(
            HotkeyCenter.shared.register(
                Self.hotkey("translate.selection", VK.d)
            ) { [weak self] in
                Task { await self?.translateSelection() }
            } ?? 0
        )
        ids.append(
            HotkeyCenter.shared.register(
                Self.hotkey("translate.screenshot", VK.s)
            ) { [weak self] in
                Task { await self?.translateScreenshot() }
            } ?? 0
        )
        ids.append(
            HotkeyCenter.shared.register(
                Self.hotkey("translate.input", VK.a)
            ) { [weak self] in
                self?.toggleInputWindow()
            } ?? 0
        )
        ids.append(
            HotkeyCenter.shared.register(
                Self.hotkey("translate.history", VK.h)
            ) { [weak self] in
                self?.showHistory()
            } ?? 0
        )
        hotkeyIDs = ids.filter { $0 != 0 }

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "translate.input",
                title: "输入翻译",
                subtitle: "翻译模块 · \(Self.hotkey("translate.input", VK.a).displayString)",
                symbolName: "character.textbox",
                keywords: ["translate", "fy", "翻译", "input"]
            ) { [weak self] in
                self?.showInputWindow()
            }
        )
        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "translate.history",
                title: "翻译历史",
                subtitle: "翻译模块 · \(Self.hotkey("translate.history", VK.h).displayString)",
                symbolName: "clock.arrow.circlepath",
                keywords: ["translate", "fy", "翻译", "history", "历史", "记录"]
            ) { [weak self] in
                self?.showHistory()
            }
        )
        #if DEBUG
        // 自检通道（发布构建里没有）：imac://translate-debugtoggle / translate-debughistory，
        // 分别开合输入面板与历史抽屉
        for (id, title, action) in [
            ("translate.debugtoggle", "输入翻译面板自检", { [weak self] in self?.toggleInputWindow() }),
            ("translate.debughistory", "翻译历史抽屉自检", { [weak self] in self?.showHistory() }),
        ] {
            CommandRegistry.shared.register(
                CommandRegistry.Command(
                    id: id,
                    title: title,
                    subtitle: "翻译模块 · 开发自测",
                    symbolName: "character.book.closed",
                    keywords: ["debug", "翻译自检"]
                ) { action() }
            )
        }
        #endif
    }

    func deactivate() {
        hotkeyIDs.forEach { HotkeyCenter.shared.unregister($0) }
        hotkeyIDs = []
        TranslateInputController.shared.hide()
        historyDrawer?.hide()
        CommandRegistry.shared.unregister(id: "translate.input")
        CommandRegistry.shared.unregister(id: "translate.history")
        #if DEBUG
        CommandRegistry.shared.unregister(id: "translate.debugtoggle")
        CommandRegistry.shared.unregister(id: "translate.debughistory")
        #endif
    }

    func menuItems() -> [NSMenuItem] {
        let selectionItem = NSMenuItem(
            title: "划词翻译  \(Self.hotkey("translate.selection", VK.d).displayString)",
            action: #selector(translateSelectionFromMenu),
            keyEquivalent: ""
        )
        selectionItem.target = self

        let screenshotItem = NSMenuItem(
            title: "截图翻译  \(Self.hotkey("translate.screenshot", VK.s).displayString)",
            action: #selector(translateScreenshotFromMenu),
            keyEquivalent: ""
        )
        screenshotItem.target = self

        let inputItem = NSMenuItem(
            title: "输入翻译  \(Self.hotkey("translate.input", VK.a).displayString)",
            action: #selector(showInputWindowFromMenu),
            keyEquivalent: ""
        )
        inputItem.target = self

        let historyItem = NSMenuItem(
            title: "翻译历史  \(Self.hotkey("translate.history", VK.h).displayString)",
            action: #selector(showHistoryFromMenu),
            keyEquivalent: ""
        )
        historyItem.target = self

        return [selectionItem, screenshotItem, inputItem, historyItem]
    }

    var settingsView: AnyView? {
        AnyView(TranslateSettingsView())
    }

    // MARK: - 三大入口

    /// 划词翻译
    func translateSelection() async {
        guard PermissionManager.shared.ensure([.accessibility]) else {
            NSSound.beep()
            return
        }
        guard let text = await TextFetcher.selectedText() else {
            NSSound.beep()
            return
        }
        TranslateInputController.shared.show(withText: text)
    }

    /// 截图翻译：复用截图选区 + OCR → 输入面板（原文可改可重翻）
    func translateScreenshot() async {
        guard PermissionManager.shared.ensure([.screenRecording]) else {
            NSSound.beep()
            return
        }
        // 授权在运行中完成的：实测未生效则引导重启
        guard PermissionManager.shared.gateScreenRecordingEffectiveness() else { return }
        // 复用截图的选区：和截图自己的各入口一样，先收掉开着的编辑器和
        // 进行中的长截图，否则两套全屏遮罩叠在一起
        ScreenshotModule.shared.prepareForSharedSelection()
        // 选区 + 抓取
        let result: Result<SelectionController.CapturedShot, SelectionController.SelectionError>
        result = await withCheckedContinuation { continuation in
            selectionController.begin { continuation.resume(returning: $0) }
        }
        switch result {
        case .success(let shot):
            // 选区一确认就亮出面板进入「识别中」——Vision 冷启动可达数秒，
            // 此前从选完区到面板出现这段毫无反馈，像热键没反应
            let inputPanel = TranslateInputController.shared
            inputPanel.showRecognizing()
            let recognized = await OCRService.recognizeText(in: shot.image)
            // 识别期间面板被收起 / 点了取消：这次结果作废，不再弹回来
            guard inputPanel.viewModel.isRecognizing else { return }
            inputPanel.viewModel.endRecognition()
            guard let text = recognized, !text.isEmpty else {
                let alert = NSAlert()
                alert.messageText = "未识别到文字"
                alert.runModal()
                return
            }
            inputPanel.show(withText: text)
        case .failure(let error):
            // 取消不提示；抓帧失败 / 没权限此前一声不吭，看起来像热键失灵
            if case .cancelled = error { return }
            let alert = NSAlert()
            alert.messageText = "截图翻译失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// 输入翻译：Bob 式窗口（目标语言可选、结果内嵌展示、可钉住常驻）
    func showInputWindow() {
        TranslateInputController.shared.show()
    }

    /// 热键行为：可见再按隐藏，不可见则唤起
    private func toggleInputWindow() {
        TranslateInputController.shared.toggle()
    }

    // MARK: - 历史

    /// 历史抽屉：可见时再点一次收起；每次打开都刷新（视图树常驻，
    /// 关闭期间新翻的记录要在这里补上）
    func showHistory() {
        if historyDrawer == nil {
            let hosting = NSHostingView(
                rootView: TranslateHistoryView(viewModel: historyViewModel) { [weak self] in
                    self?.confirmClearHistory()
                }
            )
            // 窗口高度由抽屉容器定（280），内容视图跟着窗口走。不这么写的话
            // NSHostingView 会反过来把窗口压成自己的理想高度——实测只剩顶部
            // 搜索条那 45pt，列表根本显示不出来（监控面板同款处理）
            hosting.sizingOptions = []
            hosting.autoresizingMask = [.width, .height]
            let controller = BottomDrawerController(content: hosting, widthFraction: 0.6, height: 280)
            ModuleSettingsShortcut.install(for: controller.panel, moduleID: "translate")
            historyDrawer = controller
        }
        if historyDrawer?.isVisible != true {
            historyViewModel.panelWillOpen()
        }
        historyDrawer?.toggle()
    }

    /// 清空前确认——历史一删就没了，和「清空剪贴板历史」同一套写法
    private func confirmClearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空翻译历史"
        alert.informativeText = "将删除全部翻译记录，此操作不可恢复。确定继续吗？"
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        alert.buttons[0].hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            historyViewModel.clearNow()
        }
    }

    @objc private func showHistoryFromMenu() {
        showHistory()
    }

    // MARK: - 菜单触发

    @objc private func translateSelectionFromMenu() {
        Task { await translateSelection() }
    }

    @objc private func translateScreenshotFromMenu() {
        Task { await translateScreenshot() }
    }

    @objc private func showInputWindowFromMenu() {
        showInputWindow()
    }
}

// MARK: - 历史视图

/// 翻译历史的视图模型。抽屉只建一次、视图树常驻（关闭只是 orderOut），
/// 每次打开都要从这里显式刷新
@MainActor
final class TranslateHistoryViewModel: ObservableObject {
    @Published private(set) var records: [TranslateStore.Record] = []
    @Published var search = "" {
        didSet { scheduleReload() }
    }
    /// 首次查询返回前不显示空态，免得先闪一下「还没有翻译记录」
    @Published private(set) var isLoaded = false
    private var searchTask: Task<Void, Never>?

    /// 每次打开抽屉：清掉上次的搜索词，拉最新记录
    func panelWillOpen() {
        searchTask?.cancel()
        search = ""
        reloadNow()
    }

    func clearNow() {
        TranslateStore.shared.clear()
        searchTask?.cancel()
        search = ""
        reloadNow()
    }

    private func reloadNow() {
        searchTask?.cancel()
        searchTask = Task { await apply(query: "") }
    }

    /// 搜索去抖：整段词组只查一次。旧实现是 onChange 里同步跑全表 LIKE，
    /// 中文输入法的组词过程也能触发，主线程直接被 SQLite 扫表卡住
    private func scheduleReload() {
        searchTask?.cancel()
        let query = search
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            await apply(query: query)
        }
    }

    private func apply(query: String) async {
        guard !Task.isCancelled else { return }
        let result = await Self.query(query)
        guard !Task.isCancelled else { return }
        records = result
        isLoaded = true
    }

    /// 查询一律落到后台线程：history 表的 source/result 两列都是 TEXT，
    /// 全表 LIKE 扫一遍在记录上千后明显掉帧，主线程不能等
    private static func query(_ text: String) async -> [TranslateStore.Record] {
        text.isEmpty
            ? await TranslateStore.shared.recentAsync()
            : await TranslateStore.shared.searchAsync(text)
    }
}

struct TranslateHistoryView: View {
    @ObservedObject var viewModel: TranslateHistoryViewModel
    /// 「清空历史」交给模块弹确认框（NSAlert 模态在无边框面板里比 SwiftUI alert 可靠）
    var onClear: () -> Void

    var body: some View {
        // 外壳先注入 themedPanel，内层 Content 才读得到正确的 .translate 调色板
        TranslateHistoryContent(viewModel: viewModel, onClear: onClear)
            // 主题外壳（墨纸底 + 紫罗兰色晕）走 .drawer：宿主是 BottomDrawerController
            //（窗口高度固定 280，不为投影留余量），容器 NSPanel 自带系统窗口阴影，
            // 这里补一层更深的软影
            .themedPanel(.translate, chrome: .drawer)
            .overlay {
                grabHandle()
            }
    }
}

private struct TranslateHistoryContent: View {
    @ObservedObject var viewModel: TranslateHistoryViewModel
    var onClear: () -> Void

    @FocusState private var searchFocused: Bool
    /// 面板根（themedPanel）注入的调色板
    @Environment(\.appPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s2) {
                DSSearchField(
                    text: $viewModel.search,
                    placeholder: "搜索翻译历史…",
                    scale: .compact,
                    focus: $searchFocused,
                    onKeyPress: { press in
                        // esc：有内容先清掉搜索词（不到关闭抽屉这一级）
                        guard press.key == .escape, !viewModel.search.isEmpty else { return .ignored }
                        viewModel.search = ""
                        return .handled
                    },
                    iconColor: palette.accent
                )

                Button("清空历史") {
                    onClear()
                }
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            if viewModel.isLoaded {
                if viewModel.records.isEmpty {
                    emptyState
                } else {
                    List {
                        ForEach(viewModel.records) { record in
                            recordRow(record)
                        }
                    }
                    .listStyle(.plain)
                    // 列表区不铺系统底色，让主题的墨纸底与色晕透上来
                    .scrollContentBackground(.hidden)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: viewModel.search.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(viewModel.search.isEmpty ? "还没有翻译记录" : "没有匹配「\(viewModel.search)」的记录")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recordRow(_ record: TranslateStore.Record) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(highlightedText(record.sourceText, query: viewModel.search, base: .body))
                    .lineLimit(1)
                Spacer()
                Text(record.engineDisplayName)
                    .font(.caption2)
                    .foregroundStyle(Ink.textDim.color)
            }
            Text(highlightedText(record.resultText, query: viewModel.search, base: .body))
                .lineLimit(2)
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("复制结果") {
                // 用户主动复制：和面板里的「复制」一样走入史通道
                ClipboardMonitor.shared.performUserCopy {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(record.resultText, forType: .string)
                }
            }
            Button("重新翻译") {
                TranslateInputController.shared.show(withText: record.sourceText)
            }
        }
    }
}
