import Combine
import CoreAudio
import Defaults
import SwiftUI

// MARK: - 开关

extension Defaults.Keys {
    /// 「在灵动岛显示」：展开灵动岛后，页眉多一个「声音与设备」页签（音量 / 输出设备 / 正在播放的歌）。
    /// 关掉后页签消失，正停在那一页时回主页
    ///
    /// 默认开。同类的「在灵动岛显示」是文件暂存那一行（`dynamicShelf`）：NookX 自带的页，默认开着，计时器页签
    ///（NookX 也自带）同样是默认开。声音与设备在 NookX 也是自带的页，照它默认开；上游多出来的、NookX 没有的页
    ///（便签、AI 用量）才默认关。关掉后只是页眉少一个图标，别处不受影响
    ///
    /// 键名里不能带点。Defaults（v8.2.0）靠 KVO 监听键的变化，`addObserver(forKeyPath:)` 会把带点的名字当成
    /// 「a.b.c」的键路径拆开——在这台 macOS 27.3 上实测：进程里写 `island.xxx` 这种键，`@Default` 的开关不会翻、
    /// `Defaults.publisher` 不发射，计时器那种不带点的键则都正常（对照见 `notch.sound` 的 `setting:` 自测）。
    /// 这个开关要靠监听做两件事——设置里的开关翻面、关掉时岛上离开这一页——所以名字照上游的写法不带点
    /// 默认关：页签数算在「最小刘海宽度」里，默认开会让已经开着四个以上页签的用户升级后刘海从 640 变宽到 690，
    /// 而且那个宽度只往上调、关掉也不回落。想要的人在设置里打开
    static let islandSoundTabEnabled = Key<Bool>("islandSoundTabEnabled", default: false)
}

// MARK: - 尺寸与共用动作

/// 「声音与设备」页签的尺寸，和两处都要用的几个动作。展开的高度由这里算（`notchTabContentSize` 问它），
/// 视图按同一组数排——SwiftUI 的内容框和 NSWindow 不会一个高一个矮
enum IslandSoundTab {
    // MARK: 卡片

    /// 卡片的内边距、卡片之间的间距：同主页小组件板
    static let cardPadding: CGFloat = IslandWidgetBoard.cardPadding
    static let spacing: CGFloat = IslandWidgetBoard.spacing
    /// 播放器那张卡的内容高度（封面 68 + 间距 6 + 进度条一行 12）：流光声域卡片自己的数，这里只摆不画
    static let playerContentHeight = IslandWidgetBoard.compactContentHeight
    /// 声音那张卡的宽：音量一行放得下「静音钮 + 滑杆 + 百分数」，设备名够写十来个汉字；剩下的宽度都给播放器
    static let soundCardWidth: CGFloat = 250

    // MARK: 声音卡

    /// 音量那一行（静音钮 28）
    static let volumeRowHeight: CGFloat = 28
    /// 分隔线的上下
    static let sectionGap: CGFloat = 12
    /// 「输出设备」小标题一行
    static let captionHeight: CGFloat = 14
    static let captionGap: CGFloat = 4
    static let deviceRowHeight: CGFloat = 26
    /// 列表最多整整齐齐露出这么多行，再多的在卡片里滚
    static let maxVisibleRows = 4
    /// 设备太多要滚的时候露出 4.5 行：半行露在卡片边上，看得出后面还有（同计时器页签的预设列表）。
    /// 比 `maxVisibleRows` 多半行，设备从四台变五台时岛是长高而不是缩回去
    static let scrollingRows: CGFloat = 4.5
    /// 没有设备、或只有一台时，列表也占这么多行（卡不至于矮得只剩音量那一条）
    static let minRows = 2
    /// 内容区上下的内边距（同主页）
    static let contentInset: CGFloat = 8

    /// 高度里不归页签内容的那一截：实测就是页眉的 32（展开到 263 时量到内容框 231 = 263 − 32）。
    /// 主页自己预算里的另外 16（根视图框多要的 12 + 行距 4）它用 `.frame(height:)` 定死卡片的高，
    /// 量不到；这一页的卡片是把内容框填满的，按量到的算
    private static let chrome: CGFloat = openNotchHeaderBaselineHeight

