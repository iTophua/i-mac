import AppKit
import AVFoundation
import Combine
import SwiftUI

// MARK: - 目标语种目录

/// 目标语种目录：输入窗口与设置页共用；
/// deeplCode 把 BCP-47 码折算成 DeepL 接受的 source_lang / target_lang
/// （源语种 ZH / EN / PT；目标语种 ZH-HANS、EN-US、PT-BR，其余取前两位大写）。
enum TranslateLanguage: String, CaseIterable, Identifiable {
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case en = "en"
    case ja = "ja"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case es = "es"
    case it = "it"
    case pt = "pt"
    case ru = "ru"
    case ar = "ar"
    case th = "th"
    case vi = "vi"

    var id: String { rawValue }

    var nativeName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .fr: return "Français"
        case .de: return "Deutsch"
        case .es: return "Español"
        case .it: return "Italiano"
        case .pt: return "Português"
        case .ru: return "Русский"
        case .ar: return "العربية"
        case .th: return "ไทย"
        case .vi: return "Tiếng Việt"
        }
    }

    /// DeepL 语种码。源语种**不接受地区变体**（EN-US / PT-BR 会被 400 拒绝，
    /// 只能是 EN / PT / ZH）；目标语种则要给具体变体（EN-US、ZH-HANT）。
    /// 此前源 / 目标共用一个映射，英文原文带 source_lang=EN-US 发出去必被拒
    static func deeplCode(for code: String, isSource: Bool) -> String {
        let lower = code.lowercased()
        if isSource {
            switch lower {
            case "zh", "zh-hans", "zh-hant": return "ZH"
            case "en", "en-us", "en-gb": return "EN"
            case "pt", "pt-br", "pt-pt": return "PT"
            default: break
            }
        } else {
            switch lower {
            case "zh", "zh-hans": return "ZH-HANS"
            case "zh-hant": return "ZH-HANT"
            case "en": return "EN-US"
            case "pt": return "PT-BR"
            default: break
            }
        }
        let prefix = String(lower.prefix(2)).uppercased()
        return prefix.isEmpty ? "EN-US" : prefix
    }

    /// 展示名：目录优先，未收录的语种退回系统本地化名
    static func displayName(forCode code: String) -> String? {
        if let match = TranslateLanguage(rawValue: code) { return match.nativeName }
        return Locale.current.localizedString(forLanguageCode: code)
    }
}

// MARK: - 面板尺寸常量（控制器测高与视图共用，文件内可见）

private enum PanelMetrics {
    /// 无阴影余量：阴影交给宿主 NSPanel 的系统窗口阴影绘制在窗口外，
    /// 视图四周不再留透明边（用户明确要求"透明边框去掉"）。
    static let outerMargin: CGFloat = 0
    /// 面板主体宽（即窗口宽，内容实际宽度）
    static let materialWidth: CGFloat = 500
    static let width: CGFloat = materialWidth
    /// 无结果时窗口高度 = 实际内容（头 28 + 输入 126 + 提示行 29 + 上下
    /// padding 16 ≈ 205，主题按钮行高比原 small 高 ~3pt）+ 缓冲
    /// （2026-12-05 面板加大：宽 500 / 输入 116 / 正文 15）
    static let baseHeight: CGFloat = 206
    /// 结果区除正文外的固定开销 = 结果包裹 12 + 分隔线 1 + 区内上边距 10 +
    /// 标题行 16 + 两处间距 16 + 动作行 16 ≈ 71，留 ~2pt 缓冲。此前 82 多算
    /// 约 11pt，叠加 baseHeight 的误差，「复制」行下方累计空出 22pt（用户两次反馈）。
    static let resultChrome: CGFloat = 73
    static let resultMin: CGFloat = 72
    static let resultMax: CGFloat = 400
    /// 结果区正文可用宽度（视图侧 = 主体宽 - 面板左右边距 16×2 - 结果块内边距 20）
    static let resultTextWidth: CGFloat = materialWidth - 16 * 2 - 20
    /// 失败态内的固定开销：提示文案与「重试」按钮之间的间距 + small
    /// 按钮高（宁可略高：矮了会把按钮裁掉一角）
    static let failureButtonChrome: CGFloat = DS.Space.s2 + 26
    /// 失败态提示是 Label（图标 + 文字），图标与间隔占掉的水平宽度
    static let failureIconWidth: CGFloat = 28
    /// 降级提示行（caption2 Label）行高 + 与正文间距
    static let fallbackNoteHeight: CGFloat = 22
    /// 多引擎对比：结果区的上限（整块内部滚动）；单块正文封顶 200
    static let compareMax: CGFloat = 560
    static let compareBlockMax: CGFloat = 220
    /// 对比块正文可用宽度（块内边距 8×2）
    static let compareTextWidth: CGFloat = materialWidth - 16 * 2 - 8 * 2
    /// 对比态的结果区固定开销：标题行 + 分隔线 + 上下边距（没有底部动作行）
    static let compareChrome: CGFloat = resultChrome - 16 - DS.Space.s2
}

// MARK: - 视图模型

