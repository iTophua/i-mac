import AppKit
import Defaults
import SwiftUI

// MARK: - 流光声域：主页

/// 流光声域主页。段和行的顺序对着 NookX 的流光声域页：横幅 → 歌词卡片 → 右侧音频样式 → 音乐来源，
/// 「音乐来源」段末尾的「更多播放器」通向它的子页（`IslandFlowSoundPlayersPage`）。
/// NookX 主页上有、这里没有的：十种「右侧音频样式」和整段「歌词弹幕」（都还没做，不做假开关）。NookX 主页没有、上游才有的：速览两行跟在后面，其余收进
/// 「更多音乐设置」子页（`IslandFlowSoundMorePage`）。每一段是一个独立的 struct，别让整页的泛型嵌得太深
struct IslandFlowSoundPage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            banner
            IslandFlowSoundLyricsCard()
            IslandFlowSoundAudioStyleSection()
            IslandFlowSoundHomeSourceSection()
            IslandFlowSoundSneakPeekSection()
            IslandFlowSoundMoreSection()
        }
    }

    /// 顶上的横幅（对标 NookX 流光声域页顶上那条）：一段壁纸，贴顶是收起态的岛——
    /// 左边翅膀写着「歌词会显示在这里」，刘海里一块封面，右边隔开一段是频谱
    private var banner: some View {
        ZStack(alignment: .top) {
            IslandWallpaper()
            GeometryReader { proxy in
                let size = getClosedNotchSize(screen: nil)
                let notch = CGSize(width: size.width, height: size.height)
                let center = CGPoint(x: proxy.size.width / 2, y: 10)
                HStack(spacing: 0) {
                    UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, style: .continuous)
                        .fill(.black)
                        .frame(width: 190, height: 34)
                        .overlay {
                            HStack(spacing: 8) {
                                Text("歌词会显示在这里")
                                    .font(IslandTheme.Typography.rowStrong)
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "chart.bar.doc.horizontal")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.8))
                            }
                            .padding(.horizontal, 14)
                        }
                    NotchShape(topCornerRadius: 0, bottomCornerRadius: 9)
                        .fill(.black)
                        .frame(width: notch.width, height: notch.height)
                        .overlay(alignment: .top) {
                            HStack(spacing: 6) {
                                IslandTile("music.note", tint: .indigo, size: 18, radius: 5)
                                Capsule().fill(.white.opacity(0.35)).frame(width: 46, height: 6)
                            }
                            .padding(.top, 8)
                        }
                }
                .frame(height: notch.height, alignment: .top)
                .position(x: center.x - notch.width / 2, y: center.y + notch.height / 2)
                // 右侧的频谱块
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.black)
                    .frame(width: 92, height: notch.height - 4)
                    .overlay {
                        HStack(spacing: 3) {
                            ForEach(0..<9, id: \.self) { index in
                                Capsule().fill(.white.opacity(0.55)).frame(width: 2.5, height: CGFloat(7 + (index * 5) % 13))
                            }
                        }
                    }
                    .position(x: center.x + notch.width / 2 + 30 + 46, y: center.y + (notch.height - 4) / 2)
            }
        }
        .frame(height: 96)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, -IslandTheme.Metric.cardBleed)
        .overlay(alignment: .bottomLeading) {
            Text("收起态预览")
                .font(IslandTheme.Typography.subtitle)
                .foregroundStyle(.white.opacity(0.85))
                .shadow(color: .black.opacity(0.5), radius: 3)
                .padding(10)
        }
    }
}

/// 第一张卡片，对着 NookX 横幅下面那张（显示歌词 / 歌词位置）。NookX 这张卡片没有段标题，这里标题给空串：
/// 不画标题行和段级的「重置」，横幅下面直接是卡片；三个键照旧往上报，页头的「重置」管得到。
/// 哪一行灰了，副标题换成先去哪儿开（「显示歌词」靠的两样分别在通用设置页和「更多音乐设置」子页里）
private struct IslandFlowSoundLyricsCard: View {
    @Default(.enableLyrics) private var enableLyrics
    @Default(.islandWingLyrics) private var wingLyrics
    @Default(.islandCompactShowSongName) private var showSongName
    @Default(.islandCompactMusicTextPlacement) private var textPlacement
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI

    var body: some View {
        IslandSection("", reset: IslandReset([
            .init(.enableLyrics), .init(.islandWingLyrics),
            .init(.islandCompactShowSongName), .init(.islandCompactMusicTextPlacement),
        ])) {
            IslandIconRow(
                tile: IslandTile("music.note.list", tint: .indigo, size: 26, radius: 7),
                title: "显示歌词",
                subtitle: lyricsSubtitle,
                enabled: !enableMinimalisticUI && showStandardMediaControls
            ) {
                IslandToggle(isOn: $enableLyrics, label: "显示歌词")
            }
            IslandIconRow(
                tile: IslandTile("music.note", tint: .pink, size: 26, radius: 7),
                title: "显示歌名",
                subtitle: compactMediaSubtitle("收起时在灵动岛显示正在播放的歌名"),
                enabled: compactMediaAvailable
            ) {
                IslandToggle(isOn: $showSongName, label: "显示歌名")
            }
            IslandIconRow(
                tile: IslandTile("music.quarternote.3", tint: .sky, size: 26, radius: 7),
                title: "收起时翅膀显示当前一句",
                subtitle: enableLyrics
                    ? "收起时显示当前这一句歌词；放主岛两侧还是旁边的小岛由下面的位置决定"
                    : "要先打开上面的「显示歌词」",
                enabled: enableLyrics
            ) {
                IslandToggle(isOn: $wingLyrics, label: "收起时翅膀显示当前一句")
            }
            IslandIconRow(
                tile: IslandTile("rectangle.split.2x1", tint: .purple, size: 26, radius: 7),
                title: "歌名与歌词位置",
                subtitle: textPlacementEnabled
                    ? "歌名和歌词显示在灵动岛两侧、主岛左侧 / 右侧，或者藏在旁边的小岛里"
                    : "要先打开「显示歌名」或「收起时翅膀显示当前一句」",
                enabled: textPlacementEnabled
            ) {
                IslandMenuPicker(
                    title: "歌名与歌词位置",
                    selection: $textPlacement,
                    options: IslandCompactMusicTextPlacement.allCases,
                    label: \.title,
                    width: 104,
                    enabled: textPlacementEnabled
                )
            }
        }
    }

    private var compactMediaAvailable: Bool {
        !enableMinimalisticUI && showStandardMediaControls
    }

    private var textPlacementEnabled: Bool {
        compactMediaAvailable && (showSongName || (enableLyrics && wingLyrics))
    }

    private func compactMediaSubtitle(_ on: String) -> String {
        if enableMinimalisticUI {
            return "现在用不了：开着极简界面。先去「通用设置 › 灵动岛」关掉极简界面"
        }
        if !showStandardMediaControls {
            return "现在用不了：灵动岛里的媒体控制关着。先去「更多音乐设置 › 播放器」打开「在灵动岛中显示媒体控制」"
        }
        return on
    }

    /// 「显示歌词」的副标题：能用时说它管什么，用不了时说先去哪儿（两个原因照上游的置灰条件）
    private var lyricsSubtitle: String {
        if enableMinimalisticUI {
            return "现在用不了：开着极简界面。先去「通用设置 › 灵动岛」关掉极简界面"
        }
        if !showStandardMediaControls {
            return "现在用不了：灵动岛里的媒体控制关着。先去「更多音乐设置 › 播放器」打开「在灵动岛中显示媒体控制」"
        }
        return "展开后的播放器里显示逐字歌词；也是翅膀歌词的总开关"
    }
}

/// 「右侧音频样式」：NookX 这里是十种样式选一；iMac 现在只有一种跟着真实声音跳的频谱，
/// 所以放的是「实时频谱」开关和柱数。频谱画在收起态播放器的右侧（上游 `musicRightWing`）
private struct IslandFlowSoundAudioStyleSection: View {
    @Default(.enableRealTimeWaveform) private var realTimeWaveform
    @Default(.visualizerBarCount) private var visualizerBarCount

