import AppKit
import SwiftUI

/// 换歌自动预览（Atoll sneak peek 轻量版）：
/// 播放中换歌时，闭合刘海短暂展开迷你歌曲条（2.5 秒自动收回）。
@MainActor
final class NotchSneakPeek: ObservableObject {
    static let shared = NotchSneakPeek()

    @Published private(set) var peeking = false
    @Published private(set) var trackTitle: String = ""
    @Published private(set) var trackArtist: String = ""

    private var lastTrackKey: String = ""
    private var dismissTask: Task<Void, Never>?
    private var pollTimer: Timer?

    /// 设置开关（Atoll showSneakPeekOnTrackChange）
    var enabled: Bool {
        UserDefaults.standard.object(forKey: "notch.sneakPeek") == nil
            ? true
            : UserDefaults.standard.bool(forKey: "notch.sneakPeek")
    }

    private init() {}

    /// 启动轮询（跟随播放状态变化）
    func activate() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func deactivate() {
        pollTimer?.invalidate()
        pollTimer = nil
        dismiss()
    }

    private func poll() {
        guard enabled, MediaRemoteBridge.shared.isAvailable else { return }
        Task { @MainActor in
            guard let playing = await MediaRemoteBridge.shared.nowPlaying() else { return }
            let key = "\(playing.title ?? "")|\(playing.artist ?? "")"
            defer { self.lastTrackKey = key }

            guard key != self.lastTrackKey else { return }
            guard !key.isEmpty, key != "|" else { return }
            guard playing.isPlaying else { return }

            // 换歌 → peek
            self.show(title: playing.title ?? "", artist: playing.artist ?? "")
        }
    }

    private func show(title: String, artist: String) {
        trackTitle = title
        trackArtist = artist
        peeking = true

        dismissTask?.cancel()
        dismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self.peeking = false
        }
    }

    func dismiss() {
        dismissTask?.cancel()
        peeking = false
    }
}

/// 迷你歌曲条（peek 态叠加在闭合岛右侧展开）
struct SneakPeekBar: View {
    let title: String
    let artist: String

    var body: some View {
        HStack(spacing: DS.Space.s2) {
            Image(systemName: "music.note")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(maxWidth: 180, alignment: .leading)
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.92))
                .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        )
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
