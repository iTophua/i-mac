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
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    // perform 失败时 completion 不会被调用，需手动恢复挂起
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
