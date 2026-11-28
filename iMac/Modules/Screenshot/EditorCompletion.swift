import AppKit
import SwiftUI

// MARK: - 步骤5 完成截图：成图（冻结帧重裁剪 + 标注渲染）与出口动作
//
// 出口：复制 (⌘↩) / 保存 (⌘S) / 贴图 (⌘P) / OCR / 退出按钮 / Esc。
// 每个完成动作都会收场编辑器（onDismiss）；Esc 仅退出不产出。
// 主体见 ScreenshotEditorView.swift。

extension ScreenshotEditorView {
    /// 导出圆角（设置项，未设置时默认 16，0 = 关闭）
    var exportCornerRadius: CGFloat {
        if let stored = UserDefaults.standard.object(forKey: "screenshot.cornerRadius") as? Double {
            return CGFloat(stored)
        }
        return 16
    }

    /// 成图：冻结帧按当前选区裁剪 → 标注渲染 →（可选）Retina 1x 降采样
    var finalImage: NSImage {
        var image = renderAnnotated()
        // D3 Retina 1x 降采样（设置页开关）：按选区所在屏缩放因子把
        // @2x 成图缩到 1x（分享场景文件更小）
        if UserDefaults.standard.bool(forKey: "screenshot.exportDownscale1x") {
            // regionRect 是 SwiftUI 全局坐标（左上原点），NSScreen.frame 是 AppKit
            //（左下原点）——先翻 y 再找所在屏。此前直接比，只有主屏和左右并排
            // 的副屏碰巧对得上，上下摆放时找不到屏（不降采样）或找错屏
            let mainMaxY = (NSScreen.screens ?? []).first?.frame.maxY ?? 0
            let appKitRect = CGRect(
                x: regionRect.minX,
                y: mainMaxY - regionRect.maxY,
                width: regionRect.width,
                height: regionRect.height
            )
            let screen = (NSScreen.screens ?? []).first { $0.frame.intersects(appKitRect) }
            let scale = max(1, screen?.backingScaleFactor ?? 1)
            if scale > 1 {
                image = Self.downscaled(image, by: scale) ?? image
            }
        }
        return image
    }

    /// OCR 底图：标注渲染、无导出圆角/降采样/美化。既做图内取词的显示层，
    /// 也直接交给 Live Text 分析——显示与识别用同一张图，坐标天然对齐
    var ocrSourceImage: NSImage {
        renderAnnotated(cornerRadius: 0)
    }