/// 输入翻译视图模型：引擎链 LLM → DeepL → 系统翻译，
/// 目标语种可指定（"" = 智能推断），检测到的源语种供回译交换。
@MainActor
final class TranslateInputViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// 截图翻译：选区确认后 OCR 可能耗时数秒（Vision 冷启动），先给出反馈
        case recognizing
        case translating
        case done
        case failed(String)
    }

    /// 多引擎对比里的一个引擎的结果
    struct CompareItem: Identifiable, Equatable {
        enum State: Equatable {
            case pending
            case done(String)
            case failed(String)
        }
        let engineIndex: Int
        var state: State
        var id: Int { engineIndex }
    }

    @Published var inputText = "" { didSet { scheduleDetect() } }
    @Published var detectedLanguage: String?
    /// 用户手动指定的源语种（nil = 自动识别）。自动识别偶尔不准
    /// （如 test 被识别成法语），允许在头部点开后纠正。
    @Published var sourceCode: String? = nil {
        didSet {
            if let sourceCode {
                detectedLanguage = sourceCode
                if !sourceText.isEmpty { translate() }
            } else {
                scheduleDetect()
            }
        }
    }
    @Published var sourceText = ""
    @Published var resultText = ""
    @Published var phase: Phase = .idle
    /// 用户首选的起始引擎（可在翻译前切换）。翻译失败时从此引擎向后降级。
    /// 持久化到 UserDefaults：下次打开保持上次选择（用户要求）。
    @Published var engineIndex = 0 {
        didSet { UserDefaults.standard.set(engineIndex, forKey: "translate.engineIndex") }
    }
    /// 实际完成翻译的引擎下标（降级后 ≠ engineIndex），结果区显示用
    @Published var servedEngineIndex = 0
    /// 因首选引擎不可用而自动降级时的提示（如「AI 翻译未配置，已切换到 DeepL」）
    @Published var fallbackNote: String?
    /// 结果区正文高度（控制器测量后写入，视图按此定高）
    @Published var resultHeight: CGFloat = PanelMetrics.resultMin
    /// 每次唤起 +1，驱动视图重新聚焦输入框
    @Published var focusToken = 0

    @Published var pinned = false {
        didSet { UserDefaults.standard.set(pinned, forKey: "translate.input.pinned") }
    }

    /// 目标语种：与设置的"锁定目标语言"同一存储（"" = 智能推断），
    /// 划词/截图翻译与本窗口保持一致
    @Published var targetCode = "" {
        didSet {
            UserDefaults.standard.set(targetCode, forKey: "translate.lockedTarget")
            // 换目标语言：已有原文则立即按新目标重译（Bob 同款）
            if !sourceText.isEmpty { submit() }
        }
    }

    /// 多引擎对比：所有可用引擎同时翻、结果上下排列（持久化，用户的选择）
    @Published var compareMode = false {
        didSet { UserDefaults.standard.set(compareMode, forKey: "translate.compareMode") }
    }
    @Published private(set) var compareItems: [CompareItem] = []
    /// 是否处在对比展示（开了开关且这次确实有 ≥2 个引擎参与）
    var isComparing: Bool { !compareItems.isEmpty }

    /// 切换对比模式：已有原文就立刻按新方式重翻，不用再点一次
    func setCompareMode(_ on: Bool) {
        guard on != compareMode else { return }
        compareMode = on
        if !sourceText.isEmpty { translate() }
    }

    /// 结果区标题：标准翻译是「译文」；设置里的预设是润色 / 纠错时，结果不是
    /// 译文——此前一律写「译文」，面板里完全看不出当前是哪种模式
    @Published private(set) var resultTitle = "译文"

    /// 全部失败后要不要给「打开设置」按钮：有引擎是因为没配 Key / Key 被拒 /
    /// 地址不对才失败的
    @Published private(set) var failureOpensSettings = false

    /// 请求代次：取消或发起新翻译 +1，旧请求迟到的结果一律丢弃
    private var requestID = 0

    /// 回译这一次请求专用的目标语种。不动「锁定目标语言」这个持久设置——
    /// 此前回译直接把 targetCode 改成源语种并落盘，回译一次之后智能模式就
    /// 永久变成了固定「英语」，之后的英文原文全被拿去英译英
    @Published private(set) var swapTarget: String?

    private var detectTask: Task<Void, Never>?
    private var task: Task<Void, Never>?

    /// 引擎链：LLM → DeepL → 苹果系统翻译（离线兜底）
    private let engines: [TranslationService] = [
        LLMTranslationService(),
        DeepLTranslationService(),
        AppleTranslationService(),
    ]

    init() {
        pinned = UserDefaults.standard.bool(forKey: "translate.input.pinned")
        targetCode = UserDefaults.standard.string(forKey: "translate.lockedTarget") ?? ""
        let savedEngine = UserDefaults.standard.integer(forKey: "translate.engineIndex")
        engineIndex = (0..<3).contains(savedEngine) ? savedEngine : 0
        compareMode = UserDefaults.standard.bool(forKey: "translate.compareMode")
    }

    func engineName(_ index: Int) -> String {
        engines.indices.contains(index) ? engines[index].name : ""
    }

    /// 首选引擎（翻译前下拉展示/切换用）
    var currentEngineName: String {
        guard engines.indices.contains(engineIndex) else { return "" }
        return engines[engineIndex].name
    }

    /// 引擎下拉选项（翻译前即可切换）
    var engineOptions: [(index: Int, name: String)] {
        engines.enumerated().map { (index: $0.offset, name: $0.element.name) }
    }

    /// 实际完成翻译的引擎（降级后 ≠ 首选，结果区展示用）
    var servedEngineName: String {
        guard engines.indices.contains(servedEngineIndex) else { return "" }
        return engines[servedEngineIndex].name
    }

    /// 本次请求实际用的目标语种：回译期间是回译目标，其余跟随锁定 / 智能推断
    var effectiveTarget: String {
        if let swapTarget {
            return swapTarget
        }
        return targetCode.isEmpty ? LanguageGuesser.targetLanguage(for: sourceText) : targetCode
    }

    /// 头部目标语种芯片展示的语种（回译期间跟着请求走，和结果对得上）
    var displayTargetCode: String { swapTarget ?? targetCode }

    var canSubmit: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSwap: Bool { phase == .done && !resultText.isEmpty }

    var detectedDisplayName: String? {
        detectedLanguage.flatMap(TranslateLanguage.displayName(forCode:))
    }

    // MARK: 翻译

    func submit() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sourceText = trimmed
        // 用户发起的新翻译不再是回译
        swapTarget = nil
        // 用户手动指定源语种时以手动值为准，不再被自动检测覆盖
        if sourceCode == nil {
            detectedLanguage = LanguageGuesser.detect(trimmed)
        }
        translate()
    }

    /// 回译专用提交：目标语种只对这一次请求生效
    private func submitBackTranslation(to target: String) {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sourceText = trimmed
        swapTarget = target
        detectedLanguage = LanguageGuesser.detect(trimmed)
        translate()
    }

    /// 翻译入口：对比模式下让所有可用引擎同时翻；否则从首选引擎起逐个降级。
    /// 降级只改局部变量，不覆盖用户的 engineIndex 偏好——下次仍从用户选的引擎开始。
    private func translate() {
        cancel()
        fallbackNote = nil
        failureOpensSettings = false
        compareItems = []
        let text = sourceText
        let target = effectiveTarget
        let detected = detectedLanguage
        let manualSource = sourceCode
        let start = engines.indices.contains(engineIndex) ? engineIndex : 0
        let chain = engines
        let request = requestID
        let compare = compareMode
        // 开始前就把展示的引擎对齐到本次起始引擎：翻译中/全部失败时
        // 也不会停留在上一次成功用的引擎（此前切换后标签停在「AI 翻译」）
        servedEngineIndex = start
        phase = .translating
        task = Task { [weak self] in
            guard let self else { return }
            if compare {
                var participants: [Int] = []
                for index in self.compareOrder(from: start) where await chain[index].isAvailable(from: detected, to: target) {
                    participants.append(index)
                }
                // 只有一个引擎可用：对比没有意义，走单引擎链（界面也和平时一样）
                if participants.count >= 2 {
                    await self.translateComparing(participants, chain: chain, text: text, target: target,
                                                  detected: detected, manualSource: manualSource, request: request)
                    return
                }
            }
            await self.translateChain(from: start, chain: chain, text: text, target: target,
                                      detected: detected, manualSource: manualSource, request: request)
        }
    }

    /// 降级顺序：首选引擎 → 其余按默认顺序（AI 翻译 → DeepL → 系统翻译）。
    /// 此前只往后走：首选 DeepL 失败不会试 AI 翻译。首选是系统翻译时仍然不往
    /// 云端降级——首选本地引擎通常是为了不把文本发出去
    private func fallbackOrder(from start: Int) -> [Int] {
        let others = (0..<engines.count).filter { $0 != start }
        if engines[start] is AppleTranslationService {
            return [start]
        }
        return [start] + others
    }

    /// 对比顺序：首选在前，其余按默认顺序
    private func compareOrder(from start: Int) -> [Int] {
        [start] + (0..<engines.count).filter { $0 != start }
    }

    /// 从首选引擎开始逐个尝试，第一个成功的胜出
    private func translateChain(
        from start: Int, chain: [TranslationService], text: String, target: String,
        detected: String?, manualSource: String?, request: Int
    ) async {
        var failures: [(name: String, message: String)] = []
        var opensSettings = false
        for index in fallbackOrder(from: start) {
            if Task.isCancelled || request != requestID { return }
            let engine = chain[index]
            let title = (engine as? LLMTranslationService)?.preset.title ?? "译文"
            do {
                // 源语种只在用户手动指定时告诉 LLM / DeepL——自动识别对短词
                // 不可靠（见 LanguageGuesser），这两家自己判得更准；系统翻译的
                // 命令式接口必须给源语种，才用识别值
                let source = engine is AppleTranslationService ? detected : manualSource
                // 每个引擎都套一层硬超时：系统翻译在语言包下载时框架
                // 可能长时间不回调 continuation，没有这层会永远挂在
                // 「翻译中」（用户实测）。超时按失败处理，继续降级。
                let result = try await Self.withTimeout(seconds: Self.engineTimeout) {
                    try await engine.translate(text: text, from: source, to: target)
                }
                if Task.isCancelled || request != requestID { return }
                resultText = result
                resultTitle = title
                servedEngineIndex = index
                phase = .done
                // 首选引擎没成功 → 提示已自动降级（尤其 AI 未配置时）
                if index != start {
                    fallbackNote = "\(chain[start].name)不可用，已自动切换到 \(engine.name)"
                }
                TranslateStore.shared.insert(
                    source: text, result: result,
                    engine: engine.id, from: detected, to: target
                )
                return
            } catch {
                failures.append((engine.name, error.localizedDescription))
                opensSettings = opensSettings || Self.isConfigurationFailure(error)
            }
        }
        if Task.isCancelled || request != requestID { return }
        failureOpensSettings = opensSettings
        phase = .failed(Self.failureMessage(failures))
    }

    /// 全部失败的说明：只试了一个引擎就用它自己的原因；试了多个就把每个的
    /// 原因列出来——只显示最后一个的话，首选引擎为什么失败（多半是 Key 的问题）看不到
    static func failureMessage(_ failures: [(name: String, message: String)]) -> String {
        guard !failures.isEmpty else { return "所有翻译引擎均不可用" }
        if failures.count == 1 {
            return failures[0].message
        }
        return failures.map { "\($0.name)：\($0.message)" }.joined(separator: "\n")
    }

    /// 多引擎对比：参与的引擎同时翻，谁先回来先显示；某个失败只标在它自己那一块
    private func translateComparing(
        _ participants: [Int], chain: [TranslationService], text: String, target: String,
        detected: String?, manualSource: String?, request: Int
    ) async {
        compareItems = participants.map { CompareItem(engineIndex: $0, state: .pending) }
        var opensSettings = false
        await withTaskGroup(of: (Int, Result<String, Error>).self) { group in
            for index in participants {
                let engine = chain[index]
                let source = engine is AppleTranslationService ? detected : manualSource
                group.addTask {
                    do {
                        let result = try await Self.withTimeout(seconds: Self.engineTimeout) {
                            try await engine.translate(text: text, from: source, to: target)
                        }
                        return (index, .success(result))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            for await (index, result) in group {
                if Task.isCancelled || request != requestID { continue }
                if case .failure(let error) = result, Self.isConfigurationFailure(error) {
                    opensSettings = true
                }
                recordCompare(index, result: result, chain: chain, text: text, target: target, detected: detected)
            }
        }
        if Task.isCancelled || request != requestID { return }
        finishComparing(opensSettings: opensSettings)
    }

    /// 一个引擎的结果到了：写进它那一块并入库
    private func recordCompare(
        _ index: Int, result: Result<String, Error>, chain: [TranslationService],
        text: String, target: String, detected: String?
    ) {
        switch result {
        case .success(let translated):
            if let position = compareItems.firstIndex(where: { $0.engineIndex == index }) {
                compareItems[position].state = .done(translated)
            }
            TranslateStore.shared.insert(
                source: text, result: translated,
                engine: chain[index].id, from: detected, to: target
            )
        case .failure(let error):
            if let position = compareItems.firstIndex(where: { $0.engineIndex == index }) {
                compareItems[position].state = .failed(error.localizedDescription)
            }
        }
    }

    /// 全部引擎都回来了：参与顺序里第一个成功的作为主结果（首选引擎排最前），
    /// 回译 / 朗读 / 复制都以它为准；全败则进失败态
    private func finishComparing(opensSettings: Bool) {
        let successes = compareItems.compactMap { item -> (engine: Int, text: String, title: String)? in
            guard case .done(let text) = item.state else { return nil }
            let title = (engines[item.engineIndex] as? LLMTranslationService)?.preset.title ?? "译文"
            return (item.engineIndex, text, title)
        }
        if let primary = successes.first {
            servedEngineIndex = primary.engine
            resultText = primary.text
            resultTitle = primary.title
            phase = .done
        } else {
            let message = compareItems.compactMap { item -> String? in
                if case .failed(let message) = item.state { return message }
                return nil
            }.first ?? "所有翻译引擎均不可用"
            failureOpensSettings = opensSettings
            phase = .failed(message)
        }
    }

    /// 失败是不是「设置没配好」：没填 Key、Key 被拒、地址不对——这类失败去设置页
    /// 才能解决，面板据此给出「打开设置」按钮
    static func isConfigurationFailure(_ error: Error) -> Bool {
        if let error = error as? TranslateError, case .notConfigured = error {
            return true
        }
        if let error = error as? LLMClient.LLMError {
            switch error {
            case .invalidBaseURL: return true
            case .httpError(let code, _): return [401, 403, 404].contains(code)
            case .invalidResponse: return false
            }
        }
        return false
    }

    /// 单次翻译引擎尝试的硬超时（秒）。与 UI 文案「30 秒」一致。
    private static let engineTimeout: Double = 30

    /// 给任意 async 工作套硬超时：胜出的一方返回结果，超时抛 .timeout。
    /// 用 task group 而非 Task.sleep + continuation，确保超时后工作被取消，
    /// 不泄漏挂起的 continuation（尤其系统翻译那种不回调的会话）。
    private static func withTimeout<T>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TranslateError.timeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw TranslateError.timeout
            }
            return result
        }
    }

    /// 切换首选引擎（翻译前下拉用）：立即按新引擎重译已有原文，与 Bob 一致。
    func selectEngine(_ index: Int) {
        guard engines.indices.contains(index), index != engineIndex else { return }
        engineIndex = index
        // 同步更新结果区展示的引擎：此前只等 translate 成功后才改，
        // 切换后到成功前（或新引擎失败时）标签一直停在旧引擎「AI 翻译」。
        servedEngineIndex = index
        fallbackNote = nil
        if !sourceText.isEmpty || !resultText.isEmpty { translate() }
    }

    func retry() {
        // 保留用户当前选的引擎重新走链（用户可能刚在设置里补了 Key）
        translate()
    }

    /// 回译：译文作为新输入，译回刚才的源语种。只影响这一次请求，
    /// 「锁定目标语言」保持用户设的样子
    func swap() {
        guard canSwap, let backTarget = detectedLanguage else { return }
        // 回译后输入变成译文，源语种应重新自动识别，清掉手动指定
        sourceCode = nil
        inputText = resultText
        submitBackTranslation(to: backTarget)
    }

    func cancel() {
        requestID += 1
        task?.cancel()
        task = nil
    }

    /// 用户主动取消：中断请求并把 UI 从"翻译中"收回（结果区隐藏）
    func cancelTranslation() {
        cancel()
        compareItems = []
        phase = .idle
    }

    // MARK: 截图识别

    /// 截图翻译：选区一确认就让面板进入「识别中」，OCR（Vision 冷启动可达
    /// 数秒）期间不再是一段毫无反馈的空白；识别完由模块调 show(withText:)
    func beginRecognition() {
        cancel()
        sourceCode = nil
        swapTarget = nil
        inputText = ""
        sourceText = ""
        resultText = ""
        fallbackNote = nil
        compareItems = []
        phase = .recognizing
    }

    var isRecognizing: Bool { phase == .recognizing }

    /// 识别结束（出结果 / 面板被收起 / 用户点了取消）。之后再到的识别结果作废
    func endRecognition() {
        if phase == .recognizing {
            phase = .idle
        }
    }

    // MARK: 检测

    private func scheduleDetect() {
        detectTask?.cancel()
        // 用户手动指定源语种时不被自动检测覆盖（自动识别偶尔不准）
        if sourceCode != nil { return }
        let text = inputText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            detectedLanguage = nil
            return
        }
        detectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let detected = LanguageGuesser.detect(text)
            await MainActor.run { self?.detectedLanguage = detected }
        }
    }

    func requestFocus() {
        focusToken &+= 1
    }

    // MARK: 动作

    func copyResult() {
        copy(resultText)
    }

    func copy(_ text: String) {
        guard !text.isEmpty else { return }
        // 用户主动点「复制」：和截图取词的拷贝一样走入史通道（内容是用户
        // 想要的，理应能在剪贴板历史里再找到），来源记 iMac
        ClipboardMonitor.shared.performUserCopy {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
    }

    var canSpeakSource: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - TTS

    private static let synthesizer = AVSpeechSynthesizer()

    /// 朗读译文
    func speakResult() {
        guard !resultText.isEmpty else { return }
        speak(resultText, language: effectiveTarget)
    }

    /// 朗读原文（输入框里的当前内容），语音按识别到的源语种
    func speakSource() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        speak(text, language: detectedLanguage)
    }

    func speak(_ text: String, language: String?) {
        guard !text.isEmpty else { return }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = language.flatMap { AVSpeechSynthesisVoice(language: $0) }
        Self.synthesizer.stopSpeaking(at: .immediate)
        Self.synthesizer.speak(utterance)
    }
}

