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

    /// 成图：冻结帧按当前选区裁剪 → 标注渲染
    var finalImage: NSImage {
        guard let cg = frozenImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return AnnotationExporter.render(
                base: frozenImage,
                annotations: viewModel.annotations,
                cornerRadius: exportCornerRadius
            )
        }
        let scaleX = CGFloat(cg.width) / max(frozenFrame.width, 1)
        let scaleY = CGFloat(cg.height) / max(frozenFrame.height, 1)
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
        if let cropped = cg.cropping(to: crop) {
            base = NSImage(cgImage: cropped, size: regionRect.size)
        } else {
            base = frozenImage
        }
        return AnnotationExporter.render(
            base: base,
            annotations: viewModel.annotations,
            cornerRadius: exportCornerRadius
        )
    }

    /// 复制到剪贴板并退出
    func copyAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        // 写剪贴板（旁路，避免马上被记为"复制"来源混淆）→ 显式入库标记为截图来源
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let draft = ClipboardDraft(
                type: .image,
                text: "",
                imageData: png,
                rtfData: nil,
                contentHash: ContentHasher.hash(png),
                sizeBytes: Int64(png.count)
            )
            _ = ClipboardStore.shared.insert(draft, sourceApp: "com.itophua.imac.screenshot")
        }
        onDismiss()
    }

    /// 另存为 PNG 并退出
    func saveAction() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.timestamp()).png"
        panel.directoryURL = FileManager.default.urls(
            for: .picturesDirectory, in: .userDomainMask
        ).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
        onDismiss()
    }

    /// 贴图（钉在屏幕置顶）并退出
    func pinAction() {
        let image = finalImage
        ShotHistoryStore.shared.record(image)
        onPin(image)
        onDismiss()
    }

    /// OCR 识别（结果浮层展示，不退出）
    func ocrAction() {
        ocrRunning = true
        let image = finalImage
        Task {
            let text = await OCRService.recognizeText(in: image)
            await MainActor.run {
                ocrRunning = false
                ocrResult = text ?? "未识别到文字"
            }
        }
    }

    /// OCR 结果浮层
    var ocrOverlay: some View {
        VStack(spacing: 10) {
            if ocrRunning {
                ProgressView("识别中…")
            } else if let ocrResult {
                ScrollView {
                    Text(ocrResult)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 160)
                HStack {
                    Button {
                        ClipboardMonitor.shared.performProgrammaticWrite {
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(ocrResult, forType: .string)
                        }
                    } label: {
                        Label("复制文字", systemImage: "doc.on.doc")
                    }
                    // B6 OCR → 翻译：复用翻译模块三引擎弹窗（此处 ocrResult
                    // 已被外层解包为非可选）
                    Button {
                        TranslatePopupController.shared.show(
                            at: NSEvent.mouseLocation,
                            source: ocrResult
                        )
                    } label: {
                        Label("翻译", systemImage: "character.book.closed")
                    }
                    Button("关闭") {
                        self.ocrResult = nil
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: 320)
        .background(RoundedRectangle(cornerRadius: 10).fill(.ultraThickMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
        .padding(DS.Space.s2)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }
}
