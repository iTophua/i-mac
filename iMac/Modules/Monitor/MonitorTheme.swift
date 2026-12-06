import AppKit
import SwiftUI

// MARK: - 调色板

/// 监控面板 / 监控中心 / 监控维护中心共用的取色出口。名字沿用自最早的
/// 「CleanMyMac 式深紫」主题——2026-12-05 起值全部来自全 app 的单一主题
/// 「墨纸底 + 模块色晕」：监控与清理中心同属「系统维护」这一个身份，模块色
/// 取 `ModuleIdentity.systemcare`（此前两处各用一种紫，现在合一）。每个值
/// 浅色 / 深色各一副面孔、跟随系统外观自动切换。
///
/// 为什么从 MonitorPanelView.swift 里搬出来：详情面板的增补视图（磁盘健康、
/// 风扇、告警、Top 流量）落在各自的文件里，palette 原先是 `private enum`，
/// 跨文件不可见——每个新文件各抄一份颜色常量必然漂移。这里作为统一出口。
///
/// 为什么是静态常量而不是 `@Environment(\.appPalette)`：这里有 180 多处取色，
/// 图表（Canvas）、跨视图共用的片段（infoCard / processRow）和列表行里读不到
/// 环境；`AdaptiveColor` 按绘制时的外观解析，调用点写法不变
enum CMM {
    // MARK: 模块色

    /// 文字 / 图标 / 选中描边用的强调色（浅色底上压暗一档才读得出）
    static let accent = AdaptiveColor(
        light: ModuleIdentity.systemcare.light.accent,
        dark: ModuleIdentity.systemcare.dark.accent
    ).color
    /// 曲线 / 量条 / 刻度点：深色下比 accent 更饱和，细线才立得住
    static let accentVivid = AdaptiveColor(0x7C3AED, 0xC084FC).color
    /// 选中胶囊 / 大圆钮的渐变
    static let gradient: [Color] = [
        AdaptiveColor(0xA855F7, 0xC084FC).color,
        AdaptiveColor(0x6366F1, 0x818CF8).color,
    ]
    static let halo = AdaptiveColor(0xA855F7, 0xA855F7).color

    // MARK: 状态 / 图表色相

    /// 正常 / 健康；内存、电池曲线
    static let green = AdaptiveColor(0x0A8560, 0x40D9A6).color
    /// 偏高 / 上传 / 联动内存。不用系统橙：浅色底上对比度只有 2.3，文字读不清
    static let orange = AdaptiveColor(0xC96A08, 0xFF9F0A).color
    /// 告警 / 危险；系统态 CPU
    static let red = AdaptiveColor(0xD12F2F, 0xFF6369).color
    /// 磁盘读取
    static let cyan = AdaptiveColor(0x0E8FB0, 0x66D9F2).color
    /// GPU 利用率 / 被压缩的内存
    static let pink = AdaptiveColor(0xDB2777, 0xF472B6).color
    /// 卸载这类不可逆的动作（应用卸载页的圆钮）
    static let danger = AdaptiveColor(0xE0344E, 0xF25966).color

    // MARK: 文字

    static let textSub = Ink.textSub.color
    static let textDim = Ink.textDim.color

    // MARK: 表面

    /// 浮在色晕上的纸片
    static let card = Ink.card.color
    /// 浅色下悬停把纸片提到更白，深色下提亮一档
    static let cardHover = AdaptiveColor(
        light: NSColor(white: 1, alpha: 0.95),
        dark: NSColor(white: 1, alpha: 0.12)
    ).color
    static let cardBorder = Ink.cardBorder.color
    static let cardShadow = Ink.cardShadow.color
    static let hoverFill = Ink.hoverFill.color
    /// 叠在纸片上的选中色（薄薄一层模块色；0xA855F7 = systemcare 的色晕色）
    static let selectedFill = AdaptiveColor(tint: 0xA855F7, alphaLight: 0.13, alphaDark: 0.20).color
    static let selectedStroke = AdaptiveColor(tint: 0xA855F7, alphaLight: 0.55, alphaDark: 0.55).color
    /// 小动作按钮（重新扫描这类）的淡染底与悬停态
    static let tintFill = AdaptiveColor(tint: 0xA855F7, alphaLight: 0.11, alphaDark: 0.18).color
    static let tintFillHover = AdaptiveColor(tint: 0xA855F7, alphaLight: 0.19, alphaDark: 0.30).color
    static let dangerFill = AdaptiveColor(tint: 0xE0344E, alphaLight: 0.10, alphaDark: 0.18).color
    static let dangerFillHover = AdaptiveColor(tint: 0xE0344E, alphaLight: 0.18, alphaDark: 0.30).color
    /// 图表底轨 / 进度槽
    static let track = Ink.track.color
    /// 量条、刻度环这类要读得出边界的槽
    static let trackStrong = Ink.trackStrong.color
    /// 胶囊（筛选 / 徽标）
    static let pill = Ink.pill.color
    static let pillHover = Ink.pillHover.color
    static let divider = Ink.hairline.color
    /// 表格的斑马纹：比底轨还淡一档
    static let zebra = AdaptiveColor(inkAlpha: 0.025, whiteAlpha: 0.025).color
    /// 存储环里的「系统与其他」这类不归任何分类的中性段
    static let neutral = AdaptiveColor(inkAlpha: 0.24, whiteAlpha: 0.35).color
}

