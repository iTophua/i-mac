import AppKit
import SwiftUI

/// 灵动岛内容（WP33 Atoll 风格版）：
/// 真 NotchShape（Atoll 原版形状，顶部方角+底部圆角可动画）、纯黑岛体、
/// 内容卡片为黑底白玻璃（.white.opacity 层次）、媒体/监控/剪贴板三 tab。
struct NotchRootView: View {
    @ObservedObject var controllerHolder: AtollNotchWindowController.Holder
    @ObservedObject private var collector = MetricsCollector.shared
    @ObservedObject private var clipboardMonitor = ClipboardMonitor.shared
    @State private var recentItems: [ClipboardItem] = []
    @State private var selectedTab: NotchTab = NotchTab(rawValue: NotchSettings.defaultTab) ?? .media
    @State private var nowPlaying: MediaRemoteBridge.NowPlaying?

    enum NotchTab: String, CaseIterable {
        case media = "媒体"
        case stats = "监控"
        case clipboard = "剪贴板"
    }

    var body: some View {
        GeometryReader { geometry in
            let isExpanded = geometry.size.height > 80
            ZStack {
                // 岛体：Atoll 纯黑 + 微渐变
                NotchShape(topCornerRadius: 6, bottomCornerRadius: isExpanded ? NotchSettings.bottomCornerRadius : 6)
                    .fill(
                        LinearGradient(
                            colors: [Color.black, Color(white: 0.08)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .overlay {
                        NotchShape(topCornerRadius: 6, bottomCornerRadius: isExpanded ? NotchSettings.bottomCornerRadius : 6)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                    }
                    .shadow(color: NotchSettings.enableShadow ? .black.opacity(isExpanded ? 0.5 : 0.25) : .clear, radius: isExpanded ? 24 : 8, y: isExpanded ? 12 : 3)

                if isExpanded {
                    expandedContent
                        .padding(.horizontal, 14)
                        .padding(.top, 44)
                        .padding(.bottom, 16)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(.spring(response: NotchSettings.animationDuration, dampingFraction: 0.82), value: isExpanded)
        }
    }

    // MARK: - 展开内容

    private var expandedContent: some View {
        VStack(spacing: DS.Space.s3) {
            // tab 栏（岛体上部，贴刘海下沿）
            HStack(spacing: DS.Space.s2) {
                ForEach(NotchTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue)
                        .font(.system(size: 11, weight: selectedTab == tab ? .semibold : .regular))
                        .foregroundStyle(selectedTab == tab ? .white : .white.opacity(0.45))
                        .padding(.horizontal, DS.Space.s3)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(.white.opacity(selectedTab == tab ? 0.14 : 0.03))
                        )
                        .onTapGesture { selectedTab = tab }
                }
                Spacer()
                Text(hostUptimeText)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.3))
            }

            Group {
                switch selectedTab {
                case .media: mediaView
                case .stats: statsGrid
                case .clipboard: clipboardList
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            reloadClipboard()
            refreshNowPlaying()
        }
        .onChange(of: clipboardMonitor.capturedCount) { _, _ in reloadClipboard() }
        .onChange(of: selectedTab) { _, newTab in
            if newTab == .media { refreshNowPlaying() }
        }
    }

    // MARK: - 媒体（Atoll 音乐卡风格）

    @ViewBuilder
    private var mediaView: some View {
        if MediaRemoteBridge.shared.isAvailable {
            if let playing = nowPlaying {
                HStack(spacing: DS.Space.s4) {
                    // 专辑位（Atoll 同款大圆角方块 + 呼吸）
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [.pink.opacity(0.75), .purple.opacity(0.65)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 84, height: 84)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: 32))
                                .foregroundStyle(.white)
                        }
                        .rotation3DEffect(
                            .degrees(playing.isPlaying ? 0 : -8),
                            axis: (x: 0, y: 1, z: 0)
                        )

                    VStack(alignment: .leading, spacing: DS.Space.s2) {
                        Text(playing.title ?? "未知曲目")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text([playing.artist, playing.album].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)

                        // 进度
                        if let elapsed = playing.elapsed, let duration = playing.duration, duration > 0 {
                            VStack(spacing: 3) {
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.white.opacity(0.14))
                                        Capsule()
                                            .fill(.white.opacity(0.85))
                                            .frame(width: proxy.size.width * CGFloat(elapsed / duration))
                                    }
                                }
                                .frame(height: 4)
                                HStack {
                                    Text(timeString(elapsed))
                                    Spacer()
                                    Text("-" + timeString(max(0, duration - elapsed)))
                                }
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                            }
                        }

                        // 控制
                        HStack(spacing: DS.Space.s4) {
                            notchMediaButton("backward.fill") { MediaRemoteBridge.shared.send(.previous); refreshNowPlaying(after: 0.3) }
                            notchMediaButton(playing.isPlaying ? "pause.fill" : "play.fill", size: 20) {
                                MediaRemoteBridge.shared.send(.toggle)
                                refreshNowPlaying(after: 0.3)
                            }
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(.white.opacity(0.12)))
                            notchMediaButton("forward.fill") { MediaRemoteBridge.shared.send(.next); refreshNowPlaying(after: 0.3) }
                        }
                    }
                    Spacer()
                }
                .padding(DS.Space.s4)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.white.opacity(0.05))
                )
            } else {
                emptyHint("music.note.list", "没有正在播放的内容")
            }
        } else {
            emptyHint("exclamationmark.triangle", "MediaRemote 框架不可用")
        }
    }

    private func notchMediaButton(_ icon: String, size: CGFloat = 16, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 监控

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DS.Space.s2) {
            notchMetric(GradientTile.cpu, "cpu", "CPU", "\(Int(collector.latest.cpuUsage * 100))%")
            notchMetric(GradientTile.memory, "brain", "内存", ByteCountFormatter.string(fromByteCount: collector.latest.memoryUsed, countStyle: .memory))
            notchMetric(GradientTile.network, "network", "网速", "↓\(rateText(collector.latest.networkDownBytesPerSec))")
            notchMetric(GradientTile.battery, "battery.100", "电池", collector.latest.batteryPercent >= 0 ? "\(Int(collector.latest.batteryPercent))%" : "—")
        }
    }

    private func notchMetric(_ tile: [Color], _ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: DS.Space.s2) {
            GradientTile(systemImage: symbol, colors: tile, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.45))
                Text(value)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.default, value: value)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer()
        }
        .padding(DS.Space.s2)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
    }

    // MARK: - 剪贴板

    private var clipboardList: some View {
        VStack(spacing: DS.Space.s1) {
            if recentItems.isEmpty {
                emptyHint("doc.on.clipboard", "复制点什么吧")
            }
            ForEach(recentItems.prefix(6)) { item in
                Button {
                    PasteService.paste(item, plainTextOnly: false, blobStore: .shared)
                } label: {
                    HStack(spacing: DS.Space.s2) {
                        Image(systemName: item.type.symbolName)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                        Text(item.text ?? "图片")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                        Spacer()
                        Text(ClipboardCardView.relativeTime(item.copiedAt))
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    .padding(.horizontal, DS.Space.s2)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.05)))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 辅助

    private func emptyHint(_ icon: String, _ text: String) -> some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.white.opacity(0.35))
            Text(text)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func reloadClipboard() {
        recentItems = ClipboardStore.shared.fetch(ClipboardStore.QueryFilter(limit: 7))
    }

    private func refreshNowPlaying(after delay: Double = 0) {
        Task {
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            let playing = await MediaRemoteBridge.shared.nowPlaying()
            await MainActor.run { nowPlaying = playing }
        }
    }

    private var hostUptimeText: String {
        let uptime = ProcessInfo.processInfo.systemUptime
        let hours = Int(uptime / 3600)
        return hours > 24 ? "运行 \(hours / 24) 天" : "运行 \(hours) 小时"
    }

    private func timeString(_ interval: Double) -> String {
        String(format: "%d:%02d", Int(interval) / 60, Int(interval) % 60)
    }

    private func rateText(_ bytesPerSec: Double) -> String {
        bytesPerSec > 1_000_000
            ? String(format: "%.1fMB/s", bytesPerSec / 1_000_000)
            : String(format: "%.0fKB/s", bytesPerSec / 1000)
    }
}
