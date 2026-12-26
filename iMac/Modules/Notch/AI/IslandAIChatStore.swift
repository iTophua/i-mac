import AppKit
import Combine
import Defaults
import Foundation
import SwiftUI

extension Defaults.Keys {
    /// 智能协作：发送前先用 DuckDuckGo 搜一下，把结果交给模型参考
    static let islandAIWebSearchEnabled = Key<Bool>("islandAIWebSearchEnabled", default: false)
}

/// AI 对话里的一条消息
struct IslandAIChatMessage: Identifiable, Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    let id: UUID
    var role: Role
    var content: String
    /// 用户随消息附的图片（JPEG / PNG 原始数据）
    var images: [Data]?
    var createdAt: Date
    var model: String?
    var error: String?

    init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        images: [Data]? = nil,
        createdAt: Date = Date(),
        model: String? = nil,
        error: String? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.images = images
        self.createdAt = createdAt
        self.model = model
        self.error = error
    }
}

/// 一次对话（历史记录里的一项）
struct IslandAIConversation: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var messages: [IslandAIChatMessage]
    var updatedAt: Date

    init(id: UUID = UUID(), title: String = "新对话", messages: [IslandAIChatMessage] = [], updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.messages = messages
        self.updatedAt = updatedAt
    }
}

/// 智能协作的对话仓库：流式回复、历史记录落盘（Application Support/iMac/NotchAI/chats.json）。
/// 模型配置沿用 iMac 自己的 LLM 配置（`LLMClient` / `ObservableLLMConfig`）
@MainActor
final class IslandAIChatStore: ObservableObject {
    static let shared = IslandAIChatStore()

    nonisolated static let defaultSystemPrompt = "你是 iMac 灵动岛里的 AI 助手。回答简洁、准确，需要时用 Markdown（标题、列表、代码块）排版。"
    static let maxConversations = 30
    static let maxMessagesPerConversation = 200

    @Published private(set) var conversations: [IslandAIConversation] = []
    @Published var currentConversationID: UUID?
    @Published private(set) var isStreaming = false
    @Published private(set) var isSearching = false
    @Published private(set) var streamingMessageID: UUID?
    @Published private(set) var lastError: String?

    private let fileURL: URL
    private let clientFactory: () -> LLMClient
    private let systemPrompt: String
    private var streamTask: Task<Void, Never>?
    /// 每次发送 / 停止加一：停掉后旧任务回来的增量不写进新对话
    private var streamGeneration = 0

    init(
        fileURL: URL? = nil,
        clientFactory: @escaping () -> LLMClient = { LLMClient() },
        systemPrompt: String = IslandAIChatStore.defaultSystemPrompt
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.clientFactory = clientFactory
        self.systemPrompt = systemPrompt
        load()
    }