    private static let barCounts = [4, 5, 6]

    var body: some View {
        IslandSection("右侧音频样式", icon: "waveform", reset: IslandReset([
            .init(.enableRealTimeWaveform), .init(.visualizerBarCount),
        ])) {
            IslandIconRow(
                tile: IslandTile("waveform", tint: .coral, size: 26, radius: 7),
                title: "实时频谱",
                subtitle: "收起时显示在灵动岛右侧，跟着正在放的声音跳动"
            ) {
                IslandToggle(isOn: $realTimeWaveform, label: "实时频谱")
            }
            IslandStackedRow(title: "可视化柱数", info: "灵动岛里跟着音乐跳的小柱子有几根") {
                IslandSegmented(selection: $visualizerBarCount, options: Self.barCounts) { count in
                    HStack(spacing: 5) {
                        IslandFlowSoundBarMark(count: count)
                        Text("\(count) 根")
                    }
                }
            }
        }
    }
}

/// 「速览」：从收起态的刘海下面掉出歌名。NookX 主页没有它，排在 NookX 有的三段后面
private struct IslandFlowSoundSneakPeekSection: View {
    @Default(.enableSneakPeek) private var sneakPeek
    @Default(.showSneakPeekOnTrackChange) private var sneakPeekOnTrackChange

    var body: some View {
        IslandSection("速览", icon: "music.note.text", reset: IslandReset([
            .init(.enableSneakPeek), .init(.showSneakPeekOnTrackChange),
        ])) {
            IslandIconRow(
                tile: IslandTile("music.note.text", tint: .lavender, size: 26, radius: 7),
                title: "显示速览",
                subtitle: "刘海下面掉出正在播放的歌名和歌手（也能用快捷键唤出来）"
            ) {
                IslandToggle(isOn: $sneakPeek, label: "显示速览")
            }
            IslandIconRow(
                tile: IslandTile("forward.end.fill", tint: .lavender, size: 26, radius: 7),
                title: "切歌时显示速览",
                subtitle: sneakPeek ? "每换一首歌掉出一次" : "要先打开上面的「显示速览」",
                enabled: sneakPeek
            ) {
                IslandToggle(isOn: $sneakPeekOnTrackChange, label: "切歌时显示速览")
            }
        }
    }
}

/// 主页末尾的去处：上游「媒体」页里 NookX 主页没有的那些段
private struct IslandFlowSoundMoreSection: View {
    @ObservedObject private var router = IslandSettingsRouter.shared

    var body: some View {
        IslandLabeledSection("slider.horizontal.3", "更多") {
            IslandCard {
                IslandNavRow(
                    tile: IslandTile(IslandDetailPage.flowSoundMore.symbol, tint: .magenta, size: 26, radius: 7),
                    title: IslandDetailPage.flowSoundMore.title,
                    subtitle: "播放器显示、媒体按钮、歌词样式、封面动效、锁屏媒体"
                ) {
                    router.go(to: .detail(.flowSoundMore))
                }
            }
        }
    }
}

// MARK: - 音乐来源

/// 主页的「音乐来源」：Apple Music、Spotify 各一行，末尾是「更多播放器」的入口（对着 NookX）。
/// 卡片下面那句说明里写着现在用的是哪个来源——在子页里选了别的来源时，主页这两行都是「未开启」
private struct IslandFlowSoundHomeSourceSection: View {
    @ObservedObject private var router = IslandSettingsRouter.shared
    @Default(.mediaController) private var mediaController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IslandSection("音乐来源", icon: "music.note.list", reset: IslandReset([.init(.mediaController)])) {
                IslandFlowSoundSourceRow(source: .appleMusic, selection: $mediaController)
                IslandFlowSoundSourceRow(source: .spotify, selection: $mediaController)
                IslandNavRow(
                    // 和子页页头是同一枚图标
                    tile: IslandTile(IslandDetailPage.flowSoundPlayers.symbol, tint: .magenta, size: 26, radius: 7),
                    title: IslandDetailPage.flowSoundPlayers.title,
                    subtitle: Self.moreTitles
                ) {
                    router.go(to: .detail(.flowSoundPlayers))
                }
            }
            IslandFlowSoundCaption(text: IslandFlowSoundSourceNote.homeText(for: mediaController))
        }
        // 换了来源要让 MusicManager 重新按偏好挑控制器（同上游的 onChange）；段落「重置」写回键时也会走到这里
        .onChange(of: mediaController) { _, _ in
            NotificationCenter.default.post(
                name: Notification.Name.mediaControllerChanged,
                object: nil
            )
        }
    }

    /// 「更多播放器」里那几个的名字（子页各行的标题，同一份叫法）
    private static let moreTitles: String = IslandFlowSoundSourceNote.morePlayers
        .map(\.localizedName)
        .joined(separator: "、")
}

/// 来源卡片下面那句说明。后半句是 NookX 的（「开启后才读取对应应用的状态」）加上 iMac 的实情（同一时间只接一个来源）；
/// 主页只有 Apple Music / Spotify 两行，选的是别的来源时前面先点名现在用的是哪个、去哪儿换
private enum IslandFlowSoundSourceNote {
    /// 「更多播放器」子页里列的几个；「正在播放」只在它还能用的时候列
    static let morePlayers: [MediaControllerType] = [.youtubeMusic, .amazonMusic, .netEaseCloudMusic, .qqMusic]

    static let headline = "开启后才读取对应应用的状态。同一时间只从一个来源读歌曲、发播放指令"

    /// 主页那张卡下面的
    static func homeText(for selection: MediaControllerType) -> String {
        switch selection {
        case .appleMusic:
            return headline
        case .spotify:
            // Spotify 的 Canvas 会话跟着「更多播放器」子页
            return "Spotify 的 Canvas 会话在「\(IslandDetailPage.flowSoundPlayers.title)」里。" + headline
        default:
            return currentSourceText(selection) + headline
        }
    }

    /// 「更多播放器」子页那张卡下面的：每一行都在眼前，只有偏好里存着一个这版不露出的来源时才要多说一句
    static func text(for selection: MediaControllerType) -> String {
        selection.isHiddenInSettings ? currentSourceText(selection) + headline : headline
    }

    /// 选的不是主页上那两行：说清楚现在用的是哪个、在哪儿换
    private static func currentSourceText(_ selection: MediaControllerType) -> String {
        let name = selection.localizedName
        let players = IslandDetailPage.flowSoundPlayers.title
        if selection.isHiddenInSettings {
            // TIDAL / Cider：旧版本里选的，这一版不再单独列出
            return "现在用的是 \(name)（旧版本里选的，这一版不再单独列出），在上面换一个来源就换掉它。"
        }
        if selection == .nowPlaying, MusicManager.shared.isNowPlayingDeprecated {
            // 键里是「正在播放」，但这台 Mac 上系统已经弃用了它：上游会改用 Apple Music 的控制器
            return "现在用的是「\(name)」：系统在这台 Mac 上已经弃用了它，实际由 Music app 兜底；想换就在上面选一个。"
        }
        return "现在用的是「\(name)」，在「\(players)」里切换。"
    }
}

/// 拨关一个来源后的去处。原则只有一个：只往键里写此刻设置里列得出来的值。系统的「正在播放」列得出来
/// （上游的探针没说它被弃用）就回它；列不出来就回偏好键的默认值。不然键里存着一个设置上看不见的值，
/// 上游再悄悄换成 Apple Music 的控制器，设置页却显示「都没开」
private enum IslandFlowSoundSourceFallback {
    /// 关掉 `source` 之后的去处。等于 `source` 自己，表示这一个此刻关不掉（它是唯一的兜底来源）
    static func afterTurningOff(_ source: MediaControllerType) -> MediaControllerType {
        if source == .nowPlaying || MusicManager.shared.isNowPlayingDeprecated {
            return Defaults.Keys.mediaController.defaultValue
        }
        return .nowPlaying
    }
}

