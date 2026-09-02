import AppKit
import SwiftUI
import UserNotifications

/// 计时器模型：倒计时 + 预设 + 完成提醒（Atoll Timer 功能核心，轻量重写）
@MainActor
final class NotchTimerModel: ObservableObject {
    static let shared = NotchTimerModel()

    struct Preset: Identifiable, Equatable {
        var id = UUID()
        let minutes: Int
        let label: String
    }

    @Published var remaining: TimeInterval = 0
    @Published var isRunning = false
    @Published var presets: [Preset] = [
        Preset(minutes: 5, label: "5 分钟"),
        Preset(minutes: 10, label: "10 分钟"),
        Preset(minutes: 15, label: "15 分钟"),
        Preset(minutes: 25, label: "番茄 25"),
        Preset(minutes: 45, label: "45 分钟"),
    ]

    private var endDate: Date?
    private var ticker: Timer?

    private init() {
        if let raw = UserDefaults.standard.string(forKey: "notch.timer.presets") {
            let parts = raw.split(separator: ",").compactMap { Int($0) }
            if parts.count >= 2 {
                presets = parts.map { Preset(minutes: $0, label: "\($0) 分钟") }
            }
        }
    }

    func start(minutes: Int) {
        start(seconds: TimeInterval(minutes * 60))
    }

    func start(seconds: TimeInterval) {
        endDate = Date().addingTimeInterval(seconds)
        remaining = seconds
        isRunning = true
        ticker?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    func pause() {
        guard isRunning else { return }
        isRunning = false
        ticker?.invalidate()
        ticker = nil
        if let endDate {
            remaining = max(0, endDate.timeIntervalSinceNow)
        }
        endDate = nil
    }

    func resume() {
        guard !isRunning, remaining > 0 else { return }
        start(seconds: remaining)
    }

    func reset() {
        isRunning = false
        ticker?.invalidate()
        ticker = nil
        endDate = nil
        remaining = 0
    }

    private func tick() {
        guard let endDate else { return }
        remaining = max(0, endDate.timeIntervalSinceNow)
        if remaining <= 0 {
            reset()
            notifyDone()
        }
    }

    private func notifyDone() {
        NSSound.beep()
        // 现代通知走 UserNotifications（已在 MonitorAlerts 申请过授权）
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let content = UNMutableNotificationContent()
            content.title = "计时器完成"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "notch.timer.done",
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }

    func addPreset(minutes: Int) {
        presets.append(Preset(minutes: minutes, label: "\(minutes) 分钟"))
        savePresets()
    }

    func removePreset(_ preset: Preset) {
        presets.removeAll { $0.id == preset.id }
        savePresets()
    }

    private func savePresets() {
        let raw = presets.map(\.minutes).map(String.init).joined(separator: ",")
        UserDefaults.standard.set(raw, forKey: "notch.timer.presets")
    }

    var displayText: String {
        let total = Int(remaining.rounded())
        let minutes = total / 60
        let seconds = total % 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    var progress: Double {
        guard let endDate, isRunning else { return 0 }
        let total = endDate.timeIntervalSinceNow + remaining
        return total > 0 ? remaining / total : 0
    }
}

/// 计时器 tab（Atoll NotchTimerView 风格：大倒计时 + 环形进度 + 预设）
struct NotchTimerTab: View {
    @ObservedObject private var model = NotchTimerModel.shared
    @State private var customMinutes = 10

    var body: some View {
        VStack(spacing: DS.Space.s3) {
            // 大倒计时 + 环形进度
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.1), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: 1 - min(1, model.remaining / max(1, totalSecondsForProgress)))
                    .stroke(
                        LinearGradient(colors: [.orange, .yellow], startPoint: .top, endPoint: .bottom),
                        style: StrokeStyle(lineWidth: 6, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Text(model.displayText)
                    .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .frame(width: 120, height: 120)

            // 控制
            HStack(spacing: DS.Space.s3) {
                if model.isRunning {
                    notchTimerButton("pause.fill") { model.pause() }
                    notchTimerButton("stop.fill") { model.reset() }
                } else if model.remaining > 0 {
                    notchTimerButton("play.fill") { model.resume() }
                    notchTimerButton("arrow.counterclockwise") { model.reset() }
                }
            }

            // 预设
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DS.Space.s2) {
                    ForEach(model.presets) { preset in
                        Button {
                            model.start(minutes: preset.minutes)
                        } label: {
                            Text(preset.label)
                                .font(.caption)
                                .foregroundStyle(.white)
                                .padding(.horizontal, DS.Space.s3)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(.white.opacity(0.08)))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("删除预设", role: .destructive) {
                                model.removePreset(preset)
                            }
                        }
                    }
                }
            }

            // 自定义
            HStack(spacing: DS.Space.s2) {
                Stepper("", value: $customMinutes, in: 1...180)
                    .labelsHidden()
                Text("\(customMinutes) 分钟")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                Button("开始") {
                    model.start(minutes: customMinutes)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(.orange)
            }
        }
        .padding(.top, DS.Space.s2)
    }

    private var totalSecondsForProgress: Double {
        max(model.remaining, 1)
    }

    private func notchTimerButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

