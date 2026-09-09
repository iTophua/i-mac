import SwiftUI

/// 翻译设置页：LLM API（GLM/OpenAI 兼容）、DeepL、目标语种锁定、prompt 预设
struct TranslateSettingsView: View {
    @ObservedObject private var llm = ObservableLLMConfig.shared
    @AppStorage("translate.deeplKey") private var deeplKey = ""
    @AppStorage("translate.lockedTarget") private var lockedTarget = ""
    @AppStorage("translate.llmPreset") private var llmPreset = LLMTranslationService.Preset.standard.rawValue

    var body: some View {
        Form {
            Section("AI 翻译（主力引擎）") {
                TextField("API 地址（任意 OpenAI 兼容厂商）", text: $llm.baseURL)
                    .font(.system(.caption, design: .monospaced))
                SecureField("API Key", text: $llm.apiKey)
                TextField("模型（glm-4-flash 免费 · glm-4.6 更强）", text: $llm.model)
                Picker("Prompt 预设", selection: $llmPreset) {
                    ForEach(LLMTranslationService.Preset.allCases, id: \.rawValue) { preset in
                        Text(preset.rawValue).tag(preset.rawValue)
                    }
                }
                LabeledContent("状态") {
                    Text(llm.isConfigured ? "已配置" : "未配置（填 API Key 启用）")
                        .foregroundStyle(llm.isConfigured ? .green : .secondary)
                }
                Text("默认模型 glm-4-flash 免费（智谱不扣费）；地址可改成任何 OpenAI 兼容厂商，只需改地址、Key 和模型名。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("DeepL（第二引擎）") {
                SecureField("API Key（免费版以 :fx 结尾）", text: $deeplKey)
                Link("获取免费 API Key",
                     destination: URL(string: "https://www.deepl.com/pro-api")!)
                    .font(.caption)
            }

            Section("目标语言") {
                Picker("锁定目标语言", selection: $lockedTarget) {
                    Text("智能推断（中→英 / 其他→中）").tag("")
                    ForEach(TranslateLanguage.allCases) { language in
                        Text(language.nativeName).tag(language.rawValue)
                    }
                }
            }

            Section("说明") {
                Text("AI 与 DeepL 会把文本发送到云端处理；敏感内容请使用本地引擎（后续版本接入苹果系统翻译）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
                    ModuleHotkeySection(moduleID: "translate", entries: ModuleHotkeys.entries(for: "translate"))
        }
        .formStyle(.grouped)
        .navigationTitle("翻译")
    }
}

/// LLMClient 配置的可观察包装（设置页双向绑定）
@MainActor
final class ObservableLLMConfig: ObservableObject {
    static let shared = ObservableLLMConfig()

    @Published var baseURL: String {
        didSet { save() }
    }
    @Published var apiKey: String {
        didSet { save() }
    }
    @Published var model: String {
        didSet { save() }
    }

    private let client = LLMClient()

    private init() {
        baseURL = client.config.baseURL
        apiKey = client.config.apiKey
        model = client.config.model
    }

    var isConfigured: Bool { client.isConfigured }

    private func save() {
        client.config.baseURL = baseURL
        client.config.apiKey = apiKey
        client.config.model = model
        client.saveConfig()
    }
}
