import Foundation
import os

/// 剪贴板图片 OCR 处理器：图片入史后异步识别文字，写入 ocr_text 字段
/// （进搜索索引；可复制/粘贴为文本）。
final class ClipboardOCRProcessor {
    static let shared = ClipboardOCRProcessor()

    private let pending = OSAllocatedUnfairLock(initialState: Set<Int64>())

    private init() {}

    /// 处理图片条目（幂等：处理中的跳过；已识别的由调用方保证不重入）
    func process(id: Int64, imagePath: String?) {
        guard let imagePath else { return }
        guard pending.withLock({ $0.insert(id).inserted }) else { return }

        Task.detached(priority: .utility) { [weak self] in
            defer { self?.pending.withLock { $0.remove(id) } }
            guard let data = ClipboardBlobStore.shared.load(imagePath) else { return }
            guard let text = await OCRService.recognizeText(in: data) else { return }
            ClipboardStore.shared.updateOCR(id: id, text: text)
        }
    }
}