// MARK: - 面板

/// borderless 窗口默认 canBecomeKey == false，makeKeyAndOrderFront 会
/// 静默失败、编辑器永远收不到键盘（截图 EditorWindow 同款 override）。
/// 不激活 app（macshot 模式）：成为 key 拿键盘即可，无前台焦点战。
final class TranslateInputPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - 控制器

/// 输入翻译窗口控制器：
/// - 无边框悬浮玻璃面板（与翻译结果弹窗同一视觉语言）
/// - 失焦（点击其他位置/⌘Tab）自动隐藏，钉住后常驻
/// - 结果出现时窗口沿顶边自动长高，超过上限后结果区内滚动
@MainActor
final class TranslateInputController: NSObject, NSWindowDelegate {
    static let shared = TranslateInputController()

    let viewModel = TranslateInputViewModel()

    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var cancellables: Set<AnyCancellable> = []
    private var measuredResultHeight: CGFloat = PanelMetrics.resultMin
    /// 失败态实测高度（写死值会把「重试」按钮挤出可视区）
    private var measuredFailureHeight: CGFloat = PanelMetrics.resultMin

    private override init() {
        super.init()
    }

    // MARK: 对外

    var isVisible: Bool { panel?.isVisible == true }

    /// 热键：可见 → 隐藏；不可见 → 唤起
    func toggle() {
        isVisible ? hide() : show()
    }

