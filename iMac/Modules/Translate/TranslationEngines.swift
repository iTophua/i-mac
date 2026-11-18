import Foundation
import NaturalLanguage

/// 翻译引擎协议
protocol TranslationService {
    var id: String { get }
    var name: String { get }
    /// 翻译；from 传 nil 表示自动检测
    func translate(text: String, from: String?, to: String) async throws -> String
}

// MARK: - LLM 引擎（主力）

final class LLMTranslationService: TranslationService {
    let id = "llm"
    let name = "AI 翻译"

    private let client = LLMClient()

    /// prompt 预设
    enum Preset: String, CaseIterable {
        case standard = "标准翻译"
        case polish = "润色"
        case grammar = "语法纠错"

        var systemPrompt: String {
            switch self {
            case .standard:
                return """
                你是专业翻译引擎。将用户提供的文本翻译成目标语言。
                要求：忠实原意、表达自然流畅。只输出译文本身，不要任何解释、前缀或引号。
                """
            case .polish:
                return """
                你是专业写作助手。对用户提供的文本进行润色改进（保持原语言不变），
                使表达更地道、简洁、专业。只输出润色后的文本，不要任何解释。
                """
            case .grammar:
                return """
                你是语法检查引擎。纠正用户文本中的语法与拼写错误（保持原语言不变）。
                只输出纠正后的文本，不要任何解释。
                """
            }
        }
    }

    func translate(text: String, from: String?, to: String) async throws -> String {
        guard client.isConfigured else {
            throw TranslateError.notConfigured("请先在设置中配置 AI 翻译的 API Key")
        }
        var prompt = "目标语言：\(languageName(to))。\n\n\(text)"
        if let from {
            prompt = "源语言：\(languageName(from))。\n" + prompt
        }
        var result = try await client.chat(
            messages: [.init(role: "user", content: prompt)],
            system: preset.systemPrompt,
            timeout: 30 // 翻译轻量场景：30s 无响应即失败降级，不再 120s 挂"翻译中"
        )
        result = result
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        guard !result.isEmpty else {
            throw TranslateError.emptyResult
        }
        return result
    }

    private var preset: Preset {
        Preset(rawValue: UserDefaults.standard.string(forKey: "translate.llmPreset") ?? "") ?? .standard
    }

    private func languageName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

// MARK: - DeepL 引擎（第二引擎）

final class DeepLTranslationService: TranslationService {
    let id = "deepl"
    let name = "DeepL"

    func translate(text: String, from: String?, to: String) async throws -> String {
        let apiKey = UserDefaults.standard.string(forKey: "translate.deeplKey") ?? ""
        guard !apiKey.isEmpty else {
            throw TranslateError.notConfigured("请先在设置中配置 DeepL API Key（免费版）")
        }

        // 免费版 key 以 :fx 结尾走 api-free 域名
        let host = apiKey.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        guard let url = URL(string: "https://\(host)/v2/translate") else {
            throw TranslateError.notConfigured("DeepL URL 构造失败")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30

        var body: [String: Any] = [
            "text": [text],
            "target_lang": TranslateLanguage.deeplCode(for: to),
        ]
        if let from {
            body["source_lang"] = TranslateLanguage.deeplCode(for: from)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslateError.engineFailure("DeepL 无响应")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw TranslateError.engineFailure("DeepL 错误 \(httpResponse.statusCode)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let translations = json["translations"] as? [[String: Any]],
              let result = translations.first?["text"] as? String
        else {
            throw TranslateError.emptyResult
        }
        return result
    }
}

// MARK: - 引擎目录

/// 历史记录里持久化的是引擎 id（`TranslationService.id`），展示层需要
/// 翻译成人话。id → 展示名与上面三个服务的实现一一对应，新增引擎时
/// 同步补一条；查不到的未知 id 原样返回（好过显示空串，便于排障）。
enum TranslateEngineCatalog {
    private static let names: [String: String] = [
        "llm": "AI 翻译",
        "deepl": "DeepL",
        "apple": "系统翻译",
    ]

    static func displayName(for id: String) -> String {
        names[id] ?? id
    }
}

// MARK: - 错误

enum TranslateError: LocalizedError {
    case notConfigured(String)
    case engineFailure(String)
    case emptyResult
    case noSelectedText
    /// 单次翻译尝试超时（含系统翻译：语言包下载时框架可能长时间不回调）
    case timeout

    var errorDescription: String? {
        switch self {
        case .notConfigured(let message): return message
        case .engineFailure(let message): return message
        case .emptyResult: return "引擎未返回结果"
        case .noSelectedText: return "没有找到选中的文本"
        case .timeout: return "翻译超时（30 秒），请检查网络或稍后重试"
        }
    }
}

// MARK: - 语种检测与目标推断

enum LanguageGuesser {
    /// 检测语种（NLLanguageRecognizer）
    static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return recognizer.dominantLanguage?.rawValue
    }

    /// 目标语种智能推断：中文→英文，其他→中文（可锁定）
    static func targetLanguage(for text: String) -> String {
        if let locked = UserDefaults.standard.string(forKey: "translate.lockedTarget"), !locked.isEmpty {
            return locked
        }
        if detect(text) == "zh-Hans" || detect(text) == "zh-Hant" {
            return "en"
        }
        return "zh-Hans"
    }
}
