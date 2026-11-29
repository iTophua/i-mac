import AppKit
import SwiftUI
import Translation

/// 苹果系统翻译引擎（Translation 框架，macOS 26+，免费离线）。
///
/// 优先走命令式 `TranslationSession(installedSource:target:)`：同一 session
/// 可连续翻译多次（实测连翻两次正常）。此前的隐藏窗口 + `.translationTask`
/// + continuation 方案有个致命问题：SwiftUI 的 translationTask 只对**首次**
/// config 可靠触发，第二次换新 Configuration 时闭包不再执行 → continuation
/// 永不 resume → 界面永久停在「翻译中」（用户实测"第一次快、第二次卡死"）。
///
/// 语言对未安装时，仍走隐藏窗口的 `.translationTask` 触发系统下载弹窗，
/// 下载完成后该 session 可用；下次调用即切到命令式路径，不再有续翻问题。
@MainActor
final class AppleTranslationService: TranslationService {
    let id = "apple"
    let name = "系统翻译"

    func translate(text: String, from: String?, to: String) async throws -> String {
        let source = normalizeLanguage(from ?? "en")
        let target = normalizeLanguage(to)
        let srcLang = Locale.Language(identifier: source)
        let tgtLang = Locale.Language(identifier: target)

        // 已安装 → 命令式 session，稳定支持连续翻译
        let status = await LanguageAvailability().status(from: srcLang, to: tgtLang)
        if status == .installed {
            let session = TranslationSession(installedSource: srcLang, target: tgtLang)
            let response = try await session.translate(text)
            return response.targetText
        }
        // 引擎不支持这个语对（罗 / 加泰 / 丹 / 瑞典等，常是短词被误判出来的）：
        // 直接给明确错误。此前落到下面的隐藏窗口 translationTask，拿回的只有
        // 一句英文的「Unable to Translate」
        if status == .unsupported {
            throw TranslateError.engineFailure(
                "系统翻译不支持 \(languageName(source)) → \(languageName(target))，可换 AI 或 DeepL 引擎"
            )
        }

        // 未安装 → 借 SwiftUI .translationTask 触发系统下载并等待首译
        return try await translateViaTask(text: text, source: srcLang, target: tgtLang)
    }

    /// 对比模式只让「语言包已装」的系统翻译上场：没装的语对走 translationTask
    /// 会弹系统下载提示，对比几个引擎的译文时不该冒出这个
    func isAvailable(from: String?, to: String) async -> Bool {
        let source = normalizeLanguage(from ?? "en")
        let status = await LanguageAvailability().status(
            from: Locale.Language(identifier: source),
            to: Locale.Language(identifier: normalizeLanguage(to))
        )
        return status == .installed
    }

    /// Translation 框架用 BCP-47，zh-Hans/en 等直接可用；
    /// 不支持的语种原样透传 → 框架抛错（可见失败优于静默翻成英语）
    private func normalizeLanguage(_ code: String) -> String {
        code.isEmpty ? "en" : code
    }

    private func languageName(_ code: String) -> String {
        TranslateLanguage.displayName(forCode: code) ?? code
    }

    // MARK: - 未安装语言对：触发系统下载

    /// 语言包未装时，命令式 init(installedSource:) 不可用（会崩/抛 notInstalled）。
    /// 借隐藏窗口的 .translationTask 触发系统下载弹窗，首个 session 就绪后翻译。
    private var taskPresenter: AppleTranslationTaskPresenter?

    private func translateViaTask(
        text: String,
        source: Locale.Language,
        target: Locale.Language
    ) async throws -> String {
        let presenter = AppleTranslationTaskPresenter()
        taskPresenter = presenter // 保持存活直到翻译完成
        defer { taskPresenter = nil }
        return try await withCheckedThrowingContinuation { continuation in
            presenter.perform(
                text: text,
                sourceLanguage: source,
                targetLanguage: target
            ) { result in
                continuation.resume(with: result)
            }
        }
    }
}

/// 会话协调器：发布配置驱动 .translationTask，完成回调 continuation
@MainActor
final class AppleTranslationCoordinator: ObservableObject {
    @Published var config: TranslationSession.Configuration?
    var sourceText = ""
    private var completion: ((Result<String, Error>) -> Void)?

    func perform(
        text: String,
        sourceLanguage: Locale.Language,
        targetLanguage: Locale.Language,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        self.sourceText = text
        self.completion = completion
        // 每次新配置触发 translationTask
        config = TranslationSession.Configuration(
            source: sourceLanguage,
            target: targetLanguage
        )
    }

    fileprivate func finish(_ result: Result<String, Error>) {
        completion?(result)
        completion = nil
    }
}

/// 承载视图（隐藏窗口内）——仅在语言包未安装、需要触发系统下载时使用
private struct AppleTranslationPresenter: View {
    @ObservedObject var coordinator: AppleTranslationCoordinator

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(coordinator.config) { session in
                do {
                    let response = try await session.translate(coordinator.sourceText)
                    coordinator.finish(.success(response.targetText))
                } catch {
                    coordinator.finish(.failure(TranslateError.engineFailure("系统翻译失败：\(error.localizedDescription)")))
                }
            }
    }
}

/// 隐藏窗口 + 协调器，仅在触发系统下载时用一次
@MainActor
private final class AppleTranslationTaskPresenter {
    private let coordinator = AppleTranslationCoordinator()
    private var window: NSWindow?

    func perform(
        text: String,
        sourceLanguage: Locale.Language,
        targetLanguage: Locale.Language,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let window = NSWindow(
            contentRect: .zero,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.setFrameAutosaveName("")
        window.isOpaque = false
        window.alphaValue = 0
        window.contentView = NSHostingView(
            rootView: AppleTranslationPresenter(coordinator: coordinator)
        )
        window.orderFrontRegardless()
        self.window = window
        coordinator.perform(
            text: text,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            completion: completion
        )
    }

    deinit {
        window?.orderOut(nil)
    }
}
