import AppKit
import SwiftUI

/// 选区覆盖视图（流程步骤1+2）：每屏一个覆盖窗口，但**只有鼠标所在屏
/// （activeDisplayID）**才显示冻结帧/遮罩/检测 UI——多屏下其余屏幕不蒙黑。
/// 交互：十字光标、拖拽自由画矩形、悬停窗口检测高亮；Snipaste 语义。
///
/// 桌面检测模型（不做整屏黑底；顶部菜单栏是独立检测区）：
/// - 悬停窗口 → 窗口检测框：窗口内原样还原、窗口外 0.55 遮罩，单击截窗
///   （含整屏窗口）；
/// - 光标在**桌面工作区**（无窗口、菜单栏以下）→ **工作区检测框**（整屏
///   不含顶部菜单栏），顶部菜单栏条单独压暗，单击截工作区；
/// - 光标在**顶部菜单栏条**上 → **菜单栏检测框**（只框菜单栏一条），其余
///   全遮，单击即可单独截菜单栏；
/// - 双击 / 空格 = 含菜单栏的整屏（兜底入口）。
/// 选区确定后微调（移动/手柄）都在编辑器内完成。
struct SelectionOverlayView: View {
    let screen: NSScreen
    @ObservedObject var state: SelectionState
    let controller: SelectionController
    /// 确认选区（控制器统一走 confirmSelection：防重入 + 抓取 + 交付收场）
    let confirm: (CGRect) -> Void
    /// 画选区的拖动锚点（本视图局部坐标；空格平移时随指针更新）
    @State private var dragAnchor: CGPoint?