// MARK: - 格式化

/// 复用常量：DateFormatter / ByteCountFormatter 构造成本不低，原先散落在
/// computed property（chartRangeText）与每次格式化时重建。两者都不是
/// Sendable，只在主线程（SwiftUI 渲染）使用
enum MonitorFormat {
    /// 图表时间刻度（时:分）
    static let chartTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    /// 日期刻度：跨天的长跨度（6/24 小时）需要显示到日期
    static let chartDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

func formatBytes(_ bytes: Int64) -> String {
    MonitorFormat.fileBytes.string(fromByteCount: bytes)
}

func formatRate(_ bytesPerSec: Double) -> String {
    if bytesPerSec > 1_000_000 { return String(format: "%.1fMB/秒", bytesPerSec / 1_000_000) }
    if bytesPerSec > 1000 { return String(format: "%.0fKB/秒", bytesPerSec / 1000) }
    return String(format: "%.0fB/秒", bytesPerSec)
}

// MARK: - 共用片段

/// 卡片容器：主题纸片（浮在色晕上，带一层软影）+ 悬停提亮 + 选中时叠一层
/// 模块色并描边。整卡可点击（padding 在点击区内，无死区）
struct CMCard<Content: View>: View {
    var selected = false
    var tap: (() -> Void)?
    @ViewBuilder let content: Content
    @State private var hover = false
    @Environment(\.dsExpressive) private var expressive

    var body: some View {
        Group {
            if let tap {
                label
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onTapGesture(perform: tap)
                    .onHover { hover = $0 }
            } else {
                label
            }
        }
    }

    private var label: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background {
                ZStack {
                    shape.fill(selected ? CMM.card : (hover ? CMM.cardHover : CMM.card))
                        .animation(expressive ? DS.Motion.quick : nil, value: hover)
                    if selected {
                        shape.fill(CMM.selectedFill)
                    }
                }
                .shadow(color: CMM.cardShadow, radius: 6, y: 2)
            }
            .overlay(
                shape.strokeBorder(selected ? CMM.accent : CMM.cardBorder, lineWidth: selected ? 1.5 : 1)
            )
    }
}

/// 细进度条（4pt 胶囊）
struct ThinBar: View {
    let value: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(CMM.trackStrong)
                Capsule().fill(color)
                    .frame(width: geo.size.width * CGFloat(max(0, min(1, value))))
            }
        }
        .frame(height: 4)
    }
}

func infoCard(_ symbol: String, _ title: String, _ value: String, _ desc: String) -> some View {
    CMCard {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(CMM.accent)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            Text(value).font(.system(size: 20, weight: .bold))
            Text(desc).font(.system(size: 11)).foregroundStyle(CMM.textSub).fixedSize(horizontal: false, vertical: true)
        }
    }
}

func bigStat(_ value: String, _ label: String, _ color: Color) -> some View {
    HStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 26)
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 15, weight: .bold)).monospacedDigit()
            Text(label).font(.system(size: 12)).foregroundStyle(CMM.textSub)
        }
    }
}

