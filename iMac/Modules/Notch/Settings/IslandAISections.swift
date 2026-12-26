import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

/// 智能协作页：AI 对话（流式回复、Markdown、历史记录、图片、朗读、听写）+ AI 模型接口配置。
/// 模型配置沿用 iMac 自己的 LLM 配置（和翻译 / 终端助手共用）
struct IslandSmartAIPage: View {
    @ObservedObject private var store = IslandAIChatStore.shared
    @ObservedObject private var llm = ObservableLLMConfig.shared
    @ObservedObject private var speech = IslandAISpeech.shared
    @ObservedObject private var dictation = IslandAIDictation.shared
    @ObservedObject private var weather = LockScreenWeatherManager.shared
    @Default(.islandAIWebSearchEnabled) private var webSearchEnabled

    @State private var input = ""
    @State private var pendingImages: [Data] = []
    @State private var showsHistory = false
    @State private var showsImagePicker = false
    @State private var copiedMessageID: UUID?
    @State private var dictationBase = ""
    @State private var testingConnection = false
    @State private var connectionTest: String?
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            chatSection
            configSection
        }
        .onChange(of: dictation.transcript) { _, newValue in
            guard dictation.isRecording || !newValue.isEmpty else { return }
            input = dictationBase + newValue
        }
        .onDisappear {
            speech.stop()
            dictation.stop()
        }
    }

    // MARK: 对话

    private var chatSection: some View {
        IslandLabeledSection("bubble.left.and.bubble.right.fill", "对话") {
            IslandCard {
                VStack(alignment: .leading, spacing: 10) {
                    topBar
                    if !store.isConfigured { configHint }
                    messageList
                    inputBar
                }
                .padding(.vertical, 12)
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            IslandPillButton(title: "新对话", systemImage: "plus", style: .gray) {
                speech.stop()
                store.newConversation()
                input = ""
                pendingImages = []
                dictation.stop()
            }
            IslandPillButton(title: "历史对话", systemImage: "clock.arrow.circlepath", style: .gray) {
                showsHistory.toggle()
            }
            .popover(isPresented: $showsHistory, arrowEdge: .bottom) {
                historyPopover
            }
            Spacer(minLength: 8)
            Text(store.isConfigured ? llm.model : "未配置模型")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(store.isConfigured ? IslandTheme.Palette.secondaryText : IslandTheme.Status.warn)
                .lineLimit(1)
        }
    }

    private var configHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandTheme.Status.warn)
            Text("还没有配置 AI 模型：在下面「AI 模型接口」填好 API 地址、密钥和模型名就能开始对话。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(IslandTheme.Palette.popup.opacity(0.55)))
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let conversation = store.currentConversation, !conversation.messages.isEmpty {
                        ForEach(conversation.messages) { message in
                            messageRow(message, isLast: message.id == conversation.messages.last?.id)
                                .id(message.id)
                        }
                    } else {
                        emptyState
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 360)
            .onChange(of: store.currentConversation?.messages.last?.content) { _, _ in
                scrollToBottom(proxy)
            }
            .onChange(of: store.currentConversation?.messages.count) { _, _ in
                scrollToBottom(proxy)
            }
            .onChange(of: store.currentConversationID) { _, _ in
                scrollToBottom(proxy)
            }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        guard let last = store.currentConversation?.messages.last else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text(greeting)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(IslandTheme.Palette.text)
            if let weatherLine {
                Text(weatherLine)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
            }
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                suggestion("润色一段文字", "把草稿改得更顺", prompt: "把下面这段文字润色得更通顺、自然：\n")
                suggestion("解释一段代码", "贴代码，讲清它在做什么", prompt: "解释下面这段代码在做什么，并指出可能的问题：\n")
                suggestion("总结要点", "长文压成几条重点", prompt: "把下面的内容总结成几条要点：\n")
                suggestion("中英互译", "中英之间来回翻", prompt: "把下面的内容翻译成英文（如果原文是英文就翻成中文）：\n")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早上好，想聊点什么？"
        case 11..<14: return "中午好，想聊点什么？"
        case 14..<18: return "下午好，想聊点什么？"
        default: return "晚上好，想聊点什么？"
        }
    }

    private var weatherLine: String? {
        guard let snapshot = weather.snapshot, snapshot.showsWeather, let info = snapshot.temperatureInfo else { return nil }
        let condition = WeatherWidgetView.chineseCondition(for: snapshot.symbolName) ?? snapshot.description
        let temp = info.displayCurrent + "°"
        return condition.isEmpty ? "现在 \(temp)" : "现在 \(temp) · \(condition)"
    }

    private func suggestion(_ title: String, _ subtitle: String, prompt: String) -> some View {
        Button {
            input = prompt
            inputFocused = true
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                Text(subtitle)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IslandTheme.Palette.popup.opacity(0.55)))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(IslandPressStyle())
    }

    @ViewBuilder
    private func messageRow(_ message: IslandAIChatMessage, isLast: Bool) -> some View {
        if message.role == .user {
            HStack(alignment: .top, spacing: 8) {
                Spacer(minLength: 44)
                VStack(alignment: .trailing, spacing: 5) {
                    if let images = message.images, !images.isEmpty {
                        imageGrid(images)
                    }
                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(IslandTheme.Palette.accent.opacity(0.24))
                            )
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 5) {
                if message.content.isEmpty, message.error == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(store.isSearching && message.id == store.streamingMessageID ? "正在联网搜索…" : "正在思考…")
                            .font(IslandTheme.Typography.subtitle)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                    }
                    .padding(.vertical, 4)
                } else if !message.content.isEmpty {
                    IslandMarkdownView(text: message.content)
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(IslandTheme.Palette.popup.opacity(0.38))
                        )
                }
                if let error = message.error, !error.isEmpty {
                    Text(error)
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(IslandTheme.Status.warn)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !message.content.isEmpty || message.error != nil {
                    HStack(spacing: 10) {
                        messageAction(
                            copiedMessageID == message.id ? "checkmark" : "doc.on.doc",
                            help: copiedMessageID == message.id ? "已复制" : "复制"
                        ) {
                            copy(message.content, id: message.id)
                        }
                        if !message.content.isEmpty {
                            messageAction(
                                speech.speakingMessageID == message.id ? "stop.fill" : "speaker.wave.2",
                                help: speech.speakingMessageID == message.id ? "停止朗读" : "朗读"
                            ) {
                                speech.toggle(messageID: message.id, text: message.content)
                            }
                        }
                        if isLast, !store.isStreaming {
                            messageAction("arrow.clockwise", help: "重来") {
                                store.regenerate()
                            }
                        }
                        Spacer(minLength: 0)
                        if let model = message.model, !model.isEmpty {
                            Text(model)
                                .font(.system(size: 9.5))
                                .foregroundStyle(IslandTheme.Palette.secondaryText)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func imageGrid(_ images: [Data]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, data in
                if let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private func messageAction(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func copy(_ text: String, id: UUID) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedMessageID = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedMessageID == id { copiedMessageID = nil }
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !pendingImages.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(pendingImages.enumerated()), id: \.offset) { index, data in
                        ZStack(alignment: .topTrailing) {
                            if let image = NSImage(data: data) {
                                Image(nsImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            Button {
                                pendingImages.remove(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white, .black.opacity(0.6))
                            }
                            .buttonStyle(.plain)
                            .offset(x: 4, y: -4)
                            .accessibilityLabel("移除图片")
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            if let error = dictation.errorText {
                Text(error)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Status.warn)
            }
            HStack(alignment: .bottom, spacing: 7) {
                inputIconButton("plus", help: "添加图片") {
                    showsImagePicker = true
                }
                inputIconButton(dictation.isRecording ? "mic.fill" : "mic", help: dictation.isRecording ? "停止听写" : "语音听写", active: dictation.isRecording) {
                    if dictation.isRecording {
                        dictation.stop()
                    } else {
                        dictationBase = input
                        dictation.start()
                    }
                }
                TextField("问点什么…", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .onSubmit { send() }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(IslandTheme.Palette.field)
                    )
                Button {
                    if store.isStreaming {
                        store.stop()
                    } else {
                        send()
                    }
                } label: {
                    Image(systemName: store.isStreaming ? "stop.fill" : "arrow.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(IslandTheme.Palette.accent))
                        .contentShape(Circle())
                }
                .buttonStyle(IslandPressStyle())
                .disabled(!store.isStreaming && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty)
                .opacity(!store.isStreaming && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty ? 0.45 : 1)
                .help(store.isStreaming ? "停止生成" : "发送")
                .accessibilityLabel(store.isStreaming ? "停止生成" : "发送")
            }
            HStack(spacing: 6) {
                Text("Enter 发送 · 可附图片 / 语音听写")
                    .font(.system(size: 9.5))
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                Spacer(minLength: 0)
                if store.isStreaming {
                    Text("正在回复…")
                        .font(.system(size: 9.5))
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                }
            }
        }
        .fileImporter(
            isPresented: $showsImagePicker,
            allowedContentTypes: [UTType.image],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                guard pendingImages.count < 4 else { break }
                if let data = Self.loadImageData(from: url) {
                    pendingImages.append(data)
                }
            }
        }
    }

    private func inputIconButton(_ symbol: String, help: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? Color.white : IslandTheme.Palette.buttonText)
                .frame(width: 30, height: 30)
                .background(Circle().fill(active ? IslandTheme.Palette.accent : IslandTheme.Palette.button))
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func send() {
        guard !store.isStreaming else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !pendingImages.isEmpty else { return }
        guard store.isConfigured else {
            connectionTest = "请先在下面配置 AI 模型（API 地址、密钥、模型名）"
            return
        }
        let images = pendingImages
        store.send(text: text, images: images)
        input = ""
        pendingImages = []
        dictation.stop()
    }

    private static func loadImageData(from url: URL) -> Data? {
        guard let image = NSImage(contentsOf: url),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    // MARK: 历史

    private var historyPopover: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("历史对话")
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.text)
                .padding(.horizontal, 6)
            if store.conversations.isEmpty {
                Text("还没有对话")
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .padding(10)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(store.conversations) { conversation in
                            HStack(spacing: 6) {
                                Button {
                                    speech.stop()
                                    store.select(conversation.id)
                                    showsHistory = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(conversation.title)
                                            .font(IslandTheme.Typography.row)
                                            .foregroundStyle(IslandTheme.Palette.text)
                                            .lineLimit(1)
                                        Text(Self.dateText(conversation.updatedAt))
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    if conversation.id == store.currentConversationID { speech.stop() }
                                    store.delete(conversation.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                                        .frame(width: 22, height: 22)
                                }
                                .buttonStyle(.plain)
                                .help("删除对话")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(conversation.id == store.currentConversationID ? IslandTheme.Palette.selectedRow : Color.clear)
                            )
                        }
                    }
                }
                .frame(width: 260, height: 240)
            }
        }
        .padding(10)
        .frame(width: 280)
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: date)
    }

    // MARK: AI 模型接口

    private var configSection: some View {
        IslandSection("AI 模型接口", icon: "key.fill") {
            IslandStackedRow(title: "API 地址", info: "任意 OpenAI 兼容接口；默认智谱 open.bigmodel.cn") {
                TextField("https://open.bigmodel.cn/api/paas/v4", text: $llm.baseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
            }
            IslandStackedRow(title: "API 密钥", info: "只保存在这台 Mac 上；和翻译 / 终端助手共用同一份配置") {
                SecureField("API Key", text: $llm.apiKey)
                    .textFieldStyle(.roundedBorder)
            }
            IslandStackedRow(title: "模型", info: "默认 glm-4-flash 免费；要更强可改 glm-4.6 或其他厂商模型") {
                TextField("glm-4-flash", text: $llm.model)
                    .textFieldStyle(.roundedBorder)
            }
            IslandToggleRow(
                title: "联网搜索",
                info: "发送前先用 DuckDuckGo 搜一下，把前几条结果交给模型参考；不需要额外 Key，搜索失败就照常回答",
                isOn: $webSearchEnabled
            )
            IslandInlineRow(title: "连接状态", info: "用当前配置发一条最小请求测试") {
                HStack(spacing: 8) {
                    Text(llm.isConfigured ? "已配置" : "未配置")
                        .font(IslandTheme.Typography.subtitle)
                        .foregroundStyle(llm.isConfigured ? IslandTheme.Status.ok : IslandTheme.Status.bad)
                    IslandPillButton(
                        title: testingConnection ? "测试中…" : "测试连接",
                        style: .gray,
                        enabled: llm.isConfigured && !testingConnection
                    ) {
                        testConnection()
                    }
                }
            }
            if let connectionTest {
                Text(connectionTest)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(connectionTest.hasPrefix("✓") ? IslandTheme.Status.ok : IslandTheme.Status.warn)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
                    .padding(.bottom, 10)
            }
            Text("对话内容会发送到上面配置的 AI 服务商；API 密钥只存在这台 Mac 上。图片会随消息一起发给模型（需要模型支持识图）；语音听写用系统的语音识别，朗读用系统语音；联网搜索用 DuckDuckGo 的公开结果页，把摘要交给模型参考。")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
    }

    private func testConnection() {
        guard !testingConnection else { return }
        testingConnection = true
        connectionTest = nil
        let client = LLMClient()
        Task { @MainActor in
            do {
                let reply = try await client.chat(
                    messages: [.init(role: "user", content: "只回复两个字母：ok")],
                    system: nil,
                    timeout: 10
                )
                connectionTest = reply.isEmpty ? "✗ 引擎没有返回，请检查模型名" : "✓ 连接成功（\(reply.prefix(30))）"
            } catch {
                connectionTest = "✗ \(error.localizedDescription)"
            }
            testingConnection = false
        }
    }
}
