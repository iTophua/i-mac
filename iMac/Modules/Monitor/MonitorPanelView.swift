import AppKit
import Combine
import CoreWLAN
import IOBluetooth
import IOKit.ps
import SwiftUI

// MARK: - 基础模型

/// 一次趋势切片的结果：`snapshots` 与 `dates` 平行等长，缺一不可——
/// 图表的时间刻度靠 dates，数值靠 snapshots，两者错位会让整条曲线左右偏移
private struct TrendWindow {
    let snapshots: [MetricsSnapshot]
    let dates: [Date]

    static let empty = TrendWindow(snapshots: [], dates: [])
}

/// 趋势图时间范围切换（主面板与各详情页共用同一份选择）。
///
/// 直接持有 shared state 而不是接 Binding：范围本来就是全局唯一的偏好，
/// 让每个调用方都去买一层 Binding 只会平添样板，也更容易出现「这个页面
/// 改了、那个页面没跟上」的不一致。
private struct TrendRangePicker: View {
    @ObservedObject private var state = MonitorPanelState.shared
    @Namespace private var highlight
    @Environment(\.dsExpressive) private var expressive

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(MonitorTrendRange.allCases) { range in
                    let selected = range == state.trendRange
                    Button {
                        state.trendRange = range
                    } label: {
                        Text(range.rawValue)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : CMM.textSub)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background {
                                // 选中块是一颗模块色渐变胶囊，在选项间滑动
                                if selected {
                                    Capsule()
                                        .fill(LinearGradient(colors: CMM.gradient, startPoint: .top, endPoint: .bottom))
                                        .matchedGeometryEffect(id: "range", in: highlight)
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("把趋势图的时间范围切换到 \(range.rawValue)")
                    .accessibilityLabel("时间范围 \(range.rawValue)")
                    .accessibilityValue(selected ? "已选中" : "未选中")
                }
            }
            .animation(expressive ? DS.Motion.glide : nil, value: state.trendRange)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("趋势图时间范围")
    }
}

/// 把速率序列拉伸到 0–1（图表只接受归一化输入）。
///
/// 为什么要按本段最大值而不是写死 1MB/s：家宽千兆与手机热点相差两个数量级，
/// 固定量程下日常流量几乎贴着底线走，看不出形状；按段内峰值归一，曲线的
/// 意义回归到"什么时候有尖峰"而不是绝对值。
private func normalizedRate(_ values: [Double]) -> [Double] {
    guard let max = values.max(), max > 0 else { return Array(repeating: 0, count: values.count) }
    return values.map { $0 / max }
}

/// 按所选时间范围取一次切片，主面板与各详情页共用同一份口径。
///
/// 为什么把「全量 → 切片」压在这一处：history 环形缓冲上限 8640 点，如果每个
/// 图表各自 map 一遍全量历史再截尾，一次界面刷新就要把同一份缓冲翻好几遍。
/// `MonitorTrend.thinnedIndices` 先算出抽稀后的下标，这里只按下标取一次值。
@MainActor
private func monitorTrendWindow(collector: MetricsCollector, range: MonitorTrendRange) -> TrendWindow {
    let dates = collector.historyDates
    guard !dates.isEmpty, dates.count == collector.history.count else { return .empty }
    let indices = MonitorTrend.thinnedIndices(dates: dates, range: range)
    return TrendWindow(
        snapshots: indices.map { collector.history[$0] },
        dates: indices.map { dates[$0] }
    )
}

/// 已用内存比例序列（0–1，按所选时间范围切片）。
///
/// 提到文件级是为了让主面板内存卡与内存详情页共用同一份口径：
/// 两处若各写一遍 map，改一处口径（比如把 wired 算进分母）就会漏掉另一处，
/// 同一个指标在两个页面画出两条不同的线。
private func memoryUsageHistory(_ window: TrendWindow) -> [Double] {
    window.snapshots.map { snapshot in
        let total = Double(max(1, snapshot.memoryTotal))
        return Double(snapshot.memoryUsed) / total
    }
}

/// 交换分区使用序列（字节，按所选时间范围切片）
private func swapUsedHistory(_ window: TrendWindow) -> [Double] {
    window.snapshots.map { Double(max(0, $0.swapUsed)) }
}

// MARK: - 主面板窗口根

struct MonitorPanelView: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared

    /// 卡片全局 frame 上报（SwiftUI .global = 窗口左上原点；模块再转
    /// 屏幕坐标注册给截图检测）。首帧 + 变化时上报
    private func cardFrameReporter(_ report: @escaping (CGRect?) -> Void) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { report(geo.frame(in: .global)) }
                .onChange(of: geo.frame(in: .global)) { _, frame in report(frame) }
        }
    }

    /// 双卡横排（主卡 + 详情卡）。两个分支共用同一份，保证「滚 / 不滚」
    /// 只是容器差别，卡片本身高度口径完全一致
    private var cards: some View {
        // 顶对齐 + 各卡自然高度：矮卡圆角收在自己内容底部（独立小窗观感），
        // 窗口高度由 contentHeight 上报（= 两卡较高者），不再把矮卡拉伸留空底
        HStack(alignment: .top, spacing: MonitorPanelState.gap) {
            if let card = state.selectedCard {
                // 抽屉式滑出：详情起始位置 = 自然槽位右移（卡宽+间隙），
                // 恰好整张藏在主卡正下方（z 序在主卡之下，主卡不透明遮住它），
                // 插入时向左滑出、从主卡左缘逐渐抽出；收起时原路滑回藏到主卡
                // 底下。不能用 .move(.trailing)——那是从容器右缘横穿整张主卡
                // 飞过来，起始点悬在主卡右外侧，观感突兀。淡入只是压掉起始
                // 时从主卡边缘渗出的卡片阴影
                DetailPanel(card: card, collector: collector)
                    .frame(width: MonitorPanelState.detailWidth)
                    // 每张卡各是一块主题面板（墨纸底 + 模块色晕）；投影交给宿主
                    // NSPanel——窗口框与卡片重合，自绘阴影会被贴边裁掉
                    .themedPanel(.systemcare, chrome: .host)
                    .transition(
                        .offset(x: MonitorPanelState.detailWidth + MonitorPanelState.gap, y: 0)
                            .combined(with: .opacity)
                    )
                    // 卡片全局 frame 上报（截图子区域检测用）
                    .background(cardFrameReporter { state.detailCardFrame = $0 })
                    .onDisappear { state.detailCardFrame = nil }
            }
            MainPanel(collector: collector)
                .frame(width: MonitorPanelState.mainWidth)
                .themedPanel(.systemcare, chrome: .host)
                .background(cardFrameReporter { state.mainCardFrame = $0 })
        }
        // 顺序很关键（曾因此出直角底边 bug）：
        // 1) fixedSize 先把高度定为内容自然值，测高 reporter 挂在这层——
        //    挂到外层会量到被 maxHeight 撑满的画布高；
        // 2) 对齐 frame 在外层扩满画布后 topTrailing 锚定。若反过来
        //    （frame 先扩满、fixedSize 再缩回），缩回后的视图在画布里默认
        //    垂直居中：顶部留透明条、底部圆角伸出窗口被切平成直角
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { state.contentHeight = geo.size.height }
                    .onChange(of: geo.size.height) { _, h in state.contentHeight = h }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .dsAnimate(.easeInOut(duration: 0.28), value: state.selectedCard)
        // 外观跟随系统：深浅色由上面的 themedPanel 按宿主视图的外观解析。
        // 以前紫底自绘背景下这里强制 dark（.primary 才会渲染成白色），没有浅色版
        // 与状态栏的间隔不再用窗口内边距实现（曾 .padding(.top, 8)）：
        // 内边距让窗口框比可视卡片高出一条透明带，截图窗口检测框顶部
        // 高出卡片、截出的图也带一条背景条。间隔改由窗口定位偏移承载
        // （MonitorModule 的 y = visible.maxY - height - topGap），窗口框
        // 与卡片完全重合
        // 内容保持理想高度不压缩：窗口偶发偏矮时只裁切不挤压变形
    }

    var body: some View {
        // 放得下就用原样（卡片贴合内容）；放不下才包一层 ScrollView。
        // 常开 ScrollView 会把卡片拉伸到整屏高度，破坏这套面板的独立小窗观感
        Group {
            if state.needsScrolling {
                ScrollView(.vertical, showsIndicators: false) {
                    cards
                }
                // 顶到屏幕可用上限即可：再高的话窗口本身会被 Dock/菜单栏压住
                .frame(maxHeight: state.availableHeight)
            } else {
                cards
            }
        }
    }
}

// MARK: - 主面板

/// 模块色文字 + 薄模块色底的胶囊面：卡内操作、待处理清单的动作都用它。
/// 只管画，不带手势——清单里的胶囊由外层 Button 包着，里面不能再嵌一颗
/// 按钮（点击会被内层吃掉）
private struct TintPillFace: View {
    let title: String
    var size: CGFloat = 12
    var showProgress = false
    /// 撑满所在卡片的宽度
    var expands = false
    var enabled = true
    /// 底色浓度（悬停时加深）
    var fillAlpha: Double = 0.13

    var body: some View {
        HStack(spacing: 6) {
            if showProgress {
                ProgressView()
                    .controlSize(.mini)
            }
            Text(title)
                .font(.system(size: size, weight: .semibold))
        }
        .foregroundStyle(enabled ? CMM.accent : CMM.textDim)
        .padding(.horizontal, expands ? 0 : 10)
        .padding(.vertical, expands ? 5 : 4)
        .frame(maxWidth: expands ? .infinity : nil)
        .background(Capsule().fill(CMM.accent.opacity(fillAlpha)))
        .contentShape(Capsule())
    }
}

/// 可点的胶囊：悬停加深、按压回弹
private struct TintPillButton: View {
    let title: String
    var size: CGFloat = 12
    var showProgress = false
    var expands = false
    var enabled = true
    let action: () -> Void

    @Environment(\.dsExpressive) private var expressive
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            TintPillFace(
                title: title, size: size, showProgress: showProgress, expands: expands,
                enabled: enabled, fillAlpha: hover ? 0.22 : 0.13
            )
            .animation(expressive ? DS.Motion.quick : nil, value: hover)
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.96))
        .disabled(!enabled || showProgress)
        .onHover { hover = $0 }
    }
}

