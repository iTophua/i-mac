import AppKit
import SwiftUI

/// AI 命令助手：描述需求或粘贴报错 → LLM 生成命令/解释 → 插入终端。
/// 复用 LLM 基建（与翻译模块共享 API 配置）。
struct TerminalAssistantView: View {
    let onInsert: (String) -> Void

    @State private var input = ""
    @State private var answer = ""
    @State private var running = false
    @FocusState private var focused: Bool

    /// 从回答中提取的命令（``` 代码块内容）
    @State private var extractedCommand: String?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "sparkles")
                    .foregroundStyle(.tint)
                TextField("描述要执行的命令，或粘贴报错信息…", text: $input, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...5)
                    .focused($focused)
                    .onSubmit { ask() }
                Button {
                    ask()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || running)
            }

            Divider()

            ScrollViewReader { proxy in
                answerScroll(proxy: proxy)
            }

            if let command = extractedCommand, !running {
                Button {
                    onInsert(command)
                } label: {
                    Label("插入终端（不自动回车）", systemImage: "terminal")
                }
                .buttonStyle(.borderedProminent)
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
                if running {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("思考中…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if answer.isEmpty {
                    Text("例如：找出当前目录最大的 10 个文件\n或者粘贴一段编译报错让它解释")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 24)
                } else {
                    Text(answer)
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
        .onChange(of: answer) { _, _ in
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
        .onChange(of: running) { _, newValue in
            if newValue { proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom) }
        }
    }

    private static let bottomAnchorID = "assistant.bottom"

    private func ask() {
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !running else { return }
        running = true
        answer = ""
        extractedCommand = nil

        let system = """
        你是 macOS/zsh 命令行助手。用户描述需求或粘贴报错。
        回答格式：先用一两句话解释；然后给出可直接执行的命令，命令必须放在单独的 ```bash 代码块中。
        解释使用中文，命令不加注释除非必要。不确定时说明风险。
        """
        Task {
            do {
                var result = ""
                let stream = LLMClient().streamChat(
                    messages: [.init(role: "user", content: input)],
                    system: system
                )
                for try await chunk in stream {
                    result += chunk
                    await MainActor.run {
                        answer = result
                    }
                }
                await MainActor.run {
                    extractedCommand = Self.firstCodeBlock(in: result)
                    running = false
                }
            } catch {
                await MainActor.run {
                    answer = "请求失败：\(error.localizedDescription)"
                    running = false
                }
            }
        }
    }

    /// 提取第一个 ``` 代码块
    static func firstCodeBlock(in text: String) -> String? {
        guard let start = text.range(of: "```"),
              let lineEnd = text[start.upperBound...].firstIndex(of: "\n")
        else { return nil }
        let afterLanguage = text.index(after: lineEnd)
        let remainder = text[afterLanguage...]
        guard let end = remainder.range(of: "```") else {
            return remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let block = String(remainder[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return block.isEmpty ? nil : block
    }
}

/// 终端设置页：字号/回滚/光标闪烁 + SSH 主机管理
struct TerminalSettingsView: View {
    @AppStorage("terminal.fontSize") private var fontSize = 13.0
    @AppStorage("terminal.scrollback") private var scrollback = 10000.0
    @AppStorage("terminal.optionAsMeta") private var optionAsMeta = false
    @State private var hosts: [SSHHost] = []
    @State private var editingHost: SSHHost?
    @State private var showEditor = false

    var body: some View {
        Form {
            // 快捷键置于首项：与截图/剪贴板/翻译等模块统一（全局约定）
            ModuleHotkeySection(moduleID: "terminal", entries: ModuleHotkeys.entries(for: "terminal"))

            Section("外观") {
                Stepper("字体大小：\(Int(fontSize))pt", value: $fontSize, in: 10...20)
                    .onChange(of: fontSize) { _, _ in applyAppearance() }
                Text("已打开的标签即时生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("行为") {
                VStack(alignment: .leading, spacing: 6) {
                    Stepper("回滚缓冲：\(Int(scrollback)) 行", value: $scrollback, in: 1000...100000, step: 1000)
                    // 回滚缓冲是会话构造时一次性传给终端实例的，热改不了
                    Text("回滚缓冲在会话创建时固定，对新标签生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("Option 作为 Meta 键", isOn: $optionAsMeta)
                    .onChange(of: optionAsMeta) { _, _ in applyAppearance() }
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
        .onAppear { hosts = SSHStore.shared.all() }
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

    /// 把字号/Option-Meta 推给已存在的终端视图（两者原先只在建会话时读一次）
    private func applyAppearance() {
        TerminalSessionsViewModel.applyAppearance()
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
                    let trimmed = host
                    onSave(trimmed)
                }
                .buttonStyle(.borderedProminent)
                .disabled(host.name.isEmpty || host.host.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }
}
