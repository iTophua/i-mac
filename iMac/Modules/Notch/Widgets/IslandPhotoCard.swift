import AppKit
import Defaults
import ImageIO
import SwiftUI

// 照片小组件的偏好键（键名一律不带点）
extension Defaults.Keys {
    /// 轮播哪里的照片（用户选的文件夹路径；空串 = 还没选）
    static let islandPhotoFolderPath = Key<String>("islandPhotoFolderPath", default: "")
    /// 照片卡片的样式（圆角 / 拍立得 / 胶片 / 明信片）
    static let islandPhotoStyle = Key<IslandPhotoStyle>("islandPhotoStyle", default: .rounded)
}

/// 照片卡的样式（对标 NookX 照片卡的样式库；画框是自己画的）
enum IslandPhotoStyle: String, CaseIterable, Defaults.Serializable, Identifiable {
    case rounded
    case polaroid
    case film
    case postcard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rounded: return "圆角"
        case .polaroid: return "拍立得"
        case .film: return "胶片"
        case .postcard: return "明信片"
        }
    }
}

// MARK: - 照片卡片

/// 主页上的「照片」小组件（对标 NookX 的照片卡）：轮播一个文件夹（含子文件夹）里的照片，新的在前。
/// 还没选文件夹时显示提示和「选择文件夹…」；卡片上点右键也能换文件夹 / 下一张 / 清除。
/// 卡片只在岛展开时每 8 秒换一张，收起就停。
struct IslandPhotoCard: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var store = IslandPhotoStore.shared
    @Default(.islandPhotoStyle) private var photoStyle

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { store.setActive(vm.notchState == .open) }
            .onDisappear { store.setActive(false) }
            .onChange(of: vm.notchState) { _, state in store.setActive(state == .open) }
            .contextMenu {
                Button("选择文件夹…") { store.chooseFolder() }
                if !store.photos.isEmpty {
                    Button("下一张") { store.next() }
                    Divider()
                    Button("清除照片") { store.clear() }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let image = store.currentImage {
            styledPhoto(image)
                .help("右键可以换文件夹、下一张或清除")
        } else if store.isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            placeholder
        }
    }

    // MARK: 照片样式

    @ViewBuilder
    private func styledPhoto(_ image: NSImage) -> some View {
        switch photoStyle {
        case .rounded:
            photoBody(image, cornerRadius: 12)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.5)
                )
        case .polaroid:
            VStack(spacing: 0) {
                photoBody(image, cornerRadius: 2)
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .padding(.horizontal, 4)
            .padding(.bottom, 12)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.white.opacity(0.94)))
        case .film:
            VStack(spacing: 2) {
                filmPerforations
                photoBody(image, cornerRadius: 1)
                filmPerforations
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.black.opacity(0.94)))
        case .postcard:
            photoBody(image, cornerRadius: 1)
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(islandHex: 0xF4EFE4)))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .stroke(Color.black.opacity(0.14), lineWidth: 0.5)
                )
        }
    }

    private func photoBody(_ image: NSImage, cornerRadius: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if store.photos.count > 1 {
                Text("\(store.currentIndex + 1)/\(store.photos.count)")
                    .font(.system(size: 8, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(4)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var filmPerforations: some View {
        HStack(spacing: 0) {
            ForEach(0..<12, id: \.self) { index in
                RoundedRectangle(cornerRadius: 0.8, style: .continuous)
                    .fill(Color.white.opacity(0.5))
                    .frame(width: 4, height: 2.2)
                if index < 11 { Spacer(minLength: 2) }
            }
        }
    }

    private var placeholder: some View {
        let copy = Self.placeholderCopy(loadError: store.loadError, currentFailed: store.currentFailed)
        return VStack(spacing: 4) {
            Image(systemName: copy.icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
            Text(copy.title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle = copy.subtitle {
                Text(subtitle)
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.38))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            Button {
                store.chooseFolder()
            } label: {
                Text("选择文件夹…")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("选一个有照片的文件夹")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .padding(.horizontal, 2)
    }

    static func placeholderCopy(loadError: String?, currentFailed: Bool) -> (icon: String, title: String, subtitle: String?) {
        if let loadError {
            return ("exclamationmark.triangle", loadError, "点下面重新选一个文件夹")
        }
        if currentFailed {
            return ("exclamationmark.triangle", "文件夹里的照片都无法读取", "换一个文件夹试试")
        }
        return ("photo.on.rectangle", "尚未添加照片", "轮播这个文件夹及子文件夹里的照片")
    }
}

// MARK: - 读写与轮播

/// 照片文件夹、照片清单和轮播位置。扫描文件夹和做缩略图都在后台线程，结果回主线程。
@MainActor
final class IslandPhotoStore: ObservableObject {
    static let shared = IslandPhotoStore()

    @Published private(set) var photos: [URL] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var currentImage: NSImage?
    @Published private(set) var currentFailed = false
    @Published private(set) var isLoading = false
    @Published private(set) var loadError: String?

    private var timer: Timer?
    private var active = false
    private var loadTask: Task<Void, Never>?
    private var imageTask: Task<Void, Never>?
    private let cache = NSCache<NSURL, NSImage>()

    private nonisolated static let extensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp",
    ]
    private nonisolated static let maxPhotos = 300

    private init() {
        cache.countLimit = 12
        let path = Defaults[.islandPhotoFolderPath]
        if !path.isEmpty {
            loadFolder(path)
        }
    }

    /// 岛展开时才轮播（每 8 秒下一张），收起就停
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        if active {
            startTimer()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    func next() {
        advance()
    }

    func chooseFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "选择照片文件夹"
        panel.message = "轮播这个文件夹及其子文件夹里的全部照片，新的在前。"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Defaults[.islandPhotoFolderPath] = url.path
        loadFolder(url.path)
    }

    func clear() {
        Defaults[.islandPhotoFolderPath] = ""
        loadTask?.cancel()
        imageTask?.cancel()
        photos = []
        currentIndex = 0
        currentImage = nil
        currentFailed = false
        loadError = nil
        isLoading = false
        cache.removeAllObjects()
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func advance() {
        guard photos.count > 1 else { return }
        currentIndex = (currentIndex + 1) % photos.count
        show(index: currentIndex)
    }

    private func loadFolder(_ path: String) {
        loadTask?.cancel()
        imageTask?.cancel()
        isLoading = true
        loadError = nil
        currentFailed = false
        currentImage = nil
        photos = []
        currentIndex = 0
        loadTask = Task { [weak self] in
            let outcome = await Self.scan(path: path)
            guard !Task.isCancelled, let self else { return }
            self.isLoading = false
            switch outcome {
            case .failure:
                self.photos = []
                self.loadError = "无法访问照片文件夹，请重新选择"
            case .success(let urls):
                self.photos = urls
                self.currentIndex = 0
                self.cache.removeAllObjects()
                if urls.isEmpty {
                    self.loadError = "文件夹里没有照片"
                } else {
                    self.show(index: 0)
                }
            }
        }
    }

    private func show(index: Int) {
        guard photos.indices.contains(index) else { return }
        let url = photos[index]
        currentFailed = false
        if let cached = cache.object(forKey: url as NSURL) {
            currentImage = cached
            return
        }
        imageTask?.cancel()
        imageTask = Task { [weak self] in
            // 后台只负责解出 CGImage；NSImage 在主线程包一层再交给 SwiftUI
            let cgImage = await Task.detached(priority: .utility) {
                Self.thumbnail(for: url)
            }.value
            guard !Task.isCancelled, let self else { return }
            if let cgImage {
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                self.cache.setObject(image, forKey: url as NSURL)
                self.currentImage = image
                self.currentFailed = false
            } else {
                self.currentImage = nil
                self.currentFailed = true
            }
        }
    }

    private enum ScanOutcome: Sendable {
        case success([URL])
        case failure
    }

    private nonisolated static func scan(path: String) async -> ScanOutcome {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue,
                  fm.isReadableFile(atPath: path) else { return .failure }
            let root = URL(fileURLWithPath: path, isDirectory: true)
            let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
            guard let enumerator = fm.enumerator(
                at: root, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { return .failure }
            var found: [(url: URL, date: Date)] = []
            while let item = enumerator.nextObject() {
                guard let url = item as? URL,
                      extensions.contains(url.pathExtension.lowercased()) else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                found.append((url, values.contentModificationDate ?? .distantPast))
            }
            found.sort { $0.date > $1.date }
            return .success(found.prefix(maxPhotos).map(\.url))
        }.value
    }

    /// 只解一张最大边 480 的缩略图（卡片内容区才 86 高，别把原图整张解进内存）
    private nonisolated static func thumbnail(for url: URL) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