    private static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("iMac/NotchAI/chats.json")
    }

    var currentConversation: IslandAIConversation? {
        guard let id = currentConversationID else { return nil }
        return conversations.first { $0.id == id }
    }

    var isConfigured: Bool {
        clientFactory().isConfigured
    }

    // MARK: 对话管理

    func newConversation() {
        stop()
        let conversation = IslandAIConversation()
        conversations.insert(conversation, at: 0)
        if conversations.count > Self.maxConversations {
            conversations.removeLast(conversations.count - Self.maxConversations)
        }
        currentConversationID = conversation.id
        save()
    }

    func select(_ id: UUID) {
        guard id != currentConversationID else { return }
        stop()
        currentConversationID = id
    }

    func delete(_ id: UUID) {
        if currentConversationID == id { stop() }
        conversations.removeAll { $0.id == id }
        if currentConversationID == id {
            currentConversationID = conversations.first?.id
        }
        save()
    }

    func clearAll() {
        stop()
        conversations.removeAll()
        currentConversationID = nil
        save()
    }

    // MARK: 发送 / 停止 / 重来

    func send(text: String, images: [Data] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isStreaming, !trimmed.isEmpty || !images.isEmpty else { return }
        if currentConversationID == nil || currentConversation == nil {
            newConversation()
        }
        guard let id = currentConversationID,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }

        let userMessage = IslandAIChatMessage(
            role: .user,
            content: trimmed,
            images: images.isEmpty ? nil : images
        )
        conversations[index].messages.append(userMessage)
        if conversations[index].title == "新对话" || conversations[index].title.isEmpty {
            conversations[index].title = Self.title(from: trimmed.isEmpty ? "图片对话" : trimmed)
        }
        conversations[index].updatedAt = Date()

        let client = clientFactory()
        let assistantID = UUID()
        let assistantMessage = IslandAIChatMessage(
            id: assistantID,
            role: .assistant,
            content: "",
            model: client.config.model
        )
        conversations[index].messages.append(assistantMessage)
        if conversations[index].messages.count > Self.maxMessagesPerConversation {
            conversations[index].messages.removeFirst(conversations[index].messages.count - Self.maxMessagesPerConversation)
        }
        let history = Self.llmMessages(from: Array(conversations[index].messages.dropLast().suffix(40)))
        let conversationID = id
        streamingMessageID = assistantID
        isStreaming = true
        lastError = nil
        streamGeneration &+= 1
        let generation = streamGeneration
        save()

        streamTask = Task { @MainActor [weak self] in
            var system = self?.systemPrompt ?? Self.defaultSystemPrompt
            if Defaults[.islandAIWebSearchEnabled], !trimmed.isEmpty {
                self?.isSearching = true
                let results = await IslandAIWebSearch.search(query: trimmed)
                guard let self, self.streamGeneration == generation else { return }
                self.isSearching = false
                if !results.isEmpty {
                    let lines = results.enumerated().map { index, result in
                        "\(index + 1). \(result.title)\n\(result.snippet)\n\(result.url)"
                    }.joined(separator: "\n\n")
                    system += "\n\n以下是联网搜索结果（请结合它们回答，并在末尾列出用到的来源链接）：\n\(lines)"
                }
            }
            do {
                var accumulated = ""
                for try await chunk in client.streamChat(messages: history, system: system) {
                    if Task.isCancelled { break }
                    accumulated += chunk
                    self?.updateAssistant(
                        conversationID: conversationID, messageID: assistantID,
                        content: accumulated, generation: generation
                    )
                }
                guard let self, self.streamGeneration == generation else { return }
                if Task.isCancelled {
                    self.finishStreaming(conversationID: conversationID, messageID: assistantID, error: nil, generation: generation)
                } else {
                    let error = accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "没有收到回复" : nil
                    self.finishStreaming(conversationID: conversationID, messageID: assistantID, error: error, generation: generation)
                }
            } catch {
                guard let self, self.streamGeneration == generation else { return }
                if Task.isCancelled || error is CancellationError {
                    self.finishStreaming(conversationID: conversationID, messageID: assistantID, error: nil, generation: generation)
                } else {
                    self.finishStreaming(
                        conversationID: conversationID, messageID: assistantID,
                        error: error.localizedDescription, generation: generation
                    )
                }
            }
        }
    }

    func stop() {
        streamGeneration &+= 1
        streamTask?.cancel()
        streamTask = nil
        isStreaming = false
        isSearching = false
        streamingMessageID = nil
        if let id = currentConversationID,
           let index = conversations.firstIndex(where: { $0.id == id }),
           let last = conversations[index].messages.last, last.role == .assistant,
           last.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            conversations[index].messages.removeLast()
        }
        save()
    }

    /// 重来：把最后一条助手回复（和它对应的用户消息）撤掉，用同样的内容再发一次
    func regenerate() {
        guard !isStreaming, let id = currentConversationID,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        while let last = conversations[index].messages.last, last.role == .assistant {
            conversations[index].messages.removeLast()
        }
        guard let lastUser = conversations[index].messages.last, lastUser.role == .user else {
            save()
            return
        }
        conversations[index].messages.removeLast()
        save()
        send(text: lastUser.content, images: lastUser.images ?? [])
    }

    // MARK: 流式更新

    private func updateAssistant(conversationID: UUID, messageID: UUID, content: String, generation: Int) {
        guard streamGeneration == generation,
              let index = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[index].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[index].messages[messageIndex].content = content
        conversations[index].updatedAt = Date()
    }

    private func finishStreaming(conversationID: UUID, messageID: UUID, error: String?, generation: Int) {
        guard streamGeneration == generation else { return }
        if let index = conversations.firstIndex(where: { $0.id == conversationID }),
           let messageIndex = conversations[index].messages.firstIndex(where: { $0.id == messageID }) {
            conversations[index].messages[messageIndex].error = error
            conversations[index].updatedAt = Date()
        }
        isStreaming = false
        isSearching = false
        streamingMessageID = nil
        streamTask = nil
        lastError = error
        save()
    }

    // MARK: 落盘

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([IslandAIConversation].self, from: data) else { return }
        conversations = decoded.sorted { $0.updatedAt > $1.updatedAt }
        currentConversationID = conversations.first?.id
    }

    private func save() {
        let url = fileURL
        let snapshot = conversations
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: 工具

    static func title(from text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "新对话" }
        return trimmed.count > 24 ? String(trimmed.prefix(24)) + "…" : trimmed
    }

    static func llmMessages(from messages: [IslandAIChatMessage]) -> [LLMClient.Message] {
        // 只把最近两条带图的用户消息连图一起发给模型，旧图不再重复上传（省流量也省上下文）
        let recentImageIDs = Set(
            messages.filter { $0.role == .user && !($0.images ?? []).isEmpty }
                .suffix(2)
                .map(\.id)
        )
        return messages.compactMap { message in
            if message.role == .assistant, message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            let images = recentImageIDs.contains(message.id) ? message.images : nil
            return LLMClient.Message(role: message.role.rawValue, content: message.content, images: images)
        }
    }
}