private struct MainPanel: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared
    /// 告警中心（「最近告警」列表与静音开关的数据源）
    @ObservedObject private var alerts = MonitorAlerts.shared
    /// 最近告警是否展开：默认收起——绝大多数时候这里没内容，不该长期占版面
    @State private var showAlerts = false

    var body: some View {
        let window = trendWindow
        // 这里刻意不自带 ScrollView：滚动统一由根视图「放不下才包一层」负责。
        // 若各自带一层，就形成嵌套纵向滚动容器——两层抢同一方向的手势，
        // 且内层一旦被 maxHeight 封顶，ScrollView 的贪婪性会把卡片背板吃到
        // 整屏高，与「每张卡贴合自己内容高度」的设计相冲突
        VStack(spacing: 12) {
            header
            memoryOverview(window)
            TrendRangePicker()
            cardGrid(window)
            todoSection
            alertsSection
            footer
        }
        .padding(MonitorPanelState.outerPadding)
        // 点击空白处（非卡片/按钮）收起二级面板；卡片手势优先，不受影响
        .contentShape(Rectangle())
        .onTapGesture {
            if state.selectedCard != nil {
                state.selectedCard = nil
            }
        }
    }

    // 顶部：健康度 + 右上角设置入口（CleanMyMac 式齿轮）
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                (Text("Mac 健康度：").font(.system(size: 19, weight: .bold))
                 + Text(gradeText).font(.system(size: 19, weight: .bold)).foregroundColor(gradeColor))
                Text(hostName).font(.system(size: 12)).foregroundStyle(CMM.textSub)
            }
            Spacer()
            Button {
                SettingsWindowController.shared.showWindow()
                MonitorModule.shared.dismissPanel()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            .help("打开设置")
            .accessibilityLabel("打开设置")
        }
    }

    // 内存总览：左 270° 绿环（已用）+ 右压力面积图带时间刻度（CleanMyMac 主页样式）
    private func memoryOverview(_ window: TrendWindow) -> some View {
        CMCard {
            HStack(spacing: 14) {
                MemoryRingGauge(
                    // 已用占比：剩余部分作透明段参与归一化（底盘轨道自然显出剩余）
                    segments: [
                        (Double(collector.latest.memoryUsed), CMM.green),
                        (Double(max(0, collector.latest.memoryTotal - collector.latest.memoryUsed)), .clear),
                    ],
                    centerValue: formatBytes(collector.latest.memoryUsed),
                    centerLabel: "已用内存",
                    valueFontSize: 20,
                    lineWidth: 20
                )
                .frame(width: 136, height: 136)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("内存压力").font(.system(size: 13, weight: .semibold))
                        Text("\(pressurePercent)%")
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(pressureTint)
                        Spacer(minLength: DS.Space.s2)
                        // 可用内存 = 总量 − 已用（与二级页环形图的「可用空间」同一口径）。
                        // 与压力百分比并排一行：卡片高度不变，主面板布局不用动
                        Text("可用内存").font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        Text(formatBytes(availableMemory))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    }
                    PressureAreaChart(values: memoryUsageHistory(window))
                        .frame(height: 58)
                    peakRow(window)
                    TrendRangeLabels(dates: window.dates)
                }
            }
            .padding(.top, 4)
            .padding(.horizontal, 2)
        }
    }

    private var pressureTint: Color {
        switch collector.latest.memoryPressureLevel {
        case 4: return CMM.red
        case 2: return CMM.orange
        default: return CMM.green
        }
    }

    /// 所选时间范围内的峰值 + 发生时刻。
    ///
    /// 为什么峰值要标出来：曲线只给形状，用户真正想知道的是「刚才最糟到多少、
    /// 什么时候」——比如内存峰值出现在 10 分钟前，配合进程排行就能对上是谁干的。
    private func peakRow(_ window: TrendWindow) -> some View {
        let usage = memoryUsageHistory(window)
        guard let peak = MonitorTrend.peak(values: usage, dates: window.dates) else {
            return AnyView(EmptyView())
        }
        return AnyView(
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.to.line")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(CMM.textDim)
                    .accessibilityHidden(true)
                Text("峰值 \(Int(peak.value * 100))% · \(MonitorFormat.chartTime.string(from: peak.date))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(CMM.textDim)
                Spacer()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("所选范围内存占用峰值")
            .accessibilityValue("\(Int(peak.value * 100))%，发生于 \(MonitorFormat.chartTime.string(from: peak.date))")
        )
    }

    // MARK: - 趋势切片

    /// 当前所选范围内的采样点与平行时间轴。
    ///
    /// 为什么一次算好整体再分发：面板一次刷新要画内存/CPU/网络好几条线，
    /// 若每条线各自 map 一遍全量历史（上限 8640 点）就是重复翻同一份缓冲。
    /// `MonitorTrend.thinnedIndices` 先算出抽稀下标，这里只按下标取一次值。
    private var trendWindow: TrendWindow {
        monitorTrendWindow(collector: collector.source, range: state.trendRange)
    }

    // 左右布局卡内容：左侧图标列，右侧标题（放大）+ 信息（缩小更清晰）
    private func cardBody<Info: View>(
        icon: String,
        title: String,
        bluetoothIcon: Bool = false,
        @ViewBuilder info: () -> Info
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if bluetoothIcon {
                    BluetoothGlyph(size: 17, color: CMM.accent)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(CMM.accent)
                }
            }
            .frame(width: 24)
            // 卡片图标是装饰，标题文字已经说明这张卡是什么
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                info()
            }
        }
    }

    /// 全宽操作胶囊（真 Button：SwiftUI Button 手势优先于整卡 onTapGesture，
    /// 点击只触发按钮动作）
    private func actionPill(_ title: String, showProgress: Bool = false, action: @escaping () -> Void) -> some View {
        TintPillButton(title: title, showProgress: showProgress, expands: true, action: action)
    }

    /// 释放胶囊标题：空闲/释放中/完成反馈。
    /// 状态本身与 2.5s 复位时序都交给共享状态，这里只管文案
    private var releasePillTitle: String {
        switch state.purgeState {
        case .idle: return "释放"
        case .running: return "清理中…"
        case .done(let freed): return freed > 0 ? "已释放 \(formatBytes(freed))" : "内存充裕，无需释放"
        }
    }

    /// 六张指标卡。
    ///
    /// 为什么改用 adaptive 而不是写死两列：主面板宽度将来可能随详情展开策略
    /// 变化（或窗口做自适应），写死列数会在宽度一变就出现「半张卡」的挤压。
    /// minimum 190 是卡片里两行数值 + 迷你曲线不再折行的下限。
    private func cardGrid(_ window: TrendWindow) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 12)], spacing: 12) {
            storageCard
            memoryCard(window)
            batteryCard(window)
            cpuCard(window)
            networkCard(window)
            devicesCard
        }
    }

    private var storageCard: some View {
        CMCard(selected: state.selectedCard == .storage, tap: { select(.storage) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "internaldrive.fill", title: "Macintosh HD") {
                    Text("\(formatBytes(collector.latest.diskTotal - collector.latest.diskFree)) / \(formatBytes(collector.latest.diskTotal))")
                        .font(.system(size: 12).monospacedDigit())
                    ThinBar(value: usedRatio, color: CMM.accentVivid)
                    Text("可用 \(formatBytes(collector.latest.diskFree))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                actionPill("清理") {
                    CleanModule.shared.openScanWindowPublic(page: .junkClean)
                    // 与待处理清单里同一个动作保持一致：清理是另一个独立窗口，
                    // 不收起监控面板就会两块浮窗叠在一起互相遮挡
                    MonitorModule.shared.dismissPanel()
                }
            }
        }
    }

    private func memoryCard(_ window: TrendWindow) -> some View {
        CMCard(selected: state.selectedCard == .memory, tap: { select(.memory) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "memorychip", title: "内存") {
                    Text("压力 \(pressurePercent)%")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(pressureTint)
                    Text("已用 \(formatBytes(collector.latest.memoryUsed))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    MiniTrend(values: window.snapshots.map { Double($0.memoryUsed) }, color: CMM.green)
                        .frame(height: 16)
                        .padding(.top, 2)
                }
                actionPill(releasePillTitle, showProgress: state.purgeState.isRunning) {
                    state.releaseMemory()
                }
            }
        }
    }

    private func batteryCard(_ window: TrendWindow) -> some View {
        CMCard(selected: state.selectedCard == .battery, tap: { select(.battery) }) {
            cardBody(icon: "battery.100", title: "电池") {
                Text(batteryPercentText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                Text(batteryStatusText).font(.system(size: 11)).foregroundStyle(CMM.textSub)
                // 无电池（台式机/台灯模式）不画曲线：整段 -1 会渲染成一条
                // 贴底的假线，看起来像「电量为零」而非「没有电池」
                if collector.latest.batteryPercent >= 0 {
                    MiniTrend(values: window.snapshots.map { max(0, $0.batteryPercent) }, color: batteryTrendTint)
                        .frame(height: 18)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func cpuCard(_ window: TrendWindow) -> some View {
        CMCard(selected: state.selectedCard == .cpu, tap: { select(.cpu) }) {
            cardBody(icon: "cpu", title: "CPU") {
                Text("\(Int(collector.latest.cpuUsage * 100))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                Text(cpuTempText == "—" ? "温度未知" : "温度 \(cpuTempText)")
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                MiniTrend(values: window.snapshots.map(\.cpuUsage), color: CMM.accentVivid)
                    .frame(height: 18)
                    .padding(.top, 2)
            }
        }
    }

    private func networkCard(_ window: TrendWindow) -> some View {
        CMCard(selected: state.selectedCard == .network, tap: { select(.network) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "wifi", title: WiFiInfo.ssid ?? "Wi-Fi") {
                    Text("↓ \(formatRate(collector.latest.networkDownBytesPerSec))")
                        .font(.system(size: 12).monospacedDigit())
                    Text("↑ \(formatRate(collector.latest.networkUpBytesPerSec))")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    MiniTrend(values: window.snapshots.map(\.networkDownBytesPerSec), color: CMM.orange)
                        .frame(height: 16)
                        .padding(.top, 2)
                }
                actionPill("测速") {
                    // 不能走 select：详情已经展开时 select 是"再点一下收起"——
                    // 面板收起、自动开测的标记却留着，下次随手点开网络卡就开测
                    state.autoStartSpeedTest = true
                    state.selectedCard = .network
                }
            }
        }
    }

    private var batteryTrendTint: Color {
        collector.latest.batteryPercent < 20 ? CMM.orange : CMM.green
    }

    private var devicesCard: some View {
        CMCard(selected: state.selectedCard == .bluetooth, tap: { select(.bluetooth) }) {
            VStack(alignment: .leading, spacing: 8) {
                cardBody(icon: "", title: "已连接的设备", bluetoothIcon: true) {
                    let preview = devicesPreview
                    if preview.items.isEmpty {
                        Text("暂无连接设备").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    } else {
                        ForEach(preview.items) { item in
                            HStack(spacing: 5) {
                                BluetoothGlyph(size: 10, color: CMM.textSub)
                                Text(item.name).font(.system(size: 11)).lineLimit(1)
                                Spacer()
                                if let percent = item.gaugePercent {
                                    Text("\(percent)%")
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(percent <= 20 ? CMM.orange : CMM.textSub)
                                } else {
                                    Text(item.batteryDetail ?? "已连接")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundStyle(CMM.textSub)
                                }
                            }
                        }
                        if preview.overflow > 0 {
                            Text("还有 \(preview.overflow) 台…")
                                .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                        }
                    }
                }
                actionPill("管理设备") { select(.bluetooth) }
            }
        }
        // 数据来自 BluetoothStore：常驻 30s 轮询，面板打开时切 2s
        //（presentPanel 里 setPanelOpen 驱动），视图不再自己拉取
    }

    /// 已连接设备预览（至多 4 行 + 溢出行数），电量来自设备自带读数
    private var devicesPreview: (items: [DevicesInfo.ConnectedDeviceItem], overflow: Int) {
        let batteries = DevicesInfo.mergedBatteries(collector: collector.source, bleExtra: bluetooth.prefsBatteries)
        let connected = bluetooth.devices
            .filter(\.isConnected)
            .compactMap { d in
                let display = DevicesInfo.batteryDisplay(for: d, batteries: batteries, accessories: bluetooth.accessories)
                return DevicesInfo.ConnectedDeviceItem(
                    name: d.displayName,
                    gaugePercent: display.gauge,
                    batteryDetail: display.detail
                )
            }
            .sorted { $0.name < $1.name }
        return (Array(connected.prefix(4)), max(0, connected.count - 4))
    }

    // MARK: - 待处理 / 建议

    /// 「待处理」清单：有问题是清单，没问题给一条兜底建议。
    ///
    /// 为什么把「今日建议」改写成「待处理清单」：原实现是一条 if/else 算出
    /// 的唯一 карточка——标题永远只有一句话，用户既看不到「还有别的什么事」，
    /// 也不能从中挑一件去做。改成清单后，数量来自 `MonitorHealth.issues` 的
    /// 真实判定（而不是写死的三种情况），且每条都带可执行动作，
    /// 语义与 CleanMyMac 的 "N items to review" 一致。
    private var todoSection: some View {
        let issues = MonitorHealth.issues(from: collector.latest)
        return VStack(alignment: .leading, spacing: 8) {
            Text(todoTitle(issues)).font(.system(size: 15, weight: .bold))
            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    if issues.isEmpty {
                        // 唯一一条兜底条目由数据层提供，视图不再另抄一份：
                        // 两处文案只要有一处改了，另一处就会悄悄过期
                        let only = MonitorHealth.defaultSuggestion
                        todoRow(title: only.title, detail: only.detail, action: only.action, level: nil)
                    } else {
                        ForEach(Array(issues.prefix(MonitorHealth.issueDisplayLimit))) { issue in
                            todoRow(title: issue.title, detail: issue.detail, action: issue.action, level: level(issue.severity))
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let card = relatedCard(issue) { select(card) }
                                }
                        }
                        // 标题报的是全部问题数，列表只摆最严重的几条（清单区
                        // 空间有限）。与告警列表同一条规矩：被折叠掉的那部分
                        // 要明说，否则用户会以为机器只有眼前这几个毛病
                        if issues.count > MonitorHealth.issueDisplayLimit {
                            Text("仅显示最严重的 \(MonitorHealth.issueDisplayLimit) 项（共 \(issues.count) 项）")
                                .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                        }
                    }
                }
            }
        }
    }

    /// 告警列表最多摆几条（记录本身保留上限是 MonitorAlerts.recentLimit=20）
    private static let alertsListLimit = 8

    private func todoTitle(_ issues: [MonitorHealth.Issue]) -> String {
        issues.isEmpty ? "今日建议" : "待处理（\(issues.count) 项）"
    }

    /// `level` 为 nil 表示这条不是「问题」而是兜底建议，于是用星点图标而不是严重度色点
    private func todoRow(
        title: String,
        detail: String,
        action: MonitorHealth.Action,
        level: SeverityDot.Level?
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if let level {
                    SeverityDot(level: level)
                        .padding(.top, 5)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.accent)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(CMM.accent.opacity(0.18)))
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            todoActionButton(action)
        }
    }

    @ViewBuilder
    private func todoActionButton(_ action: MonitorHealth.Action) -> some View {
        switch action {
        case .purgeMemory:
            // 释放是全局动作：与内存卡、内存详情页共用同一份状态，三处按钮
            // 的文案与禁用态因此始终一致——不然在清单点完、切到详情页看到的
            // 还是原状，会以为刚才那一下没生效
            Button {
                state.releaseMemory()
            } label: {
                actionChip(releasePillTitle, enabled: !state.purgeState.isRunning)
            }
            .buttonStyle(DSPressButtonStyle(scale: 0.94))
            .disabled(state.purgeState.isRunning)
        case .junkClean:
            Button {
                CleanModule.shared.openScanWindowPublic(page: .junkClean)
                MonitorModule.shared.dismissPanel()
            } label: { actionChip("清理") }
            .buttonStyle(DSPressButtonStyle(scale: 0.94))
        case .smartScan:
            Button {
                CleanModule.shared.openScanWindowPublic(page: .smartScan)
                MonitorModule.shared.dismissPanel()
            } label: { actionChip("扫描") }
            .buttonStyle(DSPressButtonStyle(scale: 0.94))
        case .openBattery:
            Button { select(.battery) } label: { actionChip("查看") }
            .buttonStyle(DSPressButtonStyle(scale: 0.94))
        case .none:
            EmptyView()
        }
    }

    private func actionChip(_ title: String, enabled: Bool = true) -> some View {
        TintPillFace(title: title, size: 11, enabled: enabled)
    }

    /// 问题 → 对应详情卡：让用户能从「是什么问题」一步跳到「看细节」。
    /// 按 kind 而不是 action 映射——有些问题（高温、电量偏低）没有可执行
    /// 动作，但一定有值得看一眼的详情页。
    private func relatedCard(_ issue: MonitorHealth.Issue) -> MonitorPanelState.Card? {
        switch issue.kind {
        case "diskLow": return .storage
        case "memoryPressure", "swapHeavy": return .memory
        case "batteryHealth", "batteryLow": return .battery
        case "cpuHot", "thermal": return .cpu
        default: return nil
        }
    }

    // MARK: - 最近告警

    /// 告警回放 + 静音入口。
    ///
    /// 为什么要在面板里留这个口子：系统通知是"推完即走"的——用户可能没授权、
    /// 也可能顺手清掉通知中心；而"这段时间到底触发过什么"恰恰是判断机器是否
    /// 稳定的关键线索。列表直接读 `MonitorAlerts.recent`，不额外记一份。
    private var alertsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    showAlerts.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showAlerts ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .accessibilityHidden(true)
                        Text("最近告警").font(.system(size: 12, weight: .semibold))
                        if !alerts.recent.isEmpty {
                            Text("\(alerts.recent.count)")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(CMM.red.opacity(0.85)))
                        }
                    }
                    .foregroundStyle(CMM.textSub)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("最近告警")
                .accessibilityValue(alerts.recent.isEmpty ? "无记录" : "\(alerts.recent.count) 条")
                .accessibilityHint(showAlerts ? "收起列表" : "展开列表")
                Spacer(minLength: 4)
                Button {
                    alerts.toggleMute()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: alerts.isMuted ? "bell.slash.fill" : "bell")
                            .font(.system(size: 11))
                            .accessibilityHidden(true)
                        Text(alerts.isMuted ? "已静音" : "静音 1 小时")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(alerts.isMuted ? CMM.orange : CMM.textSub)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(alerts.isMuted ? "恢复告警通知" : "接下来 1 小时不再推送告警通知")
                .accessibilityLabel(alerts.isMuted ? "取消静音" : "静音 1 小时")
                // 清空只发生在用户展开列表并主动点击之后：它是「确认我看过了」
                // 的显式动作，不该藏进折叠状态里让人误触
                if showAlerts && !alerts.recent.isEmpty {
                    Button {
                        alerts.clearRecent()
                    } label: {
                        Text("清空")
                            .font(.system(size: 11))
                            .foregroundStyle(CMM.textSub)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("清空告警记录")
                    .accessibilityLabel("清空告警记录")
                }
            }
            if showAlerts {
                alertsList
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .dsAnimate(.easeOut(duration: 0.16), value: showAlerts)
    }

    private var alertsList: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 8) {
                if alerts.recent.isEmpty {
                    Text("本次运行期间还没有触发过告警。")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                } else {
                    ForEach(Array(alerts.recent.prefix(Self.alertsListLimit))) { record in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Circle().fill(CMM.orange).frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                                Text(record.type.title).font(.system(size: 11, weight: .semibold))
                                Spacer(minLength: 4)
                                Text(alertTimeText(record.date))
                                    .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                            }
                            Text(record.body)
                                .font(.system(size: 10)).foregroundStyle(CMM.textSub)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    // 角标计的是全部条数、列表只摆最近几条——与其让两处数字对
                    // 不上，不如把「还有更早的没显示」直接写出来
                    if alerts.recent.count > Self.alertsListLimit {
                        Text("仅显示最近 \(Self.alertsListLimit) 条（共 \(alerts.recent.count) 条）")
                            .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                    }
                }
                // 静音只是「别打扰我」，不等于「没发生过」——把这一点写明，
                // 免得用户以为静音后连触发记录也一起关掉了
                if alerts.isMuted {
                    Text("通知已静音，但触发记录仍会继续累积。")
                        .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                }
            }
        }
    }

    private func alertTimeText(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "刚刚" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        return "\(hours / 24) 天前"
    }

    private var footer: some View {
        ZStack {
            Button {
                SettingsWindowController.shared.showWindow()
                MonitorModule.shared.dismissPanel()
            } label: {
                Text("打开 iMac 设置").font(.system(size: 12, weight: .medium)).foregroundStyle(CMM.textSub)
            }
            .buttonStyle(.plain)
            HStack {
                // 防护状态徽章（原独立防护卡收敛而来）
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.shield.fill").font(.system(size: 11)).foregroundStyle(CMM.green)
                    Text(MonitorAlerts.shared.isMuted ? "防护已静音" : "防护已开启")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                // 徽章是一个整体状态：图标颜色（绿色）不足以传达，值单独给
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("防护状态")
                .accessibilityValue(MonitorAlerts.shared.isMuted ? "已静音" : "已开启")
                // 下面那颗「打开 iMac 设置」是 ZStack 里被这层盖住的底图：
                // 中间的 Spacer 若不显式放行，落在标题上的点击会被它吃掉，
                // 那颗按钮就成了看得见按不到的摆设
                Spacer().allowsHitTesting(false)
                // 面板右下角 → 监控维护中心（与托盘菜单第一项同一个入口、同一页）
                Button {
                    CleanModule.shared.openScanWindowPublic(page: .dashboard)
                    MonitorModule.shared.dismissPanel()
                } label: {
                    Image(systemName: "square.grid.2x2").font(.system(size: 13)).foregroundStyle(CMM.textDim)
                }
                .buttonStyle(.plain)
                .help("监控维护中心")
                .accessibilityLabel("监控维护中心")
                .accessibilityHint("打开监控维护中心（仪表盘、监控中心与各项维护工具）")
            }
        }
        .frame(height: 28)
    }

    private func select(_ card: MonitorPanelState.Card) {
        state.selectedCard = (state.selectedCard == card) ? nil : card
    }

    /// 读一次就够：Host.current() 每次都要走一遍系统查询，而它挂在一个
    /// 每次采样都会重算的页头上
    private static let hostName = Host.current().localizedName ?? "Mac"
    private var hostName: String { Self.hostName }

    private func level(_ severity: MonitorHealth.Severity) -> SeverityDot.Level {
        switch severity {
        case .low: return .low
        case .medium: return .medium
        case .high: return .high
        }
    }

    private var gradeText: String { healthGrade.0 }
    private var gradeColor: Color { healthGrade.1 }

    /// 健康度：由待处理问题的**最高档**决定。
    ///
    /// 为什么不用原来的四分加权：加权会把两条低危（各 +1）折抵掉一条高危，
    /// 出现「磁盘告急却显示良好」这种掩盖矛盾的评级。风险不是可以互相
    /// 抵消的分数，最严重的那一档就是这台机器当前的真实状态。
    private var healthGrade: (String, Color) {
        MonitorHealth.grade(for: MonitorHealth.issues(from: collector.latest))
    }

    private var usedRatio: Double {
        let total = max(1, collector.latest.diskTotal)
        return Double(total - collector.latest.diskFree) / Double(total)
    }

    /// 压力百分比 = 已用物理内存占比（真实计算）。旧实现把内核三级压力
    /// 枚举硬编码成 6/55/85% ——数字是假的；等级色/文案仍取内核压力等级
    private var pressurePercent: Int {
        let total = max(1, collector.latest.memoryTotal)
        return min(100, Int(Double(collector.latest.memoryUsed) / Double(total) * 100))
    }

    /// 可用内存 = 总量 − 已用（采样里「已用 = 总量 − 空闲 − 投机 − 非活跃」）
    private var availableMemory: Int64 {
        max(0, collector.latest.memoryTotal - collector.latest.memoryUsed)
    }

    private var batteryPercentText: String {
        collector.latest.batteryPercent >= 0 ? "\(Int(collector.latest.batteryPercent))%" : "—"
    }

    private var batteryStatusText: String {
        let s = collector.latest
        guard s.batteryPercent >= 0 else { return "未安装电池" }
        if s.batteryCharging { return "充电中" }
        // 接着电源、没在充电（充满了或涓流间隙）：不是放电
        if s.batteryPowerSource == "电源适配器" { return "电源已接通" }
        if let t = CMMonitorBattery.timeRemainingText(minutes: s.batteryTimeRemainingMinutes) {
            return "剩余 \(t)"
        }
        return "放电中"
    }

    private var cpuTempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }

    /// 蓝牙设备快照（单例缓存：面板打开第一帧即有上次数）
    @ObservedObject private var bluetooth = BluetoothStore.shared

}

