import AppKit
import SwiftUI
import Translation

/// 苹果系统翻译引擎（Translation 框架，macOS 15+，免费离线）。
/// 通过隐藏窗口里的 SwiftUI 视图承载 .translationTask 会话
/// （框架要求会话挂在活跃视图层级上，无法纯命令式调用）。
@MainActor
final class AppleTranslationService: TranslationService {
    let id = "apple"
    let name = "系统翻译"

    private var presenterWindow: NSWindow?
    private var coordinator: AppleTranslationCoordinator?

    func translate(text: String, from: String?, to: String) async throws -> String {
        // 确保承载窗口与协调器就绪
        if coordinator == nil {
            let coordinator = AppleTranslationCoordinator()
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
            presenterWindow = window
            self.coordinator = coordinator
        }
        guard let coordinator else {
            throw TranslateError.engineFailure("翻译引擎初始化失败")
        }
        return try await withCheckedThrowingContinuation { continuation in
            coordinator.perform(
                text: text,
                sourceLanguage: normalizeLanguage(from ?? "en"),
                targetLanguage: normalizeLanguage(to)
            ) { result in
                continuation.resume(with: result)
            }
        }
    }

    /// "zh-Hans"→"zh-HANS"? Translation 框架用 BCP-47；zh-Hans/en 直接可用
    private func normalizeLanguage(_ code: String) -> String {
        switch code {
        case "zh-Hans", "zh-Hant", "zh", "en", "ja", "ko", "fr", "de", "es", "it", "pt", "ru":
            return code
        default:
            return "en"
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
        sourceLanguage: String,
        targetLanguage: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        self.sourceText = text
        self.completion = completion
        // 每次新配置触发 translationTask
        config = TranslationSession.Configuration(
            source: Locale.Language(identifier: sourceLanguage),
            target: Locale.Language(identifier: targetLanguage)
        )
    }

    fileprivate func finish(_ result: Result<String, Error>) {
        completion?(result)
        completion = nil
    }
}

/// 承载视图（隐藏窗口内）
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