/// 卡片内的迷你趋势线：18pt 高的一条 0–1 归一化曲线。
///
/// 为什么不用 `MonitorComponents.Sparkline` 那个自带 accentColor 渐变的实现：
/// 卡片每条曲线都要跟它所属指标同色（CPU 蓝、内存绿、下行橙、电池按电量变色），
/// 固定写死 `Color.accentColor` 在那个渐变色阶下会糊成一片紫，且 `Sparkline`
/// 还被 Console 模块复用，改它的默认值会影响那边。
struct MiniTrend: View {
    let values: [Double]
    var color: Color = CMM.accentVivid

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            // 自归一化到本段数据的极值：环形缓冲里的原始量纲差异太大
            // （内存几十 GB、CPU 0–1、网速每秒几 MB），统一拉伸到 0–1 才能
            // 看出「形状」——迷你曲线要看的是走势，不是绝对值
            let max = Swift.max(values.max() ?? 1, 0.000001)
            func point(_ index: Int) -> CGPoint {
                CGPoint(
                    x: size.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: size.height * (1 - CGFloat(Swift.min(1, Swift.max(0.02, values[index] / max))))
                )
            }
            var line = Path()
            for index in values.indices {
                if index == 0 { line.move(to: point(index)) } else { line.addLine(to: point(index)) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [color.opacity(0.30), color.opacity(0.02)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
    }
}

/// 图表下方的时间范围标注：左端=起点、右端=终点。
///
/// 跨天时起点必须补上日期：24 小时窗口里昨天 14:30 和今天 14:30 都渲染成
/// "14:30"，没有日期就分不出这两端其实是相差一天的两个时刻，看上去像是
/// 同一时间被画了两遍。终点不补——它总是"现在"，补了是纯噪音。
///
/// 做成共享组件而不是各页自己拼：主面板与三个详情页的图表都需要它，
/// 各拼一份迟早出现"这一页跨天了、那一页没跨"的不一致。
struct TrendRangeLabels: View {
    let dates: [Date]

    /// 与 MonitorFormat 的 formatter 同理：Calendar.current 每次访问都要
    /// 走一遍 Locale 解析，而这里随采样每 2 秒求值一次
    private static let calendar = Calendar.current

    var body: some View {
        if let first = dates.first, let last = dates.last {
            let spansDays = !Self.calendar.isDate(first, inSameDayAs: last)
            HStack {
                Text(Self.text(first, withDay: spansDays))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(CMM.textDim)
                Spacer(minLength: 0)
                Text(Self.text(last, withDay: false))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(CMM.textDim)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("时间范围")
            .accessibilityValue("\(Self.text(first, withDay: spansDays)) 至 \(Self.text(last, withDay: true))")
        }
    }

    private static func text(_ date: Date, withDay: Bool) -> String {
        let time = MonitorFormat.chartTime.string(from: date)
        return withDay ? "\(MonitorFormat.chartDay.string(from: date)) \(time)" : time
    }
}

/// 严重度色点（待处理清单的行首标记）
struct SeverityDot: View {
    enum Level { case low, medium, high }

    let level: Level

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityHidden(true)
    }

    private var color: Color {
        switch level {
        case .low: return CMM.cyan
        case .medium: return CMM.orange
        case .high: return CMM.red
        }
    }
}

// MARK: - 进程行

/// 程序图标缓存（按 appKey）：.app 组**直接取 bundle 图标**——主进程
/// 匹配可能失败（Electron 主进程 comm 是裸名，组里只剩 Helper，
/// fallback 到 Helper 的图标近空白），bundle 路径取图标是确定性的；
/// 非 app 组用 NSRunningApplication 图标，回退可执行文件图标。
/// 存进缓存前先栅格化到显示尺寸（40px）：NSWorkspace 图标带着全套
/// 表示（最大 1024px），AppKit 按需解码后每个图标常驻几百 KB——
/// 列表实际只用 18pt@2x，缩完每个 ≈6KB
///
/// 满了淘汰最久没用的一张。原先是「超过 128 张就整表清空」：进程表有
/// 几百行，往下滚一段、换几次筛选就攒满 128 个键，之后每清一次，再滚
/// 回去的行全要重新栅格化（每张都要同步等 IconServices），表格越用越卡
@MainActor
enum ProcessIconCache {
    private static var icons: [String: NSImage] = [:]
    /// 每个键最近一次被取用的序号：淘汰时挑最小的
    private static var lastUsed: [String: UInt64] = [:]
    private static var tick: UInt64 = 0
    /// 上限 ≈ 2MB（每张 40×40 的位图加 NSImage 自身）；进程表一屏只摆
    /// 二十来行，这个余量足够一次筛选 / 一段滚动不重复栅格化
    private static let capacity = 300
    private static let rasterPixelSize = 40

    static func icon(for entry: ProcessEntry) -> NSImage {
        tick &+= 1
        if let cached = icons[entry.appKey] {
            lastUsed[entry.appKey] = tick
            return cached
        }
        let source: NSImage
        if let bundlePath = entry.bundlePath {
            source = NSWorkspace.shared.icon(forFile: bundlePath)
        } else {
            source = NSRunningApplication(processIdentifier: entry.mainPID)?.icon
                ?? NSWorkspace.shared.icon(forFile: entry.executablePath)
        }
        let image = Self.rasterize(source, pixels: rasterPixelSize)
        if icons.count >= capacity,
           let oldest = lastUsed.min(by: { $0.value < $1.value })?.key {
            icons[oldest] = nil
            lastUsed[oldest] = nil
        }
        icons[entry.appKey] = image
        lastUsed[entry.appKey] = tick
        return image
    }

    /// 内存压力告警时全量清空（MetricsCollector 调用）
    static func purge() {
        icons.removeAll(keepingCapacity: false)
        lastUsed.removeAll(keepingCapacity: false)
    }

    /// 画进固定像素位图再包回 NSImage：后续绘制不再引用原图全套表示
    private static func rasterize(_ image: NSImage, pixels: Int) -> NSImage {
        let size = NSSize(width: pixels, height: pixels)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.current = nil
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: size)
        small.addRepresentation(rep)
        return small
    }
}

@MainActor
func processRow(_ entry: ProcessEntry, value: String) -> some View {
    HStack(spacing: 8) {
        Image(nsImage: ProcessIconCache.icon(for: entry))
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)
        Text(entry.name).font(.system(size: 13)).lineLimit(1)
        if entry.processCount > 1 {
            // 合并组：×N 提示同程序多进程（CPU/内存是组内求和值）
            Text("×\(entry.processCount)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(CMM.textSub.opacity(0.7))
        }
        Spacer()
        Text(value).font(.system(size: 12).monospacedDigit()).foregroundStyle(CMM.textSub)
        // 关闭仅对用户应用提供：系统进程（WindowServer/kernel_task 等）
        // TERM 会导致注销/系统异常——行业工具同样不允许直接杀系统进程
        // 自己这一行不给「重启 / 关闭」：重启承诺的拉起任务随进程一起没了，
        // 关闭则绕过退出流程（历史来不及落盘）。别的 .app 也不直接 kill：
        // SIGTERM 不给应用保存的机会，和旁边「重启」的温和退出不是一回事
        let isSelf = entry.bundlePath == Bundle.main.bundlePath
        if entry.isApp && !isSelf {
            Button("重启") {
                AppRestartService.restart(entry)
            }
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(CMM.accent)
            Button("关闭") {
                AppRestartService.quit(entry)
            }
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(CMM.accent)
        }
    }
    .padding(.vertical, 2)
}

// MARK: - 应用重启

/// 温和重启一个应用组：先优雅退出（应用有机会保存，用户也可在保存
/// 对话框里取消），确认全部退出后再拉起。
/// macOS 没有"清别的进程内存"的 API——内存清理类工具普遍做的只是
/// 系统级挤压（压缩非活跃页）；要把应用的内存真正还给系统，重启它
/// 是唯一可靠手段
@MainActor
enum AppRestartService {
    static func restart(_ entry: ProcessEntry) {
        guard let bundlePath = entry.bundlePath else { return }
        let bundleURL = URL(fileURLWithPath: bundlePath)

        let running = entry.pids.compactMap { pid in
            NSRunningApplication(processIdentifier: pid)
        }
        guard !running.isEmpty else {
            open(bundleURL)
            return
        }
        for app in running where !app.isTerminated {
            app.terminate() // 优雅退出：不是 kill，应用可弹保存框
        }

        Task {
            // 最多等 12 秒：应用可能停在保存对话框，超时不强杀、不再拉起
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(200))
                let stillRunning = entry.pids.contains { pid in
                    NSRunningApplication(processIdentifier: pid) != nil
                }
                if !stillRunning {
                    open(bundleURL)
                    return
                }
            }
        }
    }

    /// 温和关闭一个应用组（组内全部进程；与 restart 的退出方式一致——
    /// 应用可以弹保存框，也可以拒绝退出，不强杀）
    static func quit(_ entry: ProcessEntry) {
        for pid in entry.pids {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { continue }
            app.terminate()
        }
    }

    private static func open(_ url: URL) {
        Task {
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
}