    /// 列表此刻占几行
    static func visibleRows(deviceCount: Int) -> CGFloat {
        if deviceCount > maxVisibleRows { return scrollingRows }
        return CGFloat(max(deviceCount, minRows))
    }

    /// 展开到这一页要的高度
    static func notchHeight(deviceCount: Int) -> CGFloat {
        let list = visibleRows(deviceCount: deviceCount) * deviceRowHeight
        let soundCard = volumeRowHeight + sectionGap + 1 + sectionGap + captionHeight + captionGap + list + cardPadding * 2
        return chrome + contentInset * 2 + soundCard
    }

    /// 此刻有几台输出设备（自测摆着假设备时按假的算）
    @MainActor
    static var deviceCount: Int {
        #if DEBUG
        if let fake = IslandSoundTabDebug.shared.devices { return fake.count }
        #endif
        return AudioRouteManager.shared.devices.count
    }

    /// 自测换了假设备时发一声，让视图模型重算高度（正式构建里永远不发）
    @MainActor
    static var debugDeviceListChanges: AnyPublisher<Void, Never> {
        #if DEBUG
        IslandSoundTabDebug.shared.objectWillChange
            .map { _ in () }
            .eraseToAnyPublisher()
        #else
        Empty<Void, Never>().eraseToAnyPublisher()
        #endif
    }

    /// 点了一台设备：把它设成系统输出。自测摆着假设备时只挪假的高亮，不碰系统
    @MainActor
    static func select(_ device: AudioOutputDevice) {
        #if DEBUG
        if let fake = IslandSoundTabDebug.shared.devices, fake.contains(where: { $0.id == device.id }) {
            IslandSoundTabDebug.shared.activeDeviceID = device.id
            return
        }
        #endif
        AudioRouteManager.shared.select(device: device)
    }
}

// MARK: - 页签

/// 灵动岛展开态的「声音与设备」页签（对标 NookX）。左边一张是正在播放的歌（主页的流光声域卡片原样搬过来，
/// 没在播时是「唤醒」提示和已装的播放器图标）；右边一张是音量——静音钮、滑杆、百分数，下面一条线隔开，
/// 「输出设备」一行一台，点哪台切哪台，当前的那台有底色、带勾。设备多了卡片跟着长，超过四台露四行半、在卡片里滚
///
/// 拆开摆而不是挤在一张卡里：音量和设备是一件事（都是「声音从哪儿出来、多大声」），播放器是另一件。
/// 音量的读写、设备清单和切换都走上游现成的（`MediaOutputVolumeViewModel`、`AudioRouteManager`），
/// 不另起一套
struct IslandSoundTabView: View {
    @ObservedObject private var route = AudioRouteManager.shared
    @StateObject private var volume = MediaOutputVolumeViewModel()
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @State private var isScrubbing = false
    /// 鼠标停在会滚的设备列表上时递给根视图的抑制令牌：根视图的上下滑动是收起 / 展开，别来抢
    @State private var scrollSuppression = UUID()
    #if DEBUG
    @ObservedObject private var debug = IslandSoundTabDebug.shared
    #endif

    private var devices: [AudioOutputDevice] {
        #if DEBUG
        if let fake = debug.devices { return fake }
        #endif
        return route.devices
    }

    private var activeDeviceID: AudioDeviceID {
        #if DEBUG
        if debug.devices != nil { return debug.activeDeviceID }
        #endif
        return route.activeDeviceID
    }

    /// 静音时滑杆画空的（同系统的音量提示：静音就是拉到了 0）
    private var displayedLevel: Float {
        let level: Float
        let muted: Bool
        #if DEBUG
        level = debug.volume ?? volume.level
        muted = debug.muted ?? volume.isMuted
        #else
        level = volume.level
        muted = volume.isMuted
        #endif
        return muted ? 0 : min(max(level, 0), 1)
    }

