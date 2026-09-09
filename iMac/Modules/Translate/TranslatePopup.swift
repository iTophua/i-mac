import AppKit
import AVFoundation
import SwiftUI

/// 翻译结果弹窗：无边框跟随鼠标/选区，流式显示译文，
/// 动作条（复制/TTS 朗读/重查/切换引擎），点击外部或 Esc 关闭，可钉住。
@MainActor
final class TranslatePopupController {
    static let shared = TranslatePopupController()

    private var panel: NSPanel?
    private var viewModel: TranslatePopupViewModel?
    private var monitors: [Any] = []

    func show(at point: NSPoint?, source: String) {
        // 已打开则复用（重查/换引擎场景）
        if panel?.isVisible != true {
            let viewModel = TranslatePopupViewModel()
            self.viewModel = viewModel

            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 320),
                styleMask: [.borderless, .nonactivatingPanel, .resizable],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(
                rootView: TranslatePopupView(viewModel: viewModel) { [weak self] in
                    self?.hide()
                }
            )
            self.panel = panel
        }

        let location = point ?? NSEvent.mouseLocation
        position(at: location)
        panel?.alphaValue = 0
        panel?.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel?.animator().alphaValue = 1
        }
        installMonitors()
        viewModel?.start(source: source)
    }

    private func position(at location: NSPoint) {
        guard let screen = ScreenPicker.preferred() else { return }
        let visible = screen.visibleFrame
        let size = CGSize(width: 440, height: 320)
        var origin = CGPoint(
            x: location.x + 16,
            y: location.y - size.height
        )
        // 边缘避让
        if origin.x + size.width > visible.maxX {
            origin.x = location.x - size.width - 16
        }
        origin.x = max(visible.minX + 8, origin.x)
        origin.y = max(visible.minY + 8, min(origin.y, visible.maxY - size.height - 8))
        panel?.setFrame(NSRect(origin: origin, size: size), display: false)
    }

    func hide() {
        removeMonitors()
        viewModel?.cancel()
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel?.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            panel?.orderOut(nil)
        }
    }

    // MARK: - 点击外部 / Esc

    private func installMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
                DispatchQueue.main.async { self?.hideIfOutside() }
            }
        )
        monitors.append(
            NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                self?.hideIfOutside()
                return event
            }
        )
        monitors.append(
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard event.keyCode == 53 else { return }
                DispatchQueue.main.async { self?.hide() }
            }
        )
        monitors.append(
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.hide()
                    return nil
                }
                return event
            }
        )
    }

    private func removeMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors.removeAll()
    }

    private func hideIfOutside() {
        guard let panel, panel.isVisible else { return }
        if !panel.frame.insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation) {
            hide()
        }
    }
}

// MARK: - 视图模型

