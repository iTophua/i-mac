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
    private var inputWindow: NSPanel?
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
                self?.showInputWindow()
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
        inputWindow?.orderOut(nil)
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
        TranslatePopupController.shared.show(at: NSEvent.mouseLocation, source: text)
    }

    /// 截图翻译：复用截图选区 + OCR → 弹窗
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
        TranslatePopupController.shared.show(at: shot.rect.origin, source: text)
    }

    /// 输入翻译
    func showInputWindow() {
        if inputWindow == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.title = "输入翻译"
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(
                rootView: TranslateInputView { [weak self] text in
                    self?.inputWindow?.orderOut(nil)
                    TranslatePopupController.shared.show(at: nil, source: text)
                }
            )
            inputWindow = panel
        }
        if let screen = ScreenPicker.preferred() {
            let frame = screen.visibleFrame
            inputWindow?.setFrameOrigin(
                NSPoint(
                    x: frame.midX - 210,
                    y: frame.midY + 100
                )
            )
        }
        NSApp.activate(ignoringOtherApps: true)
        inputWindow?.makeKeyAndOrderFront(nil)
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

// MARK: - 输入翻译视图

struct TranslateInputView: View {
    let onSubmit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "character.book.closed")
                    .foregroundStyle(.tint)
                TextField("输入要翻译的文本，⏎ 翻译", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onSubmit(trimmed)
                        text = ""
                    }
            }
            HStack {
                Text("中→英 / 其他→中，自动检测")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("翻译") {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSubmit(trimmed)
                    text = ""
                }
                .buttonStyle(.borderedProminent)
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16)
        .onAppear { focused = true }
    }
}

// MARK: - 历史视图

struct TranslateHistoryView: View {
    @State private var records: [TranslateStore.Record] = []
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索翻译历史…", text: $search)
                    .textFieldStyle(.plain)
                    .onChange(of: search) { _, newValue in
                        reload(newValue)
                }
                Spacer()
                Button("清空") {
                    TranslateStore.shared.clear()
                    reload("")
                }
            }
            .padding(12)

            Divider()

            List {
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(record.sourceText)
                                .lineLimit(1)
                            Spacer()
                            Text(record.engine)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Text(record.resultText)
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
                            TranslatePopupController.shared.show(at: nil, source: record.sourceText)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .panelChrome()
        .overlay {
            grabHandle()
        }
        .onAppear { reload("") }
    }

    private func reload(_ query: String) {
        records = query.isEmpty
            ? TranslateStore.shared.recent()
            : TranslateStore.shared.search(query)
    }
}

// MARK: - Result 辅助

private extension Result {
    var successValue: Success? {
        if case .success(let value) = self { return value }
        return nil
    }
}
