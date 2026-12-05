import SwiftUI

/// 翻译设置页：LLM API（GLM/OpenAI 兼容）、DeepL、目标语种锁定、prompt 预设。
/// 外观主题是全 app 一套（墨纸底 + 模块色晕），没有模块级开关；
/// 动效强度在「通用 → 动态效果」
struct TranslateSettingsView: View {
    @ObservedObject private var llm = ObservableLLMConfig.shared
    @AppStorage("translate.deeplKey") private var deeplKey = ""
    @AppStorage("translate.lockedTarget") private var lockedTarget = ""
    @AppStorage("translate.llmPreset") private var llmPreset = LLMTranslationService.Preset.standard.rawValue
    @State private var connectionTest: String?
    @State private var testingConnection = false

    /// 测试连接：用当前配置发一条最小请求，10s 内返回成败
    @ViewBuilder
    private var testConnectionButton: some View {
        Button {
            guard !testingConnection else { return }
            testingConnection = true
            connectionTest = nil
            let client = LLMClient() // init 读已存配置（上方输入已实时保存）
            Task { @MainActor in
                do {
                    let reply = try await client.chat(
                        messages: [.init(role: "user", content: "只回复两个字母：ok")],
                        system: nil,
                        timeout: 10
                    )
                    connectionTest = reply.isEmpty ? "✗ 引擎无返回，请检查模型名" : "✓ 连接成功（\(reply.prefix(30))）"
                } catch {
                    connectionTest = "✗ \(error.localizedDescription)"
                }
                testingConnection = false
            }
        } label: {
            if testingConnection {
                ProgressView().controlSize(.small)
            } else {
                Text("测试连接")
            }
        }
        .controlSize(.small)
        .disabled(testingConnection)
    }

    var body: some View {
        Form {
            // 快捷键置于首项：与截图/剪贴板/终端等模块统一（全局约定）
            ModuleHotkeySection(moduleID: "translate", entries: ModuleHotkeys.entries(for: "translate"))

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
                    HStack(spacing: DS.Space.s2) {
                        Text(llm.isConfigured ? "已配置" : "未配置（填 API Key 启用）")
                            .foregroundStyle(llm.isConfigured ? .green : .secondary)
                        if llm.isConfigured {
                            testConnectionButton
                        }
                    }
                }
                if let connectionTest {
                    Text(connectionTest)
                        .font(.caption)
                        .foregroundStyle(connectionTest.hasPrefix("✓") ? .green : .orange)
                }
                Text("默认模型 glm-4-flash 免费（智谱不扣费）；地址可改成任何 OpenAI 兼容厂商，只需改地址、Key 和模型名。翻译请求 30 秒超时，超时自动降级下一引擎。")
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
                Text("AI 与 DeepL 会把文本发送到云端处理；敏感内容请把翻译面板的引擎切到「系统翻译」（苹果系统翻译，语言包装好后本机离线可用）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
        // Key 清洗：网页/聊天工具复制常混入零宽字符、全角字符、首尾空白
        // （实测出现过结尾带 å 的 key → 401）。只保留 ASCII 可打印字符
        let cleaned = String(apiKey.unicodeScalars
            .filter { $0.value > 0x20 && $0.value < 0x7f })
        if cleaned != apiKey {
            apiKey = cleaned // 再走一次 didSet 落盘
            return
        }
        client.config.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        client.config.apiKey = cleaned
        client.config.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        client.saveConfig()
    }
}