    /// 截图翻译：选区确认后先以「识别中」亮出面板，OCR 回来再走 show(withText:)
    func showRecognizing() {
        viewModel.beginRecognition()
        show()
    }

    /// 划词/截图 OCR/历史重查共用入口：文本自动进输入框并立即翻译
    /// （原文随手可改、回车重翻，复制/朗读/换引擎齐全）
    func show(withText text: String) {
        // 外部来的新文本：清掉上一次手动指定的源语种，否则下一段别的语种的
        // 文本会被按旧语种硬翻
        viewModel.sourceCode = nil
        viewModel.inputText = text
        viewModel.submit()
        show()
    }

    func show() {
        // 收起动画尾部那一拍的 orderOut 作废：隐藏后 0.1s 内再呼出（连按热键）
        // 时，它会把刚显示的面板又摘掉
        hideToken = UUID()
        ensurePanel()
        guard let panel else { return }
        // 每次呼出都重算落点：跟鼠标所在屏（创建时那一次定位只在首次生效）
        placeDefault()
        panel.alphaValue = 0
        // 不 NSApp.activate（新系统对后台 app 抢焦点不可靠，且会引发
        // 焦点战）：nonactivating panel 成为 key 即可接收键盘
        panel.makeKeyAndOrderFront(nil)
        // 淡入之外叠一层弹性缩放（全 app 共用的出场配方）
        DS.Motion.popIn(layer: panel.contentView?.layer)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        viewModel.requestFocus()
    }

    func hide() {
        viewModel.cancel()
        // 识别中途收起面板 = 用户不要这次识别了，迟到的 OCR 结果不再弹回来
        viewModel.endRecognition()
        guard let panel else { return }
        let token = UUID()
        hideToken = token
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { [weak self] in
            guard let self, self.hideToken == token else { return }
            panel.orderOut(nil)
        }
    }

    /// 标识最近一次 show / hide：hide 的延迟 orderOut 只在自己仍是最后一次
    /// 操作时才执行
    private var hideToken = UUID()

    // MARK: 面板搭建

    private func ensurePanel() {
        guard panel == nil else { return }
        let panel = TranslateInputPanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelMetrics.baseHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // 用系统窗口阴影：NSPanel 按窗口形状在窗口外绘制，不被无边框
        // 窗口矩形裁剪，因此视图无需留透明余量（outerMargin = 0）。
        // 视图侧改用 panelChrome(.host) 不自绘阴影，避免双层叠加。
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        let hosting = NSHostingView(
            rootView: TranslateInputPanelView(
                viewModel: viewModel,
                onClose: { [weak self] in self?.hide() },
                onDragEnded: { [weak self] frame in self?.rememberPosition(frame) }
            )
        )
        // 出场弹性缩放作用在内容视图的 layer 上（与底部抽屉同一做法）
        hosting.wantsLayer = true
        panel.contentView = hosting
        self.panel = panel
        placeDefault()
        installKeyMonitor()
        observeViewModel()
        // ⌘, 直达翻译设置（与剪贴板 / 启动台 / 终端面板一致）：没配 Key 时
        // 不用自己翻设置
        ModuleSettingsShortcut.install(for: panel, moduleID: "translate")
    }

    // MARK: 位置

    /// 老版本的全局位置键（只有一份、不分屏幕）。仍兼容读取：它落在哪块屏上
    /// 就归哪块屏，并迁到按屏存的键
    private static let positionKey = "translate.input.position"

    /// 按屏存的位置键：后缀是屏幕的全局 frame（重连 / 分辨率变了自然失效）。
    /// 每块屏幕各记各的——在这块屏拖到哪儿，下次还在这块屏出现时就在那儿
    private static func screenPositionKey(for screen: NSScreen) -> String {
        let frame = screen.frame
        return "\(positionKey).\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
    }