// MARK: - 详情面板

private struct DetailPanel: View {
    let card: MonitorPanelState.Card
    @ObservedObject var collector: MetricsFeed

    @ObservedObject private var state = MonitorPanelState.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.rawValue).font(.system(size: 19, weight: .bold))
                Spacer(minLength: 8)
                Button {
                    state.selectedCard = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(CMM.textSub)
                }
                .buttonStyle(DSPressButtonStyle())
                .help("收起详情（Esc）")
                .accessibilityLabel("收起详情")
                .accessibilityHint("关闭 \(card.rawValue) 详情页")
            }
            // 与主面板同理：详情内容也不自带滚动层，与根视图共用唯一一层
            // ScrollView。标题行留在滚动之外（它属于卡片自身结构），内容整体
            // 参与高度，根视图按需接手
            content.padding(.bottom, 6)
        }
        .padding(MonitorPanelState.outerPadding)
    }

    /// 页面自然高度自报：必须每页各自挂（不能挂在 ZStack 上——过渡期
    /// ZStack 高度取新旧较大者，会把当前页量高）
    private func pageHeightReporter(_ forCard: MonitorPanelState.Card) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { state.noteDetailPageHeight(geo.size.height, for: forCard) }
                .onChange(of: geo.size.height) { _, h in state.noteDetailPageHeight(h, for: forCard) }
        }
    }

    /// 换卡过渡：新页淡入走容器级 0.28s easeInOut；旧页淡出显式压到
    /// 0.12s 抢先退出布局，交叉窗口尽量短
    private static let pageTransition: AnyTransition = .asymmetric(
        insertion: .opacity,
        removal: .opacity.animation(.easeIn(duration: 0.12))
    )

    @ViewBuilder
    private var content: some View {
        // 换卡只做交叉淡入淡出：ZStack 让新旧两页过渡期叠放同位；内容高度
        // 钉在已见页面最大值上（矮页顶对齐留白），换卡时卡片高度一动不动，
        // 窗口无需任何重排——除淡入淡出外没有任何东西在动
        ZStack(alignment: .top) {
            switch card {
            case .storage: StorageDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.storage))
            case .memory: MemoryDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.memory))
            case .battery: BatteryDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.battery))
            case .cpu: CPUDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.cpu))
            case .network: NetworkDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.network))
            case .bluetooth: DevicesDetail(collector: collector).transition(Self.pageTransition).background(pageHeightReporter(.bluetooth))
            }
        }
        .frame(height: state.detailPageHeights[card], alignment: .top)
        .clipped()
        // 高度补间：SwiftUI 对「自然内容高度」无法补间（换卡只能硬跳），
        // 这里把每页自报的测量值喂给显式 frame 并配动画——卡片高度平滑
        // 过渡，长高揭示、变矮收拢（clipped 裁掉过渡期超出部分）。窗口侧
        // 配套：变高瞬时补足、变矮等动画静止后回落（MonitorModule）
        .animation(.easeInOut(duration: 0.28), value: state.detailPageHeights[card])
    }
}

// MARK: - 存储详情

/// 存储分类扫描：每个目录一个后台 du 任务，先完成先上报（渐进填充）。
/// du 按分配块统计，与 Finder 口径一致；/Applications≈5s、其余通常 <1s
@MainActor
private final class StorageScanStore: ObservableObject {
    enum ScanState: Equatable {
        case pending
        case failed
        case done(Int64)
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    /// 全部扫描目标（绝对路径）
    static let targets: [String] = [
        "/Applications",
        "\(home)/Applications",
        "\(home)/Documents",
        "\(home)/Desktop",
        "\(home)/Downloads",
        "\(home)/Movies",
        "\(home)/Pictures",
        "\(home)/Music",
        "\(home)/Library/Developer",
        "\(home)/Library/Caches",
        "\(home)/.Trash",
    ]

    @Published private(set) var states: [String: ScanState] = [:]
    @Published private(set) var scanning = false

    func startIfNeeded() {
        guard states.isEmpty else { return }
        scan(Self.targets)
    }

    /// 重扫指定目录（清空废纸篓后单独刷新该项）
    func rescan(_ paths: [String]) {
        for path in paths { states[path] = nil }
        scan(paths)
    }

    private func scan(_ paths: [String]) {
        let queued = paths.filter { states[$0] == nil }
        // 没有待扫目录时不要置位：置了也不会有对应的 finish 回调来复位，
        // 刷新按钮会一直转圈转下去
        guard !queued.isEmpty else { return }
        scanning = true
        for path in queued {
            states[path] = .pending
            Task.detached(priority: .utility) { [weak self] in
                let size = Self.duSize(path)
                guard let self else { return }
                await self.finish(path, size)
            }
        }
    }

    private func finish(_ path: String, _ size: Int64?) {
        states[path] = size.map { ScanState.done($0) } ?? .failed
        scanning = states.values.contains { $0 == .pending }
    }

    /// 返回目录分配块大小（字节）；目录不存在算 0，du 无输出（无权限）返回 nil
    /// 注意：先读管道再 waitUntilExit——du 输出超 64KB 管道缓冲会死锁
    nonisolated private static func duSize(_ path: String) -> Int64? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-xsk", path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 2, let kb = Int64(parts[0]) else { continue }
            return kb * 1024
        }
        return nil
    }
}

