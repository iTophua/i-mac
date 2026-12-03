import AppKit
import Foundation
import SwiftUI

// MARK: - 容量格式化（Formatter 复用）

/// 树图每个方块都要格式化一次容量，静态调用每次走一次 formatter 构造路径；
/// 这里复用同一个实例（ByteCount 格式化只在 SwiftUI 渲染线程上使用）
private enum LensFormat {
    static let fileBytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

private func formatLensBytes(_ bytes: Int64) -> String {
    LensFormat.fileBytes.string(fromByteCount: bytes)
}

/// 磁盘可视化（Space Lens）：目录大小扫描 + 矩形树图 + 逐层下钻 + 清理。
/// 清理入口只有工具栏按钮（选中方块后点「移到废纸篓」），树图上没有
/// contextMenu。扫描在后台线程，带时间预算保护。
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

    /// 单次扫描的时间预算（秒）。后台递归扫描与界面的「最多 N 秒」文案共用
    /// 这一个常量：之前目录兜底另写了一份 25 秒且恒不生效，界面却承诺 20 秒
    /// （磁盘可视化页的扫描提示文案直接引用它）
    static let scanTimeBudget: TimeInterval = 20

    @Published private(set) var phase: Phase = .idle
    /// 当前展示的节点（下钻栈顶）
    @Published private(set) var current: Node?
    @Published private(set) var breadcrumbs: [Node] = []

    private var scanTask: Task<Void, Never>?

    func scan(directory: URL) {
        scanTask?.cancel()
        phase = .scanning(directory.lastPathComponent)
        breadcrumbs.removeAll()
        #if DEBUG
        // 自检：把「开始扫描」记进 -clean.debugStateLog，验证这一页是进了才扫
        CleanModule.debugNote("[lens-debug] scan-start \(directory.path)")
        #endif
        // deadline 只算一次，沿整条递归链传下去（含目录大小兜底枚举）
        let deadline = Date().addingTimeInterval(Self.scanTimeBudget)

        scanTask = Task { [weak self] in
            let node = await Task.detached(priority: .userInitiated) {
                Self.scanNode(url: directory, depth: 0, deadline: deadline)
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

    /// 清理（废纸篓式）：入口是工具栏「移到废纸篓」按钮，树图上没有右键菜单。
    /// 聚合块「其他 N 项」没有路径：空串解析出来是进程的当前目录，
    /// 不拦的话「移到废纸篓」送走的是它
    func trash(_ node: Node) {
        guard !node.path.isEmpty else { return }
        let url = URL(fileURLWithPath: node.path)
        Task { @MainActor in
            _ = await TrashRecycler.recycle([url])
            // 重新扫描当前层
            if let target = self.breadcrumbs.last ?? self.current {
                let parentURL = URL(fileURLWithPath: target.path)
                self.scan(directory: parentURL)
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
            let size = directorySizeSync(url, deadline: deadline)
            return Node(path: url.path, name: url.lastPathComponent, sizeBytes: size, isDirectory: true, children: [])
        }

        guard depth < 6, Date() < deadline,
              let children = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
        else {
            let size = directorySizeSync(url, deadline: deadline)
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

    /// - Parameter deadline: 由 `scan(directory:)` 一次算好并沿递归链路传下来的
    ///   截止时刻。原实现在这里写 `Date() > Date().addingTimeInterval(25)`：
    ///   `Date()` 每次循环都重新求值，"现在"永远不可能大于"现在的 25 秒后"，
    ///   条件恒为 false，兜底从未生效——超大目录会一路枚举完，而界面还在显示
    ///   「最多 N 秒」。现在统一用调用方那一份 deadline
    nonisolated private static func directorySizeSync(_ url: URL, deadline: Date) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if Date() > deadline { break } // 兜底：与时间预算一致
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
        guard total > 0 else {
            // 下钻到子项合计为 0 的目录时必须清空：留着上一层的矩形，
            // hitTest 会继续命中那些已经不存在的方块
            layout = []
            onLayoutChange(layout)
            return
        }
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

        // 颜色：按名字哈希取色相（同一项色相稳定，深浅外观下都是同一个色）
        let hue = abs(Double(child.name.hashValue % 100)) / 100.0
        let saturation = 0.45
        let brightness = child.isDirectory ? 0.72 : 0.85
        let color = Color(hue: hue, saturation: saturation, brightness: brightness)

        let path = Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: 3)
        // 实色填充（原来 0.85 透明度）：浅色外观下块色会被背景冲淡，
        // 块上文字的对比度既算不准也压不住。实色后下面的自适应字色才成立
        context.fill(path, with: .color(color))

        // 标签（够大才画）
        if rect.width > 54, rect.height > 26 {
            // 字色按块的实际亮度自适应（深块白字 / 亮块深字）：固定白字在
            // 黄、青等亮色相上几乎不可读——HSB 同一 brightness 下不同色相的
            // 相对亮度能差好几倍
            let textColor = Self.labelColor(hue: hue, saturation: saturation, brightness: brightness)
            let label = child.name
            let sizeLabel = formatLensBytes(child.sizeBytes)
            context.draw(
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(textColor),
                at: CGPoint(x: rect.minX + 5, y: rect.minY + 8),
                anchor: .topLeading
            )
            if rect.height > 40 {
                context.draw(
                    Text(sizeLabel)
                        // 次行靠字号/字重区分，不再叠透明度：叠加会把它拉回
                        // 块色，小字对比度掉到 3:1 以下
                        .font(.system(size: 9))
                        .foregroundColor(textColor),
                    at: CGPoint(x: rect.minX + 5, y: rect.minY + 21),
                    anchor: .topLeading
                )
            }
        }
    }

    // MARK: - 对比度

    /// HSB → WCAG 相对亮度（sRGB 分量线性化后加权）
    private static func relativeLuminance(hue: Double, saturation: Double, brightness: Double) -> Double {
        let sector = (hue * 6).truncatingRemainder(dividingBy: 6)
        let index = Int(sector)
        let f = sector - Double(index)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        let rgb: (Double, Double, Double)
        switch index {
        case 0: rgb = (brightness, t, p)
        case 1: rgb = (q, brightness, p)
        case 2: rgb = (p, brightness, t)
        case 3: rgb = (p, q, brightness)
        case 4: rgb = (t, p, brightness)
        default: rgb = (brightness, p, q)
        }
        func linear(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    /// 方块上的字色。阈值 0.179 是黑白对比度相等的交点
    /// （(L+0.05)² = 1.05 × 0.05），取较优一侧后对比度不低于 4.5:1
    private static func labelColor(hue: Double, saturation: Double, brightness: Double) -> Color {
        relativeLuminance(hue: hue, saturation: saturation, brightness: brightness) > 0.179
            ? Color.black
            : Color.white
    }
}
