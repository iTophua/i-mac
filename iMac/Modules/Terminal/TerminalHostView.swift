import AppKit
import SwiftTerm
import SwiftUI

/// SwiftTerm 终端宿主视图（NSViewRepresentable）。
/// PTY 生命周期由 SwiftTerm 的 LocalProcessTerminalView 管理：
/// 抽屉隐藏不销毁视图 → 会话保活（需求：隐藏 ≠ 退出）。
struct TerminalHostView: NSViewRepresentable {
    /// 视图复用协调器：SwiftUI 重渲染不重启会话
    final class Coordinator {
        var terminalView: LocalProcessTerminalView?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        if let existing = context.coordinator.terminalView {
            return existing
        }

        let view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        view.processDelegate = TerminalDelegate.shared
        configure(view)

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        view.startProcess(
            executable: shell,
            args: ["-i"],
            environment: nil, // SwiftTerm 默认环境（含 TERM 等）
            execName: URL(fileURLWithPath: shell).lastPathComponent
        )

        context.coordinator.terminalView = view
        return view
    }

    func updateNSView(_ view: LocalProcessTerminalView, context: Context) {
        configure(view)
    }

    private func configure(_ view: LocalProcessTerminalView) {
        let fontSize = UserDefaults.standard.double(forKey: "terminal.fontSize")
        view.font = NSFont.monospacedSystemFont(
            ofSize: fontSize > 0 ? fontSize : 13,
            weight: .regular
        )
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
    }
}

/// 进程事件代理
final class TerminalDelegate: NSObject, LocalProcessTerminalViewDelegate {
    static let shared = TerminalDelegate()

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        NSLog("[iMac] 终端会话结束 exit=\(exitCode.map(String.init) ?? "?")")
    }
}

/// 终端抽屉内容（标题栏 + 终端区）
struct TerminalDrawerView: View {
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("终端", systemImage: "terminal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("⌥⇧Space 隐藏 · 会话保持运行")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider().opacity(0.4)
            TerminalHostView()
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
