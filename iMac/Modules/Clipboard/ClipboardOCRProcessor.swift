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
            let text = await Self.serial.recognize(imagePath: imagePath)
            // 没文字也写空串：行里 ocr_text 是 NULL 还是空串，下次入史时
            // 据此判断这张图识别过没有
            ClipboardStore.shared.updateOCR(id: id, text: text ?? "")
        }
    }

    /// 面板里手动「识别文字并复制」用：与入史时的自动识别共用下面那条串行队列，
    /// 不另起并发的 Vision 管线
    static func recognizeText(imagePath: String?) async -> String? {
        guard let imagePath else { return nil }
        return await serial.recognize(imagePath: imagePath)
    }

    /// 串行执行器：Vision 管线一次只跑一条。accurate 模式在 retina 整屏
    /// 图上的瞬时内存达数百 MB（5K 图实测 +222MB），此前每张图片各起
    /// 一个并发管线——连续截图/复制图片时进程被顶到 GB 级峰值。
    /// 串行把峰值钉在单管线上限；识别本身几百毫秒，排队无感
    private actor Serial {
        func recognize(imagePath: String) async -> String? {
            guard let data = ClipboardBlobStore.shared.load(imagePath) else { return nil }
            return await OCRService.recognizeText(in: data)
        }
    }

    private static let serial = Serial()
}