/// 音乐来源的一行（主页的 Apple Music / Spotify 和「更多播放器」子页共用）：磁贴 + 名字 + 状态，右边是开关。
/// iMac 同一时间只从一个来源读歌曲、发播放指令，所以一个来源「开着」= 现在选的就是它：拨开一个，别的自己关上；
/// 拨关现在用的这一个，回到 `IslandFlowSoundSourceFallback` 给的出处，回不去的（唯一的兜底来源）关不掉。
/// 写键没有连带动作，发通知在外的 `.onChange(of:)` 上
private struct IslandFlowSoundSourceRow: View {
    let source: MediaControllerType
    @Binding var selection: MediaControllerType
    /// YouTube Music 那一行：系统的「正在播放」被弃用时要它单独控制，多一个去项目主页的按钮（同上游）
    var showsProjectLink = false
    /// 关不掉的那一下被拨了之后：换个身份，让开关按绑定里的值画回去
    @State private var bounced = false

    private static let youtubeMusicURL = URL(string: "https://github.com/th-ch/youtube-music")!

    var body: some View {
        // 这一个是不是此刻唯一的兜底来源（关了没处可去）
        let locked = IslandFlowSoundSourceFallback.afterTurningOff(source) == source
        IslandIconRow(
            tile: source.islandTile,
            title: source.localizedName,
            subtitle: subtitle,
            info: locked
                ? "系统的「正在播放」在这台 Mac 上用不了，它是兜底的来源，关不掉；想换就打开另一个来源"
                : nil
        ) {
            if showsProjectLink {
                IslandPillButton(title: "打开项目主页", systemImage: "arrow.up.forward.app", style: .gray) {
                    NSWorkspace.shared.open(Self.youtubeMusicURL)
                }
            }
            IslandToggle(isOn: isOn, label: source.localizedName)
                .disabled(locked)
                .id(bounced)
                // 没锁的时候给一段空文字：空的提示不弹出来
                .help(locked ? Text(verbatim: "至少要留一个来源；想换就打开另一个") : Text(verbatim: ""))
        }
    }

    /// 「● 已开启 / 未开启 · 这一个来源的一句话说明」
    private var subtitle: String {
        (selection == source ? "● 已开启" : "● 未开启") + " · " + source.islandDetail
    }

    private var isOn: Binding<Bool> {
        Binding(
            get: { selection == source },
            set: { on in
                if on {
                    selection = source
                    return
                }
                guard selection == source else { return }
                // 现读探针的结果：body 是上一次画的，点击这一下才是现在
                let fallback = IslandFlowSoundSourceFallback.afterTurningOff(source)
                if fallback == source {
                    bounced.toggle()
                } else {
                    selection = fallback
                }
            }
        )
    }
}

private extension MediaControllerType {
    /// 设置里的磁贴：对着 NookX（Apple Music 红的音符、Spotify 绿的），其余从调色板里各挑一枚不撞色的
    var islandTile: IslandTile {
        let symbol: String
        let tint: IslandTile.Tint
        switch self {
        case .appleMusic: (symbol, tint) = ("music.note", .tomato)
        case .spotify: (symbol, tint) = ("music.note.list", .green)
        case .youtubeMusic: (symbol, tint) = ("play.rectangle", .coral)
        case .amazonMusic: (symbol, tint) = ("waveform", .indigo)
        case .netEaseCloudMusic: (symbol, tint) = ("music.quarternote.3", .purple)
        case .qqMusic: (symbol, tint) = ("music.note.tv", .amber)
        case .nowPlaying: (symbol, tint) = ("dot.radiowaves.left.and.right", .blue)
        case .tidal, .cider: (symbol, tint) = ("music.note", .gray)
        }
        return IslandTile(symbol, tint: tint, size: 26, radius: 7)
    }

    /// 一句话说明：上游 onboarding 里每个来源的 description，换成中文
    var islandDetail: String {
        switch self {
        case .nowPlaying: "对大多数媒体 app 都管用，浏览器里放的也认"
        case .appleMusic: "直接连 Music app"
        case .spotify: "直接连 Spotify app"
        case .youtubeMusic: "要装第三方客户端，并打开它的 API 插件"
        case .amazonMusic: "走系统的「正在播放」；它不支持远程拖动的话，进度条可能拖不动"
        case .netEaseCloudMusic: "网易云音乐在播时走系统的「正在播放」"
        case .qqMusic: "QQ 音乐在播时走系统的「正在播放」"
        case .tidal, .cider: "走系统的「正在播放」"
        }
    }
}

// MARK: - 更多播放器（子页）

/// 「更多播放器」子页：从流光声域页「音乐来源」段末尾点进来。主页上那两个之外的来源，选了 Spotify 时
/// 下面跟它的 Canvas 会话
struct IslandFlowSoundPlayersPage: View {
    @Default(.mediaController) private var mediaController

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandFlowSoundPlayersSourceSection()
            if mediaController == .spotify {
                IslandFlowSoundSpotifySection()
            }
        }
    }
}

/// 子页的来源段。页头已经写着「更多播放器」，段标题给空串、不再重复一遍（键照旧往上报，页头的「重置」管得到）。
/// 只列这台机器上选得到的来源（同上游：TIDAL / Cider 不露出；「正在播放」被系统弃用时也去掉）
private struct IslandFlowSoundPlayersSourceSection: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.mediaController) private var mediaController

    private var sources: [MediaControllerType] {
        var list = IslandFlowSoundSourceNote.morePlayers
        if !musicManager.isNowPlayingDeprecated {
            list.append(.nowPlaying)
        }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            IslandSection("", reset: IslandReset([.init(.mediaController)])) {
                ForEach(sources, id: \.self) { source in
                    IslandFlowSoundSourceRow(
                        source: source,
                        selection: $mediaController,
                        showsProjectLink: source == .youtubeMusic && musicManager.isNowPlayingDeprecated
                    )
                }
            }
            IslandFlowSoundCaption(text: IslandFlowSoundSourceNote.text(for: mediaController))
        }
        // 和主页那一段一样：换了来源要让 MusicManager 重新挑控制器
        .onChange(of: mediaController) { _, _ in
            NotificationCenter.default.post(
                name: Notification.Name.mediaControllerChanged,
                object: nil
            )
        }
    }
}

/// Spotify Canvas 会话。上游的 `SpotifyAuthSettingsSection` 是给 Form 用的 Section（自带标题、脚注和一组系统按钮），
/// 直接塞进卡片会重复标题，所以拆成新式的行：每一步调用的还是上游 manager 的同一个方法，登录 sheet 用上游的
/// `SpotifyLoginSheet` 原样弹出。里面只有 cookie 这一个偏好键，是登录凭据，所以这一段不挂「重置」（清除用它自己的按钮）
private struct IslandFlowSoundSpotifySection: View {
    @Default(.spotifySPDCCookie) private var spotifySPDCCookie
    @ObservedObject private var spotifyAuthManager = SpotifyAuthManager.shared
    @State private var showingLoginSheet = false

    private static let webPlayerURL = URL(string: "https://open.spotify.com")!
    private static let methodURL = URL(string: "https://github.com/Paxsenix0/Spotify-Canvas-API")!
    private static let cookieSteps = [
        "1. 在浏览器里打开 Spotify 并登录",
        "2. 开发者工具 → Application / Storage → Cookies → https://open.spotify.com",
        "3. 复制 sp_dc 的值，粘贴到上面",
    ]

    private var hasCookie: Bool {
        !SpotifyAuthManager.sanitizeCookie(spotifySPDCCookie).isEmpty
    }

