import AppKit
import SwiftUI

/// AI 命令助手的会话状态：一次提问是一个可取消的任务——面板关掉 / 点停止都不再
/// 占着这次请求。复用 LLM 基建（与翻译模块共享 API 配置）。
@MainActor
final class TerminalAssistantViewModel: ObservableObject {
    @Published var input = ""
    @Published private(set) var answer = ""
    @Published private(set) var running = false
    /// 从回答中提取的命令（``` 代码块内容）
    @Published private(set) var extractedCommand: String?
    /// 这次失败得去设置里改（没配 LLM / 地址无效 / Key 被拒），重试没有意义
    @Published private(set) var failureOpensSettings = false
    private var task: Task<Void, Never>?

    var canAsk: Bool {
        !running && !input.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func ask() {
        guard canAsk else { return }
        cancel()
        let question = input
        running = true
        answer = ""
        extractedCommand = nil
        failureOpensSettings = false

        let system = """
        你是 macOS/zsh 命令行助手。用户描述需求或粘贴报错。
        回答格式：先用一两句话解释；然后给出可直接执行的命令，命令必须放在单独的 ```bash 代码块中。
        解释使用中文，命令不加注释除非必要。不确定时说明风险。
        """
        task = Task {
            do {
                // 每次现读配置：设置页刚改的地址 / Key 下一次提问就生效
                let client = LLMClient()
                guard client.isConfigured else {
                    answer = "尚未配置 LLM：填好 API 地址和 Key 后再用命令助手"
                    failureOpensSettings = true
                    running = false
                    return
                }
                var result = ""
                let stream = client.streamChat(
                    messages: [.init(role: "user", content: question)],
                    system: system
                )
                for try await chunk in stream {
                    guard !Task.isCancelled else { return }
                    result += chunk
                    answer = result
                }
                guard !Task.isCancelled else { return }
                extractedCommand = Self.firstCodeBlock(in: result)
                running = false
            } catch {
                // 取消不算失败：cancel() 已经收尾，已到的内容留在屏幕上
                if Task.isCancelled { return }
                answer = "请求失败：\(error.localizedDescription)"
                failureOpensSettings = (error as? LLMClient.LLMError)?.isConfigurationFailure ?? false
                running = false
            }
        }
    }

    /// 停止生成：已到的内容留在屏幕上，在途请求一并掐掉
    func cancel() {
        task?.cancel()
        task = nil
        if running {
            running = false
        }
    }

    /// 提取要插入的命令：逐个解析 ``` 围栏块，优先 shell 类的（bash/sh/zsh/无语言标记）；
    /// 模型先给一段示例输出（```text）再给命令时，原来的「第一个块」会抓错
    static func firstCodeBlock(in text: String) -> String? {
        var blocks: [(language: String, code: String)] = []
        var rest = Substring(text)
        while let open = rest.range(of: "```") {
            let afterOpen = rest[open.upperBound...]
            guard let lineEnd = afterOpen.firstIndex(of: "\n") else { break }
            let language = afterOpen[..<lineEnd].trimmingCharacters(in: .whitespaces).lowercased()
            let body = afterOpen[afterOpen.index(after: lineEnd)...]
            if let close = body.range(of: "```") {
                blocks.append((language, String(body[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)))
                rest = body[close.upperBound...]
            } else {
                // 没有收尾围栏（输出被截断）：到结尾都算这一块
                blocks.append((language, String(body).trimmingCharacters(in: .whitespacesAndNewlines)))
                break
            }
        }
        let nonEmpty = blocks.filter { !$0.code.isEmpty }
        let shell: Set<String> = ["", "bash", "sh", "zsh", "shell", "console"]
        return (nonEmpty.first { shell.contains($0.language) } ?? nonEmpty.first)?.code
    }
}

/// AI 命令助手：描述需求或粘贴报错 → LLM 生成命令/解释 → 插入终端。
struct TerminalAssistantView: View {
    @ObservedObject var viewModel: TerminalAssistantViewModel
    let onInsert: (String) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                TextField("描述要执行的命令，或粘贴报错信息…", text: $viewModel.input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...5)
                    .focused($focused)
                    .onSubmit { viewModel.ask() }
                if viewModel.running {
                    Button {
                        viewModel.cancel()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .help("停止生成")
                } else {
                    Button {
                        viewModel.ask()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .disabled(!viewModel.canAsk)
                }
            }

            Divider()

            ScrollViewReader { proxy in
                answerScroll(proxy: proxy)
            }

            if let command = viewModel.extractedCommand, !viewModel.running {
                Button {
                    onInsert(command)
                } label: {
                    Label("插入终端（不自动回车）", systemImage: "terminal")
                }
                .buttonStyle(.borderedProminent)
            }
            if viewModel.failureOpensSettings {
                Button("配置 LLM…") { ModuleSettingsShortcut.open(moduleID: "translate") }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }

    /// 答案区（流式追加时自动跟到底部）
    @ViewBuilder
    private func answerScroll(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if viewModel.running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("思考中…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if viewModel.answer.isEmpty {
                    Text("例如：找出当前目录最大的 10 个文件\n或者粘贴一段编译报错让它解释")
                        .font(.caption)
                        .foregroundStyle(Ink.textDim.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 24)
                } else {
                    Text(viewModel.answer)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                // 锚点：流式输出时跟着最后一行走，否则长回答一直停在顶部，
                // 用户看不到正在生成的内容（要手动滚才知道有没有吐完）
                Color.clear
                    .frame(height: 1)
                    .id(Self.bottomAnchorID)
            }
        }
        .onChange(of: viewModel.answer) { _, _ in
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
        .onChange(of: viewModel.running) { _, newValue in
            if newValue { proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom) }
        }
    }

    private static let bottomAnchorID = "assistant.bottom"
}

/// 终端设置页：字号/回滚/光标闪烁 + SSH 主机管理
struct TerminalSettingsView: View {
    @AppStorage("terminal.fontSize") private var fontSize = 13.0
    @AppStorage("terminal.scrollback") private var scrollback = 10000.0
    @AppStorage("terminal.optionAsMeta") private var optionAsMeta = false
    @AppStorage("terminal.copyOnSelect") private var copyOnSelect = false
    @State private var hosts: [SSHHost] = []
    @State private var editingHost: SSHHost?
    @State private var showEditor = false
    @State private var llmConfigured = false

    var body: some View {
        Form {
            // 快捷键置于首项：与截图/剪贴板/翻译等模块统一（全局约定）
            ModuleHotkeySection(moduleID: "terminal", entries: ModuleHotkeys.entries(for: "terminal"))

            Section("外观") {
                Stepper("字体大小：\(Int(fontSize))pt", value: $fontSize, in: 10...20)
                    .onChange(of: fontSize) { _, _ in applySettings() }
                Text("已打开的标签即时生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("行为") {
                Stepper("回滚缓冲：\(Int(scrollback)) 行", value: $scrollback, in: 1000...100000, step: 1000)
                    .onChange(of: scrollback) { _, _ in applySettings() }
                Toggle("Option 作为 Meta 键", isOn: $optionAsMeta)
                    .onChange(of: optionAsMeta) { _, _ in applySettings() }
                Toggle("选中即复制", isOn: $copyOnSelect)
                    .onChange(of: copyOnSelect) { _, _ in applySettings() }
                if copyOnSelect {
                    Text("松开鼠标就把选中的内容拷贝到剪贴板（拖选、双击选词、三击选行都会），会覆盖剪贴板原有内容")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("AI 命令助手") {
                LabeledContent("LLM") {
                    HStack(spacing: DS.Space.s2) {
                        Text(llmConfigured ? "已配置" : "未配置")
                            .foregroundStyle(llmConfigured ? .green : .secondary)
                        Button("配置…") { ModuleSettingsShortcut.open(moduleID: "translate") }
                            .controlSize(.small)
                    }
                }
                Text("与 AI 翻译共用同一套 LLM 配置（地址 / Key / 模型在「翻译」页）；提问会连同你粘贴的内容发到该服务商。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("SSH 主机") {
                ForEach(hosts) { host in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.name)
                            Text("\(host.user)@\(host.host)\(host.port != 22 ? ":\(host.port)" : "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            SSHStore.shared.delete(id: host.id)
                            hosts = SSHStore.shared.all()
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { offsets in
                    for offset in offsets {
                        SSHStore.shared.delete(id: hosts[offset].id)
                    }
                    hosts = SSHStore.shared.all()
                }
                Button("添加主机…") {
                    editingHost = SSHHost(id: Int64(Date().timeIntervalSince1970), name: "", host: "", port: 22, user: "root", keyPath: "")
                    showEditor = true
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("终端")
        .onAppear {
            hosts = SSHStore.shared.all()
            llmConfigured = LLMClient().isConfigured
        }
        .sheet(isPresented: $showEditor) {
            if let host = editingHost {
                SSHHostEditor(host: host) { saved in
                    SSHStore.shared.add(saved)
                    hosts = SSHStore.shared.all()
                    showEditor = false
                }                 onCancel: {
                    showEditor = false
                }
            }
        }
    }

    /// 把字号 / 回滚 / Option-Meta / 选中即复制推给已存在的终端视图（原先只在建会话时读一次）
    private func applySettings() {
        TerminalSessionsViewModel.applySettings()
    }
}

/// SSH 主机编辑器
private struct SSHHostEditor: View {
    @State var host: SSHHost
    let onSave: (SSHHost) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("SSH 主机").font(.headline)
            Form {
                TextField("名称（如：生产服务器）", text: $host.name)
                TextField("主机地址", text: $host.host)
                Stepper("端口：\(host.port)", value: $host.port, in: 1...65535)
                TextField("用户名", text: $host.user)
                TextField("私钥路径（可选，如 ~/.ssh/id_rsa）", text: $host.keyPath)
            }
            HStack {
                Button("取消", action: onCancel)
                Button("保存") {
                    onSave(host.trimmed)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!host.isValid)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