private struct StorageDetail: View {
    @ObservedObject var collector: MetricsFeed
    @StateObject private var store = StorageScanStore()
    /// SMART / 介质信息（`MonitorDiskHealth.report()` 的结果；nil = 尚未读取）
    @State private var diskHealth: MonitorDiskHealth.Report?

    private struct CatDef {
        let name: String
        let color: Color
        let paths: [String]
    }

    private var home: String { StorageScanStore.home }

    /// 展示分类（扫描目录 → 聚合）；「系统与其他」= 已用 − 各分类和，兜底归类
    private var cats: [CatDef] { [
        CatDef(name: "应用程序", color: CMM.accent, paths: ["/Applications", "\(home)/Applications"]),
        CatDef(name: "文稿", color: .blue, paths: ["\(home)/Documents"]),
        CatDef(name: "桌面", color: .teal, paths: ["\(home)/Desktop"]),
        CatDef(name: "下载", color: .orange, paths: ["\(home)/Downloads"]),
        CatDef(name: "影片", color: .pink, paths: ["\(home)/Movies"]),
        CatDef(name: "图片", color: .purple, paths: ["\(home)/Pictures"]),
        CatDef(name: "音乐", color: .indigo, paths: ["\(home)/Music"]),
        CatDef(name: "开发数据", color: .yellow, paths: ["\(home)/Library/Developer"]),
        CatDef(name: "系统缓存", color: .mint, paths: ["\(home)/Library/Caches"]),
        CatDef(name: "废纸篓", color: Color(white: 0.62), paths: ["\(home)/.Trash"]),
    ] }

    private enum RowValue: Equatable {
        case bytes(Int64)
        case pending
        case failed
    }

    private struct Row: Identifiable {
        let name: String
        let color: Color
        let value: RowValue
        var isTrash = false
        var id: String { name }
    }

    private var total: Int64 { max(1, collector.latest.diskTotal) }
    private var used: Int64 { total - collector.latest.diskFree }

    /// 全部扫描落定（无 pending / failed）才计算系统与其他，避免误差张冠李戴
    private var allResolved: Bool {
        !store.states.isEmpty
            && StorageScanStore.targets.allSatisfy { state in
                guard let s = store.states[state] else { return false }
                if case .done = s { return true }
                return false
            }
    }

    private var measuredSum: Int64 {
        cats.reduce(Int64(0)) { sum, cat in
            if case .bytes(let bytes) = rowValue(for: cat) { return sum + bytes }
            return sum
        }
    }

    private var rows: [Row] {
        var list = cats.map { cat in
            Row(name: cat.name, color: cat.color, value: rowValue(for: cat), isTrash: cat.paths.contains { $0.hasSuffix("/.Trash") })
        }
        // 已解析为 0 的分类不占行（与系统设置一致：空分类不展示）
        list = list.filter { row in
            if case .bytes(let b) = row.value { return b > 0 }
            return true
        }
        list.sort { lhs, rhs in
            func rank(_ r: Row) -> Double { if case .bytes(let b) = r.value { return Double(b) }; return -1 }
            return rank(lhs) > rank(rhs)
        }
        if allResolved {
            let system = max(0, used - measuredSum)
            if system > 0 { list.append(Row(name: "系统与其他", color: CMM.neutral, value: .bytes(system))) }
        } else if !store.states.isEmpty {
            list.append(Row(name: "系统与其他", color: CMM.neutral, value: .pending))
        }
        list.append(Row(name: "可用空间", color: CMM.green, value: .bytes(collector.latest.diskFree)))
        return list
    }

    private func rowValue(for cat: CatDef) -> RowValue {
        var sum: Int64 = 0
        for path in cat.paths {
            guard let state = store.states[path] else { return .pending }
            switch state {
            case .pending: return .pending
            case .failed: return .failed
            case .done(let bytes): sum += bytes
            }
        }
        return .bytes(sum)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text("存储空间").font(.system(size: 13, weight: .semibold))
                        Text("共 \(formatBytes(total))").font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        Spacer()
                        if store.scanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Button {
                                store.rescan(StorageScanStore.targets)
                            } label: {
                                Image(systemName: "arrow.clockwise").font(.system(size: 12))
                            }
                            .buttonStyle(.plain).foregroundStyle(CMM.accent)
                            .help("重新扫描")
                            .accessibilityLabel("重新扫描")
                            .accessibilityHint("重新统计各目录占用")
                        }
                    }
                    // 左图右文：甜甜圈 + 右侧分类明细（CleanMyMac 存储页版式）
                    HStack(alignment: .center, spacing: 18) {
                        DonutChart(
                            segments: chartSegments,
                            centerTop: formatBytes(collector.latest.diskFree),
                            centerBottom: "可用空间",
                            referenceTotal: Double(total)
                        )
                        .frame(width: 148, height: 148)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(rows) { row in
                                storageRow(row)
                            }
                        }
                        .dsAnimate(.easeInOut(duration: 0.25), value: store.states)
                    }
                    if hasFailed {
                        Text("部分目录无法读取——请在系统设置中授予本应用「完全磁盘访问权限」后重新扫描")
                            .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    }
                }
            }

            HStack(spacing: 12) {
                infoCard("heart.fill", "运行状况", healthValue, healthDescription)
                // 原来这一格放的是 CPU 温度——磁盘页谈 CPU 温度会让人误读成
                // "硬盘温度"。换成介质类型（SSD/硬盘 + 内置/外置），
                // 正是 CleanMyMac 磁盘页首屏给出的那条硬件结论
                infoCard("internaldrive.fill", "介质", mediumValue, mediumDescription)
            }
            if case .failing = diskHealth?.status {
                Text("SMART 报告存在故障迹象，请尽快备份重要数据。")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(CMM.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            store.startIfNeeded()
            // diskutil 要 spawn 进程并扫一遍 IORegistry，放到 Task 里等，
            // 不阻塞面板的首帧渲染
            if diskHealth == nil { diskHealth = await MonitorDiskHealth.report() }
        }
    }

    // MARK: 磁盘健康（SMART）

    private var healthValue: String {
        guard let diskHealth else { return "检测中…" }
        switch diskHealth.status {
        case .verified: return "良好"
        case .failing: return "需要留意"
        case .unsupported: return "不支持"
        case .unknown: return "未知"
        }
    }

    private var healthDescription: String {
        guard let diskHealth else { return "正在读取磁盘健康信息…" }
        switch diskHealth.status {
        case .verified:
            return (diskHealth.medium.map { "SMART 自检通过，介质：\($0)。" } ?? "SMART 自检通过。")
        case .failing:
            return "SMART 报告此设备存在故障迹象。"
        case .unsupported:
            // 必须说清是"读不到"而不是"没问题"：很多机器（虚拟机、
            // 部分 USB 桥接盘）根本不提供 SMART，压成绿色会让用户误判
            return "此卷不提供 SMART 信息，无法判定健康状态。"
        case .unknown:
            return "未能读取到状态（多为权限限制）。"
        }
    }

    private var mediumValue: String {
        diskHealth?.medium ?? "—"
    }

    private var mediumDescription: String {
        guard let diskHealth, diskHealth.volumeTotal > 0 else { return "读取不到介质信息。" }
        return "卷容量 \(formatBytes(diskHealth.volumeTotal))，可用 \(formatBytes(diskHealth.volumeFree))。"
    }

    private var chartSegments: [(value: Double, color: Color)] {
        rows.compactMap { row in
            guard case .bytes(let bytes) = row.value, bytes > 0 else { return nil }
            return (Double(bytes), row.color)
        }
    }

    private var hasFailed: Bool {
        store.states.values.contains { $0 == .failed }
    }

    private func storageRow(_ row: Row) -> some View {
        HStack(spacing: 7) {
            Circle().fill(row.color).frame(width: 7, height: 7)
            Text(row.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            if row.isTrash, case .bytes(let bytes) = row.value, bytes > 0 {
                Button("释放") {
                    // 与菜单里的「清空废纸篓」走同一个入口：先确认再删。
                    // 按钮就在「废纸篓」行里、读起来像"释放这块空间"，
                    // 原来点一下就直接清空，不问一句
                    CleanModule.shared.confirmAndEmptyTrash { deleted in
                        if deleted > 0 { store.rescan(["\(home)/.Trash"]) }
                    }
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(CMM.accent)
            } else {
                Text(percentText(row.value)).font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(CMM.textDim)
                    .frame(width: 42, alignment: .trailing)
            }
            Text(sizeText(row.value)).font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(row.value == .failed ? CMM.textSub : Color.primary)
                .frame(width: 78, alignment: .trailing)
        }
        .frame(height: 22)
    }

    private func percentText(_ value: RowValue) -> String {
        guard case .bytes(let bytes) = value, bytes > 0 else { return "—" }
        return String(format: "%.1f%%", Double(bytes) / Double(total) * 100)
    }

    private func sizeText(_ value: RowValue) -> String {
        switch value {
        case .bytes(let bytes): return formatBytes(bytes)
        case .pending: return "…"
        case .failed: return "无法访问"
        }
    }
}

// MARK: - 内存详情

private struct MemoryDetail: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared

    private var total: Int64 { max(1, collector.latest.memoryTotal) }
    private var active: Int64 { max(0, collector.latest.memoryUsed - collector.latest.memoryWired - collector.latest.memoryCompressed) }
    private var free: Int64 { max(0, total - collector.latest.memoryUsed) }

    var body: some View {
        let window = monitorTrendWindow(collector: collector.source, range: state.trendRange)
        return VStack(alignment: .leading, spacing: 12) {
            CMCard {
                // CleanMyMac 式：左 270° 粗环 + 右两行式图例
                HStack(spacing: 22) {
                    MemoryRingGauge(
                        segments: [
                            (Double(active), .blue),
                            (Double(collector.latest.memoryWired), .orange),
                            (Double(collector.latest.memoryCompressed), .purple),
                        ],
                        centerValue: formatBytes(free),
                        centerLabel: "可用空间（总共 \(formatBytes(total))）"
                    )
                    .frame(width: 176, height: 176)
                    VStack(alignment: .leading, spacing: 16) {
                        legendBlock(.blue, "活跃内存", formatBytes(active))
                        legendBlock(.orange, "联动内存（Wired）", formatBytes(collector.latest.memoryWired))
                        legendBlock(.purple, "被压缩", formatBytes(collector.latest.memoryCompressed))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
                .padding(.bottom, 2)
                .padding(.horizontal, 8)
            }

            HStack(spacing: 12) {
                infoCard("gauge", "压力", "\(pressurePercent)%", pressureText)
                infoCard("arrow.triangle.swap", "交换分区", formatBytes(collector.latest.swapUsed),
                         collector.latest.swapUsed == 0 ? "无交换发生" : "存在交换活动")
            }

            trendCard(window)

            CMCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("使用率排行").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                        Spacer()
                        Button(releaseTitle) { state.releaseMemory() }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(CMM.accent)
                            .disabled(state.purgeState.isRunning)
                    }
                    ForEach(Array(collector.topProcesses.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(12))) { p in
                        processRow(p, value: formatBytes(p.memoryBytes))
                    }
                }
            }
        }
    }

    /// CleanMyMac 式一键直清：压缩式释放，完成后短暂显示释放量。
    /// 状态与复位时序都在 MonitorPanelState 里，与主面板内存卡、待处理
    /// 清单共用同一份——这里只负责按自己这处的宽度决定文案长短
    private var releaseTitle: String {
        switch state.purgeState {
        case .idle: return "释放内存"
        case .running: return "清理中…"
        case .done(let freed): return freed > 0 ? "已释放 \(formatBytes(freed))" : "内存充裕，无需释放"
        }
    }

    /// 两行式图例（CleanMyMac：色点 + 上标签小字 / 下数值略粗）
    private func legendBlock(_ color: Color, _ name: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12)).foregroundStyle(CMM.textSub)
                Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit()
            }
        }
    }

    private var pressurePercent: Int {
        let total = max(1, collector.latest.memoryTotal)
        return min(100, Int(Double(collector.latest.memoryUsed) / Double(total) * 100))
    }

    private var pressureText: String {
        switch collector.latest.memoryPressureLevel { case 4: return "内存压力临界"; case 2: return "内存压力偏高"; default: return "内存状态良好" }
    }

    /// 占用曲线 + 所选范围峰值 + 交换活动。
    ///
    /// 为什么内存详情页也要有趋势图：主面板那张小图只够给形状，而内存
    /// 真正要回答的是「什么时候开始涨上来的」——配合下面的进程排行就能
    /// 对上是谁干的，这也是四个指标里内存最该有图、却一直缺着的那张。
    ///
    /// swap 线只在所选范围内真的换出过时才出现：内存紧张到开始换页是
    /// 真正的危险信号，平时恒为 0，常驻一条贴底直线只是噪音。
    private func trendCard(_ window: TrendWindow) -> some View {
        let usage = memoryUsageHistory(window)
        let swap = swapUsedHistory(window)
        let peak = MonitorTrend.peak(values: usage, dates: window.dates)
        let swapped = swap.contains { $0 > 0 }
        return CMCard {
            VStack(alignment: .leading, spacing: 6) {
                TrendRangePicker()
                PressureAreaChart(values: usage)
                    .frame(height: 72)
                if swapped {
                    // 交换量按段内峰值归一：绝对量级因机器差异极大（几 MB
                    // 到几十 GB），写死量程会让小幅交换完全看不见
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.swap")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(CMM.textDim)
                            .accessibilityHidden(true)
                        Text("交换").font(.system(size: 10)).foregroundStyle(CMM.textDim)
                        ChartView(values: normalizedRate(swap), lineColor: CMM.orange)
                            .frame(height: 24)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("交换分区使用量趋势")
                }
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.to.line")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(CMM.textDim)
                        .accessibilityHidden(true)
                    if let peak {
                        Text("峰值 \(Int(peak.value * 100))% · \(MonitorFormat.chartTime.string(from: peak.date))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(CMM.textDim)
                    } else {
                        Text("暂无历史采样")
                            .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("所选范围内内存占用峰值")
                .accessibilityValue(peak.map { "\(Int($0.value * 100))%" } ?? "暂无历史采样")
                TrendRangeLabels(dates: window.dates)
            }
        }
    }
}

// MARK: - 电池详情

private struct BatteryDetail: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared
    /// 按进程网络流量（能耗估算的网络折算用；面板可见期间 10s 采样）
    @StateObject private var traffic = ProcessTrafficStore()

    var body: some View {
        let window = monitorTrendWindow(collector: collector.source, range: state.trendRange)
        return VStack(alignment: .leading, spacing: 12) {
            if collector.latest.batteryPercent < 0 {
                CMCard {
                    Text("此 Mac 未安装电池。").font(.system(size: 13)).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 30)
                }
            } else {
                CMCard {
                    HStack(spacing: 14) {
                        TickGauge(percent: collector.latest.batteryPercent)
                            .frame(width: 140, height: 140)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(powerStateText).font(.system(size: 15, weight: .semibold))
                            Text("\(collector.latest.batteryCycleCount) / 1000").font(.system(size: 20, weight: .bold))
                            Text("循环次数").font(.system(size: 12)).foregroundStyle(CMM.textSub)
                        }
                        Spacer()
                    }
                }
                batteryTrendCard(window)
            }

            HStack(spacing: 12) {
                infoCard("stethoscope", "状态", conditionText, conditionDesc)
                infoCard("thermometer.medium", "温度", tempText, batteryTemperatureDescription)
            }

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    // 瞬时耗电排行（CleanMyMac"高耗电应用"/活动监视器
                    // Energy Impact 同思路）：当前 CPU 占用 + 网络活动
                    // 折算——下载挂后台的网盘 CPU 低但耗电高，靠网络项
                    // 浮出来。权重为估算口径（精确值需 root powermetrics）
                    Text("高耗电应用（当前估算）").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                    ForEach(Array(collector.topProcesses.sorted { energyScore($0) > energyScore($1) }.prefix(12))) { p in
                        processRow(p, value: String(format: "≈%.1f", energyScore(p)))
                    }
                    Text("按当前 CPU 占用与网络活动估算 · 与系统\"显著耗电应用\"同口径")
                        .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                }
            }
        }
        .onAppear { traffic.startSampling() }
        .onDisappear { traffic.stopSampling() }
    }

    /// 电量曲线（跨会话落盘后，这条线能一直追到昨天这个时候）。
    /// 为什么标最低点而不是最高点：充电到满是预期行为，掉到低位才是要复盘的事
    private func batteryTrendCard(_ window: TrendWindow) -> some View {
        CMCard {
            VStack(alignment: .leading, spacing: 6) {
                TrendRangePicker()
                let series = window.snapshots.map { max(0, $0.batteryPercent) }
                ChartView(values: series.map { $0 / 100 }, lineColor: CMM.green)
                    .frame(height: 52)
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(CMM.textDim)
                        .accessibilityHidden(true)
                    if let low = MonitorTrend.peak(values: series.map { -$0 }, dates: window.dates) {
                        Text("最低 \(Int(-low.value))% · \(MonitorFormat.chartTime.string(from: low.date))")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(CMM.textDim)
                    } else {
                        Text("暂无历史采样")
                            .font(.system(size: 10)).foregroundStyle(CMM.textDim)
                    }
                    Spacer(minLength: 0)
                }
                TrendRangeLabels(dates: window.dates)
            }
        }
    }

    /// 供电状态行：充电中带充满估算；放电中带系统剩余时间估算
    private var powerStateText: String {
        let s = collector.latest
        if s.batteryCharging {
            if let t = CMMonitorBattery.chargeTimeText(
                current: s.batteryCurrentCapacity,
                max: s.batteryMaxCapacity,
                amperage: s.batteryAmperage
            ) {
                return "充电中 · 约 \(t) 充满"
            }
            return "充电中"
        }
        if s.batteryPowerSource == "电源适配器" {
            return "电源已接通 · 未在充电"
        }
        if let t = CMMonitorBattery.timeRemainingText(minutes: s.batteryTimeRemainingMinutes) {
            return "放电中 · 预计还能使用 \(t)"
        }
        return "放电中 · 剩余时间计算中"
    }

    /// 电池状态（行业口径：最大容量 ≥80% 为正常，否则建议更换）
    private var conditionText: String {
        let s = collector.latest
        guard s.batteryDesignCapacity > 0, s.batteryMaxCapacity > 0 else { return "—" }
        return Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity) >= 0.8 ? "正常" : "建议更换"
    }

    private var conditionDesc: String {
        let s = collector.latest
        guard s.batteryDesignCapacity > 0, s.batteryMaxCapacity > 0 else { return "读取不到电池容量信息。" }
        let pct = Int(Double(s.batteryMaxCapacity) / Double(s.batteryDesignCapacity) * 100)
        return "最大容量 \(pct)%（80% 以上为正常）。"
    }

    /// 瞬时能耗估算 = 当前 CPU 占用（机器口径%）+ 网络活动折算
    private func energyScore(_ p: ProcessEntry) -> Double {
        let netBytesPerSec = traffic.entries
            .filter { Self.trafficNameMatches($0.name, app: p.name) }
            .reduce(0.0) { $0 + $1.downBytesPerSec + $1.upBytesPerSec }
        // 无线电功耗折算：1MB/s ≈ +5，封顶 +40（估算权重）
        let netAdd = min(40, netBytesPerSec / 1_048_576 * 5)
        // cpuPercent 已改为单核口径（活动监视器同款）；本评分的权重体系
        // 沿用机器口径（全机占比），除以运行时动态检测的逻辑核数——
        // 跨机器自适应，不在公式里写死核数
        let coreCount = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
        return p.cpuPercent / coreCount + netAdd
    }

    /// nettop 进程名（pid/Helper 后缀已剥离）与品牌归并后的组名宽松匹配。
    /// 进程榜侧的名字可能已过 prettifyName（com.apple.X.Y → "X Y"），
    /// 流量名同步美化后再比，否则这两边的同名进程对不上
    private static func trafficNameMatches(_ trafficName: String, app: String) -> Bool {
        let t = MetricsCollector.prettifyName(trafficName).lowercased()
        let a = app.lowercased()
        if t == a { return true }
        return t.hasPrefix(a + " ") || a.hasPrefix(t + " ")
    }

    private var tempText: String {
        collector.latest.batteryTemperature > 0 ? String(format: "%.0f°C", collector.latest.batteryTemperature) : "—"
    }

    /// 副标题随读数分档（原来写死"当前温度在理想工作温度范围内"——
    /// 电池 50°C 也照样说理想，读不到传感器时更是对着"—"下结论）
    private var batteryTemperatureDescription: String {
        let value = collector.latest.batteryTemperature
        guard value > 0 else { return "电池未提供温度读数。" }
        if value < 10 { return "温度偏低：低温下充电效率与续航都会下降。" }
        if value <= 35 { return "处于正常工作温度范围（35°C 以下）。" }
        if value <= 45 { return "温度偏高：高温会加速电池老化，建议暂停充电、改善通风。" }
        return "温度过高：请立即暂停充电并检查散热。"
    }
}