    /// 状态点：已连接是绿的，填了 cookie 还没验证是橙的，其它是灰的（同上游）
    private var statusColor: Color {
        if spotifyAuthManager.isAuthenticated {
            return IslandTheme.Status.ok
        }
        if hasCookie {
            return IslandTheme.Status.warn
        }
        return IslandTheme.Palette.secondaryText
    }

    var body: some View {
        IslandLabeledSection("person.crop.circle.badge.checkmark", "Spotify Canvas 会话") {
            IslandCard {
                IslandInlineRow(title: "登录 Spotify", info: "登录后自动拿到 sp_dc cookie；也可以直接在下面粘贴") {
                    IslandPillButton(title: "登录", systemImage: "person.crop.circle.badge.checkmark", style: .gray) {
                        showingLoginSheet = true
                    }
                }
                cookieField
                manualSteps
                IslandFlowSoundNote([
                    "灵动岛只用这个本地的 sp_dc cookie 去换 Spotify 网页播放器的令牌，拿来取当前这首歌的 Canvas",
                ])
            }
        }
        .sheet(isPresented: $showingLoginSheet) {
            SpotifyLoginSheet { capturedValue in
                let sanitized = SpotifyAuthManager.sanitizeCookie(capturedValue)
                spotifySPDCCookie = sanitized
                Task {
                    await spotifyAuthManager.validateSession()
                }
            }
        }
    }

    /// cookie 输入框，下面依次是状态、错误（有的话）和三个按钮
    private var cookieField: some View {
        IslandStackedRow(title: "sp_dc cookie") {
            VStack(alignment: .leading, spacing: 12) {
                TextField("sp_dc cookie", text: $spotifySPDCCookie)
                    .textFieldStyle(.roundedBorder)
                    .font(IslandTheme.Typography.row.monospaced())
                    .lineLimit(1)

                HStack(spacing: 10) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(Self.localized(spotifyAuthManager.sessionStatusText) ?? "")
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let message = Self.localized(spotifyAuthManager.authErrorMessage), !message.isEmpty {
                    Text(message)
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Status.bad)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    IslandPillButton(title: "从剪贴板粘贴", style: .gray) {
                        pasteCookieFromClipboard()
                    }
                    IslandPillButton(
                        title: spotifyAuthManager.isAuthorizing ? "正在验证…" : "验证 Cookie",
                        enabled: hasCookie && !spotifyAuthManager.isAuthorizing
                    ) {
                        spotifySPDCCookie = SpotifyAuthManager.sanitizeCookie(spotifySPDCCookie)
                        Task {
                            await spotifyAuthManager.validateSession()
                        }
                    }
                    IslandPillButton(title: "清除", enabled: hasCookie || spotifyAuthManager.isAuthenticated) {
                        spotifySPDCCookie = ""
                        spotifyAuthManager.clearSession()
                    }
                }
            }
        }
    }

    /// 手动拿 cookie 的三步（同上游的折叠组，默认收着）
    private var manualSteps: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(Self.cookieSteps.enumerated()), id: \.offset) { _, step in
                    Text(step)
                        .font(IslandTheme.Typography.row)
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    IslandPillButton(title: "打开 Spotify 网页版", style: .gray) {
                        NSWorkspace.shared.open(Self.webPlayerURL)
                    }
                    IslandPillButton(title: "方法来源", systemImage: "link", style: .gray) {
                        NSWorkspace.shared.open(Self.methodURL)
                    }
                }
                .padding(.top, 4)
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("手动获取 cookie")
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.text)
        }
        .padding(.bottom, IslandTheme.Metric.rowPadding)
    }

    private func pasteCookieFromClipboard() {
        guard let clipboardText = NSPasteboard.general.string(forType: .string) else { return }
        spotifySPDCCookie = SpotifyAuthManager.sanitizeCookie(clipboardText)
    }

    /// 上游 manager 给的状态和两句错误是写死的英文，这里换成中文；没对上的（服务器、网络返回的）原样显示
    private static func localized(_ text: String?) -> String? {
        guard let text else { return nil }
        switch text {
        case "Spotify cookie not configured.": return "还没填 sp_dc cookie"
        case "Spotify Canvas session ready.": return "Canvas 会话已就绪"
        case "Cookie saved. The access token will refresh automatically.": return "Cookie 已保存，令牌会自己刷新"
        case "Cookie pasted. Validate it once to enable Canvas lookup.": return "Cookie 已粘贴，验证一次就能用"
        case "Paste the Spotify sp_dc cookie first.": return "请先粘贴 Spotify 的 sp_dc cookie"
        case "Spotify rejected the sp_dc cookie.": return "Spotify 不认这个 sp_dc cookie"
        default: return text
        }
    }
}

// MARK: - 更多音乐设置（子页）

/// 「更多音乐设置」子页：从流光声域页末尾的「更多」点进来。上游「媒体」设置页（`Media`）里 NookX 主页没有的各段，
/// 顺序照上游；歌词卡片、右侧音频样式、音乐来源、速览在主页（`IslandFlowSoundPage`）和「更多播放器」里，这里不重复
struct IslandFlowSoundMorePage: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandFlowSoundPlayerSection()
            IslandFlowSoundControlsSection()
            IslandFlowSoundLockScreenMediaSection()
            IslandFlowSoundPlaybackSection()
            IslandFlowSoundLyricsSection()
            IslandFlowSoundArtworkSection()
            IslandFlowSoundVisualizerSection()
            IslandFlowSoundLockScreenSection()
        }
    }
}

// MARK: - 播放器

/// 灵动岛上的播放器：显示不显示、没在播放时收不收、全屏时藏不藏
/// （上游「灵动岛可见性」那一段；上游放在表单最末尾的「隐藏灵动岛选项」在主页 › 显示，不在这里）
private struct IslandFlowSoundPlayerSection: View {
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.autoHideInactiveNotchMediaPlayer) private var autoHideInactive
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI

    /// 关了标准媒体控制又没开极简界面：播放器整个没有
    private var standardControlsSuppressed: Bool {
        !showStandardMediaControls && !enableMinimalisticUI
    }

    /// 上游放在这一段脚注里的一句话，三种情况只出一种
    private var visibilityNote: String? {
        if enableMinimalisticUI {
            return "开着极简界面时没有标准媒体控制；要调它们，先去「通用设置 › 灵动岛」关掉极简界面"
        }
        if standardControlsSuppressed {
            return "灵动岛里的媒体控制现在是隐藏的，打开上面第一个开关就回来"
        }
        if !autoHideInactive {
            return "关着的时候，就算没在播放，播放器也一直留着（显示占位内容）；平时的组件板里流光声域闲置时固定收成提示，这句只管极简界面和退回上游排法的时候"
        }
        return nil
    }

    var body: some View {
        IslandSection("播放器", icon: "rectangle.roundedtop", reset: IslandReset([
            .init(.showStandardMediaControls), .init(.autoHideInactiveNotchMediaPlayer),
        ])) {
            IslandToggleRow(
                title: "在灵动岛中显示媒体控制",
                info: "展开后岛上的音乐播放器；关掉它，歌词、播放实时活动和锁屏媒体面板的设置也跟着用不了",
                isOn: $showStandardMediaControls,
                enabled: !enableMinimalisticUI
            )
            IslandToggleRow(
                title: "自动隐藏闲置的播放器",
                info: "停下来以后播放器收不收。平时的组件板里，闲置的流光声域固定收成「要不要唤醒音符」那几句提示，不受它影响；只有板上只剩它一张、主页退回「播放器 + 歌词」那种排法时才管用",
                isOn: $autoHideInactive,
                enabled: !enableMinimalisticUI && showStandardMediaControls
            )
            if let note = visibilityNote {
                IslandFlowSoundNote([note])
            }
        }
        // 上游这一段里还有一行「全屏时隐藏」，和主页 › 显示是同一组键，只在主页留一份
    }
}

// MARK: - 媒体控制

