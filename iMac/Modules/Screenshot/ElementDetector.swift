import AppKit
import ApplicationServices

/// 元素级检测候选：悬停点在目标应用 AX 树中的一层（网页弹窗/卡片/
/// 图片/输入区……）。frame 为 AppKit 全局坐标；kind 驱动智能分级。
struct ElementCandidate {
    enum Kind {
        case dialog      // 网页模态弹窗（role=dialog/<dialog>/aria-modal）、原生对话框
        case sheet       // 原生 sheet
        case popover     // 浮出面板
        case menu        // 菜单
        case image       // 图片（frame 即图片边界）
        case scrollArea  // 滚动内容区
        case webArea     // 网页主区
        case group       // 通用容器（DOM 分组/卡片）
        case other

        /// 语义角色：边界就是用户心里想截的东西，直接可信，跳过
        /// 视觉验证（tier 1）
        var semantic: Bool {
            switch self {
            case .dialog, .sheet, .popover, .menu: return true
            default: return false
            }
        }

        var label: String {
            switch self {
            case .dialog: return "弹窗"
            case .sheet: return "面板"
            case .popover: return "浮层"
            case .menu: return "菜单"
            case .image: return "图片"
            case .scrollArea: return "内容区"
            case .webArea: return "网页"
            case .group: return "元素"
            case .other: return "元素"
            }
        }

        static func from(role: String) -> Kind {
            switch role {
            case "AXDialog": return .dialog
            case "AXSheet": return .sheet
            case "AXPopOver": return .popover
            case "AXMenu", "AXMenuButton": return .menu
            case "AXImage": return .image
            case "AXScrollArea": return .scrollArea
            case "AXWebArea": return .webArea
            default: return .group
            }
        }
    }

    let frame: CGRect
    let kind: Kind
}

/// 智能元素检测引擎：选区步骤1 的窗口级检测之上，按悬停点向目标应用
/// 查 AX 元素父链，供"弹窗/卡片/图片"级选区。
///
/// 线路与节流：
/// - AXUIElementCopyElementAtPosition 按点查目标应用（非 systemWide——
///   绕开自家 screenSaver 级覆盖层，不会命中自己的选区 UI），O(深度)
///   不遍历整棵树，网页大 DOM 也是毫秒级；
/// - 该调用是与目标应用的同步 IPC，全部放后台队列 + 会话令牌 + 看门狗
///   （卡死的应用只废掉当次查询，不拖垮选区 UI）；
/// - 悬停位移 <8pt 不重查；单飞行 + 尾点合并（快速划过只查最后落点）。
///
/// 无辅助功能权限/目标应用不实现 AX（Canvas、游戏）→ 返回空链，
/// 选区自然回退窗口级检测，无需用户感知。
@MainActor
final class ElementDetector {
    /// 原始查询结果（CG 左上原点坐标，主线程再转 AppKit）
    struct RawLevel {
        let role: String
        let cgFrame: CGRect
    }

    private var sessionToken = UUID()
    private var inFlight = false
    private var queryID = 0
    /// 当前在飞查询的 id（看门狗精确判定用：只废掉它自己的那次查询，
    /// 不误伤链式启动的后继查询）
    private var activeQueryID: Int?
    private var queued: (point: CGPoint, pid: Int32)?
    private var lastQueried: (point: CGPoint, pid: Int32)?
    private var axAvailable: Bool?
    /// 查询回调（主线程）：point 为发起查询的悬停点（AppKit 全局），
    /// 供控制器校验结果是否已过期（鼠标已划走则丢弃）
    var onChain: ((Int32, CGPoint, [RawLevel]) -> Void)?

    // MARK: - 会话