// MARK: - CPU 详情

private struct CPUDetail: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared
    /// 使用率排行是否包含系统守护进程（WindowServer/coreaudiod 等
    /// 非 .app 进程）；默认关——只列应用，同 CleanMyMac 口径
    @AppStorage("monitor.showSystemProcesses") private var showSystemProcesses = false

    /// 排行数据：CPU 降序；关闭开关时过滤掉系统进程（isApp 判定
    /// 依据归组键是否为 .app bundle 路径），取前 12 条
    private var rankedProcesses: [ProcessEntry] {
        let sorted = collector.topProcesses.sorted { $0.cpuPercent > $1.cpuPercent }
        let filtered = showSystemProcesses ? sorted : sorted.filter(\.isApp)
        return Array(filtered.prefix(12))
    }

    var body: some View {
        let window = monitorTrendWindow(collector: collector.source, range: state.trendRange)
        let userSeries = window.snapshots.map(\.cpuUserUsage)
        let systemSeries = window.snapshots.map(\.cpuSystemUsage)
        return VStack(alignment: .leading, spacing: 12) {
            thermalBanner
            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    TrendRangePicker()
                    // 双线曲线：用户态 + 系统态（差分真实值；历史旧样本
                    // 无该字段时系统线缺省为 0，两个采样周期后即正常）
                    ChartView(values: userSeries, secondaryValues: systemSeries)
                        .frame(height: 110)
                    HStack(spacing: 14) {
                        Circle().fill(CMM.accentVivid).frame(width: 7, height: 7)
                        Text("用户").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        Circle().fill(CMM.red).frame(width: 7, height: 7)
                        Text("系统").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        Spacer()
                        // 峰值按所选范围算：跨 6 小时看历史峰值才有意义，
                        // 用全时代最高会把上周一次编译峰值一直挂在上面
                        if let peak = peak(in: window) {
                            Text("峰值 \(Int(peak.value * 100))% · \(MonitorFormat.chartTime.string(from: peak.date))")
                                .font(.system(size: 10).monospacedDigit()).foregroundStyle(CMM.textDim)
                                .accessibilityLabel("所选范围内 CPU 占用峰值")
                                .accessibilityValue("\(Int(peak.value * 100))%")
                        }
                    }
                    TrendRangeLabels(dates: window.dates)
                    HStack(spacing: 16) {
                        bigStat("\(Int((1 - collector.latest.cpuUsage) * 100))%", "可用", CMM.green)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuUserUsage * 100), "用户", CMM.accent)
                        bigStat(String(format: "%.1f%%", collector.latest.cpuSystemUsage * 100), "系统", CMM.red)
                    }
                }
            }

            HStack(spacing: 12) {
                infoCard("clock", "正常运行时间", uptimeText, uptimeDescription)
                infoCard("thermometer.medium", "温度", tempText, cpuTemperatureDescription)
            }

            fanCard

            CMCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("使用率排行").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                        if !showSystemProcesses {
                            Text("（仅应用）").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        }
                        Spacer()
                        // 默认只列 .app 应用（同 CleanMyMac 口径）；打开后
                        // 附带 WindowServer/coreaudiod 等系统守护进程
                        Toggle("系统进程", isOn: $showSystemProcesses)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11))
                            // 开关本身有可见标题，这里只补"打开会多出什么"
                            .accessibilityHint("附带 WindowServer、coreaudiod 等系统守护进程")
                    }
                    ForEach(rankedProcesses) { p in
                        processRow(p, value: String(format: "%.1f%%", p.cpuPercent))
                    }
                    if rankedProcesses.isEmpty {
                        Text("当前没有应用产生可测的 CPU 占用")
                            .font(.system(size: 11))
                            .foregroundStyle(CMM.textSub)
                            .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    /// 所选范围内的占用峰值（用户态 + 系统态）
    private func peak(in window: TrendWindow) -> (value: Double, date: Date)? {
        let totals = window.snapshots.map { min(1, $0.cpuUserUsage + $0.cpuSystemUsage) }
        return MonitorTrend.peak(values: totals, dates: window.dates)
    }

    private var uptimeText: String {
        let boot = ProcessInfo.processInfo.systemUptime
        let days = Int(boot / 86400)
        let hours = Int(boot.truncatingRemainder(dividingBy: 86400) / 3600)
        return days > 0 ? "\(days) 天" : "\(hours) 小时"
    }

    /// 副标题跟随实际数值：原来硬编码"系统已稳定运行。"，刚开机（0 天 /
    /// 0 小时）时与"已稳定运行"语义冲突。这里与 uptimeText 同源取天数
    private var uptimeDescription: String {
        let days = Int(ProcessInfo.processInfo.systemUptime / 86400)
        return days > 0 ? "距上次启动已 \(days) 天。" : "本次启动后运行不足 1 天。"
    }

    private var tempText: String {
        collector.latest.cpuTemperature > 0 ? String(format: "%.0f°C", collector.latest.cpuTemperature) : "—"
    }

    /// 副标题随读数变化（原来写死的"CPU 当前温度与散热状态。"没有信息量，
    /// 读不到传感器时甚至会误导成"这就是当前温度状态"）
    private var cpuTemperatureDescription: String {
        let temperature = collector.latest.cpuTemperature
        guard temperature > 0 else { return "读不到温度传感器读数。" }
        if temperature < 60 { return "处于正常工作温度区间。" }
        if temperature < Self.thermalWarning { return "负载下偏高，仍在安全范围。" }
        return "已接近降频阈值，注意散热与风道。"
    }

    /// 降频预警线（°C）：Apple Silicon 在 100°C 附近开始降频，留 5°C 余量
    private static let thermalWarning = 95.0

    /// 高温横幅：只在真的逼近阈值时出现。
    /// 为什么做成一条横幅而不是只把数字染红：这句话要回答"为什么现在卡"，
    /// 一个被动观望的数值不足以让人联想到降频
    @ViewBuilder
    private var thermalBanner: some View {
        if collector.latest.cpuTemperature >= Self.thermalWarning {
            HStack(spacing: 6) {
                Image(systemName: "thermometer.sun.fill")
                    .foregroundStyle(CMM.red)
                    .accessibilityHidden(true)
                Text("CPU 温度 \(Int(collector.latest.cpuTemperature))°C，接近降频阈值")
                    .font(.system(size: 11, weight: .medium))
                Spacer()
                Text("检查散热")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(CMM.accent)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(CMM.red.opacity(0.12)))
            .accessibilityElement(children: .combine)
            .accessibilityHint("建议检查散热风道与高负载进程")
        }
    }

    /// 风扇转速（`fanSpeeds` 早就在采集却一直没上 UI：多少次"机器为什么这么烫"
    /// 的疑问，答案其实是风扇压根没转起来）
    private var fanCard: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "fan.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(CMM.accent)
                        .accessibilityHidden(true)
                    Text("风扇").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(collector.latest.fanSpeeds.isEmpty ? "无读数" : "\(collector.latest.fanSpeeds.count) 个")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                }
                if collector.latest.fanSpeeds.isEmpty {
                    // 无风扇与读不到 SMC key 看起来一样：这里必须说清楚是
                    // "没有数据"而不是"风扇没转"，否则用户会以为硬件有问题
                    Text("此机型未提供风扇转速读数（Apple Silicon 笔记本多为被动散热）。")
                        .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(collector.latest.fanSpeeds.enumerated()), id: \.offset) { index, rpm in
                        HStack(spacing: 6) {
                            Circle().fill(CMM.accentVivid).frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text("风扇 \(index + 1)").font(.system(size: 12))
                            Spacer()
                            Text("\(rpm) rpm")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(CMM.textSub)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("风扇 \(index + 1)")
                        .accessibilityValue("\(rpm) 转每分钟")
                    }
                }
            }
        }
    }
}