/// 播放器上的按钮：开不开自定义、要不要「更改媒体输出」、拖动排版（上游的槽位编辑器原样装进来）
private struct IslandFlowSoundControlsSection: View {
    @Default(.showShuffleAndRepeat) private var showShuffleAndRepeat
    @Default(.showMediaOutputControl) private var showMediaOutputControl

    var body: some View {
        IslandSection("媒体控制", icon: "button.programmable", reset: IslandReset([
            .init(.showShuffleAndRepeat), .init(.showMediaOutputControl), .init(.musicControlSlots),
        ])) {
            IslandToggleRow(
                title: "启用自定义控制",
                info: "自己排列播放器上的按钮：随机、循环、上一首、下一首、歌词，拖到下面的格子里",
                isOn: $showShuffleAndRepeat
            )
            if showShuffleAndRepeat {
                IslandToggleRow(
                    title: "显示「更改媒体输出」按钮",
                    info: "把隔空播放 / 输出设备的选择按钮加回下面的按钮面板",
                    isOn: $showMediaOutputControl
                )
                // 上游的槽位编辑器自带标题、预览、面板和「恢复默认」，整块装进卡片
                MusicSlotConfigurationView()
                    .padding(.top, IslandTheme.Metric.rowPadding)
                    .padding(.bottom, IslandTheme.Metric.stackedBottom)
                    .islandSearchable("按钮布局")
            } else {
                IslandFlowSoundNote(["开启自定义控制以重新排列媒体按钮"])
            }
        }
    }
}

// MARK: - 锁屏媒体 / 跳过按钮

/// 锁屏上的两样（和锁屏页是同一组键）；开了浮动媒体控制时，下面多一段浮动控制条上跳过按钮的行为
private struct IslandFlowSoundLockScreenMediaSection: View {
    @Default(.lockScreenMusicAlbumParallaxEnabled) private var albumParallax
    @Default(.alwaysShowLockScreenVolume) private var alwaysShowVolume
    @Default(.showMediaOutputControl) private var showMediaOutputControl
    @Default(.musicControlWindowEnabled) private var musicControlWindowEnabled
    @Default(.musicSkipBehavior) private var musicSkipBehavior

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandSection("锁屏媒体", icon: "lock.display", reset: IslandReset([
                .init(.lockScreenMusicAlbumParallaxEnabled), .init(.alwaysShowLockScreenVolume),
            ])) {
                IslandToggleRow(
                    title: "启用专辑封面视差效果",
                    info: "锁屏媒体小组件的封面跟着鼠标动，和灵动岛里一样的视差",
                    isOn: $albumParallax
                )
                IslandToggleRow(
                    title: "始终显示音量控件",
                    info: showMediaOutputControl
                        ? "锁屏的播放按钮下面常留一条音量滑块；锁屏时音量键直接控制它，锁屏页里也有这一项"
                        : "要先在「媒体控制」里打开「更改媒体输出」按钮，锁屏面板的音量滑块是从它那儿来的",
                    isOn: $alwaysShowVolume,
                    enabled: showMediaOutputControl
                )
            }

            if musicControlWindowEnabled {
                IslandSection("浮动控制", icon: "forward.end", reset: IslandReset([.init(.musicSkipBehavior)])) {
                    IslandSegmentRow(
                        title: "跳过按钮",
                        info: musicSkipBehavior.description,
                        selection: $musicSkipBehavior,
                        options: MusicSkipBehavior.allCases,
                        titles: \.displayName
                    )
                }
            }
        }
    }
}

// MARK: - 播放实时活动

/// 上游「媒体播放实时活动」那一段里不和歌词、封面有关的行（那一段太长，拆成了这里的、歌词的和封面的三段）
private struct IslandFlowSoundPlaybackSection: View {
    @ObservedObject private var coordinator = DynamicIslandViewCoordinator.shared
    /// 协调器上的 @AppStorage 不发变更通知：段里自己观察同一个键，重置之后开关才跟着翻回去
    @AppStorage("musicLiveActivityEnabled") private var musicLiveActivityObserved = true
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.musicControlWindowEnabled) private var musicControlWindowEnabled
    @Default(.enableSneakPeek) private var enableSneakPeek
    @Default(.sneakPeekStyles) private var sneakPeekStyles
    @Default(.waitInterval) private var waitInterval
    @Default(.showSongMetadataInClosedNotch) private var showSongMetadataInClosedNotch

    private var standardControlsSuppressed: Bool {
        !showStandardMediaControls && !enableMinimalisticUI
    }

    var body: some View {
        IslandSection("播放实时活动", icon: "music.note.tv", reset: IslandReset([
            // 不是偏好键：是协调者上的 @AppStorage，默认开着
            .init(
                name: "musicLiveActivityEnabled",
                isDefault: { DynamicIslandViewCoordinator.shared.musicLiveActivityEnabled },
                reset: { DynamicIslandViewCoordinator.shared.musicLiveActivityEnabled = true }
            ),
            .init(.musicControlWindowEnabled), .init(.waitInterval), .init(.sneakPeekStyles),
            .init(.showSongMetadataInClosedNotch),
        ])) {
            IslandToggleRow(
                title: "启用音乐实时活动",
                info: standardControlsSuppressed
                    ? "灵动岛里的媒体控制关着，先去「播放器」里打开"
                    : "关掉后，收起的灵动岛里不再放正在播放的歌",
                isOn: $coordinator.musicLiveActivityEnabled.animation(),
                enabled: !standardControlsSuppressed
            )
            IslandToggleRow(
                title: "显示浮动媒体控制",
                info: floatingControlsHint,
                isOn: $musicControlWindowEnabled,
                enabled: coordinator.musicLiveActivityEnabled && !standardControlsSuppressed
            )
            IslandSliderRow(
                title: "多久没播放算空闲",
                info: "暂停或停止这么久以后，播放器算空闲、歌曲信息收起来；0 秒是立刻",
                value: $waitInterval,
                range: 0...10,
                step: 1
            ) { "\(Int($0)) 秒" }
            IslandSegmentRow(
                title: "速览样式",
                selection: $sneakPeekStyles,
                options: SneakPeekStyle.allCases,
                titles: \.localizedName,
                enabled: enableSneakPeek
            )
            IslandToggleRow(
                title: "无刘海屏幕显示歌名歌手",
                info: "外接屏这类没有刘海的屏幕上，收起态里也显示歌名和歌手",
                isOn: $showSongMetadataInClosedNotch
            )
        }
    }

    /// 「显示浮动媒体控制」的说明：能用时说它是什么，灰了说先去哪儿开（上面一行的实时活动，「播放器」里的媒体控制）
    private var floatingControlsHint: String {
        if standardControlsSuppressed {
            return "要先去「播放器」打开「在灵动岛中显示媒体控制」"
        }
        if !coordinator.musicLiveActivityEnabled {
            return "要先打开上面的「启用音乐实时活动」"
        }
        return "放着歌的时候，在刘海旁边显示播放 / 暂停和跳过按钮"
    }
}

// MARK: - 歌词

/// 歌词样式 + 歌词面板。歌词能用（显示歌词开着、没开极简界面、媒体控制开着）才有样式那一段，条件和上游一样
private struct IslandFlowSoundLyricsSection: View {
    @Default(.enableLyrics) private var enableLyrics
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.showStandardMediaControls) private var showStandardMediaControls

    private var lyricsUsable: Bool {
        enableLyrics && !enableMinimalisticUI && showStandardMediaControls
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            if lyricsUsable {
                IslandFlowSoundLyricsStyleSection()
            }
            IslandFlowSoundLyricsPanelSection()
        }
    }
}

/// 歌词怎么点亮、要不要逐字时间轴、歌词缓存多大（已用多少和「清除」照上游：上限变了等一下再量，缓存一变就重量）
private struct IslandFlowSoundLyricsStyleSection: View {
    @Default(.lyricHighlightStyle) private var lyricHighlightStyle
    @Default(.preferWordTimedLyrics) private var preferWordTimedLyrics
    @Default(.lyricsCacheLimitMB) private var lyricsCacheLimitMB
    @State private var lyricsCacheUsage: Int64?

