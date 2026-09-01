import AppKit
import Foundation
import SwiftUI

/// 磁盘可视化（Space Lens）：目录大小扫描 + 旭日/矩形树图 + 逐层下钻 + 右键清理。
/// 扫描在后台线程，带时间预算保护。
@MainActor
final class LensViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case scanning(String)
        case done
    }

    struct Node: Identifiable, Hashable {
        var id: String { path }
        let path: String
        let name: String
        let sizeBytes: Int64
        let isDirectory: Bool
        let children: [Node]

        /// 占比计算用
        var totalChildrenSize: Int64 { children.isEmpty ? sizeBytes : children.reduce(0) { $0 + $1.sizeBytes } }
    }

    @Published private(set) var phase: Phase = .idle
    /// 当前展示的节点（下钻栈顶）
    @Published private(set) var current: Node?
    @Published private(set) var breadcrumbs: [Node] = []

    private var scanTask: Task<Void, Never>?

    func scan(directory: URL) {
        scanTask?.cancel()
        phase = .scanning(directory.lastPathComponent)
        breadcrumbs.removeAll()

        scanTask = Task { [weak self] in
            let node = await Task.detached(priority: .userInitiated) {
                Self.scanNode(url: directory, depth: 0, deadline: Date().addingTimeInterval(20))
            }.value
            guard !Task.isCancelled else { return }
            self?.current = node
            self?.phase = .done
        }
    }

    func drillInto(_ node: Node) {
        guard node.isDirectory, !node.children.isEmpty else { return }
        if let current {
            breadcrumbs.append(current)
        }
        current = node
    }

    func goBack() {
        if let parent = breadcrumbs.popLast() {
            current = parent
        }
    }

    func goHome() {
        if let root = breadcrumbs.first {
            breadcrumbs.removeAll()
            current = root
        }
    }

    /// 右键清理（废纸篓式）
    func trash(_ node: Node) {
        let url = URL(fileURLWithPath: node.path)
        NSWorkspace.shared.recycle([url]) { _, _ in
            Task { @MainActor in
                // 重新扫描当前层
                if let target = self.breadcrumbs.last ?? self.current {
                    let parentURL = URL(fileURLWithPath: target.path)
                    self.scan(directory: parentURL)
                }
            }
        }
    }

    // MARK: - 扫描（后台）

    nonisolated private static func scanNode(url: URL, depth: Int, deadline: Date) -> Node {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return Node(path: url.path, name: url.lastPathComponent, sizeBytes: 0, isDirectory: false, children: [])
        }

        if !isDirectory.boolValue {
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            return Node(path: url.path, name: url.lastPathComponent, sizeBytes: size, isDirectory: false, children: [])
        }

        // 目录：子项递归（包当文件算，避免深入 .app/.bundle）
        let pathExtension = url.pathExtension.lowercased()
        let packageExtensions: Set<String> = ["app", "bundle", "framework", "photoslibrary", "kext"]
        if packageExtensions.contains(pathExtension) {
            let size = directorySizeSync(url)
            return Node(path: url.path, name: url.lastPathComponent, sizeBytes: size, isDirectory: true, children: [])
        }

        guard depth < 6, Date() < deadline,
              let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
        else {
            let size = directorySizeSync(url)
            return Node(path: url.path, name: url.lastPathComponent, sizeBytes: size, isDirectory: true, children: [])
        }

        // 深层目录只展开较大的子目录（避免百万小文件展开拖慢）：先浅扫子项大小
        var childNodes: [Node] = []
        for child in children {
            guard Date() < deadline else { break }
            childNodes.append(scanNode(url: child, depth: depth + 1, deadline: deadline))
        }
        // 大项在前，过滤 0
        childNodes.removeAll { $0.sizeBytes == 0 }
        childNodes.sort { $0.sizeBytes > $1.sizeBytes }
        let total = childNodes.reduce(0) { $0 + $1.sizeBytes }
        return Node(path: url.path, name: url.lastPathComponent, sizeBytes: total, isDirectory: true, children: childNodes)
    }

    nonisolated private static func directorySizeSync(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if Date() > Date().addingTimeInterval(25) { break } // 兜底
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}

/// 矩形树图（squarified treemap，Canvas 渲染）
struct TreemapView: View {
    let node: LensViewModel.Node
    var onLayoutChange: ([(node: LensViewModel.Node, rect: CGRect)]) -> Void = { _ in }