    /// 记住面板左上角（结果区长高是向下长的，左上角才是用户摆的那个点），
    /// 记在面板所在的那块屏幕名下
    private func rememberPosition(_ frame: NSRect) {
        let anchor = NSPoint(x: frame.minX + 1, y: frame.maxY - 1)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(anchor, $0.frame, false) })
                ?? ScreenPicker.preferred() else { return }
        UserDefaults.standard.set("\(Int(frame.minX)),\(Int(frame.maxY))", forKey: Self.screenPositionKey(for: screen))
    }

    /// 记住的位置还落在给定可视区里才沿用（至少露出 120×60——别只留
    /// 一个角在屏上；外接屏拔了 / 分辨率变了就回默认位）
    static func restoredOrigin(x: CGFloat, top: CGFloat, size: NSSize, visibleFrames: [NSRect]) -> NSPoint? {
        let frame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        for visible in visibleFrames {
            let overlap = frame.intersection(visible)
            if overlap.width >= 120 && overlap.height >= 60 {
                return frame.origin
            }
        }
        return nil
    }

    private static func rememberedOrigin(_ text: String, on visible: NSRect, size: NSSize) -> NSPoint? {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        return restoredOrigin(x: parts[0], top: parts[1], size: size, visibleFrames: [visible])
    }

    /// 每次呼出都落到**鼠标所在屏**（与启动台 / 剪贴板同一套选屏逻辑）：多屏下
    /// 人在哪块屏干活，面板就出现在哪块屏。此前只在创建面板时定位一次，且只
    /// 要有「上次拖过的位置」就无条件恢复——面板永远停在第一次 / 拖过的那块屏
    ///（用户反馈：启动台和剪贴板跟屏，只有翻译不跟）
    private func placeDefault() {
        guard let panel else { return }
        let size = panel.frame.size
        guard let screen = ScreenPicker.preferred() ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        if let origin = rememberedOrigin(on: screen, visible: visible, size: size) {
            panel.setFrameOrigin(origin)
            return
        }
        panel.setFrameOrigin(Self.defaultOrigin(in: visible, size: size))
    }

    /// 这块屏幕上上次的位置：优先读按屏存的键；老版本的全局位置落在哪块屏上
    /// 就归哪块屏
    private func rememberedOrigin(on screen: NSScreen, visible: NSRect, size: NSSize) -> NSPoint? {
        let defaults = UserDefaults.standard
        if let text = defaults.string(forKey: Self.screenPositionKey(for: screen)),
           let origin = Self.rememberedOrigin(text, on: visible, size: size) {
            return origin
        }
        if let text = defaults.string(forKey: Self.positionKey),
           let origin = Self.rememberedOrigin(text, on: visible, size: size) {
            // 迁到按屏存的键，之后每块屏各记各的
            defaults.set(text, forKey: Self.screenPositionKey(for: screen))
            return origin
        }
        return nil
    }

    /// 首选屏幕顶部居中（Bob 唤起位），并保证整块面板落在可视区内——结果区
    /// 很高 / 屏幕矮时不探底，左右各留 12pt
    static func defaultOrigin(in visible: NSRect, size: NSSize) -> NSPoint {
        let x = min(
            max(visible.midX - size.width / 2, visible.minX + 12),
            max(visible.minX + 12, visible.maxX - size.width - 12)
        )
        let y = max(visible.maxY - size.height - 48, visible.minY + 12)
        return NSPoint(x: x, y: y)
    }

    // MARK: 键盘

    /// ⏎ 翻译 / ⇧⏎ 换行 / esc 隐藏。
    /// 输入法组词中的 ⏎ 必须放行（提交候选词），否则中文无法上屏。
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel else { return event }
            switch event.keyCode {
            case 53: // esc
                self.hide()
                return nil
            case 36: // return
                let composing = (panel.firstResponder as? NSTextView)?.hasMarkedText() == true
                if composing || event.modifierFlags.contains(.shift) { return event }
                self.viewModel.submit()
                return nil
            default:
                return event
            }
        }
    }

    // MARK: 失焦隐藏（钉住除外）

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let panel = self.panel,
                  panel.isVisible, !self.viewModel.pinned else { return }
            self.hide()
        }
    }

    // MARK: 自适应高度

    private func observeViewModel() {
        viewModel.$resultText
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: true) }
            .store(in: &cancellables)
        viewModel.$phase
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: true) }
            .store(in: &cancellables)
        viewModel.$fallbackNote
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: true) }
            .store(in: &cancellables)
        // 对比模式：每个引擎的结果到了都会改变总高度
        viewModel.$compareItems
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.relayout(animated: true) }
            .store(in: &cancellables)
    }

    private func relayout(animated: Bool) {
        guard let panel else { return }
        let total = totalHeight()
        let current = panel.frame
        guard abs(current.height - total) > 0.6 else { return }
        var frame = current
        frame.origin.y = current.maxY - total // 顶边固定，向下生长
        frame.size.height = total
        // 长高后出了屏幕可视区（面板被拖到屏幕下方时）：贴回可视区。
        // 否则「复制 / 朗读」那一行掉到屏幕外，点也点不到
        if let visible = panel.screen?.visibleFrame {
            if frame.maxY > visible.maxY {
                frame.origin.y = visible.maxY - frame.height
            }
            if frame.minY < visible.minY {
                frame.origin.y = visible.minY
            }
        }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.allowsImplicitAnimation = true
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func totalHeight() -> CGFloat {
        guard let panel else { return PanelMetrics.baseHeight }
        guard viewModel.phase != .idle else { return PanelMetrics.baseHeight }
        // 对比展示（翻译中 / 完成 / 全败都一样）：每个引擎一块，块多块高都整块内部滚动
        if viewModel.isComparing {
            measureCompare()
            // 全败且是设置问题：列表下面多一个「打开设置」按钮
            var extra: CGFloat = 0
            if case .failed = viewModel.phase, viewModel.failureOpensSettings {
                extra = PanelMetrics.failureButtonChrome
            }
            return PanelMetrics.baseHeight + PanelMetrics.compareChrome + measuredResultHeight + extra
        }
        switch viewModel.phase {
        case .recognizing:
            return max(panel.frame.height, PanelMetrics.baseHeight + PanelMetrics.resultChrome + PanelMetrics.resultMin)
        case .failed(let message):
            // 按文案实测：错误提示换行成两行时，原先写死的 +64 装不下
            // 提示 + 「重试」按钮，按钮被挤出可视区
            measureFailure(message)
            return PanelMetrics.baseHeight + PanelMetrics.resultChrome + measuredFailureHeight
        case .translating:
            // 保持现高度，只保底到"结果区最小"结构，避免跳变
            return max(panel.frame.height, PanelMetrics.baseHeight + PanelMetrics.resultChrome + PanelMetrics.resultMin)
        default:
            measureResult()
            let note = viewModel.fallbackNote == nil ? 0 : PanelMetrics.fallbackNoteHeight
            return PanelMetrics.baseHeight + PanelMetrics.resultChrome + measuredResultHeight + note
        }
    }

    /// 失败态文字高度（.callout ≈ 13pt），夹在 [72, 400]
    private func measureFailure(_ message: String) {
        let width = PanelMetrics.resultTextWidth - PanelMetrics.failureIconWidth
        let height = ceil(Self.textHeight(message, width: width, size: 13))
        let total = height + PanelMetrics.failureButtonChrome
        measuredFailureHeight = min(max(total, PanelMetrics.resultMin), PanelMetrics.resultMax)
    }

    private static func textHeight(_ text: String, width: CGFloat, size: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size)]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        return rect.height
    }

    /// 用 NSAttributedString 量正文自然高度（SwiftUI Text 同为系统 15pt），
    /// 夹在 [72, 400]：短译文也给足阅读区（72），长文 400 后内部滚动
    private func measureResult() {
        let width = PanelMetrics.resultTextWidth
        let measured = ceil(Self.textHeight(viewModel.resultText, width: width, size: 15))
        measuredResultHeight = min(max(measured + 6, PanelMetrics.resultMin), PanelMetrics.resultMax)
        viewModel.resultHeight = measuredResultHeight
    }

    /// 对比模式：各块高度之和，封顶后整个结果区内部滚动
    private func measureCompare() {
        var total: CGFloat = 0
        for item in viewModel.compareItems {
            total += (total > 0 ? DS.Space.s3 : 0) + Self.compareBlockHeight(item)
        }
        measuredResultHeight = max(min(total, PanelMetrics.compareMax), PanelMetrics.resultMin)
        viewModel.resultHeight = measuredResultHeight
    }

    /// 一个对比块的高度：标题行 16 + 间距 6 + 正文（单块正文封顶 200）
    static func compareBlockHeight(_ item: TranslateInputViewModel.CompareItem) -> CGFloat {
        let captionRow: CGFloat = 16
        switch item.state {
        case .pending:
            return captionRow + 6 + 28
        case .failed(let message):
            let height = ceil(textHeight(message, width: PanelMetrics.compareTextWidth - PanelMetrics.failureIconWidth, size: 13))
            return captionRow + 6 + height
        case .done(let text):
            let height = ceil(textHeight(text, width: PanelMetrics.compareTextWidth, size: 15)) + 16
            return captionRow + 6 + min(height, PanelMetrics.compareBlockMax)
        }
    }
}

