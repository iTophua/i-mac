import AppKit
import Foundation

/// 剪贴板采集器：0.3s 轮询 NSPasteboard.changeCount，
/// 类型识别（借鉴 Atoll 的优先级：文件→图片→URL→颜色→文本）、
/// 密码管理器内容过滤、来源 app 黑名单、隐身模式、程序化写入旁路。
final class ClipboardMonitor: ObservableObject {
    static let shared = ClipboardMonitor()

    /// 暂停记录的持久化键：隐身模式是用户明确要的状态，重启后悄悄恢复记录
    /// 等于背着用户失效，所以落盘
    private static let pausedDefaultsKey = "clipboard.recordingPaused"

    /// 隐身模式（暂停记录）
    @Published private(set) var isPaused = UserDefaults.standard.bool(forKey: ClipboardMonitor.pausedDefaultsKey)
    /// 当前历史总数（面板展示用）
    @Published private(set) var capturedCount = 0

    private let store = ClipboardStore.shared
    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    /// 程序化写入旁路：这些 changeCount 不入史（回贴/翻译取词写入）
    private var bypassCounts: Set<Int> = []
    private let workQueue = DispatchQueue(label: "imac.clipboard.work", qos: .utility)

    /// 密码管理器等敏感内容的通用隐藏标记（nspasteboard.org 约定）
    private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    private init() {
        capturedCount = store.totalCount()
    }

    // MARK: - 生命周期