    var body: some View {
        IslandSection("歌词样式", icon: "quote.bubble", reset: IslandReset([
            .init(.lyricHighlightStyle), .init(.preferWordTimedLyrics), .init(.lyricsCacheLimitMB),
        ])) {
            IslandSegmentRow(
                title: "歌词高亮样式",
                info: lyricHighlightStyle.explanation,
                selection: $lyricHighlightStyle,
                options: LyricHighlightStyle.allCases,
                titles: \.localizedName
            )
            IslandToggleRow(title: "逐字时间轴", isOn: $preferWordTimedLyrics)
            IslandFlowSoundNote([
                "当 LRCLIB 的歌词只有整句时间轴时，再向网易云音乐获取逐字时间轴的歌词，让高亮跟着唱词走。开启期间，这些歌曲的标题和歌手会发送给网易云音乐。LRCLIB 没有歌词时始终会向网易云音乐获取",
            ])
            IslandSliderRow(
                title: "歌词缓存",
                value: cacheLimit,
                range: 0...2_000,
                step: 10
            ) { $0 == 0 ? "关" : "\(Int($0)) MB" }
            usageRow
            IslandFlowSoundNote([
                "把在这台 Mac 上播放过的歌曲的歌词留在本机，下次（包括重新启动之后）直接显示，不用再联网获取。缓存满了时，最久没用的歌词先让位。拉到「关」则一首也不留",
            ])
        }
    }

    /// 上游是步进器（0…2000，一步 10），这里是滑杆，键还是那个整数键
    private var cacheLimit: Binding<Double> {
        Binding(
            get: { Double(lyricsCacheLimitMB) },
            set: { lyricsCacheLimitMB = Int($0) }
        )
    }

    /// 「已用多少」和「清除」。.task / .onReceive 挂在这一行上，这一段出现了才开始量（同上游）
    private var usageRow: some View {
        IslandInlineRow(title: "歌词缓存已用") {
            if let lyricsCacheUsage {
                Text(ByteCountFormatter.string(fromByteCount: lyricsCacheUsage, countStyle: .file))
                    .font(IslandTheme.Typography.rowStrong)
                    .foregroundStyle(IslandTheme.Palette.text)
                    .padding(.trailing, 4)
            }
            IslandPillButton(title: "清除", systemImage: "trash", style: .gray, enabled: (lyricsCacheUsage ?? 0) != 0) {
                Task {
                    await LyricsDiskCache.shared.removeAll()
                    lyricsCacheUsage = await LyricsDiskCache.shared.size()
                }
            }
        }
        .task(id: lyricsCacheLimitMB) {
            // 等上限落定再读：调小了上限，看到的是清掉最旧的歌词之后剩下的
            try? await Task.sleep(for: .milliseconds(300))
            lyricsCacheUsage = await LyricsDiskCache.shared.size()
        }
        // 这一段开着的时候存进 / 清掉歌词都会变「已用」，也决定还有没有东西可清
        .onReceive(
            NotificationCenter.default
                .publisher(for: LyricsDiskCache.didChangeNotification)
                .receive(on: RunLoop.main)
        ) { _ in
            Task {
                lyricsCacheUsage = await LyricsDiskCache.shared.size()
            }
        }
    }
}

/// 收起后钉在刘海下方的歌词，和侧栏歌词面板的宽度、位置
private struct IslandFlowSoundLyricsPanelSection: View {
    @Default(.enableLyrics) private var enableLyrics
    @Default(.enableMinimalisticUI) private var enableMinimalisticUI
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.showCalendar) private var showCalendar
    @Default(.pinLyricsWhenClosed) private var pinLyricsWhenClosed
    @Default(.pinnedLyricContext) private var pinnedLyricContext
    @Default(.lyricsPanelWidth) private var lyricsPanelWidth
    @Default(.lyricsPanelOffset) private var lyricsPanelOffset

    private var lyricsUsable: Bool {
        enableLyrics && !enableMinimalisticUI && showStandardMediaControls
    }

    /// 侧栏歌词的两条滑杆只在关掉日历、歌词能用的时候出来（同上游）
    private var showsSidePanelSliders: Bool {
        lyricsUsable && !showCalendar
    }

    var body: some View {
        IslandSection("歌词面板", icon: "rectangle.split.2x1", reset: IslandReset([
            .init(.pinLyricsWhenClosed), .init(.pinnedLyricContext),
            .init(.lyricsPanelWidth), .init(.lyricsPanelOffset),
        ])) {
            if lyricsUsable {
                IslandToggleRow(
                    title: "收起后固定显示歌词",
                    info: "收起后歌词钉在刘海下方；间奏时位置留着，屏幕上有 HUD 时先藏起来，歌词面板上的图钉也能开关它",
                    isOn: $pinLyricsWhenClosed
                )
                IslandSegmentRow(
                    title: "固定歌词显示几行",
                    info: "钉在下面的是当前一句，还是连着上下几行",
                    selection: $pinnedLyricContext,
                    options: PinnedLyricContext.allCases,
                    titles: \.localizedName,
                    enabled: pinLyricsWhenClosed
                )
            }
            IslandFlowSoundNote(notes, first: !lyricsUsable)
            if showsSidePanelSliders {
                IslandSliderRow(
                    title: "侧栏歌词宽度",
                    value: panelWidth,
                    range: 180...420,
                    step: 10
                ) { "\(Int($0)) px" }
                IslandSliderRow(
                    title: "侧栏歌词水平偏移",
                    value: panelOffset,
                    range: -100...100,
                    step: 1
                ) { Self.offsetText($0) }
                IslandFlowSoundNote(["这几项只在关掉日历时有用"])
            }
        }
    }

    /// 上游那几句说明：歌词和日历谁占哪儿，再是三种「现在用不了歌词」的原因（可能都不出）。
    /// 第一种指到流光声域主页：「显示歌词」在那边的第一张卡片上，这一页里的样式和面板都靠它
    private var notes: [String] {
        var lines = [
            showCalendar
                ? "日历开着，歌词只能挤在歌手名下面占一行；关掉日历，它就能在播放器旁边占一整块"
                : "歌词在播放器旁边有自己的一块面板；打开日历后它会挪到歌手名下面",
        ]
        if !enableLyrics {
            lines.append("「显示歌词」关着，先回流光声域页打开它")
        }
        if enableMinimalisticUI {
            lines.append("开着极简界面时用不了歌词，先去「通用设置 › 灵动岛」把它关掉")
        }
        if !showStandardMediaControls {
            lines.append("灵动岛里的媒体控制关着，先打开「播放器」里的第一个开关")
        }
        return lines
    }

    private var panelWidth: Binding<Double> {
        Binding(
            get: { Double(lyricsPanelWidth) },
            set: { lyricsPanelWidth = CGFloat($0) }
        )
    }

    private var panelOffset: Binding<Double> {
        Binding(
            get: { Double(lyricsPanelOffset) },
            set: { lyricsPanelOffset = CGFloat($0) }
        )
    }

    /// 正数带加号（同上游）
    private static func offsetText(_ value: Double) -> String {
        "\(value >= 0 ? "+" : "")\(Int(value)) px"
    }
}

// MARK: - 封面与动效

/// 动态 Canvas 和视差强度（上游和歌词放在同一段，这里按内容挪出来单独成段）
private struct IslandFlowSoundArtworkSection: View {
    @Default(.showLiveCanvasInDynamicIsland) private var showLiveCanvas
    @Default(.parallaxEffectIntensity) private var parallaxEffectIntensity

