import SwiftUI

// MARK: - 流光歌词卡片

/// 主页上的「流光歌词」小组件（对标 NookX 的流光歌词）：在播时显示歌名、歌手和当前这一句歌词，
/// 上下各带一句谈出的邻句，跟着逐句滚动；没在播 / 没歌词时给提示。
/// 歌词直接用 `MusicManager` 已经加载好的那套（和收起态歌词翅膀同源），不额外发请求。
struct IslandFlowLyricsCard: View {
    @ObservedObject private var music = MusicManager.shared

    var body: some View {
        Group {
            if music.hasActiveSession {
                playing
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: 在播

    private var playing: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            lyrics
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 5) {
            Image(systemName: "music.note")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text(music.songTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(music.artistName)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
        }
        .frame(height: 15)
    }

    @ViewBuilder
    private var lyrics: some View {
        if let display = Self.displayLines(for: music) {
            VStack(spacing: 2) {
                Text(display.previous ?? " ")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(display.previous == nil ? 0 : 0.28))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                Text(display.current)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.white, Color.white.opacity(0.78)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                Text(display.next ?? " ")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(display.next == nil ? 0 : 0.32))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        } else {
            Text(waitingText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.38))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var waitingText: String {
        switch music.lyricsAvailability {
        case .loading: return "正在找歌词…"
        case .instrumental: return "纯音乐，慢慢听"
        case .unavailable: return "这首歌暂时没有歌词"
        case .timed, .untimed: return "正在等歌词…"
        }
    }

    // MARK: 没在播

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: "music.note.list")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            Text("歌词会在这里流动")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
            Text("播放音乐后，当前这一句会亮起来")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.4))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: 当前句

    struct LineDisplay {
        let previous: String?
        let current: String
        let next: String?
    }

    /// 取当前句和上下相邻的两句。有逐行时间轴就按播放进度找当前句（`elapsedTime` 是 Published，
    /// 卡片自己会跟着刷新）；只有整段歌词时按行拆开摆出来
    static func displayLines(for music: MusicManager) -> LineDisplay? {
        let lines = music.syncedLyrics
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !lines.isEmpty {
            let trimmed = music.syncedLyrics.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let index: Int
            if music.syncedLyrics.contains(where: \.isTimed) {
                let now = music.elapsedTime
                index = trimmed.lastIndex { $0.timestamp <= now + 0.15 } ?? 0
            } else {
                let raw = max(0, min(music.currentLyricIndex, music.syncedLyrics.count - 1))
                let before = music.syncedLyrics.prefix(raw + 1)
                    .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
                index = max(0, min(before - 1, lines.count - 1))
            }
            let current = lines[max(0, min(index, lines.count - 1))]
            let previous = index > 0 ? lines[index - 1] : nil
            let next = index + 1 < lines.count ? lines[index + 1] : nil
            return LineDisplay(previous: previous, current: current, next: next)
        }
        let plain = music.currentLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        switch music.lyricsAvailability {
        case .timed, .untimed:
            guard !plain.isEmpty else { return nil }
            return LineDisplay(previous: nil, current: plain, next: nil)
        case .loading, .unavailable, .instrumental:
            return nil
        }
    }
}