    private var isMuted: Bool {
        #if DEBUG
        if let fake = debug.muted { return fake }
        #endif
        return volume.isMuted
    }

    var body: some View {
        let devices = devices
        HStack(spacing: IslandSoundTab.spacing) {
            card(alignment: .center) {
                IslandMusicCard()
                    .frame(height: IslandSoundTab.playerContentHeight)
            }
            card(alignment: .top) {
                soundSections(devices)
            }
            .frame(width: IslandSoundTab.soundCardWidth)
        }
        .padding(IslandSoundTab.contentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            #if DEBUG
            // 自测：量一量两张卡连同四周内边距占多大（= 卡片 + 16），和 `notchHeight` 算出来的对一遍
            // （notch.sound 不带动作时写进报告）
            GeometryReader { geometry in
                Color.clear
                    .onChange(of: geometry.size, initial: true) { _, size in
                        IslandSoundTabDebug.shared.measuredCards = size
                    }
            }
            #endif
        }
        .onAppear {
            // 进来时重新问一遍系统（上次可能是别的入口在很久之前问的）
            route.refreshDevices()
        }
        .onDisappear {
            // 已经离开这一页了，手里那张抑制令牌还回去
            vm.setScrollGestureSuppression(false, token: scrollSuppression)
        }
    }

    /// 一张卡的壳：主页卡片在编辑模式下的样子（`#1C1C1C`、圆角 16），内容填满
    private func card<Content: View>(alignment: Alignment, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(IslandSoundTab.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background(
                RoundedRectangle(cornerRadius: IslandBoardStyle.cardCornerRadius, style: .continuous)
                    .fill(IslandBoardStyle.cardFill)
            )
    }

    // MARK: 声音卡

    private func soundSections(_ devices: [AudioOutputDevice]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            volumeRow
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.vertical, IslandSoundTab.sectionGap)
            Text("输出设备")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(IslandBoardStyle.hintTint)
                .lineLimit(1)
                .frame(height: IslandSoundTab.captionHeight)
            deviceList(devices)
                .padding(.top, IslandSoundTab.captionGap)
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            IslandCircleButton(
                symbol: speakerSymbol,
                diameter: IslandSoundTab.volumeRowHeight,
                pointSize: 14,
                weight: .semibold,
                help: isMuted ? "取消静音" : "静音"
            ) {
                volume.toggleMute()
            }
            IslandSoundSlider(level: displayedLevel, isDragging: $isScrubbing) { newValue in
                volume.setVolume(newValue)
            }
            Text("\(Int((displayedLevel * 100).rounded()))%")
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(IslandBoardStyle.hintTint)
                .lineLimit(1)
                .frame(width: 36, alignment: .trailing)
        }
        .frame(height: IslandSoundTab.volumeRowHeight)
    }

    /// 静音钮上的喇叭：档位同上游音量弹窗里的那颗
    private var speakerSymbol: String {
        let level = displayedLevel
        if isMuted || level <= 0.001 { return "speaker.slash.fill" }
        if level < 0.33 { return "speaker.wave.1.fill" }
        if level < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    /// 设备清单。一台都没有是空态；放得下就一列铺开，放不下（超过 `maxVisibleRows` 台）在卡片里滚
    @ViewBuilder
    private func deviceList(_ devices: [AudioOutputDevice]) -> some View {
        let list = VStack(spacing: 0) {
            ForEach(devices) { device in
                IslandSoundDeviceRow(
                    device: device,
                    isActive: device.id == activeDeviceID,
                    action: { IslandSoundTab.select(device) }
                )
            }
        }
        let height = IslandSoundTab.visibleRows(deviceCount: devices.count) * IslandSoundTab.deviceRowHeight

        if devices.isEmpty {
            emptyState
                .frame(height: height)
        } else if devices.count > IslandSoundTab.maxVisibleRows {
            ScrollView(.vertical, showsIndicators: false) {
                list
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
            .onHover { inside in
                vm.setScrollGestureSuppression(inside, token: scrollSuppression)
            }
            // 指针正停在列表上时拔掉了设备、列表不再需要滚：分支一换 onHover(false) 不一定送得到，这里补还令牌
            .onChange(of: devices.count) { _, _ in
                vm.setScrollGestureSuppression(false, token: scrollSuppression)
            }
        } else {
            list
                .frame(height: height, alignment: .top)
        }
    }

    /// 一台输出设备都没有
    private var emptyState: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.slash")
                .font(.system(size: 12, weight: .medium))
                .accessibilityHidden(true)
            Text("没有可用的输出设备")
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .foregroundStyle(IslandBoardStyle.hintTint)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 音量滑杆

/// 音量滑杆：一条圆头的轨（白 18%），已开的那一段是白的；拖着的时候轨从 4 粗到 6，点哪儿就跳到哪儿。
/// 样子照主页卡片底部那条进度条（同一个岛上另一条白轨），交互照上游的 `CustomSlider`（音量提示里用的那条）。
/// 不直接用 `CustomSlider`：它悬停时会按「实时频谱」的设置换成波形擦洗器，那是给进度条用的
private struct IslandSoundSlider: View {
    /// 画出来的音量 0…1（静音时是 0）
    let level: Float
    @Binding var isDragging: Bool
    /// 拖动或点一下时的目标音量 0…1
    let onScrub: (Float) -> Void

    private static let restingTrackHeight: CGFloat = 4
    private static let draggingTrackHeight: CGFloat = 6
    /// 点击区的高：和静音钮差不多高，不然要瞄准
    private static let hitHeight: CGFloat = 22

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let trackHeight = isDragging ? Self.draggingTrackHeight : Self.restingTrackHeight

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                Capsule()
                    .fill(Color.white)
                    .frame(width: max(trackHeight, width * CGFloat(level)))
            }
            .frame(height: trackHeight)
            .frame(width: width, height: geometry.size.height)
            .contentShape(Rectangle())
            .animation(.bouncy.speed(1.4), value: isDragging)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        isDragging = true
                        onScrub(Float(min(max(gesture.location.x / width, 0), 1)))
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
        }
        .frame(height: Self.hitHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("输出音量")
        .accessibilityValue(level <= 0.001 ? "静音" : "\(Int((level * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            // 读屏软件的「调大 / 调小」：一步 5%
            let current = level
            switch direction {
            case .increment: onScrub(min(current + 0.05, 1))
            case .decrement: onScrub(max(current - 0.05, 0))
            @unknown default: break
            }
        }
    }
}