// MARK: - 网络详情

private struct NetworkDetail: View {
    @ObservedObject var collector: MetricsFeed
    @ObservedObject private var state = MonitorPanelState.shared
    @State private var downTotal: Double = 0
    @State private var upTotal: Double = 0
    /// 上次收到快照的时刻（累计流量按「速率 × 间隔」积分，见 startAccumulating）
    @State private var lastTickAt: Date?
    @State private var rateCancellable: AnyCancellable?
    @State private var connectedSince = Date()
    @State private var speedTestRunning = false
    /// 测速任务跟着这张详情卡走：卡收起就取消，下载不留在后台继续跑
    @State private var speedTestTask: Task<Void, Never>?
    @State private var speedTestProgress: Double = 0
    /// 测速阶段文案与实时数值（服务层 @MainActor 回调直接写入，天然有序）。
    /// 仪表中心只显示速率/延迟本身，从不显示百分比
    @State private var speedTestPhaseLabel = ""
    @State private var speedTestLiveMbps: Double = 0
    @State private var speedTestPingMillis: Double?
    @State private var speedTestResult: SpeedTestService.Result?
    @State private var speedTestFailed = false
    /// 按进程网络流量（可见期间 10s 采样；与电池详情各持一份——两个详情页
    /// 互斥显示，不会同时跑两个 nettop）
    @StateObject private var traffic = ProcessTrafficStore()

    var body: some View {
        let window = monitorTrendWindow(collector: collector.source, range: state.trendRange)
        return VStack(alignment: .leading, spacing: 12) {
            // Wi-Fi 连接状态（CleanMyMac 式：图标 + 网络 + 类型 + 连接时长）
            CMCard {
                HStack(spacing: 10) {
                    Image(systemName: "wifi")
                        .font(.system(size: 17))
                        .foregroundStyle(CMM.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(WiFiInfo.ssid ?? "Wi-Fi").font(.system(size: 13, weight: .semibold))
                        Text("Wi-Fi·连接").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                    }
                    Spacer()
                    TimelineView(.periodic(from: connectedSince, by: 1)) { _ in
                        Text(connectedDurationText)
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                    }
                }
            }

            CMCard {
                VStack(alignment: .leading, spacing: 5) {
                    Text("网络安全")
                        .font(.system(size: 13, weight: .semibold))
                    if let security = WiFiInfo.security {
                        Text("当前网络使用 \(security.text) 加密。")
                            .font(.system(size: 12)).foregroundStyle(CMM.textSub)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(security.level.text)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(security.level.color)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("未连接 Wi-Fi，或无法读取当前网络的加密方式。")
                            .font(.system(size: 12)).foregroundStyle(CMM.textSub)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            TrendRangePicker()
            HStack(spacing: 12) {
                trafficCard("下载", total: downTotal,
                            rate: collector.latest.networkDownBytesPerSec,
                            history: normalizedRate(window.snapshots.map(\.networkDownBytesPerSec)),
                            color: CMM.accentVivid)
                trafficCard("上传", total: upTotal,
                            rate: collector.latest.networkUpBytesPerSec,
                            history: normalizedRate(window.snapshots.map(\.networkUpBytesPerSec)),
                            color: CMM.orange)
            }
            TrendRangeLabels(dates: window.dates)

            trafficTopCard

            speedTestSection
        }
        .onAppear {
            connectedSince = Date()
            startAccumulating()
            traffic.startSampling()
            // 上次测速结果从历史恢复：speedTestResult 是 @State，换详情页/
            // 重开面板视图重建就清零——刚测完的数字一下消失体验很差
            if speedTestResult == nil {
                speedTestResult = SpeedTestStore.shared.recent(limit: 1).first
            }
            // 主面板「测速」按钮直达：挂载即开测
            if state.autoStartSpeedTest {
                state.autoStartSpeedTest = false
                startSpeedTest()
            }
        }
        .onChange(of: state.autoStartSpeedTest) { _, wanted in
            // 详情已经展开时再点「测速」：视图不会重新出现，靠这个标记接住
            guard wanted else { return }
            state.autoStartSpeedTest = false
            startSpeedTest()
        }
        .onDisappear {
            rateCancellable?.cancel()
            traffic.stopSampling()
            speedTestTask?.cancel()
            speedTestTask = nil
        }
    }

    /// 占用带宽排行（CleanMyMac / Little Snitch 那类"谁在吃网速"的入口）。
    /// `ProcessTrafficStore` 以前只拿来给电池页做能耗折算，事实上它本身就是
    /// 用户最常问的那件事的直接答案：网速被谁占了。
    ///
    /// 行槽恒定为 6：没数据时渲染等高的透明占位行（首行放提示文案），
    /// 区域高度永远不变——首个采样到达时整块列表"弹出来撑开卡片"、
    /// 行数随采样波动把面板顶得一跳一跳的，这两种都不丝滑
    private var trafficTopCard: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("占用带宽的应用").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(CMM.textSub)
                    Spacer()
                    Text("10 秒采样").font(.system(size: 10)).foregroundStyle(CMM.textDim)
                }
                let top = Array(traffic.entries.prefix(6))
                VStack(spacing: 8) {
                    ForEach(0..<6, id: \.self) { slot in
                        trafficRow(slot < top.count ? top[slot] : nil,
                                   hint: slot == 0 && top.isEmpty ? "暂无可见的网络活动。" : "")
                    }
                }
                Text("累计 \(formatBytes(traffic.entries.reduce(Int64(0)) { $0 + $1.cumulativeBytes })) · nettop 口径")
                    .font(.system(size: 10)).foregroundStyle(CMM.textDim)
            }
        }
    }

    /// 单行应用流量。entry 为 nil 时渲染同结构的透明占位（等高，撑住行槽）
    private func trafficRow(_ entry: ProcessTrafficStore.Entry?, hint: String) -> some View {
        HStack(spacing: 6) {
            if let entry {
                // nettop 给的是反向域名风可执行名，同进程榜做可读化
                Text(MetricsCollector.prettifyName(entry.name)).font(.system(size: 12)).lineLimit(1)
            } else if !hint.isEmpty {
                Text(hint).font(.system(size: 11)).foregroundStyle(CMM.textSub)
            } else {
                Text(" ").font(.system(size: 12))
            }
            Spacer(minLength: 4)
            if let entry {
                Text("↓ \(formatRate(entry.downBytesPerSec))")
                    .font(.system(size: 11).monospacedDigit())
                Text("↑ \(formatRate(entry.upBytesPerSec))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(CMM.textSub)
            } else {
                Text("↓ 0KB/秒").font(.system(size: 11).monospacedDigit()).hidden()
                Text("↑ 0KB/秒").font(.system(size: 11).monospacedDigit()).hidden()
            }
        }
        .opacity(entry == nil && hint.isEmpty ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entry?.name ?? hint)
        .accessibilityValue(entry.map { "下载 \(formatRate($0.downBytesPerSec))，上传 \(formatRate($0.upBytesPerSec))" } ?? "")
    }

    // MARK: 测速区（CleanMyMac：点状刻度环仪表 + 运作方式说明）

    private var speedTestSection: some View {
        CMCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("测试您的网络连接").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 16) {
                    SpeedtestGauge(
                        running: speedTestRunning,
                        progress: speedTestProgress,
                        phaseLabel: speedTestPhaseLabel,
                        liveMbps: speedTestLiveMbps,
                        pingMillis: speedTestPingMillis,
                        result: speedTestResult
                    ) {
                        startSpeedTest()
                    }
                    .frame(width: 150, height: 150)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("运作方式").font(.system(size: 13, weight: .semibold))
                        // 把流量上限明说出来：原文只讲"一个小型测试文件"，
                        // 而多路并行 6 秒在千兆线路上会吞掉几个 GB——
                        // 上限本身就该是让用户安心的那句话
                        Text("iMac 会从测速节点并行下载一段数据来分析您的网速（单次上限约 250MB）。")
                            .font(.system(size: 12)).foregroundStyle(CMM.textSub)
                            .fixedSize(horizontal: false, vertical: true)
                        if let r = speedTestResult, r.pingMillis >= 0 {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(format: "%.0f ms", r.pingMillis)).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                                Text("↓ \(SpeedTestService.mbpsToMBText(r.downloadMbps)) MB/s").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(CMM.accent)
                                Text("↑ \(SpeedTestService.mbpsToMBText(r.uploadMbps)) MB/s").font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(CMM.orange)
                            }
                        } else if speedTestFailed {
                            Text("测速失败：这 6 秒里没能从测速节点收到任何数据，请检查网络连接后重试。")
                                .font(.system(size: 11)).foregroundStyle(CMM.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if speedTestRunning {
                            Text("\(speedTestPhaseLabel)…")
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private var connectedDurationText: String {
        let seconds = Int(Date().timeIntervalSince(connectedSince))
        let h = seconds / 3600, m = seconds % 3600 / 60, s = seconds % 60
        return "\(h) 小时 \(m) 分钟 \(s) 秒"
    }

    private func trafficCard(_ title: String, total: Double, rate: Double, history: [Double], color: Color) -> some View {
        CMCard {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(formatBytes(Int64(total))).font(.system(size: 15, weight: .semibold))
                Text(formatRate(rate)).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                ChartView(values: history, lineColor: color)
                    .frame(height: 46)
            }
        }
    }

    /// 速率 × 间隔 = 字节。
    ///
    /// 原来直接把 `networkDownBytesPerSec` 往累加器上加——那是**速率**，
    /// 累加出来的东西单位既不是字节也不是速率；更要命的是面板在前台 2 秒
    /// 一轮、切到后台 15 秒一轮，同一个网速下"累计下载"会随采样率差 7.5
    /// 倍。这里按本次到上次发布的真实间隔做矩形积分
    private func startAccumulating() {
        rateCancellable?.cancel()
        connectedSince = Date()
        lastTickAt = nil
        rateCancellable = collector.latestUpdates
            .receive(on: RunLoop.main)
            .sink { sample in
                let now = Date()
                let elapsed = lastTickAt.map { now.timeIntervalSince($0) } ?? 0
                downTotal += sample.networkDownBytesPerSec * elapsed
                upTotal += sample.networkUpBytesPerSec * elapsed
                lastTickAt = now
            }
    }

    private func startSpeedTest() {
        guard !speedTestRunning else { return }
        speedTestRunning = true
        speedTestProgress = 0
        speedTestPhaseLabel = "正在测延迟"
        speedTestLiveMbps = 0
        speedTestResult = nil
        speedTestFailed = false
        speedTestTask = Task {
            do {
                // 回调本身就是 @MainActor：直接写 @State，逐次有序，
                // 也不再有非结构化 Task 把上一场的 1.0 落到这一场的竞态
                let result = try await SpeedTestService.run { phase, p in
                    speedTestProgress = p
                    switch phase {
                    case .ping(let ms):
                        speedTestPhaseLabel = "正在测延迟"
                        speedTestLiveMbps = 0
                        if let ms { speedTestPingMillis = ms }
                    case .download(let live):
                        speedTestPhaseLabel = "正在测下载"
                        speedTestLiveMbps = live
                    case .upload(let live):
                        speedTestPhaseLabel = "正在测上传"
                        speedTestLiveMbps = live
                    }
                }
                speedTestResult = result
            } catch {
                speedTestResult = nil
                // 失败要留下痕迹：否则仪表默默回到"测速"两个字，
                // 用户只知道自己没等到结果，不知道是网络不通还是没点着
                speedTestFailed = true
            }
            speedTestRunning = false
        }
    }
}

// MARK: 测速仪表（CleanMyMac：点状刻度环 + 中心状态切换）

private struct SpeedtestGauge: View {
    let running: Bool
    /// 点阵环的点亮进度（仅作环内部使用，中心不显示百分比）
    let progress: Double
    /// 测速阶段文案（正在测延迟/下载/上传），由服务层阶段驱动
    let phaseLabel: String
    /// 当前阶段实时速率（Mbps）
    let liveMbps: Double
    /// 延迟阶段的最新 ping（第一次返回前为 nil）
    let pingMillis: Double?
    let result: SpeedTestService.Result?
    let action: () -> Void

    private let dotCount = 48

    var body: some View {
        Button(action: action) {
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = min(size.width, size.height) / 2 - 6
                    let lit = Int(Double(dotCount) * max(0, min(1, progress)) + 0.5)
                    let done = result != nil && !running
                    for i in 0..<dotCount {
                        let angle = -90.0 + Double(i) / Double(dotCount) * 360
                        let point = CGPoint(
                            x: center.x + cos(angle * .pi / 180) * radius,
                            y: center.y + sin(angle * .pi / 180) * radius
                        )
                        let dotSize: CGFloat = i % 4 == 0 ? 5 : 3.2
                        let rect = CGRect(x: point.x - dotSize / 2, y: point.y - dotSize / 2, width: dotSize, height: dotSize)
                        let color: Color = done || i < lit
                            ? CMM.accentVivid.opacity(done ? 0.9 : 1)
                            : CMM.trackStrong
                        context.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                }
                centerContent
            }
        }
        .buttonStyle(.plain)
        // 仪表主体是 Canvas 自绘的点阵，VoiceOver 读不到任何信息，
        // 统一给一句按下去会发生什么
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(.isButton)
    }

    /// 仪表按钮的朗读文案（随阶段变化）
    private var spokenLabel: String {
        if running {
            if liveMbps > 0.5 { return "\(phaseLabel)，当前 \(SpeedTestService.mbpsToMBText(liveMbps)) MB/s" }
            if let ms = pingMillis { return "正在测延迟，\(Int(ms)) 毫秒" }
            return "正在测延迟"
        }
        if let r = result, r.downloadMbps > 0 {
            return "重新测速，上次下载 \(SpeedTestService.mbpsToMBText(r.downloadMbps)) MB/s"
        }
        return "开始测速"
    }

    @ViewBuilder
    private var centerContent: some View {
        if running {
            VStack(spacing: 2) {
                if liveMbps > 0.5 {
                    Text(SpeedTestService.mbpsToMBText(liveMbps))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("MB/s").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                } else if let ms = pingMillis {
                    // 延迟阶段显示 ping 值；中心从不用百分比——用户要的
                    // 是"现在多快"，不是"进行到哪一步"
                    Text("\(Int(ms))")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("ms").font(.system(size: 11)).foregroundStyle(CMM.textSub)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(CMM.accent)
                }
                Text(phaseLabel.isEmpty ? "测速中" : phaseLabel)
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
            }
        } else if let r = result, r.downloadMbps > 0 {
            VStack(spacing: 2) {
                Text(SpeedTestService.mbpsToMBText(r.downloadMbps))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("MB/s")
                    .font(.system(size: 11)).foregroundStyle(CMM.textSub)
                Text("再测一次")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(CMM.accent)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Capsule().fill(CMM.accent.opacity(0.15)))
                    .padding(.top, 2)
            }
        } else {
            VStack(spacing: 2) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
                Text("测速")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
    }
}

