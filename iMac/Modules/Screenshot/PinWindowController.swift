import AppKit
import SwiftUI

// 贴图（Pin）重写 · 阶段 1/3 —— 对照 macshot（GPLv3）纯 AppKit 实现
//
// 阶段 1（本文件当前）：PinPanel + PinView 自绘核心
// - 窗口：nonactivating 面板（不激活 app 即可收滚轮/捏合）、任意处拖动、
//   阴影、等比纵横、⌘Q 只关本贴图
// - 视图：圆角 6pt 裁剪自绘 + 0.5pt 白细边；悬停跟踪
// - 缩放：滚轮（触控板精确增量 0.005 / 离散滚轮 0.03）与捏合，
//   光标屏幕点锚定（缩放前后光标下的图像点不动），比例钳制 0.1–5.0×
// - 百分比标签：等宽数字、深色胶囊底、垂直居中（VerticallyCenteredTextField）；
//   点击标签 = 重置 100%（窗口中心不动）
// - 多屏：按放置点所在屏适配初始尺寸（上限该屏可视区 80%）
//
// 阶段 2：悬停浮现 ✕/✏️ 按钮、右键菜单全项、双击复制、悬停 Esc、透明度
// 阶段 3：PinWindowManager 重写接入与集成验证

// MARK: - 面板