    /// 本屏是否为鼠标当前所在屏（只有它渲染遮罩/UI）
    private var isActive: Bool {
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int)
            .map(CGDirectDisplayID.init) else { return false }
        return id == state.activeDisplayID
    }

    /// 顶部菜单栏高度（该屏 frame 与 visibleFrame 的顶差；副屏无菜单栏=0）
    private var menuBarHeight: CGFloat {
        max(0, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    /// 本视图局部坐标（SwiftUI，左上原点）→ 全局 AppKit（左下原点）。
    private func toGlobal(_ point: CGPoint) -> NSPoint {
        NSPoint(
            x: screen.frame.minX + point.x,
            y: screen.frame.maxY - point.y
        )
    }

    /// AppKit 全局 rect → 本屏局部（SwiftUI 左上原点）
    private func toLocal(_ global: CGRect) -> CGRect {
        CGRect(
            x: global.minX - screen.frame.minX,
            y: screen.frame.maxY - global.maxY,
            width: global.width,
            height: global.height
        )
    }

    // MARK: - 桌面检测目标（无窗口可检测时，按鼠标位置分工作区/菜单栏）

    /// 鼠标是否落在本屏顶部菜单栏条上（仅主屏有菜单栏时生效）。
    /// 按下冻结期用冻结的 mousePoint 判定（实时位置会把工作区/菜单栏
    /// 检测目标来回切换——画面闪变）
    private var mouseOnMenuBar: Bool {
        guard isActive, menuBarHeight > 1 else { return false }
        let mouse = state.pressLockedFrame != nil
            ? (state.mousePoint ?? NSEvent.mouseLocation)
            : NSEvent.mouseLocation
        return screen.frame.contains(mouse) && mouse.y > screen.frame.maxY - menuBarHeight
    }

    /// 桌面/无窗口时的检测目标 frame（AppKit 全局）：
    /// 菜单栏条上 = 只框菜单栏；其余 = 工作区（整屏不含顶部菜单栏）
    private var desktopZoneFrame: CGRect {
        if mouseOnMenuBar {
            return CGRect(
                x: screen.frame.minX,
                y: screen.frame.maxY - menuBarHeight,
                width: screen.frame.width,
                height: menuBarHeight
            )
        }
        return CGRect(
            x: screen.frame.minX,
            y: screen.frame.minY,
            width: screen.frame.width,
            height: screen.frame.height - menuBarHeight
        )
    }

    /// 当前检测洞（本屏局部）：选区 > 元素/悬停窗口 > 桌面目标（工作区/菜单栏）
    private var detectionHoleLocal: CGRect? {
        if let rect = highlightedRect { return rect }
        if let hovered = effectiveDetectionLocal { return hovered }
        guard isActive else { return nil }
        return toLocal(desktopZoneFrame)
    }

    /// 冻结帧是否已到（本屏）
    private var hasFrozenFrame: Bool {
        state.frozenImage(for: screen) != nil
    }

    var body: some View {
        ZStack {
            if isActive {
                // 冻结帧垫底：遮罩/检测框已即时亮起，冻结帧到屏后在压暗下
                // 0.06s 淡入落位（淡入前压暗下透出实时画面——比"整屏无
                // 反馈地裸奔到冻结"感知好得多，Snipaste 同款时序）
                if let frozen = state.frozenImage(for: screen) {
                    Image(nsImage: frozen)
                        .resizable()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                }

                // 变暗遮罩（检测目标外；工作区目标只压暗顶部菜单栏条）
                dimMask

                // 检测框：选区 / 悬停窗口 / 工作区 / 菜单栏条
                detectionHighlight

                // 底部提示
                VStack {
                    Spacer()
                    Text("拖动=画选区（⇧ 正方形 · 按住空格平移） · 单击检测框=截取 · 滚轮=调层级 · 双击/空格=整屏 · Esc 取消")
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.ultraThinMaterial))
                        .padding(.bottom, 48)
                }
                .allowsHitTesting(false)

                // 选区放大镜取色（B1）：未开始画时跟随鼠标——像素级取景 6×，
                // 中心十字 + 坐标/颜色信息条；开始画/已画出后隐藏
                if state.selectionRect == nil {
                    selectionLoupe
                }
            }
        }
        .animation(.easeOut(duration: 0.06), value: hasFrozenFrame)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            // 步骤1 自由画：只有持续拖动 ≥clickSlop 才切换为画矩形（磁吸
            // 按"选区边缘距窗口边缘 ≤8pt"实时吸附）。单击/双击确认已收归
            // SelectionController 的左键监控（mouseDown 即锁定检测框，
            // 按下后无论怎么抖松手都按锁定框截取）——SwiftUI tap 手势的
            // 移动容差小且不可控，抖动点击会两头落空，已弃用
            DragGesture(minimumDistance: SelectionController.clickSlop)
                .onChanged { value in
                    // 拖动起手就激活本屏：活动屏按"最近一次 mouseMoved 所在屏"
                    // 判定，但按住拖动只产生 mouseDragged（HoverTracker 不换屏）
                    // ——热键触发时鼠标在 A 屏、人到 B 屏开始拖动的话，这里的
                    // isActive 还是 A 屏，整次拖动会被静默吞掉（跨屏拖动死区）。
                    // 收到拖动的恰是按下所在屏的覆盖层，就地把活动屏切过来
                    if !isActive {
                        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int)
                            .map(CGDirectDisplayID.init) else { return }
                        state.activeDisplayID = id
                    }
                    // 拖动锚点（本视图局部坐标）：起手 = 按下点；空格平移时随指针更新
                    if dragAnchor == nil { dragAnchor = value.startLocation }
                    let start = toGlobal(dragAnchor ?? value.startLocation)
                    let current = toGlobal(value.location)

                    // B3 空格平移：拖动中按住空格 = 平移已画矩形（不重定大小，
                    // 设计工具惯例）。锚点随指针移动 → 松开空格继续画时从新
                    // 锚点起算，尺寸衔接无缝不跳变
                    if state.spaceHeld {
                        let base = state.selectionRect
                            ?? CGRect(
                                x: min(start.x, current.x),
                                y: min(start.y, current.y),
                                width: abs(current.x - start.x),
                                height: abs(current.y - start.y)
                            )
                        let moved = base.offsetBy(
                            dx: current.x - start.x,
                            dy: current.y - start.y
                        )
                        dragAnchor = value.location
                        // 与手画同一上屏门槛（构造出的平移基底可能未达
                        // 确认线——不足则不显示，维持"看得见即可截取"）
                        guard moved.width >= SelectionController.clickSlop,
                              moved.height >= SelectionController.clickSlop else { return }
                        state.selectionRect = moved
                        return
                    }

                    // B2 ⇧ 正方形：宽高取大者，以按下点为锚向当前方向等比扩展
                    var end = current
                    if NSEvent.modifierFlags.contains(.shift) {
                        let side = max(abs(current.x - start.x), abs(current.y - start.y))
                        let sx: CGFloat = current.x >= start.x ? 1 : -1
                        let sy: CGFloat = current.y >= start.y ? 1 : -1
                        end = CGPoint(x: start.x + sx * side, y: start.y + sy * side)
                    }
                    var rect = CGRect(
                        x: min(start.x, end.x),
                        y: min(start.y, end.y),
                        width: abs(end.x - start.x),
                        height: abs(end.y - start.y)
                    )
                    rect = magnetizing(rect)
                    // 只把"可确认的选区"上屏（两边 ≥clickSlop）：不足时
                    // selectionRect 保持 nil——检测框原样显示、松手走
                    // 点击确认。否则快速点击的拖尾会闪出小矩形、松手又
                    // 回退检测框（"变一下又恢复"的闪烁）。附带性质：
                    // 看得见的选区必然会被截取（上屏即达确认线）
                    guard rect.width >= SelectionController.clickSlop,
                          rect.height >= SelectionController.clickSlop else { return }
                    state.selectionRect = rect
                }
                .onEnded { _ in
                    dragAnchor = nil
                    guard isActive else { return }
                    // 步骤2：有效手画矩形（两边 ≥clickSlop）松手直接确定；
                    // 拖了但没画出有效矩形（单击伴抖动被拖画抢占的窗口期）
                    // → 回退按点击确认。悬停态在按下期间冻结（拖动不产生
                    // mouseMoved），检测框即按下时刻的锁定框，与控制器
                    // 左键监控的语义一致
                    if let rect = state.effectiveRect,
                       rect.width >= SelectionController.clickSlop,
                       rect.height >= SelectionController.clickSlop {
                        confirm(rect)
                    } else {
                        state.selectionRect = nil
                        confirmDetectionFrame()
                    }
                }
        )
        .onHover { hovering in
            guard hovering else {
                // 冻结期不清悬停窗（跨屏甩动离开本屏视图时的共享状态
                // 突变，会让冻结屏的检测框跳回桌面目标）
                if state.pressLockedFrame == nil {
                    state.hoveredWindow = nil
                }
                return
            }
        }
        // 单击/双击确认不在此挂 tap 手势：SelectionController 的左键
        // 监控统一处理（按下即锁定检测框 + 双击窗口期）
        .background {
            HoverTrackerRepresentable(screen: screen, state: state, controller: controller)
        }
    }

    // MARK: - 遮罩

    /// 单击确认当前检测框：元素（智能分级/滚轮选定）> 悬停窗口 > 桌面
    /// 目标（菜单栏条/工作区）。onTapGesture 与拖拽 onEnded 的"没拖出
    /// 有效矩形"回退共用同一语义
    private func confirmDetectionFrame() {
        if let detection = effectiveDetectionFrame {
            confirm(detection.frame)
        } else {
            confirm(desktopZoneFrame)
        }
    }

    // MARK: 选区放大镜取色（B1）

    /// 跟随鼠标的取景放大镜：冻结帧 21×21pt 采样窗 6× 像素级放大 +
    /// 中心十字 + 坐标/颜色信息条；贴鼠标右下，出屏自动翻到左上
    @ViewBuilder
    private var selectionLoupe: some View {
        if let mouse = state.mousePoint,
           let cg = state.frozenCGImage(for: screen) {
            // 鼠标全局（AppKit）→ 本屏局部（SwiftUI 左上原点）
            let local = CGPoint(
                x: mouse.x - screen.frame.minX,
                y: screen.frame.maxY - mouse.y
            )
            // 采样窗：21pt（像素 = ×backingScale）；越图像边缘时裁剪交集。
            // 显示 = 21pt × 6 倍 = 126pt 见方（Snipaste 量级）。
            // （曾误缩到 15pt/90pt——当时的"过大"实为弹性 Shape 被全屏
            // 提案撑大的 bug，放大镜本体从未真正过大，已恢复原尺寸）
            let scale = CGFloat(cg.width) / max(screen.frame.width, 1)
            let sampleSide: CGFloat = 21
            let crop = CGRect(
                x: (local.x - sampleSide / 2) * scale,
                y: (local.y - sampleSide / 2) * scale,
                width: sampleSide * scale,
                height: sampleSide * scale
            ).integral.intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            if !crop.isNull, crop.width > 2, crop.height > 2,
               let sample = cg.cropping(to: crop) {
                let zoom: CGFloat = 6
                let size = sampleSide * zoom
                let info = loupeInfo(cropped: sample)
                // 定位：右下偏移 18pt；越屏翻左上（三元式，ViewBuilder 兼容）
                let offset: CGFloat = 18
                let lx = local.x + offset + size <= screen.frame.width
                    ? local.x + offset + size / 2
                    : local.x - offset - size / 2
                let ly = local.y + offset + size <= screen.frame.height
                    ? local.y + offset + size / 2
                    : local.y - offset - size / 2

                VStack(spacing: 4) {
                    ZStack {
                        Image(nsImage: NSImage(
                            cgImage: sample,
                            size: NSSize(width: sampleSide, height: sampleSide)
                        ))
                        .resizable()
                        .interpolation(.none)
                        // 盒内贯穿十字（黑晕白芯双线，Snipaste 式取景线）
                        CrosshairLines()
                            .stroke(Color.black.opacity(0.55), lineWidth: 2)
                        CrosshairLines()
                            .stroke(Color.white, lineWidth: 1)
                    }
                    // 尺寸钉死在 ZStack：Image 虽固定 126pt，但 Shape 是弹性
                    // 尺寸——.position 父级传来的全屏提案会被 Shape 接住把
                    // ZStack 撑成全屏（白色边框 overlay 跟着变全屏大、随
                    // 鼠标平移——"屏幕大的灰白边框跟着鼠标"的根因）
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(.white.opacity(0.5), lineWidth: 1)
                    }
                    Text(info)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.65)))
                }
                .position(x: lx, y: ly)
                .allowsHitTesting(false)
                .zIndex(20)
            }
        }
    }

    /// 信息条：局部坐标 + 中心像素 RGB hex
    private func loupeInfo(cropped: CGImage) -> String {
        let color = Self.centerPixelHex(of: cropped)
        guard let mouse = state.mousePoint else { return color }
        let x = Int(mouse.x - screen.frame.minX)
        let y = Int(screen.frame.maxY - mouse.y)
        return "(\(x), \(y)) · \(color)"
    }

    /// 中心像素颜色：把正中央那 1×1 像素画进 1×1 的 RGBA 上下文再读——像素格式
    /// （RGBA）与取样位置都由自己定，不经任何缩放/滤镜。此前直接按字节下标读
    /// 裁剪图的 dataProvider：屏幕帧多为 BGRA 字节序（红蓝互换），而且裁剪图
    /// 与原图共用数据缓冲，按裁剪图自己的宽高算下标读到的其实是原图左上角
    /// 附近的像素
    private static func centerPixelHex(of image: CGImage) -> String {
        guard image.width > 0, image.height > 0,
              let center = image.cropping(
                to: CGRect(
                    x: (image.width - 1) / 2,
                    y: (image.height - 1) / 2,
                    width: 1,
                    height: 1
                )
              ),
              let context = CGContext(
                data: nil,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return "#——" }
        context.interpolationQuality = .none
        context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.data else { return "#——" }
        let pixel = data.bindMemory(to: UInt8.self, capacity: 4)
        return String(format: "#%02X%02X%02X", pixel[0], pixel[1], pixel[2])
    }

    /// 放大镜取景十字线（盒内贯穿，黑晕白芯）
    private struct CrosshairLines: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }

    /// 当前选区（本屏局部坐标，SwiftUI 左上原点）
    private var highlightedRect: CGRect? {
        guard let global = state.effectiveRect else { return nil }
        let local = toLocal(global)
        guard local.intersects(CGRect(origin: .zero, size: screen.frame.size)) else { return nil }
        return local
    }

    /// 悬停窗口 frame（**仅当鼠标当前确实在其范围内**才有效）——
    /// 防"窗口高亮残留 + 整屏误遮成黑"：悬浮面板自动收起/窗口移动后
    /// hoveredWindow 未及时清空，直接画高亮/挖洞会把整屏遮成黑的。
    /// 按下冻结期（pressLockedFrame 非 nil）跳过实时位置校验：指针
    /// 甩出窗口边界也不撤框——检测框钉死在按下时刻，画面不闪变
    private var effectiveHoveredWindowFrame: CGRect? {
        guard let frame = state.hoveredWindowFrame else { return nil }
        if state.pressLockedFrame == nil {
            let mouse = NSEvent.mouseLocation
            guard frame.insetBy(dx: -6, dy: -6).contains(mouse) else { return nil }
        }
        return frame
    }

    /// 统一生效检测框（AppKit 全局）：元素（智能分级/滚轮选定）优先，
    /// 否则悬停窗口。挖洞遮罩、检测框渲染、单击确认共用一个真相源
    private var effectiveDetectionFrame: (frame: CGRect, label: String?)? {
        if let element = state.effectiveElement {
            // 多层可用时标注层级（用户知道可滚轮调整）
            let level = state.elementChain.count > 1
                ? " · \(state.elementIndex! + 1)/\(state.elementChain.count) 层（滚轮调整）"
                : ""
            return (element.frame, element.kind.label + level)
        }
        if let frame = effectiveHoveredWindowFrame {
            return (frame, state.hoveredWindow?.label)
        }
        return nil
    }

    private var effectiveDetectionLocal: CGRect? {
        effectiveDetectionFrame.map { toLocal($0.frame) }
    }

    @ViewBuilder
    private var dimMask: some View {
        // 变暗遮罩（Canvas 绘制，洞外 0.55 黑）：
        // - 选区/窗口/菜单栏目标：目标外全遮；
        // - 工作区目标（≈整屏减去菜单栏）：只单独压暗被排除的菜单栏条；
        // - 整屏目标（整屏窗口/全屏）不遮任何像素。
        let hole = detectionHoleLocal
        let area = screen.frame.width * screen.frame.height
        let holeCovers = (hole?.width ?? 0) * (hole?.height ?? 0) > area * 0.95
        // 工作区目标 = 无选区/无窗口悬停（指针须真在窗口内）时的大洞：
        // 只压暗被排除的菜单栏条（整屏窗口/整屏选区悬停则完全不遮）
        let isWorkspaceTarget = holeCovers
            && state.selectionRect == nil
            && effectiveDetectionFrame == nil
            && !mouseOnMenuBar
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            if isWorkspaceTarget {
                // 工作区检测：仅压暗被排除的顶部菜单栏条
                let strip = CGRect(x: 0, y: 0, width: size.width, height: menuBarHeight)
                context.fill(Path(strip), with: .color(.black.opacity(0.45)))
            } else if let hole, !holeCovers {
                var path = Path(bounds)
                path.addRoundedRect(
                    in: hole,
                    cornerSize: CGSize(width: 3, height: 3),
                    style: .continuous
                )
                context.fill(
                    path,
                    with: .color(.black.opacity(0.55)),
                    style: FillStyle(eoFill: true)
                )
            }
            // 其余情况不遮任何像素（整屏/整屏窗口目标仅显示检测框）
        }
        .allowsHitTesting(false)
    }

    /// 选区边框颜色（设置页可调，默认模块品红）
    @AppStorage("screenshot.selectionBorderColor") private var borderColorHex = ShotBorder.defaultHex
    private var selectionBorderColor: Color {
        Color(hex: borderColorHex) ?? ModuleIdentity.screenshot.dark.halo
    }

    /// 自由画磁吸：对全部候选窗口（整屏伪窗口除外）试吸，选区某条边
    /// 距某窗口对应边 ≤8pt 即吸附；多窗口同时临近时取位移最小者。
    private func magnetizing(_ rect: CGRect) -> CGRect {
        var best = rect
        var bestMove = CGFloat.infinity
        for hit in controller.windowHits
        where hit.frame.width < screen.frame.width * 0.98
            || hit.frame.height < screen.frame.height * 0.98 {
            let snapped = SelectionController.magnetized(rect, to: hit.frame)
            let move = abs(snapped.minX - rect.minX)
                + abs(snapped.minY - rect.minY)
                + abs(snapped.maxX - rect.maxX)
                + abs(snapped.maxY - rect.maxY)
            guard move > 0, move < bestMove else { continue }
            bestMove = move
            best = snapped
        }
        return best
    }

    /// 检测框通用：边框 + 可选顶部小标签 + 四角/四边圆点
    /// （圆点 = 可编辑视觉提示：Snipaste 式，框出现即显示拖点；
    /// 仅视觉，命中等在编辑器内，此处不允许命中避免抢手势）
    private func detectFrame(
        _ rect: CGRect,
        corner: CGFloat,
        label: String?,
        width: CGFloat = 2,
        showDots: Bool = false
    ) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner)
                .strokeBorder(selectionBorderColor, lineWidth: width)
                // 同色微光：把检测框从任何深浅的画面里托出来
                .shadow(color: selectionBorderColor.opacity(0.4), radius: 4)
            if showDots {
                editDots(in: rect, corner: corner)
            }
            if let label {
                Text(label)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.65)))
                    .foregroundStyle(.white)
                    .offset(y: -22)
                    .lineLimit(1)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }

    /// 框四角 + 四边中点圆点（白底彩边 + 深色描边阴影，10pt：
    /// 深浅画面上都完整清晰，与编辑器手柄同款视觉）
    private func editDots(in rect: CGRect, corner: CGFloat) -> some View {
        let points: [(CGFloat, CGFloat)] = [
            (0, 0), (rect.width / 2, 0), (rect.width, 0),
            (0, rect.height / 2), (rect.width, rect.height / 2),
            (0, rect.height), (rect.width / 2, rect.height), (rect.width, rect.height),
        ]
        return ZStack {
            ForEach(0..<8, id: \.self) { i in
                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle().strokeBorder(selectionBorderColor, lineWidth: 1.5)
                    }
                    .shadow(color: .black.opacity(0.55), radius: 1, x: 0, y: 0.5)
                    .position(x: points[i].0, y: points[i].1)
            }
        }
    }

    private func selectionBorder(_ rect: CGRect) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(selectionBorderColor, lineWidth: 1.5)
                // 同色微光：手画选区在任何深浅的画面上都看得清
                .shadow(color: selectionBorderColor.opacity(0.4), radius: 4)

            // 画的过程中圆点即时可见（Snipaste：边画边看到可编辑框）
            editDots(in: rect, corner: 2)

            Text("\(Int(rect.width)) × \(Int(rect.height))")
                .font(.caption2.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.black.opacity(0.6)))
                .foregroundStyle(.white)
                .offset(y: -24)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }

    /// 检测框：手画选区（带尺寸）/ 元素·悬停窗口 / 桌面工作区 / 菜单栏条
    @ViewBuilder
    private var detectionHighlight: some View {
        if let rect = highlightedRect {
            selectionBorder(rect)
        } else if let detection = effectiveDetectionFrame {
            let local = toLocal(detection.frame)
            // 元素框圆角小于窗口（网页卡片 6~8pt）；全屏尺寸无圆角
            let coversScreen = local.width >= screen.frame.width * 0.995
                && local.height >= screen.frame.height * 0.995
            let isElement = state.effectiveElement != nil
            // 悬停目标在窗口 / 元素之间切换时，检测框滑过去而不是闪现
            //（手画选区不补间——必须逐帧贴着光标）
            detectFrame(
                local,
                corner: coversScreen ? 0 : (isElement ? 6 : 10),
                label: detection.label,
                showDots: true
            )
            .dsAnimate(DS.Motion.quick, value: detection.frame)
        } else if isActive {
            let target = toLocal(desktopZoneFrame)
            if mouseOnMenuBar {
                // 菜单栏条是独立检测区：只框这一条
                detectFrame(target, corner: 0, label: "菜单栏 · 单击截取", width: 2)
            } else {
                // 工作区（整屏不含顶部菜单栏）：菜单栏条单独压暗
                detectFrame(target, corner: 0, label: "工作区 · 单击截取", width: 1.5)
            }
        }
    }
}

