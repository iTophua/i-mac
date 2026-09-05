import AppKit
import SwiftUI

/// 截图历史面板：网格缩略图 + 大图预览 + 复制/贴图/保存/删除。
@MainActor
final class ShotHistoryPanelController {
    static let shared = ShotHistoryPanelController()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "截图历史"
        window.minSize = NSSize(width: 560, height: 380)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShotHistoryView(onClose: { [weak window] in
            window?.orderOut(nil)
        }))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}

/// 历史视图：左列表 + 右预览
struct ShotHistoryView: View {
    var onClose: (() -> Void)?

    @ObservedObject private var store = ShotHistoryStore.shared
    @State private var selected: ShotHistoryStore.Item?
    @State private var previewImage: NSImage?
    @State private var confirmClear = false

    private let columns = [
        GridItem(.adaptive(minimum: 132), spacing: DS.Space.s2)
    ]

    var body: some View {
        HStack(spacing: 0) {
            listPane
                .frame(width: 300)

            Divider()

            previewPane
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if selected == nil {
                selected = store.items.first
            }
            loadPreview()
        }
        .onChange(of: selected) { _, _ in
            loadPreview()
        }
        .alert("清空全部截图历史？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) {
                store.clearAll()
                selected = nil
                previewImage = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除 \(store.items.count) 张截图记录，已保存到其他位置的文件不受影响。")
        }
    }

    // MARK: - 列表

    private var listPane: some View {
        VStack(spacing: 0) {
            if store.items.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: DS.Space.s2) {
                        ForEach(store.items) { item in
                            thumbnailCell(item)
                        }
                    }
                    .padding(DS.Space.s3)
                }
            }

            Divider()

            HStack {
                Text("\(store.items.count) 张 · 上限 \(ShotHistoryStore.limit)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清空") {
                    confirmClear = true
                }
                .disabled(store.items.isEmpty)
                Button("关闭") { onClose?() }
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
        }
    }

    private var emptyState: some View {
        VStack(spacing: DS.Space.s2) {
            Spacer()
            Image(systemName: "camera.on.rectangle")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("还没有截图记录")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("截图后复制、保存或贴图时会自动存入历史")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func thumbnailCell(_ item: ShotHistoryStore.Item) -> some View {
        VStack(spacing: 4) {
            ThumbnailImage(item: item)
                .aspectRatio(4 / 3, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(
                            selected?.id == item.id ? Color.accentColor : DS.hairline,
                            lineWidth: selected?.id == item.id ? 2 : 1
                        )
                }
            Text(Self.dateFormatter.string(from: item.date))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            pin(item)
        }
        .onTapGesture {
            selected = item
        }
        .contextMenu {
            Button("复制") { copyItem(item) }
            Button("贴图") { pin(item) }
            Button("保存…") { save(item) }
            Divider()
            Button("删除", role: .destructive) {
                if selected?.id == item.id {
                    selected = nil
                }
                store.remove(item)
            }
        }
    }

    // MARK: - 预览

    private var previewPane: some View {
        VStack(spacing: 0) {
            if let previewImage {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: previewImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(DS.Space.s3)
                }
            } else {
                VStack {
                    Spacer()
                    Image(systemName: "photo")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text("选择左侧截图查看")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }

            Divider()

            HStack(spacing: DS.Space.s2) {
                if let item = selected {
                    Text("\(item.pixelWidth) × \(item.pixelHeight)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("复制") { copyItem(selected) }.disabled(selected == nil)
                Button("贴图") { pin(selected) }.disabled(selected == nil)
                Button("保存…") { save(selected) }.disabled(selected == nil)
                Button("删除", role: .destructive) {
                    guard let item = selected else { return }
                    store.remove(item)
                    selected = store.items.first
                }
                .disabled(selected == nil)
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.vertical, DS.Space.s2)
        }
    }

    private func loadPreview() {
        guard let selected else {
            previewImage = nil
            return
        }
        previewImage = store.image(for: selected)
    }

    // MARK: - 操作

    private func copyItem(_ item: ShotHistoryStore.Item?) {
        guard let item, let image = store.image(for: item) else { return }
        ClipboardMonitor.shared.performProgrammaticWrite {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([image])
        }
    }

    private func pin(_ item: ShotHistoryStore.Item?) {
        guard let item, let image = store.image(for: item) else { return }
        // 历史存的是原始像素（Retina 2x），按屏幕 scale 折算成逻辑尺寸 1:1 贴图
        let scale = max(1, NSScreen.main?.backingScaleFactor ?? 2)
        let pointSize = CGSize(
            width: CGFloat(item.pixelWidth) / scale,
            height: CGFloat(item.pixelHeight) / scale
        )
        PinWindowManager.shared.pin(image: image, preferredSize: pointSize)
    }

    private func save(_ item: ShotHistoryStore.Item?) {
        guard let item else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "截图 \(Self.fileFormatter.string(from: item.date)).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? FileManager.default.copyItem(at: item.fileURL, to: url)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private static let fileFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter
    }()
}

/// 缩略图单元格（NSImage 懒加载，网格滚动时按需解码）
private struct ThumbnailImage: View {
    let item: ShotHistoryStore.Item
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Rectangle()
                    .fill(Color.primary.opacity(0.05))
            }
        }
        .task {
            image = ShotHistoryStore.shared.thumbnail(for: item)
        }
    }
}