// MARK: - 视图

/// Bob 式输入翻译面板：头部语种行（识别 → 目标 ⇄ + 钉住）、
/// 输入区、提示行、结果区（引擎行 + 译文 + 复制/朗读）。
struct TranslateInputPanelView: View {
    @ObservedObject var viewModel: TranslateInputViewModel
    let onClose: () -> Void
    /// 用户拖完面板（控制器据此记住位置，下次启动沿用）
    var onDragEnded: ((NSRect) -> Void)? = nil

    var body: some View {
        // 外壳先注入 themedPanel，内层 Content 才读得到正确的 .translate 调色板与深浅色；
        // 写在同一个 struct 上会读到 defaultValue（.launcher + 浅色），深色下输入框变惨白
        TranslateInputPanelContent(viewModel: viewModel, onClose: onClose, onDragEnded: onDragEnded)
            // 主题外壳：墨纸底 + 紫罗兰模块色晕 + 发光描边。阴影交给宿主 NSPanel
            //（.host 不自绘），四周零透明余量
            .themedPanel(.translate, chrome: .host)
    }
}

private struct TranslateInputPanelContent: View {
    @ObservedObject var viewModel: TranslateInputViewModel
    let onClose: () -> Void
    var onDragEnded: ((NSRect) -> Void)? = nil

    @FocusState private var inputFocused: Bool
    /// 面板根（themedPanel）注入的调色板
    @Environment(\.appPalette) private var palette
    /// 动效「生动」档（系统「减弱动态效果」或设置选了精简时为 false）
    @Environment(\.dsExpressive) private var expressive
    /// 回译箭头的翻转计数（每点一次 +180°）
    @State private var swapFlip = 0