    var body: some View {
        IslandSection("封面与动效", icon: "photo.on.rectangle.angled", reset: IslandReset([
            .init(.showLiveCanvasInDynamicIsland), .init(.parallaxEffectIntensity),
        ])) {
            IslandToggleRow(
                title: "显示动态 Canvas",
                info: "app 给了动态画面时，用它替换封面那一块，四周的光效也跟着它动",
                isOn: $showLiveCanvas
            )
            IslandSliderRow(
                title: "视差效果强度",
                info: "封面跟着鼠标倾斜、位移的幅度，0 是不动",
                value: $parallaxEffectIntensity,
                range: 0...12,
                step: 1
            ) { String(format: "%.1f", $0) }
        }
    }
}

// MARK: - 音乐可视化

/// 封面取色的办法、波形进度条（「实时频谱」开关和「可视化柱数」在主页的「右侧音频样式」里，
/// 「实时波形」的进度条要开着实时频谱才有）
private struct IslandFlowSoundVisualizerSection: View {
    @Default(.colorExtractionMode) private var colorExtractionMode
    @Default(.enableWaveformScrubber) private var enableWaveformScrubber

    var body: some View {
        IslandSection("音乐可视化", icon: "chart.bar.fill", reset: IslandReset([
            .init(.colorExtractionMode), .init(.enableWaveformScrubber),
        ])) {
            IslandSegmentRow(
                title: "封面取色模式",
                info: "从封面里挑颜色的办法，影响进度条、光效这些跟着封面走的地方",
                selection: $colorExtractionMode,
                options: ColorExtractionMode.allCases,
                titles: Self.extractionTitle
            )
            IslandToggleRow(
                title: "可拖动实时波形",
                info: "鼠标放到进度条上时换成实时波形的样子（要开着「实时频谱」），能拖着快进快退",
                isOn: $enableWaveformScrubber
            )
        }
    }

    /// 上游写死的两个名字，枚举自己没有显示名
    private static func extractionTitle(_ mode: ColorExtractionMode) -> String {
        switch mode {
        case .legacy: "经典"
        case .vibrant: "鲜艳"
        }
    }
}

// MARK: - 锁屏集成

/// 上游「锁屏集成」那一段：面板自己一组，全屏封面一组（上游也是拿一个 VStack 把它们隔开的）
private struct IslandFlowSoundLockScreenSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            IslandFlowSoundLockScreenPanelSection()
            IslandFlowSoundLockScreenArtworkSection()
        }
    }
}

/// 锁屏媒体面板的样子。上游给整段挂了「灵动岛里显示媒体控制关着就灰掉」，再给每行挂了「面板没开就灰掉」，
/// 这里把两个条件合到每一行的 enabled 上
private struct IslandFlowSoundLockScreenPanelSection: View {
    @ObservedObject private var musicManager = MusicManager.shared
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.enableLockScreenMediaWidget) private var enableLockScreenMediaWidget
    @Default(.lockScreenShowAppIcon) private var showAppIcon
    @Default(.lockScreenMusicMergedAirPlayOutput) private var mergedAirPlayOutput
    @Default(.lockScreenPanelShowsBorder) private var panelShowsBorder
    @Default(.lockScreenGlassCustomizationMode) private var glassCustomizationMode
    @Default(.lockScreenMusicUsesEnhancedLiquidBorder) private var enhancedLiquidBorder
    @Default(.lockScreenGlassStyle) private var glassStyle
    @Default(.lockScreenPanelUsesBlur) private var panelUsesBlur

    private var isAppleMusicActive: Bool {
        musicManager.bundleIdentifier == "com.apple.Music"
    }

    private var panelOn: Bool {
        showStandardMediaControls && enableLockScreenMediaWidget
    }

    var body: some View {
        IslandSection("锁屏媒体面板", icon: "lock.rectangle", reset: IslandReset([
            .init(.enableLockScreenMediaWidget), .init(.lockScreenShowAppIcon),
            .init(.lockScreenMusicMergedAirPlayOutput), .init(.lockScreenPanelShowsBorder),
            .init(.lockScreenMusicUsesEnhancedLiquidBorder), .init(.lockScreenPanelUsesBlur),
        ])) {
            IslandToggleRow(
                title: "显示锁屏媒体面板",
                info: showStandardMediaControls
                    ? "锁屏时在屏幕上放一块正在播放的面板"
                    : "要先去「播放器」打开「在灵动岛中显示媒体控制」",
                isOn: $enableLockScreenMediaWidget,
                enabled: showStandardMediaControls
            )
            IslandToggleRow(
                title: "显示媒体应用图标",
                info: "面板上标出是哪个 app 在放",
                isOn: $showAppIcon,
                enabled: panelOn
            )
            if isAppleMusicActive {
                IslandToggleRow(
                    title: "合并显示隔空播放和输出设备",
                    info: "Apple Music 在播时，输出按钮里把隔空播放设备和本机输出设备列在一起",
                    isOn: $mergedAirPlayOutput,
                    enabled: panelOn
                )
            }
            IslandToggleRow(
                title: "显示面板边框",
                isOn: $panelShowsBorder,
                enabled: panelOn
            )
            if glassCustomizationMode == .customLiquid {
                IslandToggleRow(
                    title: "使用增强型液态玻璃边框",
                    isOn: $enhancedLiquidBorder,
                    enabled: panelOn
                )
            }
            // 模糊只有材质是磨砂玻璃时才是一项开关；自定义液态玻璃自动管，液态玻璃用不上（同上游三种情况）
            if glassCustomizationMode == .customLiquid {
                unavailableBlurRow(status: "自动")
                IslandFlowSoundNote(["自定义液态玻璃本来就是用 Apple 的液态材质画的，模不模糊它自己管，不用设"])
            } else if glassStyle == .frosted {
                IslandToggleRow(
                    title: "启用媒体面板模糊",
                    isOn: $panelUsesBlur,
                    enabled: panelOn
                )
            } else {
                unavailableBlurRow(status: "不适用")
                IslandFlowSoundNote(["只有材质设成磨砂玻璃时才有这一项"])
            }
        }
    }

    /// 上游这里是两行灰字（没法开关），右边补一个状态词
    private func unavailableBlurRow(status: String) -> some View {
        IslandInlineRow(title: "启用媒体面板模糊", enabled: panelOn) {
            Text(status)
                .font(IslandTheme.Typography.rowStrong)
                .foregroundStyle(IslandTheme.Palette.secondaryText)
                .padding(.trailing, 4)
        }
    }
}

/// 锁屏面板上右键封面铺满全屏，和铺开之后的几张
private struct IslandFlowSoundLockScreenArtworkSection: View {
    @Default(.showStandardMediaControls) private var showStandardMediaControls
    @Default(.enableLockScreenMediaWidget) private var enableLockScreenMediaWidget
    @Default(.lockScreenMusicFullscreenArtworkEnabled) private var fullscreenArtwork
    @Default(.lockScreenUseArtworkLayoutOverFullscreenCanvas) private var artworkLayoutOverCanvas
    @Default(.lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork) private var keepAlbumArtVisible

    private var panelOn: Bool {
        showStandardMediaControls && enableLockScreenMediaWidget
    }

    var body: some View {
        IslandSection("锁屏全屏封面", icon: "arrow.up.left.and.arrow.down.right", reset: IslandReset([
            .init(.lockScreenMusicFullscreenArtworkEnabled),
            .init(.lockScreenUseArtworkLayoutOverFullscreenCanvas),
            .init(.lockScreenKeepAlbumArtVisibleDuringFullscreenArtwork),
        ])) {
            IslandToggleRow(
                title: "右键显示全屏封面",
                info: fullscreenArtworkHint,
                isOn: $fullscreenArtwork,
                enabled: panelOn
            )
            IslandToggleRow(
                title: "全屏动态画布上保留封面布局",
                info: "有动态画面（Canvas）时，全屏的还是封面加播放器那一套布局",
                isOn: $artworkLayoutOverCanvas,
                enabled: panelOn && fullscreenArtwork
            )
            IslandToggleRow(
                title: "全屏封面时保留专辑封面",
                info: "封面铺满以后，面板上那张小封面还留着",
                isOn: $keepAlbumArtVisible,
                enabled: panelOn && fullscreenArtwork
            )
            IslandFlowSoundNote([
                "在锁屏上右键点击专辑封面，可以把它设成壁纸；再右键一次或者点一下背景就换回原来的壁纸",
            ])
        }
    }