// MARK: - 已连接的设备详情

private struct DevicesDetail: View {
    /// 外置卷快照（path, 显示名, 可用字节）
    typealias Volume = (path: String, name: String, free: Int64)

    @ObservedObject var collector: MetricsFeed
    /// 蓝牙设备快照（单例缓存：进入详情页第一帧即有上次数）
    @ObservedObject private var bluetooth = BluetoothStore.shared
    /// 挂在 @State 上而不是在 body 里现算：面板每 2 秒刷新一次，body 每次
    /// 求值都去枚举一遍卷并读资源属性等于把 I/O 绑到刷新频率上
    @State private var volumes: [Volume] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("已连接的设备").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
                if let at = bluetooth.updatedAt {
                    Text("· \(ScanAgeText.since(at))更新")
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textDim)
                }
                Spacer()
                Button {
                    bluetooth.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textSub)
                }
                .buttonStyle(.plain)
                .help("重新读取设备与电量")
                .accessibilityLabel("重新读取设备与电量")
            }
            let batteries = DevicesInfo.mergedBatteries(collector: collector.source, bleExtra: bluetooth.prefsBatteries)
            let items = DevicesInfo.connectedItems(devices: bluetooth.devices, batteries: batteries, accessories: bluetooth.accessories)
            if items.isEmpty {
                CMCard {
                    Text("没有已连接的蓝牙设备。").font(.system(size: 13)).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(items) { item in
                        CMCard {
                            VStack(spacing: 6) {
                                HStack {
                                    DeviceGauge(percent: item.gaugePercent ?? 0, symbol: symbolFor(item.name), known: item.gaugePercent != nil)
                                    Spacer()
                                    if let percent = item.gaugePercent {
                                        Text("\(percent)%").font(.system(size: 20, weight: .bold))
                                    } else {
                                        Text("已连接").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.accent)
                                    }
                                }
                                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                HStack(spacing: 4) {
                                    BluetoothGlyph(size: 11, color: CMM.textSub)
                                    Text(item.batteryDetail ?? "蓝牙").font(.system(size: 11)).monospacedDigit()
                                    Spacer()
                                }
                                .foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
            }

            Text("外置驱动器").font(.system(size: 13, weight: .semibold)).foregroundStyle(CMM.textSub)
            if volumes.isEmpty {
                CMCard {
                    Text("连接后，外部存储设备会在这里显示。").font(.system(size: 13)).foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
                }
            } else {
                CMCard {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(volumes, id: \.path) { v in
                            HStack {
                                Image(systemName: "externaldrive")
                                    .foregroundStyle(CMM.textSub)
                                    .accessibilityHidden(true)
                                Text(v.name).font(.system(size: 13)).lineLimit(1)
                                Spacer()
                                Text("\(formatBytes(v.free)) 可用").font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
                            }
                        }
                    }
                }
            }
        }
        .task {
            // 数据来自 BluetoothStore（常驻轮询 + 面板打开 2s），这里只拉外置卷
            volumes = await Task.detached(priority: .utility) { Self.loadExternalVolumes() }.value
        }
    }

    /// 枚举外置卷（可能枚举到虚拟卷，走后台线程避免占住刷新帧）
    ///
    /// 为什么不能用路径前缀判断外置：macOS 10.15+ 的内置卷同时挂在 `/`
    /// 和 `/System/Volumes/Data` 两处，只挡 `/System/Volumes` 会把根卷 `/`
    /// 漏进来，于是"外置驱动器"里凭空多出一块内置盘。直接问系统的
    /// `volumeIsInternalKey` 才是准的；少数虚拟卷上这个键会缺失，那时才
    /// 退回"挂在 /Volumes/ 下"这条路径规则。
    private static func loadExternalVolumes() -> [Volume] {
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys)) ?? [])
            .compactMap { url -> Volume? in
                let values = try? url.resourceValues(forKeys: keys)
                let external = values?.volumeIsInternal.map { !$0 } ?? url.path.hasPrefix("/Volumes/")
                guard external else { return nil }
                let free = Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0)
                return (url.path, url.lastPathComponent, free)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func symbolFor(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("mouse") { return "computermouse" }
        if lower.contains("key") { return "keyboard" }
        if lower.contains("airpod") || lower.contains("head") { return "airpodspro" }
        return "personalhotspot"
    }

}

// MARK: - 蓝牙图标（SF Symbols 无蓝牙符号，Canvas 自绘 rune：竖线+右锯齿）

struct BluetoothGlyph: View {
    var size: CGFloat = 13
    var color: Color = CMM.textSub

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: w * x / 24, y: h * y / 24)
            }
            var spine = Path()
            spine.move(to: point(12, 2.5))
            spine.addLine(to: point(12, 21.5))
            var zig = Path()
            zig.move(to: point(12, 21.5))
            zig.addLine(to: point(17, 17))
            zig.addLine(to: point(12, 12))
            zig.addLine(to: point(17, 7))
            zig.addLine(to: point(12, 2.5))
            let style = StrokeStyle(lineWidth: max(1.4, size / 8), lineCap: .round, lineJoin: .round)
            context.stroke(spine, with: .color(color), style: style)
            context.stroke(zig, with: .color(color), style: style)
        }
        .frame(width: size, height: size * 1.15)
    }
}

// MARK: - 图表组件

/// 270° 开口粗环（CleanMyMac 内存式）：暗色圆头底盘 + 分段渐变 + 辉光 + 中心大数值。
/// 描边向内缩进半个线宽（`.padding(lineWidth / 2)`），保证圆环外缘严格落在
/// 自身 frame 之内，不会把外层卡片的内边距吃掉而贴着边框。
struct MemoryRingGauge: View {
    let segments: [(value: Double, color: Color)]
    let centerValue: String
    let centerLabel: String
    /// 中心大数值字号（随环尺寸调整，避免盖住环体）
    var valueFontSize: CGFloat = 27
    /// 圆环线宽
    var lineWidth: CGFloat = 22

    private var total: Double {
        max(0.0001, segments.reduce(0) { $0 + max(0, $1.value) })
    }