    // 面板拖动：isMovableByWindowBackground 在 NSHostingView 下不生效
    //（SwiftUI 吃掉鼠标事件），头部整条作为拖拽把手
    @State private var dragWindowOrigin: CGPoint?
    @State private var dragMouseOrigin: CGPoint?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            inputSection
                .padding(.top, 10)
            hintRow
                .padding(.top, 8)
            if viewModel.phase != .idle {
                VStack(spacing: 0) {
                    themeDivider
                    resultSection
                        .padding(.top, 10)
                }
                .padding(.top, 12)
                // 结果区出现/消失与窗口高度动画（0.16s）同步：
                // 插入时随窗口向下推 + 淡入，收回时只淡出（不再往上抽，
                // 否则会和收拢中的窗口顶边打架）
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .move(edge: .top)),
                    removal: .opacity
                ))
            }
        }
        // 水平 16pt；顶部 12pt；底部收至 4pt——「复制/朗读」行到面板
        // 下边缘的空白此前过大（用户反馈两次），系统阴影由宿主绘制不占内边距
        .padding(.horizontal, DS.Space.s4)
        .padding(.top, DS.Space.s3)
        .padding(.bottom, DS.Space.s1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // 整窗空白区可拖：手势挂在根上，AppKit 控件（输入框/语种菜单/
        // 按钮/结果滚动区）自己消费鼠标事件，拖拽只落在空白处——
        // 顶部与四周余量、头部空白、标签行都能拖
        .contentShape(Rectangle())
        .gesture(panelDrag)
        // 结果区的出现/消失折叠过渡；开启「减弱动态效果」后自动降级为直接切换
        .dsAnimate(.easeOut(duration: 0.16), value: viewModel.phase)
        .onAppear { inputFocused = true }
        .onChange(of: viewModel.focusToken) { _, _ in inputFocused = true }
    }

    /// 主题分隔线：发丝线色取自调色板
    private var themeDivider: some View {
        Rectangle().fill(palette.divider).frame(height: 1)
    }

    // MARK: 面板拖动

    /// 位移用 NSEvent.mouseLocation 的屏幕坐标计算（免 SwiftUI/AppKit
    /// y 轴翻转换算）。拖完把最终 frame 交给控制器记住
    private var panelDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { _ in
                guard let window = NSApp.windows.first(where: { $0 is TranslateInputPanel }),
                      window.isVisible else { return }
                let mouse = NSEvent.mouseLocation
                if dragWindowOrigin == nil {
                    dragWindowOrigin = window.frame.origin
                    dragMouseOrigin = mouse
                }
                guard let windowOrigin = dragWindowOrigin, let mouseOrigin = dragMouseOrigin else { return }
                window.setFrameOrigin(
                    NSPoint(
                        x: windowOrigin.x + mouse.x - mouseOrigin.x,
                        y: windowOrigin.y + mouse.y - mouseOrigin.y
                    )
                )
            }
            .onEnded { _ in
                dragWindowOrigin = nil
                dragMouseOrigin = nil
                if let window = NSApp.windows.first(where: { $0 is TranslateInputPanel }) {
                    onDragEnded?(window.frame)
                }
            }
    }

    // MARK: 头部：识别 → 目标 ⇄ … 📌 ✕

    private var header: some View {
        HStack(spacing: DS.Space.s2) {
            Image(systemName: "character.book.closed")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.accent)

            sourceChip

            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)

            targetMenu

            Button {
                swapFlip += 1
                viewModel.swap()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 10, weight: .semibold))
                    // 回译 = 语种对调：箭头每点一次翻半圈
                    .rotationEffect(.degrees(Double(swapFlip) * 180))
            }
            .buttonStyle(DSPressButtonStyle())
            .animation(expressive ? DS.Motion.lively : nil, value: swapFlip)
            .foregroundStyle(viewModel.canSwap ? Color.primary : Color(nsColor: .tertiaryLabelColor))
            .disabled(!viewModel.canSwap)
            .help("回译：译文作为新输入，目标切换为源语种")

            Button {
                viewModel.setCompareMode(!viewModel.compareMode)
            } label: {
                Image(systemName: "square.split.2x1")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(DSPressButtonStyle())
            .foregroundStyle(viewModel.compareMode ? palette.accent : .secondary)
            .help(viewModel.compareMode
                  ? "多引擎对比已开：所有可用引擎同时翻译、结果上下排列（点击关闭）"
                  : "多引擎对比：所有可用引擎同时翻译、结果上下排列")

            Spacer(minLength: DS.Space.s2)

            Button {
                viewModel.pinned.toggle()
            } label: {
                Image(systemName: viewModel.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(viewModel.pinned ? palette.accent : .secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: expressive && viewModel.pinned)
            }
            .buttonStyle(DSPressButtonStyle())
            .help(viewModel.pinned ? "已钉住：点击其他位置不隐藏" : "钉住后点击其他位置不隐藏")

            Button {
                // 关闭按钮收面板 = 这轮用完了：钉住态一并复位，否则下次呼出还
                // 钉着、点别处不收（用户反馈）
                viewModel.pinned = false
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(DSPressButtonStyle())
            .help("关闭 (esc)")
        }
        .frame(height: 28)
    }

    // 源/目标/引擎三处下拉统一走 TranslateDropdown：同一套浅色胶囊 +
    // 细描边 + 文字 + 箭头 + 悬停提亮，避免此前一处实心、一处纯文字的杂乱。

    private var sourceChip: some View {
        // 源语种可手动指定：自动识别偶有偏差（如 test 被识别成法语），
        // 点开选「自动识别」或具体语言即可纠正，并重译已有原文。
        TranslateDropdown(title: viewModel.detectedDisplayName ?? "自动识别",
                          help: "源语种：自动识别不准时可手动指定") {
            Button {
                viewModel.sourceCode = nil
            } label: {
                if viewModel.sourceCode == nil {
                    Label("自动识别", systemImage: "checkmark")
                } else {
                    Text("自动识别")
                }
            }
            Divider()
            ForEach(TranslateLanguage.allCases) { language in
                Button {
                    viewModel.sourceCode = language.rawValue
                } label: {
                    if viewModel.sourceCode == language.rawValue {
                        Label(language.nativeName, systemImage: "checkmark")
                    } else {
                        Text(language.nativeName)
                    }
                }
            }
        }
    }

    private var targetMenu: some View {
        TranslateDropdown(title: targetLabel,
                          help: "选择翻译目标语言（划词/截图翻译同步生效）") {
            Button {
                viewModel.targetCode = ""
            } label: {
                if viewModel.displayTargetCode.isEmpty {
                    Label("智能推断 · 中 ↔ 英", systemImage: "checkmark")
                } else {
                    Text("智能推断 · 中 ↔ 英")
                }
            }
            Divider()
            ForEach(TranslateLanguage.allCases) { language in
                Button {
                    viewModel.targetCode = language.rawValue
                } label: {
                    if viewModel.displayTargetCode == language.rawValue {
                        Label(language.nativeName, systemImage: "checkmark")
                    } else {
                        Text(language.nativeName)
                    }
                }
            }
        }
    }

    private var targetLabel: String {
        if viewModel.displayTargetCode.isEmpty { return "智能" }
        return TranslateLanguage.displayName(forCode: viewModel.displayTargetCode) ?? viewModel.displayTargetCode
    }

    // MARK: 输入区

    private var inputSection: some View {
        ZStack(alignment: .topTrailing) {
            // NSTextView 直包（SwiftUI TextEditor/TextField 都无法同时
            // 保证"从第一行顶格输入"+"占位符精确对齐"：前者内部 inset
            // 不可控，后者固定高度下内容垂直居中）。这里 lineFragment
            // Padding=0 + inset(10,10)，文字起点精确 = (10,10)，与占位
            // Text 的 padding(10) 逐像素对齐；文字天然顶格排版
            InputTextView(text: $viewModel.inputText, focused: $inputFocused)
                // 清空按钮浮右上角：文字避让由 NSTextView 内部的
                // exclusionPaths 处理（只首行绕开按钮区，其余行铺满整宽）。
                // 此前整列预留 26pt 右侧留白，每行文字到按钮都空一大块
                // （用户反馈）；scrollView 因此占满输入框宽，滚动条天然贴右缘
                .frame(height: 116)
                // 主题卡片：聚焦时描边转模块色，并带一圈同色光晕（投影画在
                // 背景形状上——NSTextView 内容加 shadow 会发虚）
                .background {
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .fill(palette.cardFill)
                        .shadow(
                            color: inputFocused ? palette.accent.opacity(0.25) : .black.opacity(palette.isDark ? 0.22 : 0.05),
                            radius: 7,
                            y: 2
                        )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
                        .strokeBorder(
                            inputFocused ? palette.accent.opacity(0.75) : palette.cardBorder,
                            lineWidth: inputFocused ? 1.5 : 1
                        )
                }
                // 占位符已移入 NSTextView 自身（见 PlaceholderTextView）：
                // 与真实文字共用一套布局、同一个绘制源，避免 SwiftUI overlay
                // 与 NSTextView 内容因绑定更新时序不同步而短暂并存（重影）

            if !viewModel.inputText.isEmpty {
                Button {
                    viewModel.inputText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                // 上下 8 / 右侧 8，落在输入框自身让出的右下角空白里
                .padding(.top, 8)
                .padding(.trailing, 8)
                .help("清空输入")
            }
        }
    }

    // MARK: 提示行

    private var hintRow: some View {
        HStack(spacing: DS.Space.s2) {
            HintRow(pairs: [("⏎", "翻译"), ("⇧⏎", "换行"), ("esc", "隐藏")])
            Spacer(minLength: DS.Space.s1)
            Button {
                viewModel.speakSource()
            } label: {
                Image(systemName: "speaker.wave.2")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(viewModel.canSpeakSource ? .secondary : .tertiary)
            .disabled(!viewModel.canSpeakSource)
            .help("朗读原文")
            enginePicker
            Button("翻译") {
                viewModel.submit()
            }
            .buttonStyle(DSGradientButtonStyle())
            .disabled(!viewModel.canSubmit)
        }
    }

    /// 翻译前的引擎选择：原先只能出结果后在译文行切换，用户希望点翻译
    /// 前就能指定。选中即设为首选引擎；已有原文时立即按新引擎重译。
    private var enginePicker: some View {
        TranslateDropdown(title: viewModel.currentEngineName,
                          icon: "cpu",
                          help: "翻译前选择引擎（AI / DeepL / 系统）") {
            ForEach(viewModel.engineOptions, id: \.index) { option in
                Button {
                    viewModel.selectEngine(option.index)
                } label: {
                    if option.index == viewModel.engineIndex {
                        Label(option.name, systemImage: "checkmark")
                    } else {
                        Text(option.name)
                    }
                }
            }
        }
    }

    // MARK: 结果区

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack(spacing: DS.Space.s2) {
                Text(viewModel.resultTitle)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if !viewModel.isComparing {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 5, height: 5)
                        // 显示实际完成翻译的引擎：降级后与首选不同，避免误导
                        Text(viewModel.servedEngineName)
                            .font(.caption2)
                            .foregroundStyle(Ink.textDim.color)
                    }
                }
                Spacer()
            }

            // 首选引擎不可用而自动降级时给出明确提示（尤其 AI 未配置 Key）
            if let note = viewModel.fallbackNote {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }

            if viewModel.isComparing {
                // 多引擎对比：每个引擎一块，复制 / 朗读跟在各自的块上
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: DS.Space.s3) {
                        ForEach(viewModel.compareItems) { item in
                            compareBlock(item)
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(height: viewModel.resultHeight)
                // 全部引擎都因设置失败：列表下面给一个直达设置的出口
                if case .failed = viewModel.phase, viewModel.failureOpensSettings {
                    Button("打开设置…") { ModuleSettingsShortcut.open(moduleID: "translate") }
                        .controlSize(.small)
                }
            } else {
                Group {
                    switch viewModel.phase {
                    case .recognizing:
                        recognizingRow
                    case .translating:
                        translatingRow
                    case .failed(let message):
                        failureBlock(message)
                    default:
                        resultScroll
                    }
                }

                resultActions(viewModel.resultText)
            }
        }
    }

    /// 截图翻译：选区已确认、OCR 还在跑
    private var recognizingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("识别图中文字…")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("取消") { viewModel.cancelTranslation() }
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: PanelMetrics.resultMin, alignment: .leading)
    }

    private var translatingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("翻译中…")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("取消") { viewModel.cancelTranslation() }
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: PanelMetrics.resultMin, alignment: .leading)
    }

    /// 全部引擎失败：原因 + 重试；是设置没配好导致的，再多一个直达设置的出口
    private func failureBlock(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.orange)
            HStack(spacing: DS.Space.s3) {
                Button("重试") { viewModel.retry() }
                    .controlSize(.small)
                if viewModel.failureOpensSettings {
                    Button("打开设置…") { ModuleSettingsShortcut.open(moduleID: "translate") }
                        .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: PanelMetrics.resultMin, alignment: .leading)
    }

    private var resultScroll: some View {
        ScrollView(.vertical) {
            Text(viewModel.resultText)
                .font(.system(size: 15))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(DS.Space.s2)
        }
        .scrollIndicators(.never)
        .frame(height: viewModel.resultHeight)
        .themedCard()
    }

    /// 「复制 / 朗读」：单结果时在结果区底部一行，对比时拆开跟在每一块上
    private func resultActions(_ text: String) -> some View {
        HStack(spacing: DS.Space.s3) {
            copyButton(text)
            speakButton(text)
            Spacer()
        }
    }

    /// 刚复制的译文：对应的那一枚「复制」短暂变成 ✓（对比态下各块独立）
    @State private var copiedText: String?

    private func copyButton(_ text: String) -> some View {
        let justCopied = copiedText == text
        return Button {
            viewModel.copy(text)
            copiedText = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                // 期间又复制了别的块，就让那一枚接管，这里不动
                if copiedText == text { copiedText = nil }
            }
        } label: {
            Label(justCopied ? "已复制" : "复制", systemImage: justCopied ? "checkmark" : "doc.on.doc")
                .font(.caption)
                .foregroundStyle(justCopied ? Color.accentColor : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(DSPressButtonStyle())
        .animation(expressive ? DS.Motion.lively : nil, value: justCopied)
        .help("复制译文")
    }

    private func speakButton(_ text: String) -> some View {
        Button {
            viewModel.speak(text, language: viewModel.effectiveTarget)
        } label: {
            Label("朗读", systemImage: "speaker.wave.2")
                .font(.caption)
        }
        .buttonStyle(DSPressButtonStyle())
        .foregroundStyle(.secondary)
        .help("朗读译文")
    }

    // MARK: 多引擎对比

    /// 一个引擎一块：名字 + 这一块的复制 / 朗读，下面是它的结果（或等待 / 错误）
    private func compareBlock(_ item: TranslateInputViewModel.CompareItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DS.Space.s3) {
                Text(viewModel.engineName(item.engineIndex))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if case .done(let text) = item.state {
                    copyButton(text)
                    speakButton(text)
                }
            }
            switch item.state {
            case .pending:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("翻译中…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            case .done(let text):
                Text(text)
                    .font(.system(size: 15))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DS.Space.s2)
                    .themedCard()
            }
        }
    }
}