    func start() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        UserDefaults.standard.set(paused, forKey: Self.pausedDefaultsKey)
    }

    /// 面板「清空历史」这类直接改库的操作之后，同步刷新总数（轮询只盯
    /// pasteboard，感知不到库被外部清掉）
    func refreshCapturedCount() {
        let total = store.totalCount()
        Task { @MainActor in
            self.capturedCount = total
        }
    }

    /// 程序化写入旁路通道：回贴 / 翻译取词写剪贴板时使用，写入内容不进历史
    func performProgrammaticWrite(_ write: () -> Void) {
        let pasteboard = NSPasteboard.general
        bypassCounts.insert(pasteboard.changeCount + 1)
        write()
    }

    /// 写入发生在**别的进程**时的旁路登记（给前台 app 模拟 ⌘C 取词：复制由
    /// 对方完成，包不进闭包）。返回登记的 changeCount；对方最终没写（没有
    /// 选区）时要调 releaseBypass 撤回——否则这个数一直留在表里，会吞掉
    /// 用户之后的一次真实复制
    func bypassFutureChange() -> Int {
        let count = NSPasteboard.general.changeCount + 1
        bypassCounts.insert(count)
        return count
    }

    func releaseBypass(_ count: Int) {
        bypassCounts.remove(count)
    }

    /// 用户主动复制通道（截图取词右键复制这类用户明确执行的"复制"）：
    /// 内容照常入史。手动入史而不是放开旁路等轮询——取词浮层是
    /// nonactivating 面板，轮询取到的 frontmost 是被遮住的其他 app，
    /// 来源会记错；这里直接把来源记成 iMac，且无 0.3s 轮询延迟。
    /// 隐身模式（isPaused）下尊重用户意愿不入史。
    func performUserCopy(_ write: () -> Void) {
        let pasteboard = NSPasteboard.general
        bypassCounts.insert(pasteboard.changeCount + 1)
        write()
        guard !isPaused else { return }
        workQueue.async { [weak self] in
            guard let self, let draft = Self.readDraft(from: pasteboard) else { return }
            _ = self.store.insert(draft, sourceApp: Bundle.main.bundleIdentifier)
            let total = self.store.totalCount()
            Task { @MainActor in
                self.capturedCount = total
            }
        }
    }

    // MARK: - 轮询

    private func poll() {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        // 旁路：程序化写入不入史
        if bypassCounts.contains(count) {
            bypassCounts.remove(count)
            return
        }
        guard !isPaused else { return }

        // 密码管理器等标记的敏感内容
        if pasteboard.types?.contains(Self.concealedType) == true { return }

        // 来源 app 黑名单（bundleID）
        let sourceBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let sourceBundle, isBlacklisted(sourceBundle) { return }

        workQueue.async { [weak self] in
            guard let self, let draft = Self.readDraft(from: pasteboard) else { return }
            let (rowID, _) = self.store.insert(draft, sourceApp: sourceBundle)
            // 图片条目异步 OCR（识别文本进搜索索引）。同一张图再次入史是合并，
            // 已经识别过的不再跑——没文字的图识别完没有 ocr_text，靠 ocrAttempted 区分
            if draft.type == .image, rowID > 0,
               let item = self.store.item(id: rowID), !item.ocrAttempted {
                ClipboardOCRProcessor.shared.process(id: rowID, imagePath: item.imagePath)
            }
            let total = self.store.totalCount()
            Task { @MainActor in
                self.capturedCount = total
            }
        }
    }

    private func isBlacklisted(_ bundleID: String) -> Bool {
        let blacklist = UserDefaults.standard.stringArray(forKey: "clipboard.sourceBlacklist") ?? []
        return blacklist.contains(bundleID)
    }

    // MARK: - 类型识别（后台队列执行）

    /// 优先级：文件（单图片文件转图片）→ 图片 → URL → 颜色 → 文本（携带 RTF）
    static func readDraft(from pasteboard: NSPasteboard) -> ClipboardDraft? {
        // 1. 文件
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            // Finder 复制单个图片文件 → 视作图片（借鉴 Atoll）
            if urls.count == 1, isImageFile(urls[0]), let imageData = try? Data(contentsOf: urls[0]) {
                if let normalized = normalizedImageData(imageData) {
                    return ClipboardDraft(
                        type: .image,
                        text: urls[0].lastPathComponent,
                        imageData: normalized,
                        rtfData: nil,
                        contentHash: ContentHasher.hash(normalized),
                        sizeBytes: Int64(normalized.count)
                    )
                }
            }
            let paths = urls.map(\.path).joined(separator: "\n")
            return ClipboardDraft(
                type: .files,
                text: paths,
                imageData: nil,
                rtfData: nil,
                contentHash: ContentHasher.hash(string: "files:" + paths),
                sizeBytes: Int64(paths.utf8.count)
            )
        }

        // 2. 图片
        if let imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
           let normalized = normalizedImageData(imageData) {
            return ClipboardDraft(
                type: .image,
                text: "",
                imageData: normalized,
                rtfData: nil,
                contentHash: ContentHasher.hash(normalized),
                sizeBytes: Int64(normalized.count)
            )
        }

        // 3. URL（http/https）
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [URL],
           let url = urls.first,
           url.scheme == "http" || url.scheme == "https" {
            return ClipboardDraft(
                type: .url,
                text: url.absoluteString,
                imageData: nil,
                rtfData: nil,
                contentHash: ContentHasher.hash(string: "url:" + url.absoluteString),
                sizeBytes: Int64(url.absoluteString.utf8.count)
            )
        }

        // 4. 颜色
        if let colors = pasteboard.readObjects(forClasses: [NSColor.self], options: [:]) as? [NSColor],
           let color = colors.first {
            let hex = Self.hexString(from: color.usingColorSpace(.sRGB) ?? color)
            return ClipboardDraft(
                type: .color,
                text: hex,
                imageData: nil,
                rtfData: nil,
                contentHash: ContentHasher.hash(string: "color:" + hex),
                sizeBytes: Int64(hex.utf8.count)
            )
        }

        // 5. 文本（富文本同时携带 RTF 数据）
        if let text = pasteboard.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let rtfData = pasteboard.data(forType: .rtf)
            return ClipboardDraft(
                type: .text,
                text: text,
                imageData: nil,
                rtfData: rtfData,
                contentHash: ContentHasher.hash(string: "text:" + text),
                sizeBytes: Int64(text.utf8.count) + Int64(rtfData?.count ?? 0)
            )
        }

        return nil
    }

    /// 图片数据统一为 PNG（TIFF 等转换），同时限制尺寸避免超大图
    private static func normalizedImageData(_ data: Data) -> Data? {
        // 本身是 PNG 直接用
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return data
        }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return nil }
        return png
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "tiff", "tif", "bmp", "heic", "webp",
    ]

    private static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    private static func hexString(from color: NSColor) -> String {
        String(
            format: "#%02X%02X%02X",
            Int(round(color.redComponent * 255)),
            Int(round(color.greenComponent * 255)),
            Int(round(color.blueComponent * 255))
        )
    }
}