@MainActor
final class TranslatePopupViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case translating
        case done
        case failed(String)
    }

    @Published var sourceText = ""
    @Published var resultText = ""
    @Published var phase: Phase = .idle
    @Published var engineIndex = 0
    @Published var pinned = false

    private var task: Task<Void, Never>?

    /// 引擎链：LLM → DeepL → 苹果系统翻译（离线兜底）
    private let engines: [TranslationService] = [
        LLMTranslationService(),
        DeepLTranslationService(),
        AppleTranslationService(),
    ]

    var currentEngineName: String {
        guard engines.indices.contains(engineIndex) else { return "" }
        return engines[engineIndex].name
    }

    func start(source: String) {
        sourceText = source
        resultText = ""
        translate()
    }

    func translate() {
        cancel()
        let engine = engines.indices.contains(engineIndex) ? engines[engineIndex] : nil
        guard let engine else { return }
        let text = sourceText
        let target = LanguageGuesser.targetLanguage(for: text)
        let detected = LanguageGuesser.detect(text)

        phase = .translating
        task = Task { [weak self] in
            do {
                let result = try await engine.translate(text: text, from: detected, to: target)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.resultText = result
                    self?.phase = .done
                    TranslateStore.shared.insert(
                        source: text, result: result,
                        engine: engine.id, from: detected, to: target
                    )
                }
            } catch {
                // 当前引擎失败 → 自动降级到下一个引擎；全部失败才报错
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                let nextIndex = (self?.engineIndex ?? 0) + 1
                if let self, nextIndex < self.engines.count {
                    await MainActor.run {
                        self.engineIndex = nextIndex
                        self.translate()
                    }
                } else {
                    await MainActor.run {
                        self?.phase = .failed(message)
                    }
                }
            }
        }
    }

    /// 多开对比：并行调用全部引擎（一期简化为逐个显示，后续做并排视图）
    func switchEngine() {
        engineIndex = (engineIndex + 1) % engines.count
        translate()
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// 用户主动取消：中断请求，UI 从"翻译中"回到空译文（可换引擎重查）
    func cancelTranslation() {
        cancel()
        phase = .idle
    }

    func copyResult() {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(resultTextForCopy, forType: .string)
        }
    }

    private var resultTextForCopy: String {
        resultText
    }

    // MARK: - TTS

    private static let synthesizer = AVSpeechSynthesizer()

    func speak(kind: SpeechKind) {
        let text: String
        switch kind {
        case .source: text = sourceText
        case .result: text = resultText
        }
        let utterance = AVSpeechUtterance(string: text)
        if let language = LanguageGuesser.detect(text) {
            utterance.voice = AVSpeechSynthesisVoice(language: language)
        }
        Self.synthesizer.stopSpeaking(at: .immediate)
        Self.synthesizer.speak(utterance)
    }

    enum SpeechKind {
        case source, result
    }
}

// MARK: - 弹窗视图

private extension TranslatePopupView {
    var engineColor: Color {
        viewModel.currentEngineName.contains("DeepL") ? .blue : .purple
    }
}

struct TranslatePopupView: View {
    @ObservedObject var viewModel: TranslatePopupViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s3) {
            // 头部：引擎 chip + 换引擎 + 关闭（只留三件事，不再挤一排小图标）
            HStack(spacing: DS.Space.s3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(engineColor)
                        .frame(width: 6, height: 6)
                    Text(viewModel.currentEngineName)
                        .font(.caption.bold())
                }
                .padding(.horizontal, DS.Space.s2)
                .padding(.vertical, 3)
                .background(Capsule().fill(engineColor.opacity(0.14)))
                .overlay(Capsule().strokeBorder(engineColor.opacity(0.35), lineWidth: 0.8))
                .foregroundStyle(engineColor)

                Button {
                    viewModel.switchEngine()
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("切换引擎重查")

                Spacer()

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭 (Esc)")
            }

            // 原文（灰块，标签 + 充足内边距与行距）
            VStack(alignment: .leading, spacing: DS.Space.s1) {
                Text("原文")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                ScrollView(.vertical) {
                    Text(viewModel.sourceText)
                        .font(.callout)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.Space.s3)
                }
                .frame(maxHeight: 120)
                .scrollIndicators(.never)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }

            // 译文（灰块 + 状态）
            VStack(alignment: .leading, spacing: DS.Space.s1) {
                Text("译文")
                    .font(.caption2.bold())
                    .foregroundStyle(.tertiary)
                ScrollView(.vertical) {
                    switch viewModel.phase {
                    case .translating:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("翻译中…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("取消") { viewModel.cancelTranslation() }
                                .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    default:
                        Text(viewModel.resultText.isEmpty ? " " : viewModel.resultText)
                            .font(.body)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(DS.Space.s3)
                    }
                }
                .scrollIndicators(.never)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }

            // 动作行：带文字的按钮（输入窗口同款），不再是无名小图标
            HStack(spacing: DS.Space.s3) {
                Button {
                    viewModel.copyResult()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("复制译文")

                Button {
                    viewModel.speak(kind: .source)
                } label: {
                    Label("读原文", systemImage: "speaker.wave.1")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("朗读原文")

                Button {
                    viewModel.speak(kind: .result)
                } label: {
                    Label("读译文", systemImage: "speaker.wave.2")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("朗读译文")

                Spacer()
            }
        }
        .padding(DS.Space.s4)
        .frame(minWidth: 420, minHeight: 260, alignment: .topLeading)
        .panelChrome()
    }
}