// MARK: - 悬停跟踪 + 活动屏切换 + 十字光标（NSView 层，SwiftUI onHover 全屏窗口不可靠）

private final class HoverTracker: NSView {
    let screen: NSScreen
    let state: SelectionState
    let controller: SelectionController
    var trackingArea: NSTrackingArea?

    init(screen: NSScreen, state: SelectionState, controller: SelectionController) {
        self.screen = screen
        self.state = state
        self.controller = controller
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        // 按下冻结期：悬停跟踪整体停更（活动屏/取景/窗口/元素检测全部
        // 钉死在按下时刻）——点击确认期间指针再怎么甩，检测 UI 不跟随；
        // 会话收场时 state 丢弃即解冻
        guard state.pressLockedFrame == nil else { return }
        // 鼠标落点屏 = 活动屏（该屏才有遮罩/UI；跨屏移动即切换）
        if let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int)
            .map(CGDirectDisplayID.init) {
            state.activeDisplayID = id
        }
        let global = NSPoint(
            x: screen.frame.minX + event.locationInWindow.x,
            y: screen.frame.minY + event.locationInWindow.y
        )
        // 放大镜取景：全局鼠标位置（AppKit 坐标）
        state.mousePoint = global
        state.hoveredWindow = controller.windowHit(at: global)
        // 元素检测（智能分级：网页弹窗/卡片/图片；内部节流合并）
        controller.hoverMoved(to: global)
    }

    /// 步骤1：覆盖层内基线光标 = 大号十字准星（进入截图即生效，无需先动
    /// 鼠标；Snipaste 选区全程大十字——窗口选中/边缘微调都在编辑器内）
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: CaptureCursor.crosshair)
    }
}

/// HoverTracker 的 SwiftUI 包装
private struct HoverTrackerRepresentable: NSViewRepresentable {
    let screen: NSScreen
    let state: SelectionState
    let controller: SelectionController

    func makeNSView(context: Context) -> HoverTracker {
        HoverTracker(screen: screen, state: state, controller: controller)
    }

    func updateNSView(_ nsView: HoverTracker, context: Context) {}
}
