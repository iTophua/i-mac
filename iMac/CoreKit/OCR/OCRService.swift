import AppKit
import Foundation
import Vision

/// OCR 服务：Vision 框架，简体中文 + 英文识别。
/// 剪贴板图片入史 / 截图模块 / 翻译截图取词 共用此引擎。
enum OCRService {
    /// 识别图片中的文本；无文字或失败返回 nil
    static func recognizeText(in data: Data, languages: [String] = ["zh-Hans", "en-US"]) async -> String? {
        guard let image = NSImage(data: data),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        return await recognizeText(in: cgImage, languages: languages)
    }

    static func recognizeText(in image: NSImage, languages: [String] = ["zh-Hans", "en-US"]) async -> String? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        return await recognizeText(in: cgImage, languages: languages)
    }

    private static func recognizeText(in cgImage: CGImage, languages: [String]) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let request = VNRecognizeTextRequest { request, error in
                guard error == nil,
                      let observations = request.results as? [VNRecognizedTextObservation]
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let text = observations
                    .compactMap { $0.topCandidates(1).first?.string }
                    .joined(separator: "\n")
                continuation.resume(returning: text.isEmpty ? nil : text)
            }
            request.recognitionLevel = .accurate
            request.recognitionLanguages = languages
            request.usesLanguageCorrection = true

            DispatchQueue.global(qos: .utility).async {
                // 超长边 >4096 先降采样：Vision 管线内存随像素数走，retina
                // 整屏截图（如 10240×5760 ≈236MB 位图）单次识别瞬时 +222MB；
                // 压到 4096 位图缩到 ~37MB，截图文字尺寸通常远超识别下限，
                // 精度无可感损失
                let handler = VNImageRequestHandler(cgImage: downscaleIfNeeded(cgImage), options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    // perform 失败时 completion 不会被调用，需手动恢复挂起
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    /// 长边超限时等比缩小（高质量插值）；小图或失败原样返回
    private static func downscaleIfNeeded(_ image: CGImage, maxDimension: Int = 4096) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(longest)
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}