    func beginSession() {
        sessionToken = UUID()
        inFlight = false
        queryID += 1
        queued = nil
        lastQueried = nil
        axAvailable = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: false]
                as CFDictionary
        ) ? true : false
    }

    func endSession() {
        sessionToken = UUID()
        inFlight = false
        queryID += 1
        queued = nil
    }

    // MARK: - 悬停驱动

    /// 悬停移动：命中窗口归属变化或位移超阈值时（合并到队尾）发起检测。
    /// - Parameters:
    ///   - point: 悬停点（AppKit 全局）
    ///   - window: 该点命中的窗口（取其 ownerPID 作为 AX 查询目标）
    func hoverMoved(to point: NSPoint, window: WindowHit?) {
        guard axAvailable == true, let window else { return }
        if let last = lastQueried,
           last.pid == window.ownerPID,
           hypot(point.x - last.point.x, point.y - last.point.y) < 8 {
            return
        }
        queued = (point, window.ownerPID)
        pumpIfNeeded()
    }

    private func pumpIfNeeded() {
        guard !inFlight, let next = queued else { return }
        queued = nil
        inFlight = true
        let id = queryID
        activeQueryID = id
        let token = sessionToken
        lastQueried = next

        // AppKit 全局（左下原点）→ CG 全局（左上原点）；主屏信息主线程取
        let mainMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let cgPoint = CGPoint(x: next.point.x, y: mainMaxY - next.point.y)

        Task.detached(priority: .userInteractive) { [weak self] in
            let levels = Self.queryChain(pid: next.pid, at: cgPoint)
            await MainActor.run { [weak self] in
                guard let self, self.sessionToken == token else { return }
                if self.activeQueryID == id {
                    self.activeQueryID = nil
                    self.inFlight = false
                    self.onChain?(next.pid, next.point, levels)
                    self.pumpIfNeeded()
                }
            }
        }
        // 看门狗：目标应用卡死时 IPC 永不返回——0.35s 后复位飞行位，
        // 让后续悬停还能继续查。按 activeQueryID 精确判定：只处理自己
        // 那次查询（前序查询的看门狗不得误伤链式启动的后继查询）
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            await MainActor.run { [weak self] in
                guard let self, self.sessionToken == token, self.activeQueryID == id else { return }
                self.activeQueryID = nil
                self.inFlight = false
                self.queryID += 1
                shotLog("元素检测：查询超时（目标应用无响应），复位")
                self.pumpIfNeeded()
            }
        }
    }

    // MARK: - AX 查询（后台线程）

    /// 按点查目标应用最深元素并沿父链上溯，返回最深→最外各层
    /// （CG 左上原点坐标；到 AXWindow 止，不进 AXApplication）
    nonisolated private static func queryChain(pid: Int32, at cgPoint: CGPoint) -> [RawLevel] {
        let app = AXUIElementCreateApplication(pid)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
            app, Float(cgPoint.x), Float(cgPoint.y), &hit
        ) == .success, let hit else { return [] }

        var levels: [RawLevel] = []
        var current: AXUIElement? = hit
        let deadline = Date().addingTimeInterval(0.25)
        for _ in 0..<14 {
            guard let node = current, Date() < deadline else { break }
            var roleCF: CFTypeRef?
            AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleCF)
            let role = (roleCF as? String) ?? ""
            if role == "AXApplication" || role.isEmpty { break }

            var posCF: CFTypeRef?
            var sizeCF: CFTypeRef?
            AXUIElementCopyAttributeValue(node, kAXPositionAttribute as CFString, &posCF)
            AXUIElementCopyAttributeValue(node, kAXSizeAttribute as CFString, &sizeCF)
            // CF 类型先校验再转：as! 遇到非 AXValue 会直接 trap 崩应用
            if let posCF, let sizeCF,
               CFGetTypeID(posCF) == AXValueGetTypeID(),
               CFGetTypeID(sizeCF) == AXValueGetTypeID() {
                let pos = unsafeBitCast(posCF, to: AXValue.self)
                let size = unsafeBitCast(sizeCF, to: AXValue.self)
                if AXValueGetType(pos) == .cgPoint, AXValueGetType(size) == .cgSize {
                    var p = CGPoint.zero, s = CGSize.zero
                    AXValueGetValue(pos, .cgPoint, &p)
                    AXValueGetValue(size, .cgSize, &s)
                    if s.width > 1, s.height > 1 {
                        levels.append(RawLevel(role: role, cgFrame: CGRect(origin: p, size: s)))
                    }
                }
            }

            if role == "AXWindow" { break }
            var parentCF: CFTypeRef?
            AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentCF)
            if let parentCF, CFGetTypeID(parentCF) == AXUIElementGetTypeID() {
                current = unsafeBitCast(parentCF, to: AXUIElement.self)
            } else {
                current = nil
            }
        }
        return levels
    }

    // MARK: - 智能默认分级（tier 1/2 之外由控制器结合冻结帧做 tier 3）

    /// 语义级（tier 1）：链中最小的弹窗/面板/浮层/菜单，尺寸合理
    /// （太小是控件碎片，≈整窗则与窗口级检测重复）
    static func semanticIndex(in chain: [ElementCandidate], windowFrame: CGRect) -> Int? {
        let windowArea = windowFrame.width * windowFrame.height
        var best: (index: Int, area: CGFloat)?
        for (index, candidate) in chain.enumerated() where candidate.kind.semantic {
            let area = candidate.frame.width * candidate.frame.height
            guard candidate.frame.width >= 90, candidate.frame.height >= 60,
                  area <= windowArea * 0.98 else { continue }
            if best == nil || area < best!.area { best = (index, area) }
        }
        return best?.index
    }

    /// 图片级（tier 2）：直接悬停在图片上时框住图片
    static func imageIndex(in chain: [ElementCandidate]) -> Int? {
        chain.firstIndex {
            $0.kind == .image && $0.frame.width >= 40 && $0.frame.height >= 36
        }
    }

    /// 容器突变级（tier 3 候选生成，是否可信由冻结帧视觉验证裁决）：
    /// 沿链向外找"面积相对上一层跳增"的容器——DOM 卡片的体积特征
    static func jumpIndices(in chain: [ElementCandidate], windowFrame: CGRect) -> [Int] {
        let windowArea = windowFrame.width * windowFrame.height
        var result: [Int] = []
        for index in 1..<chain.count {
            let inner = chain[index - 1].frame.width * chain[index - 1].frame.height
            let outer = chain[index].frame.width * chain[index].frame.height
            let candidate = chain[index]
            guard inner > 0,
                  outer / inner >= 3.2,
                  candidate.frame.width >= 60, candidate.frame.height >= 48,
                  outer <= windowArea * 0.9
            else { continue }
            if result.last != index { result.append(index) }
        }
        return result
    }

    // MARK: - 冻结帧视觉验证

    /// 候选框四条边是否在冻结帧上真实可见（tier 3 的裁决）：
    /// AX 分组经常没有可见边界（透明 div 包半篇文章），框出来用户会
    /// 莫名其妙。沿四边采样内外各 2px 的亮度差，≥2 条边可见才算数。
    /// 无冻结帧时保守放行（AX frame 本身已含位置信息，只是缺边界感）。
    static func visuallyBounded(
        _ rect: CGRect,
        screen: NSScreen,
        frozen: NSImage
    ) -> Bool {
        guard let cg = frozen.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width > 8, cg.height > 8,
              let dataProvider = cg.dataProvider?.data
        else { return true }
        let data = dataProvider as Data
        let bpr = cg.bytesPerRow
        let bpp = max(1, cg.bitsPerPixel / 8)
        // 实际像素尺寸自适配缩放（冻结帧被栅格化到 2x 时同样成立）
        let scaleX = CGFloat(cg.width) / screen.frame.width
        let scaleY = CGFloat(cg.height) / screen.frame.height
        // AppKit 全局（左下原点）→ 图像像素（左上原点）
        let px = CGRect(
            x: (rect.minX - screen.frame.minX) * scaleX,
            y: (screen.frame.maxY - rect.maxY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
        func luma(_ x: Int, _ y: Int) -> Double? {
            guard x >= 0, y >= 0, x < cg.width, y < cg.height else { return nil }
            let i = y * bpr + x * bpp
            guard i + 2 < data.count else { return nil }
            return 0.299 * Double(data[i]) + 0.587 * Double(data[i + 1]) + 0.114 * Double(data[i + 2])
        }

        let samples = 10
        let offset = max(2, Int(2 * scaleX))
        var visibleEdges = 0
        // 四条边：上下左右，每边内外各采 N 点取平均亮度差
        for edge in 0..<4 {
            var totalDiff = 0.0
            var counted = 0
            for s in 0..<samples {
                let t = (CGFloat(s) + 0.5) / CGFloat(samples)
                let (ix, iy, ox, oy): (Int, Int, Int, Int)
                switch edge {
                case 0:  // 上
                    ix = Int(px.minX + px.width * t)
                    iy = max(0, Int(px.minY) + offset)
                    ox = Int(px.minX + px.width * t)
                    oy = max(0, Int(px.minY) - offset)
                case 1:  // 下
                    ix = Int(px.minX + px.width * t)
                    iy = min(cg.height - 1, Int(px.maxY) - offset)
                    ox = Int(px.minX + px.width * t)
                    oy = min(cg.height - 1, Int(px.maxY) + offset)
                case 2:  // 左
                    ix = max(0, Int(px.minX) + offset)
                    iy = Int(px.minY + px.height * t)
                    ox = max(0, Int(px.minX) - offset)
                    oy = iy
                default: // 右
                    ix = min(cg.width - 1, Int(px.maxX) - offset)
                    iy = Int(px.minY + px.height * t)
                    ox = min(cg.width - 1, Int(px.maxX) + offset)
                    oy = iy
                }
                if let inner = luma(ix, iy), let outer = luma(ox, oy) {
                    totalDiff += abs(inner - outer)
                    counted += 1
                }
            }
            // 平均亮度差 ≥10/255 视为可见边（阴影/描边都远超此值）
            if counted > 0, totalDiff / Double(counted) >= 10 {
                visibleEdges += 1
            }
        }
        return visibleEdges >= 2
    }
}
