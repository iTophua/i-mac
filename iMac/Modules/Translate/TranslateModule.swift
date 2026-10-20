import AppKit
import SwiftUI

/// 翻译模块：⌥D 划词 / ⌥S 截图翻译 / ⌥A 输入翻译 + 历史 + 设置。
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

    private init() {}

    func activate() {
        var ids: [UInt32] = []
        ids.append(
            HotkeyCenter.shared.register(
                HotkeyCenter.resolveCombo(key: "translate.selection", default: KeyCombo(keyCode: VK.d, modifiers: [.option]))
            ) { [weak self] in
                Task { await self?.translateSelection() }
            } ?? 0
        )
        ids.append(
            HotkeyCenter.shared.register(
                HotkeyCenter.resolveCombo(key: "translate.screenshot", default: KeyCombo(keyCode: VK.s, modifiers: [.option]))
            ) { [weak self] in
                Task { await self?.translateScreenshot() }
            } ?? 0
        )
        ids.append(
            HotkeyCenter.shared.register(
                HotkeyCenter.resolveCombo(key: "translate.input", default: KeyCombo(keyCode: VK.a, modifiers: [.option]))
            ) { [weak self] in
                self?.toggleInputWindow()
            } ?? 0
        )
        hotkeyIDs = ids.filter { $0 != 0 }

        CommandRegistry.shared.register(
            CommandRegistry.Command(
                id: "translate.input",
                title: "输入翻译",
                subtitle: "翻译模块 · ⌥A",
                symbolName: "character.textbox",
                keywords: ["translate", "fy", "翻译", "input"]
            ) { [weak self] in
                self?.showInputWindow()
            }
        )
    }

    func deactivate() {
        hotkeyIDs.forEach { HotkeyCenter.shared.unregister($0) }
        hotkeyIDs = []
        TranslateInputController.shared.hide()
        CommandRegistry.shared.unregister(id: "translate.input")
    }

    func menuItems() -> [NSMenuItem] {
        let selectionItem = NSMenuItem(
            title: "划词翻译  ⌥D",
            action: #selector(translateSelectionFromMenu),
            keyEquivalent: ""
        )
        selectionItem.target = self

        let screenshotItem = NSMenuItem(
            title: "截图翻译  ⌥S",
            action: #selector(translateScreenshotFromMenu),
            keyEquivalent: ""
        )
        screenshotItem.target = self

        let inputItem = NSMenuItem(
            title: "输入翻译  ⌥A",
            action: #selector(showInputWindowFromMenu),
            keyEquivalent: ""
        )
        inputItem.target = self

        let historyItem = NSMenuItem(
            title: "翻译历史…",
            action: #selector(showHistory),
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
        // 选区 + 抓取
        let shot: SelectionController.CapturedShot?
        shot = await withCheckedContinuation { continuation in
            selectionController.begin { result in
                continuation.resume(
                    returning: result.successValue ?? nil
                )
            }
        }
        guard let shot else { return }

        let recognized = await OCRService.recognizeText(in: shot.image)
        guard let text = recognized, !text.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "未识别到文字"
            alert.runModal()
            return
        }
        TranslateInputController.shared.show(withText: text)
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

    @objc private func showHistory() {
        let drawerContent = NSHostingView(
            rootView: TranslateHistoryView()
        )
        let controller = BottomDrawerController(content: drawerContent, widthFraction: 0.6, height: 280)
        controller.show()
        // controller 需要Stay retained：挂在 module 上
        historyDrawer = controller
    }

    private var historyDrawer: BottomDrawerController?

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

struct TranslateHistoryView: View {
    @State private var records: [TranslateStore.Record] = []
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    /// 搜索去抖：整段词组只查一次。旧实现是 onChange 里同步跑全表
    /// LIKE，中文输入法的组词过程也能触发，主线程直接被 SQLite 扫表卡住
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s2) {
                DSSearchField(
                    text: $search,
                    placeholder: "搜索翻译历史…",
                    scale: .compact,
                    focus: $searchFocused
                ) { press in
                    // esc：有内容先清掉搜索词（不到关闭抽屉这一级）
                    guard press.key == .escape, !search.isEmpty else { return .ignored }
                    search = ""
                    return .handled
                }
                .onChange(of: search) { _, newValue in scheduleReload(newValue) }

                Button("清空历史") {
                    TranslateStore.shared.clear()
                    search = ""
                    reloadNow("")
                }
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            if records.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(records) { record in
                        recordRow(record)
                    }
                }
                .listStyle(.plain)
            }
        }
        // .drawer：与剪贴板同款——宿主是 BottomDrawerController（窗口高度固定 280，
        // 不为投影留余量），容器 NSPanel 自带系统窗口阴影，这里补一层更深的软影
        .panelChrome(.drawer)
        .overlay {
            grabHandle()
        }
        .task { reloadNow("") }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: search.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(search.isEmpty ? "还没有翻译记录" : "没有匹配「\(search)」的记录")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recordRow(_ record: TranslateStore.Record) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(highlightedText(record.sourceText, query: search, base: .body))
                    .lineLimit(1)
                Spacer()
                Text(record.engineDisplayName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(highlightedText(record.resultText, query: search, base: .body))
                .lineLimit(2)
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("复制结果") {
                ClipboardMonitor.shared.performProgrammaticWrite {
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

    private func reloadNow(_ query: String) {
        searchTask?.cancel()
        searchTask = Task { records = await Self.query(query) }
    }

    private func scheduleReload(_ query: String) {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let result = await Self.query(query)
            guard !Task.isCancelled else { return }
            records = result
        }
    }

    /// 查询一律落到后台线程：history 表的 source/result 两列都是 TEXT，
    /// 全表 LIKE 扫一遍在记录上千后明显掉帧，主线程不能等
    private static func query(_ text: String) async -> [TranslateStore.Record] {
        text.isEmpty
            ? await TranslateStore.shared.recentAsync()
            : await TranslateStore.shared.searchAsync(text)
    }
}

// MARK: - Result 辅助

private extension Result {
    var successValue: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
}
