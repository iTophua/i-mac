import Foundation
import NaturalLanguage

/// 翻译引擎协议
protocol TranslationService {
    var id: String { get }
    var name: String { get }
    /// 翻译；from 传 nil 表示自动检测
    func translate(text: String, from: String?, to: String) async throws -> String
    /// 这个语对现在能不能直接翻（没配 Key、语言包没装都算不可用）。多引擎对比
    /// 模式用它决定让哪些引擎上场——对比时不弹语言包下载、不为没配的引擎占位
    func isAvailable(from: String?, to: String) async -> Bool
}

extension TranslationService {
    func isAvailable(from: String?, to: String) async -> Bool { true }
}

// MARK: - LLM 引擎（主力）

final class LLMTranslationService: TranslationService {
    let id = "llm"
    let name = "AI 翻译"

    /// 每次请求现读配置：设置页改了 Key / 地址 / 模型立即生效。此前是常量，
    /// 面板只要建过一次就一直用当时读到的旧配置——「补了 Key 再点重试」
    /// 要重启 app 才生效
    private var client: LLMClient { LLMClient() }

    /// prompt 预设
    enum Preset: String, CaseIterable {
        case standard = "标准翻译"
        case polish = "润色"
        case grammar = "语法纠错"

        /// 结果区的标题：标准翻译才是「译文」，润色 / 纠错的结果不是译文
        var title: String {
            switch self {
            case .standard: return "译文"
            case .polish: return "润色"
            case .grammar: return "纠正"
            }
        }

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
        // 润色 / 纠错要求「保持原语言不变」，再写目标语言等于给模型两个互相
        // 矛盾的指令（可能把中文「润色」成英文）；只有标准翻译才指定目标
        var prompt = ""
        if preset == .standard {
            if let from {
                prompt += "源语言：\(languageName(from))。\n"
            }
            prompt += "目标语言：\(languageName(to))。\n\n"
        }
        prompt += text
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

    /// 当前预设（设置页的全局设置，每次请求现读）
    var preset: Preset {
        Preset(rawValue: UserDefaults.standard.string(forKey: "translate.llmPreset") ?? "") ?? .standard
    }