    /// 「右键显示全屏封面」的说明：能用时说它是什么，灰了说先去哪儿开（上一段的锁屏媒体面板，再往上是「播放器」）
    private var fullscreenArtworkHint: String {
        if !showStandardMediaControls {
            return "要先去「播放器」打开「在灵动岛中显示媒体控制」"
        }
        if !enableLockScreenMediaWidget {
            return "要先打开上一段的「显示锁屏媒体面板」"
        }
        return "在锁屏面板的封面上按右键，把封面铺满全屏"
    }
}

// MARK: - 卡片里的说明小字

/// 卡片里的说明小字（上游分区的脚注）。行自己带着上下留白，它只补下面的；
/// `first`：它是卡片里的第一样东西（上面没有行）时，补上和行一样的上留白
private struct IslandFlowSoundNote: View {
    let lines: [String]
    var first = false

    init(_ lines: [String], first: Bool = false) {
        self.lines = lines
        self.first = first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(IslandTheme.Typography.subtitle)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, first ? IslandTheme.Metric.rowPadding : 0)
        .padding(.bottom, 16)
    }
}

/// 段落卡片下面的一句小字说明（NookX 的段脚注画在卡片外面）。和上一张卡片隔 10，左缩进 6
private struct IslandFlowSoundCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(IslandTheme.Typography.subtitle)
            .foregroundStyle(IslandTheme.Palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 6)
    }
}

/// 「可视化柱数」每一格里的小样：几根高矮不一的柱子。颜色跟着分段控件走（选中的白、没选中的灰）
private struct IslandFlowSoundBarMark: View {
    let count: Int

    private static let heights: [CGFloat] = [8, 14, 11, 16, 9, 13]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(.foreground)
                    .frame(width: 2.5, height: Self.heights[index % Self.heights.count])
            }
        }
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

// MARK: - 搜索

extension IslandFlowSoundMorePage {
    /// 「更多音乐设置」子页的搜索用：每一行的标题（必须和行的 title 一字不差）和中文关键词。
    /// 流光声域主页上的行在 `IslandPageSearchEntries`，「更多播放器」子页的在 `IslandFlowSoundPlayersPage.searchEntries`。
    /// 标了「条件行」的几条，它那一行要满足条件才画出来：搜到了照样跳到这一页，只是那一行不在，高亮不出来
    static let searchEntries: [(title: String, keywords: [String])] = [
        // 播放器
        ("在灵动岛中显示媒体控制", ["媒体控制", "播放器", "灵动岛", "媒体"]),
        ("自动隐藏闲置的播放器", ["播放器", "隐藏", "空闲", "闲置", "没在播放"]),
        // 媒体控制
        ("启用自定义控制", ["媒体控制", "自定义", "按钮", "随机", "循环", "自定义控制"]),
        ("显示「更改媒体输出」按钮", ["媒体输出", "隔空播放", "airplay", "输出设备", "按钮"]),
        ("按钮布局", ["按钮", "布局", "槽位", "拖动", "随机", "循环", "自定义"]),  // 条件行：开着「启用自定义控制」才有
        // 锁屏媒体 / 浮动控制
        ("启用专辑封面视差效果", ["锁屏", "封面", "视差"]),
        ("始终显示音量控件", ["锁屏", "音量"]),
        ("跳过按钮", ["跳过", "快进", "上一首", "下一首", "10 秒", "浮动"]),  // 条件行：开着「显示浮动媒体控制」才有这一段
        // 播放实时活动
        ("启用音乐实时活动", ["实时活动", "音乐", "播放"]),
        ("显示浮动媒体控制", ["浮动", "悬浮", "媒体控制", "播放", "暂停", "跳过"]),
        ("多久没播放算空闲", ["空闲", "超时", "秒", "停顿", "没在播放"]),
        ("速览样式", ["速览", "快速预览", "内嵌", "切歌"]),
        ("无刘海屏幕显示歌名歌手", ["歌名", "歌手", "外接屏", "无刘海", "屏幕"]),
        // 歌词
        ("歌词高亮样式", ["歌词", "高亮", "逐字高亮", "渐变", "纯色"]),
        ("逐字时间轴", ["歌词", "逐字", "时间轴", "网易云音乐"]),
        ("歌词缓存", ["歌词", "缓存", "大小"]),
        ("歌词缓存已用", ["歌词", "缓存", "清除", "已用"]),
        ("收起后固定显示歌词", ["歌词", "固定", "收起", "图钉"]),
        ("固定歌词显示几行", ["歌词", "固定", "几行", "上下文"]),
        ("侧栏歌词宽度", ["歌词", "侧栏", "宽度", "面板"]),
        ("侧栏歌词水平偏移", ["歌词", "侧栏", "偏移", "面板"]),
        // 封面与动效
        ("显示动态 Canvas", ["canvas", "封面", "动态"]),
        ("视差效果强度", ["视差", "封面", "动效"]),
        // 音乐可视化
        ("封面取色模式", ["取色", "封面", "颜色", "经典", "鲜艳"]),
        ("可拖动实时波形", ["波形", "进度条", "拖动", "快进", "频谱"]),
        // 锁屏
        ("显示锁屏媒体面板", ["锁屏", "媒体面板", "面板"]),
        ("显示媒体应用图标", ["锁屏", "图标", "应用"]),
        ("合并显示隔空播放和输出设备", ["锁屏", "隔空播放", "airplay", "输出设备"]),  // 条件行：Apple Music 在播时才有
        ("显示面板边框", ["锁屏", "边框", "面板"]),
        ("使用增强型液态玻璃边框", ["锁屏", "边框", "液态玻璃"]),  // 条件行：玻璃模式选了「自定义液态玻璃」才有
        // 「启用媒体面板模糊」三种材质下都在，只是磨砂玻璃时才是开关，另外两种是写明状态的灰字
        ("启用媒体面板模糊", ["锁屏", "模糊", "磨砂玻璃", "面板"]),
        ("右键显示全屏封面", ["锁屏", "全屏", "封面", "右键", "壁纸"]),
        ("全屏动态画布上保留封面布局", ["锁屏", "全屏", "封面", "canvas", "布局"]),
        ("全屏封面时保留专辑封面", ["锁屏", "全屏", "封面", "专辑"]),
    ]
}

extension IslandFlowSoundPlayersPage {
    /// 「更多播放器」子页的搜索用。来源那几行的标题是上游的本地化名字，这里用同一个式子取，永远和行对得上。
    /// 标了「条件行」的几条，它那一行此刻不一定在：搜到了照样跳到这一页，只是高亮不出来
    static let searchEntries: [(title: String, keywords: [String])] = [
        (MediaControllerType.youtubeMusic.localizedName, ["音乐来源", "音源", "媒体来源", "youtube music", "第三方", "客户端", "api"]),
        (MediaControllerType.amazonMusic.localizedName, ["音乐来源", "音源", "媒体来源", "amazon music", "正在播放"]),
        (MediaControllerType.netEaseCloudMusic.localizedName, ["音乐来源", "音源", "媒体来源", "网易云音乐", "netease"]),
        (MediaControllerType.qqMusic.localizedName, ["音乐来源", "音源", "媒体来源", "qq 音乐", "qq"]),
        (MediaControllerType.nowPlaying.localizedName, ["音乐来源", "音源", "媒体来源", "正在播放", "now playing"]),  // 条件行：系统没弃用「正在播放」时才列
        ("登录 Spotify", ["spotify", "登录", "canvas", "cookie"]),  // 条件行：选了 Spotify 才有 Canvas 会话这一段
        ("sp_dc cookie", ["spotify", "cookie", "sp_dc", "canvas", "验证"]),  // 同上
    ]
}
