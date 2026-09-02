import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 热键录制器（Thaw/KeyboardShortcuts 风格）：点击开始录制 → 按下组合键捕获 → Esc 取消。
/// 用于快捷键设置页的可视化改键。
struct HotkeyRecorderView: View {
    let title: String
    let initialCombo: KeyCombo
    let onChange: (KeyCombo?) -> Void

    @State private var isRecording = false
    @State private var combo: KeyCombo

    init(title: String, initialCombo: KeyCombo, onChange: @escaping (KeyCombo?) -> Void) {
        self.title = title
        self.initialCombo = initialCombo
        self.onChange = onChange
        _combo = State(initialValue: initialCombo)
    }

    var body: some View {
        LabeledContent(title) {
            Button {
                isRecording.toggle()
            } label: {
                if isRecording {
                    Text("按下组合键…")
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.orange, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                } else {
                    Text(combo.isValid ? combo.displayString : "未设置")
                        .font(.system(.body, design: .monospaced))
                        .frame(minWidth: 80)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.primary.opacity(0.06))
                        )
                }
            }
            .buttonStyle(.plain)
        }
        .background(recordingCatcher(enabled: isRecording))
    }

    /// 录制态：全屏透明捕获层（局部窗口级 keyDown 监听）
    @ViewBuilder
    private func recordingCatcher(enabled: Bool) -> some View {
        if enabled {
            KeyCatcherView { event in
                let keyCode = UInt32(event.keyCode)
                let flags = event.modifierFlags

                // Esc 取消
                if keyCode == 53 {
                    isRecording = false
                    return true
                }

                let carbonFlags = KeyCombo.carbonFlags(from: flags)
                // 忽略纯修饰键按下
                if flags.isDisjoint(with: [.command, .option, .control, .shift]) {
                    return false
                }
                // 忽略修饰键本身（ keyCode 54=右Option 61=右Shift 等）
                if [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(event.keyCode) {
                    return false
                }

                let newCombo = KeyCombo(keyCode: keyCode, carbonModifiers: carbonFlags)
                if newCombo.isValid {
                    combo = newCombo
                    onChange(newCombo)
                    isRecording = false
                }
                return true
            }
            .frame(width: 0, height: 0)
        }
    }
}

/// NSView 层按键捕获
private struct KeyCatcherView: NSViewRepresentable {
    let onKey: (NSEvent) -> Bool

    final class CatcherView: NSView {
        var handler: ((NSEvent) -> Bool)?
        var monitor: Any?

        override var acceptsFirstResponder: Bool { true }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let handler else { return event }
                return handler(event) ? nil : event
            }
            window?.makeFirstResponder(self)
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.handler = onKey
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) {
        view.handler = onKey
        if view.monitor == nil {
            DispatchQueue.main.async { view.start() }
        }
    }

    static func dismantleNSView(_ view: CatcherView, coordinator: ()) {
        view.stop()
    }
}