    /// 标注渲染（不含美化/降采样——OCR 用这份纯净图）。
    /// cornerRadius 传 nil 时按导出设置；OCR 传 0（图内取词底图要与
    /// 屏幕上原始画面一致，不能带导出圆角把四角文字裁掉）
    private func renderAnnotated(cornerRadius: CGFloat? = nil) -> NSImage {
        // 美化模式：图片圆角全权交给美化滑杆（beautified() 内按 beautifyRadius
        // 裁剪）。此前这里仍先按 exportCornerRadius（设置页默认 16）剪一轮，
        // 像素只能裁不能补 → 美化滑杆 >16 的值全部被封顶在 16、滑到 0 也
        // 仍是 16 圆角（叠加 bug）。导出圆角设置只在非美化导出时生效
        let preRadius: CGFloat = cornerRadius ?? (beautifyOn ? 0 : exportCornerRadius)
        guard let cg = frozenImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return AnnotationExporter.render(
                base: frozenImage,
                annotations: viewModel.annotations,
                cornerRadius: preRadius
            )
        }
        let scaleX = CGFloat(cg.width) / max(frozenFrame.width, 1)
        let scaleY = CGFloat(cg.height) / max(frozenFrame.height, 1)
        shotLog("成图诊断：冻结帧=\(cg.width)×\(cg.height)px frame=\(Int(frozenFrame.width))×\(Int(frozenFrame.height))pt scaleX=\(String(format: "%.3f", scaleX))")
        // 裁剪 = 区域相对冻结帧的**左上偏移** × 像素比（CG 裁剪坐标原点在
        // 图像左上）。曾误用 (frozenFrame.maxY - regionRect.maxY)（=区域下方
        // 留白），导致成图整体下移——"最终图与选定区域不符"的根因。
        let crop = CGRect(
            x: (regionRect.minX - frozenFrame.minX) * scaleX,
            y: (regionRect.minY - frozenFrame.minY) * scaleY,
            width: regionRect.width * scaleX,
            height: regionRect.height * scaleY
        ).integral
        let base: NSImage
        var basePixels: CGSize?
        if let cropped = cg.cropping(to: crop) {
            base = NSImage(cgImage: cropped, size: regionRect.size)
            // 原生像素直传：编辑器进程内 cgImage(forProposedRect:) 会按
            // 在屏 2x 窗口重新栅格化 1x 图（导出发虚的根因），必须绕开
            basePixels = CGSize(width: cropped.width, height: cropped.height)
        } else {
            base = frozenImage
        }
        let rendered = AnnotationExporter.render(
            base: base,
            annotations: viewModel.annotations,
            cornerRadius: preRadius,
            basePixelSize: basePixels
        )
        // 画布是缩小显示的（长截图的长图放不进屏）：标注照画布的比例画（所见即
        // 所得），但成图的点尺寸要还原成「像素 ÷ 屏缩放」——否则 1714px 宽的图
        // 顶着 564pt 的尺寸，按点显示的应用里只有该有的一半多一点大
        let displayScale = (NSScreen.screens ?? []).first { $0.frame.intersects(regionRectAppKit) }?.backingScaleFactor ?? 2
        if let cropped = basePixels, abs(scaleX - displayScale) > 0.01 {
            let natural = CGSize(width: cropped.width / displayScale, height: cropped.height / displayScale)
            rendered.size = natural
            for representation in rendered.representations {
                representation.size = natural
            }
        }
        return rendered
    }

    /// 导出用成图：美化开 → 渐变背景 + 边距 + 圆角 + 阴影合成（D1）。
    /// OCR 不走这里（识别用 renderAnnotated 纯净图）
    var exportImage: NSImage {
        let image = finalImage
        guard beautifyOn else { return image }
        return Self.beautified(
            image,
            preset: Self.beautifyGradients[min(max(beautifyGradient, 0), Self.beautifyGradients.count - 1)].nsColors,
            padding: beautifyPadding,
            cornerRadius: beautifyRadius,
            shadow: beautifyShadow
        ) ?? image
    }

    /// 美化合成：渐变底 + 圆角裁剪绘图 + NSShadow（阴影在边距内呈现）。
    /// 画布密度跟随成图（lockFocus 固定按主屏 2x，1x 屏成图会被放大发虚）
    static func beautified(
        _ base: NSImage,
        preset: [NSColor],
        padding: CGFloat,
        cornerRadius: CGFloat,
        shadow: Bool
    ) -> NSImage? {
        guard let gradient = NSGradient(colors: preset) else { return nil }
        // 像素尺寸优先取自身 rep（render 产物 rep 像素即原生）；
        // cgImage(forProposedRect:) 在编辑器进程会被在屏 2x 窗口重栅格化
        let pxSize: CGSize
        if let rep = base.representations.first as? NSBitmapImageRep {
            pxSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        } else if let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            pxSize = CGSize(width: cg.width, height: cg.height)
        } else {
            return nil
        }
        let scale = max(1, pxSize.width / max(base.size.width, 1))
        let shadowMargin: CGFloat = shadow ? 20 : 0
        let total = NSSize(
            width: base.size.width + padding * 2 + shadowMargin * 2,
            height: base.size.height + padding * 2 + shadowMargin * 2
        )
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int((total.width * scale).rounded()),
            pixelsHigh: Int((total.height * scale).rounded()),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = total
        guard let nsContext = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        defer {
            nsContext.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }

        gradient.draw(in: NSRect(origin: .zero, size: total), angle: 90)

        let imageRect = NSRect(
            x: shadowMargin + padding,
            y: shadowMargin + padding,
            width: base.size.width,
            height: base.size.height
        )
        if shadow {
            let nsShadow = NSShadow()
            nsShadow.shadowBlurRadius = 16
            nsShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            nsShadow.shadowOffset = NSSize(width: 0, height: -3)
            nsShadow.set()
        }
        nsContext.imageInterpolation = .high
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(roundedRect: imageRect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
        base.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.current?.restoreGraphicsState()
        NSShadow().set() // 清除阴影状态
        let canvas = NSImage(size: total)
        canvas.addRepresentation(rep)
        return canvas
    }

    /// D3 高质量降采样（NSImage 重绘 @1x；high 插值）
    static func downscaled(_ image: NSImage, by scale: CGFloat) -> NSImage? {
        let size = NSSize(width: image.size.width / scale, height: image.size.height / scale)
        let out = NSImage(size: size)
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1.0)
        out.unlockFocus()
        return out
    }

    /// 复制到剪贴板并退出（美化开时为美化成图）。
    /// 主线程只做：渲染成图 + 写剪贴板（writeObjects 延迟提供，开销小）
    /// + 退出；PNG 编码/历史落盘/剪贴板历史全部后台——此前全在主线程
    /// 同步做（大屏成图一次编码几百 ms），点击后 UI 冻结 = "复制有延时"；
    /// 卡顿中连点还会重复执行 = "点了没效果"。isCompleting 防重入
    func copyAction() {
        guard !isCompleting else {
            shotLog("copyAction：isCompleting 防重入拦截（重复点击）")
            return
        }
        isCompleting = true
        commitTextInput() // 输入中的文字草稿先进标注模型，成图才带得上
        shotLog("copyAction 开始")
        let image = exportImage
        // 剪贴板优先写（立即可用，粘贴不等待后台）。
        // 微信/企微式双风味：PNG 字节直写（字节级所见即所得，接收方
        // 优先取 PNG 风味）+ TIFF（NSImage 兼容）。均从自身 rep 编码，
        // 绝不经过 tiffRepresentation 重栅格化
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            var written = false
            if let rep = image.representations.first as? NSBitmapImageRep,
               let png = rep.representation(using: .png, properties: [:]) {
                pasteboard.setData(png, forType: .png)
                if let tiff = rep.tiffRepresentation {
                    pasteboard.setData(tiff, forType: .tiff)
                }
                written = true
            }
            if !written {
                written = pasteboard.writeObjects([image])
            }
            if !written {
                shotLog("copyAction：剪贴板写入失败")
                NSSound.beep()
            }
        }
        // 历史 + 剪贴板历史：recordAsync 完成时回调的是**主线程**，这里的
        // SHA-256 与 SQLite 写入放到后台——编辑器刚退出时再卡一下主线程不值
        ShotHistoryStore.shared.recordAsync(image) { pngData in
            guard let pngData else { return }
            DispatchQueue.global(qos: .utility).async {
                let draft = ClipboardDraft(
                    type: .image,
                    text: "",
                    imageData: pngData,
                    rtfData: nil,
                    contentHash: ContentHasher.hash(pngData),
                    sizeBytes: Int64(pngData.count)
                )
                _ = ClipboardStore.shared.insert(draft, sourceApp: "com.itophua.imac.screenshot")
            }
        }
        shotLog("copyAction 提交完成，退出编辑器")
        onDismiss()
    }

    /// 另存为并退出（D2：PNG / JPEG，JPEG 质量 0.92；美化开时为美化成图）。
    /// 编码与写盘在后台（保存大图也几百 ms，不再阻塞退出）。
    /// 保存框必须以编辑器窗口的 **sheet** 弹出：编辑器遮罩在 screenSaver
    /// 层盖满全屏，NSSavePanel 默认层级会被整体挡住——runModal 看似
    /// "点了没反应"（面板其实开了，藏在遮罩后面）；sheet 挂在编辑器
    /// 窗口上、继承其层级，必定可见
    func saveAction() {
        guard !isCompleting else { return }
        guard let hostWindow = NSApp.windows.first(where: { $0.isVisible && $0 is EditorWindow })
            ?? NSApp.keyWindow else { return }
        commitTextInput() // 点保存 = 点击别处：草稿先上画布（取消保存也不丢字）
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = "截图 \(Self.timestamp()).png"
        // 默认目录 = 设置页的截图目录（未配置回落 ~/Pictures/iMac，与快速保存同处）
        let screenshotDir = ScreenshotModule.resolvedSaveDirectory
        try? FileManager.default.createDirectory(at: screenshotDir, withIntermediateDirectories: true)
        panel.directoryURL = screenshotDir
        isCompleting = true
        panel.beginSheetModal(for: hostWindow) { response in
            guard response == .OK, let url = panel.url else {
                isCompleting = false // 取消保存：回编辑器继续
                return
            }
            let image = exportImage
            ShotHistoryStore.shared.recordAsync(image)
            DispatchQueue.global(qos: .userInitiated).async {
                Self.writeImage(image, to: url)
            }
            onDismiss()
        }
    }

    /// 按扩展名编码写盘（png 无损 / jpeg 质量 0.92 / 其他按 png）。
    /// 后台调用：编码 + 文件写都在工作队列，失败记日志不打断退出。
    /// rep 优先取像素：tiffRepresentation 在编辑器进程会按在屏 2x 窗口
    /// 重栅格化（保存文件翻倍发虚，与剪贴板历史同源）
    private static func writeImage(_ image: NSImage, to url: URL) {
        let rep: NSBitmapImageRep
        if let own = image.representations.first as? NSBitmapImageRep {
            rep = own
        } else if let tiff = image.tiffRepresentation,
                  let fromTIFF = NSBitmapImageRep(data: tiff) {
            rep = fromTIFF
        } else {
            NSLog("[Editor] 保存：图像编码失败")
            return
        }
        let fileType: NSBitmapImageRep.FileType = url.pathExtension.lowercased() == "jpg"
            || url.pathExtension.lowercased() == "jpeg" ? .jpeg : .png
        let properties: [NSBitmapImageRep.PropertyKey: Any] =
            fileType == .jpeg ? [.compressionFactor: 0.92] : [:]
        guard let data = rep.representation(using: fileType, properties: properties) else {
            NSLog("[Editor] 保存：编码失败")
            return
        }
        do {
            try data.write(to: url)
        } catch {
            NSLog("[Editor] 保存失败：\(error.localizedDescription)")
        }
    }

    /// 贴图（钉在屏幕置顶）并退出
    func pinAction() {
        guard !isCompleting else { return }
        isCompleting = true
        commitTextInput() // 输入中的文字草稿先进标注模型
        let image = exportImage
        ShotHistoryStore.shared.recordAsync(image)
        onPin(image)
        onDismiss()
    }

    /// OCR：弹出「图内取词」浮层——无边框窗口正好盖在选区上，成图铺底 +
    /// Live Text 高亮/拖选，右键复制。独立窗口是为了绕开 SwiftUI 手势树
    /// （画布的 DragGesture 会吞掉左键拖动，取词层收不到 mouseDown）。
    /// 再点按钮或 Esc 关闭浮层；截图编辑器与标注保持不变
    func ocrAction() {
        if ocrActive {
            exitOCRAction()
            return
        }
        commitTextInput() // 输入中的文字草稿先进标注模型，识别范围一致
        viewModel.deselect() // 收起标注手柄，别压在文字上
        shotLog("OCR 点击：key=\(NSApp.keyWindow.map { "level=\($0.level.rawValue) \(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "nil") app=\(NSApp.isActive ? "active" : "background")")
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else {
            shotLog("OCR 放弃：没有可用窗口")
            return
        }
        let screenRect = window.convertToScreen(windowRect(for: regionRect))
        let image = ocrSourceImage
        shotLog("OCR 浮层参数：screenRect=\(screenRect) windowFrame=\(window.frame)")

        ocrActive = true
        ocrRunning = true
        LiveTextPanelController.shared.onAnalysis = { _ in
            ocrRunning = false
        }
        LiveTextPanelController.shared.onTranslate = { text in
            // 翻译面板在 floating 层，开在盖满全屏的编辑器后面看不见、还抢走键盘
            // 焦点——取完词要翻译，就先结束这次截图
            onDismiss()
            TranslateInputController.shared.show(withText: text)
        }
        LiveTextPanelController.shared.onDismiss = {
            ocrActive = false
            ocrRunning = false
        }
        LiveTextPanelController.shared.show(image: image, screenRect: screenRect, above: window)
    }

    // MARK: - 从编辑器发起长截图 / 录屏

    /// 当前选区（SwiftUI 全局、左上原点）→ AppKit 全局（左下原点）
    private var regionRectAppKit: CGRect {
        let mainMaxY = (NSScreen.screens ?? []).first?.frame.maxY ?? 0
        return CGRect(
            x: regionRect.minX,
            y: mainMaxY - regionRect.maxY,
            width: regionRect.width,
            height: regionRect.height
        )
    }

    /// 长截图：当前选区就是要滚动拼接的区域（可先在编辑器里拖/拉调好）。
    /// 先结束这次截图——编辑器盖满全屏，不收掉就抓不到页面；标注不保留，
    /// 拼好的长图再进编辑器
    func scrollCaptureAction() {
        guard !isCompleting else { return }
        isCompleting = true
        let rect = regionRectAppKit
        onDismiss()
        onScrollCapture?(rect)
    }

    /// 录屏：录制当前选区（含系统声音）。同样先结束这次截图
    func recordAction() {
        guard !isCompleting else { return }
        isCompleting = true
        let rect = regionRectAppKit
        onDismiss()
        onRecord?(rect)
    }

    /// 退出图内取词态（关闭浮层，保留截图编辑器与已有标注）
    func exitOCRAction() {
        LiveTextPanelController.shared.dismiss()
        ocrActive = false
        ocrRunning = false
    }

    /// 选区 rect（SwiftUI 全局左上原点）→ 窗口坐标（左下原点）。
    /// 编辑器窗口是无边框全屏窗，contentView 原点即窗口原点
    private func windowRect(for region: CGRect) -> CGRect {
        CGRect(
            x: region.minX - windowSwiftOrigin.x,
            y: windowSwiftSize.height - (region.maxY - windowSwiftOrigin.y),
            width: region.width,
            height: region.height
        )
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }
}

extension NSColor {
    /// "#RRGGBB"（无 #）解析；非法输入回退黑色（美化预设色恒合法）
    convenience init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            alpha: 1
        )
    }
}
