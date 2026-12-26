import Foundation

/// OpenAI 兼容 API 客户端（GLM 等）：流式 SSE 聊天补全。
/// 翻译模块与终端 LLM 助手共用。
final class LLMClient: @unchecked Sendable {
    struct Config: Codable, Equatable {
        var baseURL: String = "https://open.bigmodel.cn/api/paas/v4"
        var apiKey: String = ""
        // 默认免费模型（智谱 glm-4-flash 不计费）；要更强改 glm-4.6
        var model: String = "glm-4-flash"
    }

    struct Message: Codable {
        var role: String
        var content: String
        /// 随消息一起发的图片（JPEG / PNG 原始数据）；OpenAI 兼容接口按 image_url data URL 发
        var images: [Data]? = nil
    }

    var config: Config

    init(config: Config? = nil) {
        if let stored = UserDefaults.standard.data(forKey: "llm.config"),
           let decoded = try? JSONDecoder().decode(Config.self, from: stored) {
            self.config = decoded
        } else {
            self.config = config ?? Config()
        }
    }

    func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: "llm.config")
        }
    }

    var isConfigured: Bool {
        !config.apiKey.isEmpty && !config.baseURL.isEmpty
    }

    /// 基础地址 → chat/completions 完整地址。两个实测踩过的坑：地址带结尾
    /// 斜杠会拼出 `v1//chat/completions`；漏写协议头（api.openai.com/v1）会被
    /// 当成相对地址，请求根本发不出去
    static func chatCompletionsURL(baseURL: String) -> URL? {
        var text = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text) else { return nil }
        let path = components.path
        if !path.hasSuffix("/chat/completions") {
            components.path = path + (path.hasSuffix("/") ? "" : "/") + "chat/completions"
        }
        return components.url
    }

    /// 流式聊天补全，逐段产出增量文本。
    /// timeout：资源超时（翻译等轻量场景传短值，默认 120s 供终端助手）
    func streamChat(messages: [Message], system: String?, timeout: TimeInterval = 120) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let producer = Task {
                do {
                    var allMessages: [Message] = []
                    if let system {
                        allMessages.append(Message(role: "system", content: system))
                    }
                    allMessages.append(contentsOf: messages)

                    guard let url = Self.chatCompletionsURL(baseURL: config.baseURL) else {
                        throw LLMError.invalidBaseURL
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
                    request.timeoutInterval = timeout

                    let body: [String: Any] = [
                        "model": config.model,
                        "messages": allMessages.map { Self.encodedMessage($0) },
                        "stream": true,
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw LLMError.invalidResponse
                    }
                    guard (200...299).contains(httpResponse.statusCode) else {
                        // 读取错误正文
                        var errorText = ""
                        for try await line in bytes.lines {
                            errorText += line
                            if errorText.count > 500 { break }
                        }
                        throw LLMError.httpError(httpResponse.statusCode, String(errorText.prefix(300)))
                    }

                    for try await line in bytes.lines {
                        guard line.hasPrefix("data: ") else { continue }
                        let payload = String(line.dropFirst(6))
                        guard payload != "[DONE]" else { break }
                        if let data = payload.data(using: .utf8),
                           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let choices = json["choices"] as? [[String: Any]],
                           let delta = choices.first?["delta"] as? [String: Any],
                           let content = delta["content"] as? String {
                            continuation.yield(content)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // 消费方取消（超时 / 用户点停止）时把请求一并掐掉，否则这次请求会一直跑到结束
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    /// 一条消息编码成 OpenAI 兼容格式：没图就是字符串 content，有图就是 text + image_url 数组
    private static func encodedMessage(_ message: Message) -> [String: Any] {
        guard let images = message.images, !images.isEmpty else {
            return ["role": message.role, "content": message.content]
        }
        var parts: [[String: Any]] = []
        if !message.content.isEmpty {
            parts.append(["type": "text", "text": message.content])
        }
        for data in images {
            let mime = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
            let url = "data:\(mime);base64,\(data.base64EncodedString())"
            parts.append(["type": "image_url", "image_url": ["url": url]])
        }
        return ["role": message.role, "content": parts]
    }

    /// 非流式（拼接全部）
    func chat(messages: [Message], system: String?, timeout: TimeInterval = 120) async throws -> String {
        var result = ""
        for try await chunk in streamChat(messages: messages, system: system, timeout: timeout) {
            result += chunk
        }
        return result
    }

    enum LLMError: LocalizedError {
        case invalidBaseURL
        case invalidResponse
        case httpError(Int, String)

        /// 没配 Key / 地址无效 / Key 被拒：该去设置里改，重试没有意义
        var isConfigurationFailure: Bool {
            switch self {
            case .invalidBaseURL: return true
            case .httpError(let code, _): return [401, 403, 404].contains(code)
            case .invalidResponse: return false
            }
        }

        var errorDescription: String? {
            switch self {
            case .invalidBaseURL: return "无效的 API 地址"
            case .invalidResponse: return "无效响应"
            case .httpError(let code, let text): return "API 错误 (\(code)): \(text)"
            }
        }
    }
}