// MARK: - 输入框（NSTextView 直包）

/// 文字从第一行顶格排版（NSTextView 天然行为），inset(10,10) +
/// lineFragmentPadding=0 使文字起点精确可算，占位符逐像素对齐。
/// 回车翻译/esc 隐藏由窗口级 keyMonitor 拦截，不在此处理
private struct InputTextView: NSViewRepresentable {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        // 细滚动条：系统默认 scroller 在 92pt 高的输入框右侧画成一条偏亮
        // 偏宽的竖条，深色面板上很突兀（用户截图反馈）。换成自绘 3pt
        // 半透明圆角条，内容超出滚动时才出现。
        scrollView.verticalScroller = SlimScroller(
            frame: NSRect(x: 0, y: 0, width: 8, height: 0)
        )
        // scrollView 占满输入框宽，滚动条天然贴背景框右缘；
        // top: 20 让开右上角浮着的清空按钮，滚动时从按钮下方开始
        scrollView.scrollerInsets = NSEdgeInsets(
            top: 20, left: 0, bottom: 0, right: 0
        )

        let textView = PlaceholderTextView()
        textView.placeholder = "输入要翻译的文本…"
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 15)
        textView.textColor = .labelColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.delegate = context.coordinator
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PlaceholderTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        // focusToken 驱动：唤起面板时把焦点给输入框
        if focused.wrappedValue, scrollView.window?.firstResponder !== textView {
            scrollView.window?.makeFirstResponder(textView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: InputTextView
        init(_ parent: InputTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.focused.wrappedValue = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.focused.wrappedValue = false
        }
    }
}

/// 自绘占位符的 NSTextView：占位文字与真实文字都在同一 draw 调用里按
/// `string.isEmpty` 二选一绘制。此前用 SwiftUI overlay 叠加占位符，
/// 绑定更新（IME 组词 / 程序写入）与 NSTextView 绘制有一帧时差，出现
/// "输入内容 + 占位符"同时可见的重影（用户截图实证）。
private final class PlaceholderTextView: NSTextView {
    var placeholder: String = ""

    /// 右上角清空按钮的避让区（container 坐标，y=0 为顶部）：
    /// 按钮浮在背景框右上（距边 8pt、宽高 13pt），换算到 container
    /// （inset 10,10）后横跨右缘内外。宽 16pt / 高 12pt 只圈住按钮带，
    /// 高度小于首行行高 → 仅首行绕开，其余行铺满整宽。
    private let clearButtonZone = CGSize(width: 16, height: 12)

    override func layout() {
        super.layout()
        updateClearButtonExclusion()
    }

    /// 用 exclusionPaths 而非整列留白：此前右侧整体缩窄 26pt，每行
    /// 文字到清空按钮都空一大块（用户反馈）。exclusion 只影响首行。
    private func updateClearButtonExclusion() {
        guard let container = textContainer else { return }
        let width = max(0, container.size.width)
        let rect = CGRect(
            x: width - clearButtonZone.width,
            y: 0,
            width: clearButtonZone.width,
            height: clearButtonZone.height
        )
        // 值未变化时不重设，避免 layout 内触发布局失效的死循环
        if container.exclusionPaths.first?.bounds != rect {
            container.exclusionPaths = [NSBezierPath(rect: rect)]
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        // 有真实文字，或正在输入法组词（marked text）时都不画占位符——
        // 组词内容不在 string 里，只判 string.isEmpty 仍会与组词内容重影
        guard string.isEmpty, markedRange().location == NSNotFound else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: self.font ?? NSFont.systemFont(ofSize: 15),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        // textContainerInset 与真实文字起点一致（10,10），逐像素对齐
        (placeholder as NSString).draw(
            at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
            withAttributes: attrs
        )
    }
}

// MARK: - 统一下拉组件

/// 源语种 / 目标语种 / 引擎三处下拉共用的外观：
/// 6pt 圆角小芯片（与输入框 8pt 圆角同族）+ 系统 quaternary 底（深浅色
/// 模式都自然）+ 细描边 + 可选前置图标 + 文字 + 箭头，悬停叠层提亮。
/// 之前三处各写一套（源实心胶囊、目标纯文字无底、引擎带 cpu 图标），
/// 样式不统一且目标那处又因"不要背景色"反复改动——统一到本组件后
/// 一处调整三处同步，观感一致。
private struct TranslateDropdown<Content: View>: View {
    let title: String
    var icon: String? = nil
    var help: String? = nil
    @ViewBuilder let content: Content

    @State private var hovering = false

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                // quaternary 是系统分层底色，深浅色都合适；hover 再叠一层
                shape.fill(.quaternary)
                shape.fill(Color.primary.opacity(hovering ? 0.08 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        // macOS 26（Tahoe）Liquid Glass：Menu 默认自带玻璃按钮底，包在
        // 自定义芯片外面形成"框中框"（用户截图反馈）。显式声明按钮式菜单
        // + plain 按钮样式，把系统外观完全剥掉，只留我们画的芯片。
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.12), value: hovering)
        .help(help ?? "")
    }
}

// MARK: - 细滚动条

/// 替换系统 NSScroller 的默认粗竖条：在输入框右侧画一条 3pt 宽、半透明、
/// 圆角的拇指，只在能滚动时显示（knob 不占满时）。宽度仍占 8pt 便于命中，
/// 但绘制收在中间 3pt，视觉上极轻。
private final class SlimScroller: NSScroller {
    override func draw(_ dirtyRect: NSRect) {
        // 内容没超出（knob 占满整个轨道）时不画——NSScroller 只在可滚动时
        // 才被 NSScrollView 显示，这里再兜一层避免空槽露出来
        guard knobProportion < 0.999 else { return }
        let usable = rect(for: .knob)
        let bar = NSRect(
            x: bounds.midX - 1.5,
            y: usable.minY,
            width: 3,
            height: max(usable.height, 8)
        )
        NSColor.controlTextColor.withAlphaComponent(0.28).setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
    }
}