#if DEBUG
extension IslandAIChatStore {
    /// 自测用：不联网，只验仓库的建 / 删 / 落盘 / 标题 / 消息转换
    func debugAppend(role: IslandAIChatMessage.Role, content: String) {
        guard let id = currentConversationID,
              let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].messages.append(IslandAIChatMessage(role: role, content: content))
        if conversations[index].title == "新对话", role == .user {
            conversations[index].title = Self.title(from: content)
        }
        conversations[index].updatedAt = Date()
        save()
    }

    static func debugSelfTest() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("imac-ai-selftest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: temp) }
        let store = IslandAIChatStore(fileURL: temp)
        store.newConversation()
        check(store.conversations.count == 1, "新对话应该建出一条")
        check(store.currentConversationID != nil, "新对话应该选中")
        store.debugAppend(role: .user, content: "帮我解释一下 Swift 的 async let")
        check(store.currentConversation?.title.hasPrefix("帮我解释") == true, "标题取第一条用户消息")
        check(store.currentConversation?.messages.count == 1, "追加后应该有一条消息")
        let reloaded = IslandAIChatStore(fileURL: temp)
        check(reloaded.conversations.count == 1, "重新加载应该读回一条对话")
        check(reloaded.conversations.first?.messages.first?.content == "帮我解释一下 Swift 的 async let", "消息内容应该落盘")
        let id = reloaded.conversations.first?.id
        if let id { reloaded.delete(id) }
        check(reloaded.conversations.isEmpty, "删除后应该没有对话")
        check(reloaded.currentConversationID == nil, "删掉当前对话后应该没有选中")
        check(Self.title(from: "   ") == "新对话", "空标题回退新对话")
        check(Self.title(from: String(repeating: "长", count: 40)).hasSuffix("…"), "长标题截断加省略号")
        let converted = Self.llmMessages(from: [
            IslandAIChatMessage(role: .user, content: "你好"),
            IslandAIChatMessage(role: .assistant, content: ""),
            IslandAIChatMessage(role: .assistant, content: "你好！"),
        ])
        check(converted.count == 2, "空助手占位不发给模型")
        return failures
    }
}
#endif