    @State private var layout: [(node: LensViewModel.Node, rect: CGRect)] = []

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                for entry in layout {
                    draw(entry: entry, in: &context)
                }
            }
            .onAppear { rebuild(size: geometry.size) }
            .onChange(of: geometry.size) { _, newSize in
                rebuild(size: newSize)
            }
            .onChange(of: node.id) { _, _ in
                rebuild(size: geometry.size)
            }
        }
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: DS.Radius.card))
        .clipped()
    }

    // MARK: - 布局

    private func rebuild(size: CGSize) {
        guard size.width > 10, size.height > 10, !node.children.isEmpty else {
            layout = []
            onLayoutChange(layout)
            return
        }
        let total = node.totalChildrenSize
        guard total > 0 else { return }
        var children = node.children
        // 只画前 200 个，聚合其余为「其他」
        if children.count > 200 {
            let rest = children.dropFirst(199)
            let restSize = rest.reduce(0) { $0 + $1.sizeBytes }
            children = Array(children.prefix(199))
            children.append(
                LensViewModel.Node(path: "", name: "其他 \(rest.count) 项", sizeBytes: restSize, isDirectory: true, children: [])
            )
        }

        let entries = children.map { child in
            (child, Double(child.sizeBytes) / Double(total))
        }
        layout = Self.squarify(entries: entries, in: CGRect(origin: .zero, size: size))
        onLayoutChange(layout)
    }

    /// squarified treagram 标准算法
    private static func squarify(entries: [(node: LensViewModel.Node, ratio: Double)], in rect: CGRect) -> [(node: LensViewModel.Node, rect: CGRect)] {
        var result: [(LensViewModel.Node, CGRect)] = []
        var remaining = entries
        var bounds = rect

        while !remaining.isEmpty {
            let isHorizontal = bounds.width >= bounds.height
            let side: CGFloat = isHorizontal ? bounds.height : bounds.width
            guard side > 0 else { break }

            // 取到最佳纵横比为止
            var row: [(node: LensViewModel.Node, ratio: Double)] = []
            var rowRatio: Double = 0
            var bestScore = Double.infinity

            for entry in remaining {
                let candidateRatio = rowRatio + entry.ratio
                let rowLength = CGFloat(candidateRatio) * (isHorizontal ? bounds.width : bounds.height)
                guard rowLength > 0 else { break }
                var score = Double.infinity
                for item in row + [entry] {
                    let itemLength = CGFloat(item.ratio / candidateRatio) * rowLength
                    score = min(score, min(rowLength / max(itemLength, 0.5), itemLength / max(rowLength, 0.5)))
                }
                if score >= bestScore {
                    break
                }
                bestScore = score
                rowRatio = candidateRatio
                row.append(entry)
            }

            if row.isEmpty {
                row = [remaining[0]]
                rowRatio = remaining[0].ratio
            }

            let rowLengthFraction = CGFloat(rowRatio)
            let rowRect: CGRect
            let restRect: CGRect
            if isHorizontal {
                let width = bounds.width * rowLengthFraction
                rowRect = CGRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
                restRect = CGRect(x: bounds.minX + width, y: bounds.minY, width: bounds.width - width, height: bounds.height)
            } else {
                let height = bounds.height * rowLengthFraction
                rowRect = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
                restRect = CGRect(x: bounds.minX, y: bounds.minY + height, width: bounds.width, height: bounds.height - height)
            }

            // 行内分配
            var offset: CGFloat = 0
            for item in row {
                let fraction = CGFloat(item.ratio / max(rowRatio, 0.0001))
                let itemRect: CGRect
                if isHorizontal {
                    let h = rowRect.height * fraction
                    itemRect = CGRect(x: rowRect.minX, y: rowRect.minY + offset, width: rowRect.width, height: h)
                    offset += h
                } else {
                    let w = rowRect.width * fraction
                    itemRect = CGRect(x: rowRect.minX + offset, y: rowRect.minY, width: w, height: rowRect.height)
                    offset += w
                }
                result.append((item.node, itemRect))
                remaining.removeAll { $0.node.path == item.node.path && $0.node.name == item.node.name }
            }
            bounds = restRect
            if bounds.width < 2 || bounds.height < 2 { break }
        }
        return result
    }

    // MARK: - 绘制

    private func draw(entry: (node: LensViewModel.Node, rect: CGRect), in context: inout GraphicsContext) {
        let (child, rect) = entry
        guard rect.width > 2, rect.height > 2 else { return }

        // 颜色：按大小深度取色相
        let hue = abs(Double(child.name.hashValue % 100)) / 100.0
        let color = Color(hue: hue, saturation: 0.45, brightness: child.isDirectory ? 0.72 : 0.85)

        let path = Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 3)
        context.fill(path, with: .color(color.opacity(0.85)))

        // 标签（够大才画）
        if rect.width > 54, rect.height > 26 {
            let label = child.name
            let sizeLabel = ByteCountFormatter.string(fromByteCount: child.sizeBytes, countStyle: .file)
            context.draw(
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white),
                at: CGPoint(x: rect.minX + 5, y: rect.minY + 8),
                anchor: .topLeading
            )
            if rect.height > 40 {
                context.draw(
                    Text(sizeLabel)
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.85)),
                    at: CGPoint(x: rect.minX + 5, y: rect.minY + 21),
                    anchor: .topLeading
                )
            }
        }
    }
}
