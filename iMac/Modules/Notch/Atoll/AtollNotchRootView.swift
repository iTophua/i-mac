import AppKit
import SwiftUI
import UniformTypeIdentifiers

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
    @ObservedObject private var sneakPeek = NotchSneakPeek.shared

    enum NotchTab: String, CaseIterable {
        case media = "媒体"
        case timer = "计时器"
        case calendar = "日历"
        case shelf = "暂存"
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

                // 换歌 peek（闭合态右侧展开迷你歌曲条）
                if !isExpanded, sneakPeek.peeking {
                    HStack(spacing: 0) {
                        Spacer()
                        SneakPeekBar(title: sneakPeek.trackTitle, artist: sneakPeek.trackArtist)
                    }
                    .padding(.leading, 200)
                    .offset(y: 6)
                    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: sneakPeek.peeking)
                    .allowsHitTesting(false)
                }

                // 充电实时活动（闭合态：右侧闪电指示 + 呼吸）
                if !isExpanded, collector.latest.batteryCharging, collector.latest.batteryPercent >= 0 {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                            .opacity(0.4 + 0.6 * sin(Date().timeIntervalSince1970 * 2.2)) // 呼吸
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                        Text("\(Int(collector.latest.batteryPercent))%")
                            .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(false)
                }

                if isExpanded {
                    expandedContent
                        .padding(.horizontal, 14)
                        .padding(.top, 44)
                        .padding(.bottom, 16)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(.spring(response: NotchSettings.animationDuration, dampingFraction: 0.82), value: isExpanded)
            .onDrop(of: [.text, .image, .fileURL], isTargeted: $dropTargeting) { providers in
                if dropTargeting && !isExpanded {
                    controllerHolder.controller?.expandForDrop()
                }
                handleDrop(providers)
                return true
            }
        }
    }

    // MARK: - 拖放接收

    private func handleDrop(_ providers: [NSItemProvider]) {
        var handled = false
        for provider in providers {
            if provider.canLoadObject(ofClass: NSImage.self), !handled {
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage else { return }
                    Task { @MainActor in
                        NotchShelfModel.shared.add(image: image)
                        selectedTab = .shelf
                    }
                }
                handled = true
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
                    guard let urlData = data as? Data,
                          let url = URL(dataRepresentation: urlData, relativeTo: nil)
                    else { return }
                    Task { @MainActor in
                        NotchShelfModel.shared.add(fileURLs: [url])
                        selectedTab = .shelf
                    }
                }
                continue
            }
            if provider.canLoadObject(ofClass: String.self) {
                provider.loadObject(ofClass: String.self) { object, _ in
                    guard let text = object as? String else { return }
                    Task { @MainActor in
                        NotchShelfModel.shared.add(text: text)
                        selectedTab = .shelf
                    }
                }
            }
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

            ScrollView {
                Group {
                    switch selectedTab {
                    case .media: mediaView
                    case .timer: NotchTimerTab()
                    case .calendar: NotchCalendarTab()
                    case .shelf: NotchShelfTab()
                    case .stats: statsGrid
                    case .clipboard: clipboardList
                    }
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            reloadClipboard()
            refreshNowPlaying()
            NotchSneakPeek.shared.activate()
        }
        .onChange(of: clipboardMonitor.capturedCount) { _, _ in reloadClipboard() }
        .onChange(of: selectedTab) { _, newTab in
            if newTab == .media { refreshNowPlaying() }
        }
        .onDisappear { NotchCalendarModel.shared.deactivate() }
    }

    // MARK: - 媒体（Atoll 完整音乐卡：封面/拖拽进度/随机/循环）

    /// 拖拽进度本地状态
    @State private var draggingProgress: Double?
    /// 拖放目标态
    @State private var dropTargeting = false

    @ViewBuilder
    private var mediaView: some View {
        if MediaRemoteBridge.shared.isAvailable {
            if let playing = nowPlaying {
                HStack(spacing: DS.Space.s4) {
                    // 封面（有真实封面用封面，否则渐变占位）；换歌翻转
                    ZStack {
                        if let artwork = playing.artwork {
                            Image(nsImage: artwork)
                                .resizable().scaledToFill()
                                .frame(width: 92, height: 92)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [.pink.opacity(0.75), .purple.opacity(0.65)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 92, height: 92)
                                .overlay {
                                    Image(systemName: "music.note")
                                        .font(.system(size: 34))
                                        .foregroundStyle(.white)
                                }
                        }
                    }
                    .rotation3DEffect(
                        .degrees(playing.isPlaying ? 0 : -8),
                        axis: (x: 0, y: 1, z: 0)
                    )
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
                    .id(playing.title ?? "track") // 换歌重置动画

                    VStack(alignment: .leading, spacing: DS.Space.s2) {
                        Text(playing.title ?? "未知曲目")
                            .font(.system(.body, design: .rounded).weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text([playing.artist, playing.album].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)

                        // 进度（拖拽跳转）
                        if let elapsed = playing.elapsed, let duration = playing.duration, duration > 0 {
                            let progress = draggingProgress ?? (elapsed / duration)
                            VStack(spacing: 3) {
                                GeometryReader { proxy in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(.white.opacity(0.14))
                                        Capsule()
                                            .fill(.white.opacity(0.85))
                                            .frame(width: proxy.size.width * CGFloat(progress))
                                    }
                                    .frame(height: 5)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                draggingProgress = min(1, max(0, value.location.x / max(proxy.size.width, 1)))
                                            }
                                            .onEnded { value in
                                                let target = min(1, max(0, value.location.x / max(proxy.size.width, 1)))
                                                MediaRemoteBridge.shared.seek(to: target * duration)
                                                draggingProgress = nil
                                                refreshNowPlaying(after: 0.4)
                                            }
                                    )
                                }
                                .frame(height: 5)
                                HStack {
                                    Text(timeString(progress * duration))
                                    Spacer()
                                    Text("-" + timeString(max(0, duration - progress * duration)))
                                }
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                            }
                        }

                        // 控制 + 随机/循环
                        HStack(spacing: DS.Space.s3) {
                            notchMediaButton(playing.isShuffled ? "shuffle" : "shuffle", tint: playing.isShuffled ? .white : .white.opacity(0.45)) {
                                MediaRemoteBridge.shared.setShuffle(!playing.isShuffled)
                                refreshNowPlaying(after: 0.3)
                            }
                            .background(
                                Capsule().fill(.white.opacity(playing.isShuffled ? 0.18 : 0))
                            )

                            notchMediaButton("backward.fill") { MediaRemoteBridge.shared.send(.previous); refreshNowPlaying(after: 0.3) }

                            notchMediaButton(playing.isPlaying ? "pause.fill" : "play.fill", size: 20) {
                                MediaRemoteBridge.shared.send(.toggle)
                                refreshNowPlaying(after: 0.3)
                            }
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(.white.opacity(0.12)))

                            notchMediaButton("forward.fill") { MediaRemoteBridge.shared.send(.next); refreshNowPlaying(after: 0.3) }

                            notchMediaButton(repeatIcon(playing.repeatMode), tint: playing.repeatMode > 0 ? .white : .white.opacity(0.45)) {
                                // 关 → 列表 → 单曲 → 关（Atoll 循环）
                                let next = playing.repeatMode == 0 ? 3 : (playing.repeatMode == 3 ? 2 : 0)
                                MediaRemoteBridge.shared.setRepeat(next)
                                refreshNowPlaying(after: 0.3)
                            }
                            .background(
                                Capsule().fill(.white.opacity(playing.repeatMode > 0 ? 0.18 : 0))
                            )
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

    private func repeatIcon(_ mode: Int) -> String {
        switch mode {
        case 2: return "repeat.1"
        default: return "repeat"
        }
    }

    private func notchMediaButton(_ icon: String, size: CGFloat = 16, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundStyle(tint)
                .frame(height: 34)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 监控

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: DS.Space.s2) {
            notchMetric(GradientTile.cpu, "cpu", "CPU", "\(Int(collector.latest.cpuUsage * 100))%")
            notchMetric(GradientTile.memory, "brain", "内存", ByteCountFormatter.string(fromByteCount: collector.latest.memoryUsed, countStyle: .memory))
            notchMetric(GradientTile.network, "network", "网速", "↓\(rateText(collector.latest.networkDownBytesPerSec))")
            batteryTile
        }
    }

    private var batteryTile: some View {
        let latest = collector.latest
        let charging = latest.batteryCharging && latest.batteryPercent >= 0
        return HStack(spacing: DS.Space.s2) {
            ZStack {
                if charging {
                    Circle()
                        .stroke(Color.green.opacity(0.35), lineWidth: 2)
                        .opacity(0.4 + 0.6 * sin(Date().timeIntervalSince1970 * 2.2))
                }
                GradientTile(
                    systemImage: charging ? "bolt.batteryblock.fill" : "battery.100",
                    colors: GradientTile.battery,
                    size: 30
                )
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("电池")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.45))
                Text(latest.batteryPercent >= 0 ? "\(Int(latest.batteryPercent))%" : "—")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.default, value: latest.batteryPercent)
            }
            Spacer()
        }
        .padding(DS.Space.s2)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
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