// MARK: - 设备行

/// 输出设备的一行：设备图标、名字，当前的那台右边一个勾。当前的有常驻的底（`#3A3A3A`）、字是白的；
/// 其余的字淡一点，悬停出一层白 10% 的底（同 ⋯ 菜单里的行）。当前的点了没反应——已经是它了
private struct IslandSoundDeviceRow: View {
    let device: AudioOutputDevice
    let isActive: Bool
    let action: () -> Void

    @State private var isHovering = false
    #if DEBUG
    @ObservedObject private var debug = IslandSoundTabDebug.shared
    #endif

    private var isHighlighted: Bool {
        #if DEBUG
        if debug.hoveredDeviceID == device.id { return true }
        #endif
        return isHovering
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: device.iconName)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(device.name)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isActive ? .white : IslandBoardStyle.iconTint)
            .padding(.horizontal, 8)
            .frame(height: IslandSoundTab.deviceRowHeight)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(rowFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isActive)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovering)
        .help(isActive ? "\(device.name)（当前输出）" : "切换到 \(device.name)")
        .accessibilityLabel("\(device.name)\(isActive ? "，当前输出" : "")")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private var rowFill: Color {
        if isActive { return IslandBoardStyle.chromeFill }
        return Color.white.opacity(isHighlighted ? 0.1 : 0)
    }
}

// MARK: - 自测