/// 贴图面板：nonactivating（接收手势事件而不激活 app，不抢任何焦点）
final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// 捏合事件走 firstResponder 链——nonactivating 面板从不成为 key，
    /// firstResponder 是窗口自身而非内容视图，magnify 到不了 PinView
    /// （滚轮走命中视图所以正常）。在 sendEvent 层直接路由，投递确定。
    /// 系统可能以 .gesture 包裹捏合（magnification 属性同样可读），
    /// 两种类型都路由
    override func sendEvent(_ event: NSEvent) {
        // 捏合事件链：系统投递 .gesture（magnification 恒 0）→ AppKit 在
        // super.sendEvent 内合成为带数值的 .magnify → 再进 sendEvent。
        // 只路由合成出的 .magnify；.gesture 必须交还 super，截走会掐断
        // 合成链（曾致缩放因子恒 1+0，捏合无效果）
        // 精确复刻诊断版事件形态（该形态实测 touches 有数据）：
        // .magnify/.gesture → view.magnify（gesture 的 mag=0 为 no-op），
        // 随后所有事件一律交 super（触摸投递依赖 super 的完整处理）
        switch event.type {
        case .magnify, .gesture:
            (contentView as? PinView)?.magnify(with: event)
        case .rotate, .smartMagnify:
            return
        default:
            break
        }
        super.sendEvent(event)
    }

    /// ⌘Q 不透传给 app —— 只关闭本贴图（macshot 同款语义）
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 12, // VK_ANSI_Q
           event.modifierFlags.contains(.command) {
            (contentView as? PinView)?.onClose?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - 控制器

@MainActor
final class PinWindowController {
    let panel: PinPanel
    private let pinView: PinView
    private let image: NSImage
    /// 初始窗口尺寸（比例钳制与重置的基准）
    private let initialSize: NSSize
    private static let minScale: CGFloat = 0.1
    private static let maxScale: CGFloat = 5.0

    /// - Parameters:
    ///   - preferredSize: 期望显示尺寸（编辑器 ⌘P 传选区 point 尺寸 1:1；
    ///     nil 用图片自身尺寸）。按放置点所在屏可视区上限 80% 等比收缩。
    ///   - screenPoint: 放置中心点（AppKit 全局坐标）
    init(image: NSImage, preferredSize: CGSize? = nil, screenPoint: NSPoint) {
        self.image = image

        // 多屏正确：在放置点所在屏适配（旧实现按 NSScreen.main，
        // 副屏贴图会被错误收缩/放大、窗口跳屏）。
        // 上限=该屏可视区（不再打 8 折——最大化窗口约 96% 屏高，
        // 被 80% 上限硬缩后"100% 却比原窗口小"；窗口本就完整可见，
        // 完整适配即天然 1:1）
        let screen = (NSScreen.screens ?? []).first { $0.frame.contains(screenPoint) }
            ?? (NSScreen.screens ?? []).first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main
        var size = preferredSize ?? image.size
        if let visible = screen?.visibleFrame {
            let fit = min(1, visible.width / size.width, visible.height / size.height)
            size = CGSize(width: size.width * fit, height: size.height * fit)
        }
        size = NSSize(width: max(60, size.width), height: max(60, size.height))
        initialSize = size

        let panel = PinPanel(
            contentRect: NSRect(
                origin: NSPoint(x: screenPoint.x - size.width / 2, y: screenPoint.y - size.height / 2),
                size: size
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 保持窗口等比（缩放只按初始基准的统一比例）
        panel.contentAspectRatio = image.size
        // 滚轮/捏合无需先点选成 key
        panel.becomesKeyOnlyIfNeeded = true

        let view = PinView(image: image)
        view.frame = NSRect(origin: .zero, size: size)
        view.autoresizingMask = [.width, .height]

        self.panel = panel
        self.pinView = view

        // 回调接线放在存储属性全部初始化之后（闭包捕获 self）。
        // 注意 onZoom 必须在列——阶段2 重排列清单时曾把它弄丢，
        // 滚轮/捏合事件正常到达却无人响应（"pin 缩放无效"的真根因）
        view.onZoom = { [weak self] factor, viewPoint in
            self?.zoom(by: factor, around: viewPoint)
        }
        view.onClose = { [weak self] in self?.close() }
        view.onEdit = { [weak self] in self?.reopenInEditor() }
        view.onCopy = { [weak self] in self?.copyImage() }
        view.onSaveAs = { [weak self] in self?.saveImageAs() }
        view.onZoomStep = { [weak self] factor in self?.zoom(factor) }
        view.onSetOpacity = { [weak self] value in self?.setOpacity(value) }
        view.onResetZoom = { [weak self] in self?.resetZoom() }
        view.currentOpacity = { [weak self] in self?.panel.alphaValue ?? 1 }

        panel.contentView = view
        // 出生即 key：手势（捏合）会话在首个事件时绑定目标窗口，若贴图
        // 尚未成 key（悬停 makeKey 有时序窗口）会话即作废——实测表现为
        // 同一构建时灵时不灵。非激活面板创建即 key 不影响前台 app 焦点
        panel.makeKeyAndOrderFront(nil)
    }

    // MARK: 缩放（macshot 数学：光标屏幕点锚定）

    /// 缩放：光标下的屏幕点在缩放前后保持不动；比例钳制 0.1–5.0×
    /// （相对 initialSize，而非窗口像素宽——旧实现的钳制语义）
    func zoom(by factor: CGFloat, around viewPoint: NSPoint) {
        let oldFrame = panel.frame
        let oldSize = oldFrame.size

        let currentScale = oldSize.width / initialSize.width
        let newScale = min(Self.maxScale, max(Self.minScale, currentScale * factor))
        guard abs(newScale - currentScale) > 0.001 else { return }

        let newSize = NSSize(
            width: (initialSize.width * newScale).rounded(),
            height: (initialSize.height * newScale).rounded()
        )

        // 锚定：viewPoint（视图坐标，y 向上）映射到屏幕坐标，缩放前后
        // 该屏幕点保持在图像的同一相对位置（分数锚定）
        let cursorScreen = NSPoint(
            x: oldFrame.origin.x + viewPoint.x,
            y: oldFrame.origin.y + viewPoint.y
        )
        let fractionX = viewPoint.x / max(oldSize.width, 1)
        let fractionY = viewPoint.y / max(oldSize.height, 1)
        let newOrigin = NSPoint(
            x: cursorScreen.x - fractionX * newSize.width,
            y: cursorScreen.y - fractionY * newSize.height
        )
        panel.setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        pinView.zoomPercent = Int((newScale * 100).rounded())
    }

    /// 重置缩放：恢复初始尺寸，窗口中心不动
    func resetZoom() {
        let frame = panel.frame
        let origin = NSPoint(
            x: frame.midX - initialSize.width / 2,
            y: frame.midY - initialSize.height / 2
        )
        panel.setFrame(NSRect(origin: origin, size: initialSize), display: true)
        pinView.zoomPercent = 100
    }

    /// 预设缩放（右键菜单「放大/缩小」用）
    func zoom(_ factor: CGFloat) {
        zoom(by: factor, around: NSPoint(x: panel.frame.width / 2, y: panel.frame.height / 2))
    }

    // MARK: 生命周期

    func close() {
        panel.orderOut(nil)
        PinWindowManager.shared.remove(self)
    }

    /// 重新编辑：关掉贴图，在贴图当前位置原位重开标注编辑器
    func reopenInEditor() {
        let image = self.image
        let rect = panel.frame
        close()
        ScreenshotModule.shared.reopenEditor(image: image, at: rect)
    }

    func setOpacity(_ value: CGFloat) {
        panel.alphaValue = value
    }

    func copyImage() {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    /// 另存为 PNG（保存面板浮层置顶可点；入历史与保存一致）
    func saveImageAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        panel.nameFieldStringValue = "贴图 \(formatter.string(from: Date())).png"
        panel.directoryURL = ShotHistoryStore.directory
        // 贴图面板在 floating 层，保存面板必须同层否则被压在下面点不到
        panel.level = .floating
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            do {
                try png.write(to: url)
                ShotHistoryStore.shared.record(image)
            } catch {
                NSSound.beep()
            }
        }
    }
}

// MARK: - 内容视图（纯 AppKit 自绘）

/// 贴图内容：自绘图片（圆角 + 细边）+ 悬停浮现控件（✕ 关闭 / ✏️ 编辑 /
/// 百分比标签点击重置）+ 滚轮/捏合缩放 + 双击复制 + 右键菜单全项。
/// 不用 SwiftUI 宿主——旧实现的缩放回调挂在 EditorHostingView.zoomHitTest 上
/// 且从未接线，滚轮/捏合全部失效（重写根因之一）；AppKit 直收事件最可靠
final class PinView: NSView {
    var onClose: (() -> Void)?
    var onEdit: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onZoom: ((CGFloat, NSPoint) -> Void)?
    /// 预设步进缩放（右键菜单 放大/缩小）
    var onZoomStep: ((CGFloat) -> Void)?
    var onSetOpacity: ((CGFloat) -> Void)?
    var onResetZoom: (() -> Void)?
    /// 当前透明度（右键菜单勾选态）
    var currentOpacity: () -> CGFloat = { 1 }

    private let image: NSImage
    private var closeButton: NSButton?
    private var editButton: NSButton?
    private var zoomLabel: NSTextField?
    private var trackingArea: NSTrackingArea?
    private var isHovering = false

    var zoomPercent: Int = 100 {
        didSet {
            zoomLabel?.stringValue = "\(zoomPercent)%"
            zoomLabel?.sizeToFit()
            needsLayout = true
        }
    }

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
        setupOverlayControls()
        // 双指捏合的实测通道：系统投递的 .gesture 事件 magnification 恒为 0
        //（只是起止标记，AppKit 也不会为 nonactivating 面板合成 .magnify），
        // 而 touches 通道带真实触点数据——用双指间距比值驱动缩放
        acceptsTouchEvents = true
    }

    /// 上一帧双指间距（归一化坐标）；nil = 未在捏合
    private var pinchLastDistance: CGFloat?

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        let touches = event.touches(matching: .any, in: self)
        if touches.count >= 2 {
            pinchLastDistance = Self.touchDistance(touches)
        }
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        let touches = event.touches(matching: .any, in: self)
        guard touches.count >= 2 else { pinchLastDistance = nil; return }
        let distance = Self.touchDistance(touches)
        guard let last = pinchLastDistance, last > 0.5, distance > 0.5 else {
            pinchLastDistance = distance
            return
        }
        // 锚点 = 双指质心（视图坐标）
        let anchor = Self.touchCentroid(touches, in: self)
        onZoom?(distance / last, anchor)
        pinchLastDistance = distance
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        if event.touches(matching: .any, in: self).count < 2 {
            pinchLastDistance = nil
        }
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        pinchLastDistance = nil
    }

    private static func touchDistance(_ touches: Set<NSTouch>) -> CGFloat {
        // 用视图坐标（location(in:)）：与质心同源必有实值；归一化坐标
        // 在部分会话里返回 0（距离恒 0 → 缩放永不触发的实测根因之一）
        let points = touches.map { $0.location(in: nil) }
        guard let first = points.first else { return 0 }
        var maxD: CGFloat = 0
        for a in points {
            for b in points where a != b {
                maxD = max(maxD, hypot(a.x - b.x, a.y - b.y))
            }
        }
        return maxD == 0 ? abs(first.x) + abs(first.y) : maxD
    }

    private static func touchCentroid(_ touches: Set<NSTouch>, in view: NSView) -> NSPoint {
        let locations = touches.map { $0.location(in: view) }
        guard !locations.isEmpty else { return CGPoint(x: view.bounds.midX, y: view.bounds.midY) }
        let sum = locations.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(locations.count), y: sum.y / CGFloat(locations.count))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 悬停浮现控件

    /// 24pt 圆形深底悬浮按钮（SF Symbol 白色图标）
    private func makeOverlayButton(symbol: String, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.bezelStyle = .circular
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 12
        button.layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.isHidden = true
        return button
    }

    private func setupOverlayControls() {
        let close = makeOverlayButton(symbol: "xmark", action: #selector(closeClicked))
        addSubview(close)
        closeButton = close

        let edit = makeOverlayButton(symbol: "pencil", action: #selector(editClicked))
        addSubview(edit)
        editButton = edit

        // 缩放百分比标签：等宽数字、深色胶囊底、垂直居中、点击重置
        let label = VerticallyCenteredTextField(labelWithString: "100%")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.isBezeled = false
        label.drawsBackground = true
        label.backgroundColor = NSColor(white: 0, alpha: 0.6)
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.cornerRadius = 11
        label.layer?.masksToBounds = true
        label.isHidden = true
        addSubview(label)
        zoomLabel = label
    }

    @objc private func closeClicked() { onClose?() }
    @objc private func editClicked() { onEdit?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        [closeButton, editButton, zoomLabel].forEach { $0?.isHidden = false }
        // 手势事件（捏合）由 AppKit 路由给本 app 的 key 窗口（滚轮走命中
        // 视图所以一直正常）；贴图面板从不激活 app 也不自动成 key，捏合
        // 到达后被丢弃。悬停即 makeKey：nonactivating 面板成为 key 不激活
        // 本 app、也不影响前台 app 的焦点——只为接住手势事件
        window?.makeKey()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        [closeButton, editButton, zoomLabel].forEach { $0?.isHidden = true }
    }

    override func layout() {
        super.layout()
        // 顶行右对齐：✕（最右）· ✏️（其左）· 百分比（再左）——macshot 布局
        let btnSize: CGFloat = 24
        let y = bounds.maxY - 30
        closeButton?.frame = NSRect(x: bounds.maxX - 30, y: y, width: btnSize, height: btnSize)
        editButton?.frame = NSRect(x: bounds.maxX - 58, y: y, width: btnSize, height: btnSize)
        if let label = zoomLabel {
            let width = max(label.intrinsicContentSize.width + 14, 42)
            label.frame = NSRect(
                x: bounds.maxX - 58 - width - 6,
                y: y,
                width: width,
                height: btnSize
            )
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // 圆角裁剪绘制 + 0.5pt 白色 30% 细边（macshot 同款观感）
        let radius: CGFloat = 6
        let clip = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        clip.addClip()
        image.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)
        NSColor.white.withAlphaComponent(0.3).setStroke()
        let border = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: radius,
            yRadius: radius
        )
        border.lineWidth = 1
        border.stroke()
    }

    // MARK: 交互

    /// 点击百分比标签 = 重置缩放；双击 = 复制；其余走默认（拖动移动窗口）
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let loc = convert(event.locationInWindow, from: nil)
        if let label = zoomLabel, !label.isHidden, label.frame.contains(loc) {
            onResetZoom?()
            return
        }
        if event.clickCount == 2 {
            onCopy?()
            return
        }
        super.mouseDown(with: event)
    }

    /// 右键菜单：复制 / 另存为… / 透明度（预设档）/ 放大 / 缩小 /
    /// 重新编辑… / 关闭
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        menu.addItem(withTitle: "复制", action: #selector(copyClicked), keyEquivalent: "c")
        menu.addItem(withTitle: "另存为…", action: #selector(saveAsClicked), keyEquivalent: "s")

        let opacityMenu = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let opacitySub = NSMenu()
        let presets: [String: CGFloat] = [
            "20%": 0.2, "35%": 0.35, "50%": 0.5, "70%": 0.7, "85%": 0.85, "100%": 1.0,
        ]
        let current = currentOpacity()
        for (title, value) in presets.sorted(by: { $0.value < $1.value }) {
            let item = NSMenuItem(
                title: title,
                action: #selector(opacitySelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = NSNumber(value: Float(value))
            item.state = abs(value - current) < 0.06 ? .on : .off
            opacitySub.addItem(item)
        }
        opacityMenu.submenu = opacitySub
        menu.addItem(opacityMenu)

        menu.addItem(withTitle: "放大", action: #selector(zoomInClicked), keyEquivalent: "")
        menu.addItem(withTitle: "缩小", action: #selector(zoomOutClicked), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "重新编辑…", action: #selector(editClicked), keyEquivalent: "")
        menu.addItem(withTitle: "关闭", action: #selector(closeClicked), keyEquivalent: "")
        for item in menu.items where item.hasSubmenu == false {
            item.target = self
        }
        return menu
    }

    @objc private func copyClicked() { onCopy?() }
    @objc private func saveAsClicked() { onSaveAs?() }
    @objc private func zoomInClicked() { onZoomStep?(1.25) }
    @objc private func zoomOutClicked() { onZoomStep?(0.8) }
    @objc private func opacitySelected(_ sender: NSMenuItem) {
        if let number = sender.representedObject as? NSNumber {
            onSetOpacity?(CGFloat(number.floatValue))
        }
    }

    /// 滚轮缩放：触控板精确增量（细粒度敏感度）与离散鼠标滚轮（大步进）分档。
    /// 双指捏合期间屏蔽（开合手势伴生的滚动增量会造成双重缩放）
    override func scrollWheel(with event: NSEvent) {
        guard pinchLastDistance == nil else { return }
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.005 : 0.03
        let factor = 1.0 + delta * sensitivity
        let loc = convert(event.locationInWindow, from: nil)
        onZoom?(factor, loc)
    }

    /// 捏合缩放
    override func magnify(with event: NSEvent) {
        let factor = 1.0 + event.magnification
        let loc = convert(event.locationInWindow, from: nil)
        onZoom?(factor, loc)
    }

    // MARK: 键盘（面板持键时 Esc 关闭；悬停 Esc 由 Manager 全局监控兜底）

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // VK.escape
            onClose?()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - 垂直居中的 NSTextField（macshot 同款）

private class VerticallyCenteredCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let textSize = cellSize(forBounds: rect)
        let y = max(0, (rect.height - textSize.height) / 2)
        return NSRect(x: rect.origin.x, y: rect.origin.y + y, width: rect.width, height: textSize.height)
    }
}

private class VerticallyCenteredTextField: NSTextField {
    override class var cellClass: AnyClass? {
        get { VerticallyCenteredCell.self }
        set {}
    }
}

// MARK: - 贴图管理器（阶段 3 重写接入；当前保持既有对外行为）

/// 贴图窗口管理器：多张共存 + 鼠标悬停贴图时按 Esc 关闭
@MainActor
final class PinWindowManager: ObservableObject {
    static let shared = PinWindowManager()

    @Published private(set) var pins: [PinWindowController] = []
    /// Esc 监听（有贴图才安装）：不依赖窗口焦点——鼠标悬停在贴图上按 Esc 即关
    private var escMonitors: [Any] = []

    func pin(image: NSImage, preferredSize: CGSize? = nil, at point: NSPoint? = nil) {
        let location = point ?? NSEvent.mouseLocation
        let pin = PinWindowController(image: image, preferredSize: preferredSize, screenPoint: location)
        pins.append(pin)
        installEscMonitor()
        objectWillChange.send()
    }

    func remove(_ pin: PinWindowController) {
        pins.removeAll { $0 === pin }
        if pins.isEmpty {
            uninstallEscMonitor()
        }
        objectWillChange.send()
    }

    var count: Int { pins.count }

    func closeAll() {
        pins.forEach { $0.panel.orderOut(nil) }
        pins.removeAll()
        uninstallEscMonitor()
        objectWillChange.send()
    }

    /// 悬停命中的贴图（鼠标位置在某张贴图 frame 内）
    func hoveredPin() -> PinWindowController? {
        let mouse = NSEvent.mouseLocation
        return pins.first { $0.panel.frame.contains(mouse) }
    }

    private func installEscMonitor() {
        guard escMonitors.isEmpty else { return }
        // app 激活时：仅当事件来自贴图窗口自身（编辑器打开时 Esc 归编辑器）
        escMonitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, // VK.escape
               let panel = event.window as? PinPanel,
               let pin = PinWindowManager.shared.pins.first(where: { $0.panel === panel }) {
                DispatchQueue.main.async { pin.close() }
            }
            return event
        })
        // app 后台时（贴图常态：不抢焦点）：鼠标悬停贴图上按 Esc 即关
        escMonitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return } // VK.escape
            DispatchQueue.main.async {
                if let pin = PinWindowManager.shared.hoveredPin() {
                    pin.close()
                }
            }
        })
    }

    private func uninstallEscMonitor() {
        escMonitors.forEach { NSEvent.removeMonitor($0) }
        escMonitors.removeAll()
    }
}