    var body: some View {
        // 底部缺口 90°：从 135° 起顺时针扫 270°（Circle.trim 从 3 点钟方向计，旋转对齐）
        let sweep: CGFloat = 0.75
        let startFractions = runningStarts
        let inset = lineWidth / 2
        ZStack {
            Circle()
                .trim(from: 0, to: sweep)
                .stroke(CMM.track, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
                .padding(inset)
            ForEach(0..<segments.count, id: \.self) { i in
                let seg = segments[i]
                let start = startFractions[i]
                let len = max(0, seg.value) / total * Double(sweep)
                if len > 0.001 {
                    Circle()
                        .trim(from: start, to: start + len)
                        .stroke(
                            LinearGradient(
                                colors: [seg.color.opacity(0.65), seg.color],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            // 圆头线帽：开口两端与底盘圆角一致，段间圆头衔接
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(135))
                        .padding(inset)
                        .shadow(color: seg.color.opacity(0.4), radius: 7)
                }
            }
            VStack(spacing: 3) {
                Text(centerValue)
                    .font(.system(size: valueFontSize, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    // 这里原先挂着数字逐位滚动（contentTransition(.numericText()) +
                    // 0.14s 动画）。别加回来：采样每 2 秒跳一次，每跳一次 SwiftUI
                    // 要连着几十帧重排、重画这块文字所在的整层（环、辉光一起），
                    // 面板开着什么都不干也要多吃约 8% CPU（2026-12-06 探针实测，
                    // 把文字单独成层也省不下来）。数字直接换，每跳只要几毫秒
                Text(centerLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textSub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
            // 约束在圆环内圈之内，避免宽数值盖住环体
            .padding(.horizontal, lineWidth + 4)
        }
    }

    /// 每段在整圈中的累计起点（trim 比例）
    private var runningStarts: [Double] {
        var starts: [Double] = []
        var acc = 0.0
        for seg in segments {
            starts.append(acc)
            acc += max(0, seg.value) / total * 0.75
        }
        return starts
    }
}

/// 环形图（存储）
struct DonutChart: View {
    let segments: [(value: Double, color: Color)]
    let centerTop: String
    let centerBottom: String
    /// 比例分母（默认取分段和）。存储页传磁盘总量：渐进扫描时未完成
    /// 分段留空而不是按现有分段归一化放大（底轨露出=尚未统计部分）
    var referenceTotal: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                Canvas { context, canvasSize in
                    let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
                    let radius = size / 2 - 12
                    let lineWidth: CGFloat = 14
                    let total = max(0.0001, referenceTotal ?? segments.reduce(0) { $0 + max(0, $1.value) })
                    var track = Path()
                    track.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
                    context.stroke(track, with: .color(CMM.track), lineWidth: lineWidth)
                    var start = Angle.degrees(-90)
                    for segment in segments {
                        let value = max(0, segment.value)
                        // 钳制不超过整圈：du 对 APFS 克隆重复计数时分类和可能超已用
                        let sweep = min(Angle.degrees(value / total * 360), Angle.degrees(270) - start)
                        guard sweep > .zero else { break }
                        var path = Path()
                        path.addArc(center: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
                        context.stroke(path, with: .color(segment.color), lineWidth: lineWidth)
                        start += sweep
                    }
                }
                VStack(spacing: 0) {
                    Text(centerTop).font(.system(size: 20, weight: .bold, design: .rounded)).minimumScaleFactor(0.6)
                    Text(centerBottom).font(.system(size: 12)).foregroundStyle(CMM.textSub)
                }
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity)
        }
    }
}

/// 刻度环形电量计
struct TickGauge: View {
    let percent: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 6
            let tickCount = 44
            let filled = Int(Double(tickCount) * max(0, min(1, percent / 100)) + 0.5)
            for i in 0..<tickCount {
                let angle = Angle.degrees(-90 + Double(i) / Double(tickCount) * 360)
                let inner = CGPoint(x: center.x + cos(CGFloat(angle.radians)) * (radius - 12),
                                    y: center.y + sin(CGFloat(angle.radians)) * (radius - 12))
                let outer = CGPoint(x: center.x + cos(CGFloat(angle.radians)) * radius,
                                    y: center.y + sin(CGFloat(angle.radians)) * radius)
                var path = Path()
                path.move(to: inner)
                path.addLine(to: outer)
                let color: Color = i < filled ? CMM.green : CMM.trackStrong
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            }
        }
        .overlay {
            VStack(spacing: 0) {
                Text("\(Int(percent))").font(.system(size: 34, weight: .bold, design: .rounded))
                Text("%").font(.system(size: 15))
            }
        }
    }
}

/// 内存压力面积图（CleanMyMac 主页：绿渐变填充 + 两条横向细网格线）
private struct PressureAreaChart: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            for fraction in [0.25, 0.75] {
                let y = size.height * fraction
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(CMM.track), lineWidth: 1)
            }
            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(CMM.green), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            var fill = path
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [CMM.green.opacity(0.35), CMM.green.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

/// 折线图（CPU/流量）；secondaryValues 有值时叠加第二条线（CPU 用户/系统）
struct ChartView: View {
    let values: [Double]
    var lineColor: Color = CMM.accentVivid
    var secondaryValues: [Double]? = nil
    var secondaryColor: Color = CMM.red

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            var path = Path()
            for (index, value) in values.enumerated() {
                let x = size.width * CGFloat(index) / CGFloat(values.count - 1)
                let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            context.stroke(path, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            var fill = path
            fill.addLine(to: CGPoint(x: size.width, y: size.height))
            fill.addLine(to: CGPoint(x: 0, y: size.height))
            fill.closeSubpath()
            context.fill(fill, with: .linearGradient(
                Gradient(colors: [lineColor.opacity(0.35), lineColor.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))

            // 次线（系统态）：不带填充，压在主线上层可分辨
            if let secondary = secondaryValues, secondary.count > 1 {
                var second = Path()
                let n = secondary.count
                for (index, value) in secondary.enumerated() {
                    let x = size.width * CGFloat(index) / CGFloat(n - 1)
                    let y = size.height * (1 - CGFloat(max(0, min(1, value))))
                    if index == 0 { second.move(to: CGPoint(x: x, y: y)) }
                    else { second.addLine(to: CGPoint(x: x, y: y)) }
                }
                context.stroke(second, with: .color(secondaryColor),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 2]))
            }
        }
    }
}

/// 蓝牙设备小环形电量。known=false（电量未知，如蓝牙音频耳机读不到
/// 电量）时只画底环和图标，不画误导性的 0% 进度弧
struct DeviceGauge: View {
    let percent: Int
    let symbol: String
    var known: Bool = true

    var body: some View {
        ZStack {
            Circle().strokeBorder(CMM.trackStrong, lineWidth: 3)
            if known {
                Circle()
                    .trim(from: 0, to: max(0, min(1, Double(percent) / 100)))
                    .stroke(percent <= 20 ? CMM.orange : CMM.green, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: symbol)
                .font(.system(size: 12))
                .accessibilityHidden(true)
        }
        .frame(width: 34, height: 34)
    }
}

// MARK: - 电池时间估算

@MainActor
enum CMMonitorBattery {
    /// 系统剩余时间估算的展示文案。分钟数由采样线程经 IOPSGetTimeRemainingEstimate
    /// 取好放进快照（系统按近期负载动态计算；<0 = 计算中或接电源不限时——
    /// 旧实现读描述字典的 "Time Remaining" 键并不可靠）。原先在这里现查，
    /// 等于每次刷新都同步问一遍 powerd
    static func timeRemainingText(minutes: Int) -> String? {
        guard minutes >= 0 else { return nil }
        let m = Int(minutes)
        let h = m / 60
        return h > 0 ? "\(h) 小时 \(m % 60) 分钟" : "\(m) 分钟"
    }

    /// 充满剩余时间（瞬时充电电流估算：Δ容量/电流；nil = 数据不可用
    /// 或即将充满电流趋零导致估算发散）
    static func chargeTimeText(current: Int, max: Int, amperage: Int) -> String? {
        guard max > 0, current > 0, current < max, amperage < -50 else { return nil }
        let minutes = Int(Double(max - current) / Double(-amperage) * 60)
        guard minutes > 0, minutes < 24 * 60 else { return nil }
        let h = minutes / 60
        return h > 0 ? "\(h) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
    }
}

@MainActor
enum WiFiInfo {
    /// 最近一次读到的 Wi-Fi 名称与时刻。读它是跟 wifid 的一次同步往返，
    /// 而它挂在每次刷新都重算的卡片标题上——换网不至于在乎这 20 秒
    private static var ssidCache: (name: String?, at: Date)?
    /// 加密方式同理
    private static var securityCache: (mode: CWSecurity?, at: Date)?
    private static let cacheTTL: TimeInterval = 20

    static var ssid: String? {
        if let ssidCache, Date().timeIntervalSince(ssidCache.at) < cacheTTL { return ssidCache.name }
        let name = CWWiFiClient.shared().interface()?.ssid()
        ssidCache = (name, Date())
        return name
    }

    /// 加密强度档位：卡片按它给结论与配色
    enum SecurityLevel {
        case strong, good, weak, risky

        var text: String {
            switch self {
            case .strong: return "强度良好，可继续使用。"
            case .good: return "强度可接受，如路由器支持建议改到 WPA3。"
            case .weak: return "WPA 已被攻破，建议改用 WPA2/WPA3。"
            case .risky: return "该加密方式已不安全，请改用 WPA2/WPA3 网络。"
            }
        }

        var color: Color {
            switch self {
            case .strong, .good: return CMM.green
            case .weak: return CMM.orange
            case .risky: return CMM.red
            }
        }
    }

    /// 当前 Wi-Fi 的加密方式与档位。**读不到就返回 nil**，不再拿
    /// "WPA2 Personal" 当兜底：连没连上都说成 WPA2 等于在编数据，
    /// 而这一行是用户判断要不要换网络用的
    private static var cachedSecurity: CWSecurity? {
        if let securityCache, Date().timeIntervalSince(securityCache.at) < cacheTTL { return securityCache.mode }
        let mode = CWWiFiClient.shared().interface()?.security()
        securityCache = (mode, Date())
        return mode
    }

    static var security: (text: String, level: SecurityLevel)? {
        guard let mode = cachedSecurity else { return nil }
        switch mode {
        case .dynamicWEP: return ("WEP", .risky)
        case .wpaPersonal: return ("WPA Personal", .weak)
        case .wpaEnterprise: return ("WPA Enterprise", .weak)
        case .wpa2Personal: return ("WPA2 Personal", .good)
        case .wpa2Enterprise: return ("WPA2 Enterprise", .good)
        case .wpa3Personal: return ("WPA3 Personal", .strong)
        case .wpa3Enterprise: return ("WPA3 Enterprise", .strong)
        case .wpa3Transition: return ("WPA2/WPA3", .strong)
        default: return ("Open（无加密）", .risky)
        }
    }
}

@MainActor
enum DevicesInfo {
    /// HID/BLE/plist 电量合并（主面板预览与详情页共用）
    static func mergedBatteries(
        collector: MetricsCollector,
        bleExtra: [String: Int]? = nil
    ) -> [String: Int] {
        var result = collector.latest.bluetoothBatteries
        for (name, percent) in bleExtra ?? [:] where result[name] == nil {
            result[name] = percent
        }
        return result
    }

    /// 已连接设备展示条目：电量可未知（读得到就显示，读不到也不能
    /// 让设备从列表里消失——"耳机连上了却看不到"比"电量未知"糟糕得多）
    struct ConnectedDeviceItem: Identifiable {
        var id: String { name }
        let name: String
        /// 仪表盘百分比（左右耳取较低值）；nil = 电量未知
        let gaugePercent: Int?
        /// 电量明细（AirPods 的"左 80 · 右 75 · 仓 100"）；nil = 未知
        let batteryDetail: String?
    }

    /// 单设备电量展示：设备自带读数（IOBluetooth 私有属性，免权限）优先，
    /// HID/BLE/plist 合并结果兜底。返回 (仪表百分比, 明细文本)，均 nil = 未知。
    /// 单电池设备（耳机等）以系统配件电源 accessories 为准：IOBluetooth 的
    /// 读数在常驻进程里不跟着电量更新（见 BluetoothBatteryReader 头注），
    /// 控制中心显示的就是配件电源那份。
    static func batteryDisplay(
        for device: BluetoothDeviceInfo,
        batteries: [String: Int],
        accessories: [BluetoothBatteryReader.Accessory] = []
    ) -> (gauge: Int?, detail: String?) {
        if device.batteryLeft > 0 && device.batteryRight > 0 {
            var text = "左 \(device.batteryLeft) · 右 \(device.batteryRight)"
            if device.batteryCase > 0 { text += " · 仓 \(device.batteryCase)" }
            return (min(device.batteryLeft, device.batteryRight), text)
        }
        let accessoryPercent = device.accessory(in: accessories)?.percent
        if device.batterySingle > 0 || accessoryPercent != nil {
            return (accessoryPercent ?? device.batterySingle, nil)
        }
        let name = device.displayName
        if let single = batteries[name] {
            return (single, nil)
        }
        let left = batteries["\(name) 左"]
        let right = batteries["\(name) 右"]
        if let l = left, let r = right {
            var text = "左 \(l) · 右 \(r)"
            if let c = batteries["\(name) 仓"], c > 0 { text += " · 仓 \(c)" }
            return (min(l, r), text)
        }
        return (nil, nil)
    }

    /// 以 IOBluetooth 连接态为准合并展示条目：电量按设备名在 HID/BLE/
    /// plist 合并结果里找；AirPods 风格的「名 左/右/仓」三键折叠成一张卡
    static func connectedItems(
        devices: [BluetoothDeviceInfo],
        batteries: [String: Int],
        accessories: [BluetoothBatteryReader.Accessory] = []
    ) -> [ConnectedDeviceItem] {
        var items: [ConnectedDeviceItem] = []
        var consumed = Set<String>()

        for device in devices where device.isConnected {
            let name = device.displayName
            let display = batteryDisplay(for: device, batteries: batteries, accessories: accessories)
            ["左", "右", "仓"].forEach { consumed.insert("\(name) \($0)") }
            consumed.insert(name)
            items.append(ConnectedDeviceItem(name: name, gaugePercent: display.gauge, batteryDetail: display.detail))
        }

        // 读到了电量但 IOBluetooth 没列为已连接的（HID 缓存残留等少见
        // 情况）：照旧展示，不丢信息
        for (name, percent) in batteries
        where !consumed.contains(name) && !consumed.contains(where: { name.hasPrefix($0 + " ") }) {
            items.append(ConnectedDeviceItem(name: name, gaugePercent: percent, batteryDetail: nil))
        }
        return items.sorted { $0.name < $1.name }
    }
}

/// 蓝牙设备包装（IOBluetoothDevice 不可 Hashable 的桥接）。
/// 只做只读读取（名称/地址/连接态/电量）供列表展示：下面的 disconnect/connect
/// 是对 IOBluetooth 的一层封装，目前详情页并未暴露任何入口，也不构成
/// "管理设备"——主面板的「管理设备」按钮只是跳到设备详情页
struct BluetoothDeviceInfo: Identifiable, Equatable {
    var id: String { addressString }
    let addressString: String
    let displayName: String
    let isConnected: Bool
    /// IOBluetoothDevice 私有电量属性（KVC 读取，无需任何权限——控制中心
    /// 显示的耳机电量就是同一数据源）：单值覆盖 classic 耳机/Magic 键鼠，
    /// 左/右/仓覆盖 AirPods 类。0 = 未知或不适用
    let batterySingle: Int
    let batteryLeft: Int
    let batteryRight: Int
    let batteryCase: Int
    private let device: IOBluetoothDevice

    init(device: IOBluetoothDevice) {
        self.device = device
        addressString = device.addressString ?? UUID().uuidString
        displayName = device.nameOrAddress ?? "未知设备"
        isConnected = device.isConnected()
        batterySingle = Self.readInt(device, "batteryPercentSingle")
        batteryLeft = Self.readInt(device, "batteryPercentLeft")
        batteryRight = Self.readInt(device, "batteryPercentRight")
        batteryCase = Self.readInt(device, "batteryPercentCase")
    }

    private static func readInt(_ device: IOBluetoothDevice, _ key: String) -> Int {
        (device.value(forKey: key) as? NSNumber)?.intValue ?? 0
    }

    /// 系统配件电源里对应的条目（地址优先、名称兜底；无则 nil）
    func accessory(in accessories: [BluetoothBatteryReader.Accessory]) -> BluetoothBatteryReader.Accessory? {
        BluetoothBatteryReader.accessory(accessories, forAddress: addressString, name: displayName)
    }

    func disconnect() { device.closeConnection() }
    func connect() { device.openConnection() }

    /// 展示用的那几个读数相同即视为同一台设备（下面的 device 是 IOBluetooth
    /// 对象，没有稳定的相等语义；轮询每次都新建一组包装）
    static func == (lhs: BluetoothDeviceInfo, rhs: BluetoothDeviceInfo) -> Bool {
        lhs.addressString == rhs.addressString
            && lhs.displayName == rhs.displayName
            && lhs.isConnected == rhs.isConnected
            && lhs.batterySingle == rhs.batterySingle
            && lhs.batteryLeft == rhs.batteryLeft
            && lhs.batteryRight == rhs.batteryRight
            && lhs.batteryCase == rhs.batteryCase
    }
}