#if DEBUG
/// `notch.sound` 自测命令的状态（DebugCommandBridge 写、视图读）。真的不碰系统：摆几台假设备、假音量，
/// 用来截各种样子——多台设备、一台没有、静音、悬停、切换之后勾挪到哪
@MainActor
final class IslandSoundTabDebug: ObservableObject {
    static let shared = IslandSoundTabDebug()

    /// 摆着假设备时不是 nil；nil 表示看系统的
    @Published var devices: [AudioOutputDevice]?
    @Published var activeDeviceID: AudioDeviceID = 0
    /// 当成「鼠标正停在这台上」的那台
    @Published var hoveredDeviceID: AudioDeviceID?
    /// 假音量 0…1、假静音；nil 表示看系统的
    @Published var volume: Float?
    @Published var muted: Bool?
    /// 视图量上来的：两张卡连间距一起的大小
    @Published var measuredCards: CGSize = .zero

    private init() {}

    /// 假设备的样子。名字挑过，`AudioOutputDevice.iconName` 能各认各的：内置喇叭、AirPods、显示器、HomePod、耳机、USB 声卡
    private static let samples: [(name: String, transport: UInt32)] = [
        ("内置扬声器", UInt32(kAudioDeviceTransportTypeBuiltIn)),
        ("AirPods Pro", UInt32(kAudioDeviceTransportTypeBluetooth)),
        ("DELL U2723QE", UInt32(kAudioDeviceTransportTypeDisplayPort)),
        ("HomePod mini", UInt32(kAudioDeviceTransportTypeAirPlay)),
        ("Beats Studio Buds", UInt32(kAudioDeviceTransportTypeBluetooth)),
        ("JBL Flip 6", UInt32(kAudioDeviceTransportTypeBluetooth)),
        ("USB Audio Codec", UInt32(kAudioDeviceTransportTypeUSB)),
    ]

    /// 前 `count` 台假设备。id 从 9001 起，不会和真的撞
    private static func sampleDevices(_ count: Int) -> [AudioOutputDevice] {
        (0..<max(count, 0)).map { index in
            let sample = samples[index % samples.count]
            return AudioOutputDevice(
                id: AudioDeviceID(9001 + index),
                name: sample.name,
                transportType: sample.transport
            )
        }
    }

    /// `notch.sound + name=<动作,动作…>`。动作有：
    /// `devices:<n>` 摆 n 台假设备（第一台是当前的）、`none` 一台都没有、`real` 回到看系统的；
    /// `active:<n>` 第几台是当前的（从 1 数，0 = 都不是）、`hover:<n>` / `hover` 鼠标停在第几台 / 挪开；
    /// `vol:<0-100>`、`muted`、`unmuted`、`clearvol` 假音量；`tap:<n>` 当作点了第几台（只在摆着假设备时才做，
    /// 真的设备不切）；`setting:off` / `setting:on` 在进程里拨「在灵动岛显示」（会写用户偏好，测完恢复）。
    /// 不带动作什么都不改。返回一行报告
    func apply(_ actions: String) -> String {
        for token in actions.split(separator: ",").map(String.init) {
            let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
            let key = parts.first ?? ""
            let argument = parts.count > 1 ? parts[1] : ""
            switch key {
            case "devices":
                if let count = Int(argument), count >= 0 {
                    devices = Self.sampleDevices(count)
                    activeDeviceID = devices?.first?.id ?? 0
                    hoveredDeviceID = nil
                }
            case "none":
                devices = []
                activeDeviceID = 0
                hoveredDeviceID = nil
            case "real":
                devices = nil
                activeDeviceID = 0
                hoveredDeviceID = nil
            case "vol":
                if let percent = Double(argument) {
                    volume = Float(min(max(percent, 0), 100)) / 100
                    muted = muted ?? false
                }
            case "muted":
                muted = true
            case "unmuted":
                muted = false
            case "clearvol":
                volume = nil
                muted = nil
            case "setting":
                // 在进程里拨「在灵动岛显示」（和设置里点开关走同一条路：进程内写 Defaults）。off 时岛上正停在
                // 这一页就该回主页、设置页里那个开关翻面。测完要恢复：on，或者最后 defaults delete 这个键
                if argument == "off" || argument == "on" {
                    Defaults[.islandSoundTabEnabled] = argument == "on"
                }
            case "active", "hover":
                // 没摆假设备时先摆三台，不然没得指
                if devices == nil {
                    devices = Self.sampleDevices(3)
                    activeDeviceID = devices?.first?.id ?? 0
                }
                applyRowAction(key, argument: argument)
            case "tap":
                // 只在摆着假设备时做：真的设备不切
                guard devices != nil else {
                    NSLog("[iMac][debugcmd] notch.sound tap 拒绝：看着真设备，不切系统的输出（先 devices:<n>）")
                    break
                }
                applyRowAction(key, argument: argument)
            default:
                break
            }
        }
        return report()
    }

