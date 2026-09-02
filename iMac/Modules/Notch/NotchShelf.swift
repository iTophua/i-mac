import AppKit
import SwiftUI

/// Shelf 拖放暂存架（Atoll dynamicShelf 核心，轻量重写）：
/// 拖任何东西到刘海 → 暂存 → 点按取回（复制到剪贴板）/拖走。
@MainActor
final class NotchShelfModel: ObservableObject {
    static let shared = NotchShelfModel()

    struct ShelfItem: Identifiable, Equatable {
        let id = UUID()
        let name: String
        let text: String?
        let image: NSImage?
        let fileURLs: [URL]
        let addedAt: Date

        var symbol: String {
            if image != nil { return "photo" }
            if !fileURLs.isEmpty { return "doc.on.doc" }
            return "textformat"
        }
    }

    @Published private(set) var items: [ShelfItem] = []

    private init() {}

    // MARK: - 存取

    func add(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        items.insert(ShelfItem(name: String(text.prefix(30)), text: text, image: nil, fileURLs: [], addedAt: Date()), at: 0)
        trim()
    }

    func add(image: NSImage, name: String? = nil) {
        items.insert(
            ShelfItem(name: name ?? "图片", text: nil, image: image, fileURLs: [], addedAt: Date()),
            at: 0
        )
        trim()
    }

    func add(fileURLs: [URL]) {
        guard !fileURLs.isEmpty else { return }
        let name = fileURLs.count == 1
            ? fileURLs[0].lastPathComponent
            : "\(fileURLs.count) 个文件"
        items.insert(ShelfItem(name: name, text: nil, image: nil, fileURLs: fileURLs, addedAt: Date()), at: 0)
        trim()
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
    }

    func clear() {
        items.removeAll()
    }

    private func trim() {
        if items.count > 12 {
            items.removeLast(items.count - 12)
        }
    }

    // MARK: - 取回

    /// 取回到剪贴板
    func retrieve(_ item: ShelfItem) {
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if let image = item.image {
                pasteboard.writeObjects([image])
            } else if !item.fileURLs.isEmpty {
                pasteboard.writeObjects(item.fileURLs as [NSURL])
            } else if let text = item.text {
                pasteboard.setString(text, forType: .string)
            }
        }
        remove(item)
    }
}

/// Shelf tab：暂存项网格（点按取回/右键删除）
struct NotchShelfTab: View {
    @ObservedObject private var model = NotchShelfModel.shared

    var body: some View {
        VStack(spacing: DS.Space.s2) {
            HStack {
                Label("暂存架", systemImage: "tray.full")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                if !model.items.isEmpty {
                    Text("\(model.items.count) 项 · 点按取回")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))
                    Button {
                        model.clear()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            if model.items.isEmpty {
                VStack(spacing: DS.Space.s2) {
                    Image(systemName: "tray")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.35))
                    Text("拖放任何内容到刘海暂存")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.45))
                        Text("文本 / 图片 / 文件，随时取回")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.3))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.15), .white.opacity(0.05)],
                                startPoint: .top, endPoint: .bottom
                            ),
                            style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                        )
                )
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: DS.Space.s2), count: 4),
                    spacing: DS.Space.s2
                ) {
                    ForEach(model.items) { item in
                        shelfCell(item)
                    }
                }
            }
        }
    }

    private func shelfCell(_ item: NotchShelfModel.ShelfItem) -> some View {
        Button {
            model.retrieve(item)
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    if let image = item.image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(.white.opacity(0.07))
                            .frame(width: 64, height: 48)
                            .overlay {
                                Image(systemName: item.symbol)
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                    }
                }
                Text(item.name)
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .frame(maxWidth: 64)
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(.white.opacity(0.04))
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("取回（复制到剪贴板）") { model.retrieve(item) }
            Button("删除", role: .destructive) { model.remove(item) }
        }
    }
}
