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

            ScrollView {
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

    private func ask() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running else { return }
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
                    messages: [.init(role: "user", content: text)],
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
            }

            Section("行为") {
                Stepper("回滚缓冲：\(Int(scrollback)) 行", value: $scrollback, in: 1000...100000, step: 1000)
                Toggle("Option 作为 Meta 键", isOn: $optionAsMeta)
                if optionAsMeta {
                    Text("开启后终端内 ⌥ 组合键发送 ESC 前缀（emacs/bash 元键），需新标签生效")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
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
                } onCancel: {
                    showEditor = false
                }
            }
        }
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