    /// `active:<n>` / `hover:<n>` / `tap:<n>`：第 n 台（从 1 数）。n 是 0 或超出范围：hover 是挪开，别的什么都不做
    private func applyRowAction(_ key: String, argument: String) {
        let index = Int(argument) ?? 0
        guard let list = devices, index >= 1, index <= list.count else {
            if key == "hover" { hoveredDeviceID = nil }
            return
        }
        let device = list[index - 1]
        switch key {
        case "active": activeDeviceID = device.id
        case "hover": hoveredDeviceID = device.id
        default: IslandSoundTab.select(device)
        }
    }

    /// 一行报告：现在停在哪一页、页签开没开、设备几台、算出来多高、岛实际多高、卡片量出来多大
    func report() -> String {
        let coordinator = DynamicIslandViewCoordinator.shared
        let deviceCount = IslandSoundTab.deviceCount
        let list: [AudioOutputDevice]
        if let fake = devices {
            list = fake
        } else {
            list = AudioRouteManager.shared.devices
        }
        // 摆着假设备时当前的那台是假的，否则看系统的
        let current = devices == nil ? AudioRouteManager.shared.activeDeviceID : activeDeviceID
        let activeIndex = list.firstIndex { $0.id == current }.map { $0 + 1 } ?? 0
        let cards = measuredCards
        // 每块屏各有一套视图模型和窗口：各自的开关状态、要的尺寸、窗口实际尺寸、内容视图实际尺寸。
        // 展开着的岛变高变矮要三处一致，少一处卡片就被窗口边裁掉
        var windows: [String] = []
        if let delegate = NSApp.delegate as? AppDelegate {
            let models: [(String, DynamicIslandViewModel, NSWindow?)] = [("main", delegate.vm, delegate.window)]
                + delegate.viewModels
                    .sorted { $0.key.localizedName < $1.key.localizedName }
                    .map { ($0.key.localizedName, $0.value, delegate.windows[$0.key]) }
            for (screen, model, window) in models.sorted(by: { $0.0 < $1.0 }) {
                let frame = window?.frame.size ?? .zero
                let content = window?.contentView?.frame.size ?? .zero
                windows.append("[\(screen) \(model.notchState) notch=\(Int(model.notchSize.width))x\(Int(model.notchSize.height)) "
                    + "window=\(Int(frame.width))x\(Int(frame.height)) content=\(Int(content.width))x\(Int(content.height))]")
            }
        }
        return "view=\(coordinator.currentView) tabEnabled=\(Defaults[.islandSoundTabEnabled]) "
            + "tabAvailable=\(coordinator.availableStandardTabs.contains(.sound)) "
            + "devices=\(devices == nil ? "real:\(list.count)" : "fake:\(list.count)") active=\(activeIndex) "
            + "expectedHeight=\(Int(IslandSoundTab.notchHeight(deviceCount: deviceCount))) "
            + "locked=\(IslandBoardState.shared.keepExpanded) "
            + "measuredCards=\(Int(cards.width))x\(Int(cards.height)) models{\(windows.joined(separator: " | "))}"
    }
}
#endif