    func isAvailable(from: String?, to: String) async -> Bool {
        client.isConfigured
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
            "target_lang": TranslateLanguage.deeplCode(for: to, isSource: false),
        ]
        if let from {
            body["source_lang"] = TranslateLanguage.deeplCode(for: from, isSource: true)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw TranslateError.engineFailure("DeepL 无响应")
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            // 401 / 403 是 Key 的问题（填错、过期、免费版 / 专业版选反），
            // 归到「没配置好」——面板据此给出「打开设置」按钮
            let code = httpResponse.statusCode
            if code == 401 || code == 403 {
                throw TranslateError.notConfigured("DeepL 拒绝了这个 API Key（\(code)），请检查 Key 以及免费版 / 专业版是否选对")
            }
            throw TranslateError.engineFailure("DeepL 错误 \(code)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let translations = json["translations"] as? [[String: Any]],
              let result = translations.first?["text"] as? String
        else {
            throw TranslateError.emptyResult
        }
        return result
    }

    func isAvailable(from: String?, to: String) async -> Bool {
        !(UserDefaults.standard.string(forKey: "translate.deeplKey") ?? "").isEmpty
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

/// 语种检测。NLLanguageRecognizer 有两类不可靠，这里的规则全部按实测样本调过：
/// - **单个词**：330 个常见英文词有 114 个被判成罗马尼亚语 / 加泰罗尼亚语 /
///   法语 / 丹麦语……（merge→ro、table→fr、cancel→ca）
/// - **夹着英文的中文**：「用 git push origin main 推送代码」被判成印尼语
/// 误判不只是显示难看——它会被当成「源语言」交给引擎：系统翻译对罗 / 加泰这类
/// 语对直接报错，法语则会弹语言包下载；LLM 收到的是「源语言：法语」加一段英文。
enum LanguageGuesser {
    /// 检测语种
    static func detect(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.unicodeScalars.allSatisfy(\.isASCII) {
            // 单个 ASCII 词：UI 文案 / 代码标识符几乎都是英文，一律按英文
            if !trimmed.contains(where: \.isWhitespace) { return "en" }
            return detectASCIIPhrase(trimmed)
        }
        // 带非 ASCII 字符：中日韩看字形；其余脚本（西里尔 / 阿拉伯 / 带变音符的
        // 拉丁）本身信号够强，交给识别器
        if let code = eastAsianCode(trimmed) {
            return code
        }
        return hypotheses(trimmed, constraints: nil).top()?.code
    }

    /// 目标语种智能推断：中文→英文，其他→中文（可锁定）
    static func targetLanguage(for text: String) -> String {
        if let locked = UserDefaults.standard.string(forKey: "translate.lockedTarget"), !locked.isEmpty {
            return locked
        }
        return isChinese(detect(text)) ? "en" : preferredChineseVariant
    }

    static func isChinese(_ code: String?) -> Bool {
        code == "zh-Hans" || code == "zh-Hant"
    }

    /// 用户偏好的中文变体（简 / 繁）：智能推断的「其他→中文」与简繁通用字形
    /// 的归一都以它为准
    static let preferredChineseVariant: String = {
        let tags = Set((Locale.preferredLanguages.first ?? "").lowercased().split(separator: "-").map(String.init))
        return tags.isDisjoint(with: ["hant", "tw", "hk", "mo"]) ? "zh-Hans" : "zh-Hant"
    }()

    // MARK: - 私有

    /// 引擎支持的语种（与目标语种目录一致）
    private static let catalogLanguages: [NLLanguage] = TranslateLanguage.allCases.map { NLLanguage(rawValue: $0.rawValue) }

    private static func hypotheses(_ text: String, constraints: [NLLanguage]?) -> [(code: String, probability: Double)] {
        let recognizer = NLLanguageRecognizer()
        if let constraints {
            recognizer.languageConstraints = constraints
        }
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 30)
            .map { ($0.key.rawValue, $0.value) }
            .sorted { $0.1 > $1.1 }
    }

    /// 纯 ASCII 的句子（多词）。识别器对真外语的置信度很高（荷 / 印尼 / 德 /
    /// 西多在 0.9 以上，英文通常也是），够高就信它；不够高（"git push origin
    /// main" 会被判成印尼语，置信度 0.65）就只在引擎支持的语种里判，且英文
    /// 只要拿到两成概率就优先
    private static func detectASCIIPhrase(_ text: String) -> String {
        let open = hypotheses(text, constraints: nil)
        if let top = open.top(), top.code != "en", top.probability >= 0.9 {
            return top.code
        }
        let scoped = hypotheses(text, constraints: catalogLanguages)
        let top = scoped.top() ?? (code: "en", probability: 1)
        let english = scoped.first { $0.code == "en" }?.probability ?? 0
        return english >= 0.2 * top.probability ? "en" : top.code
    }

    /// 中日韩：文字本身比统计模型可靠。含假名即日文、含谚文即韩文；汉字占
    /// 字母（汉字 + 拉丁字母）的一成以上算中文——英文里引用一个中文词不算
    private static func eastAsianCode(_ text: String) -> String? {
        var han = 0
        var latin = 0
        var hasKana = false
        var hasHangul = false
        for scalar in text.prefix(2000).unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F:
                hasKana = true
            case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                hasHangul = true
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x3134F:
                han += 1
            case 0x41...0x5A, 0x61...0x7A:
                latin += 1
            default:
                break
            }
        }
        if hasKana { return "ja" }
        if hasHangul { return "ko" }
        guard han > 0, Double(han) >= 0.1 * Double(han + latin) else { return nil }
        return chineseVariant(text)
    }

    /// 中文简繁归一：识别器对短的简体文本常判成繁体（「你好」0.80、「的」0.57）。
    /// 按字形定——含简体专属字形（设置 / 登陆）记简体，含繁体专属字形（測試 /
    /// 軟體）记繁体；简繁通用字形（你好 / 微信）取用户偏好
    private static func chineseVariant(_ text: String) -> String {
        let sample = String(text.prefix(2000))
        let simplified = sample.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? sample
        let traditional = sample.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? sample
        switch (traditional != sample, simplified != sample) {
        case (true, false): return "zh-Hans"
        case (false, true): return "zh-Hant"
        case (false, false): return preferredChineseVariant
        // 两种专属字形都有（繁体文本里夹着「里面」这类两边都用的写法）：交给识别器
        case (_, _): return hypotheses(sample, constraints: nil).top()?.code == "zh-Hant" ? "zh-Hant" : "zh-Hans"
        }
    }
}

private extension Array where Element == (code: String, probability: Double) {
    func top() -> Element? { first }
}
