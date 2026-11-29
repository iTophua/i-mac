import AppKit
import SwiftUI

/// 重复文件面板（清理中心主题专用）：三级哈希找内容完全相同的文件，
/// 每组默认保留最新一份、勾选其余进废纸篓。
struct DuplicatesPane: View {
    let accentTop: Color
    let accentBottom: Color

    @StateObject private var finder = DuplicateFinder()
    @State private var expandedGroups: Set<UUID> = []
    @State private var selectedPaths: Set<String> = []
    @State private var isCleaning = false
    @State private var showConfirm = false
    @State private var feedback: String?
    /// 扫描配置（目录 + 最小大小），持久化；变更后缓存自动失效
    @State private var config: DuplicateScanConfig

    init(accentTop: Color, accentBottom: Color) {
        self.accentTop = accentTop
        self.accentBottom = accentBottom
        if let data = UserDefaults.standard.data(forKey: "clean.duplicates.config"),
           let saved = try? JSONDecoder().decode(DuplicateScanConfig.self, from: data) {
            _config = State(initialValue: saved)
        } else {
            _config = State(initialValue: DuplicateScanConfig.default)
        }
    }

    private let textSub = Color.white.opacity(0.6)

    private var selectedWastedBytes: Int64 {
        var total: Int64 = 0
        for group in finder.groups {
            let selected = group.files.filter { selectedPaths.contains($0.path) }
            // 一组里勾掉的每份都释放一份（保留份数不小于 1 的前提下）
            let kept = group.files.count - selected.count
            if kept >= 1 {
                total += Int64(selected.count) * group.sizeBytes
            } else {
                total += Int64(selected.count - 1) * group.sizeBytes // 全勾也按留一份计
            }
        }
        return total
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                header
                content
            }
            bottomButton
        }
        .confirmationDialog("清理重复文件", isPresented: $showConfirm) {
            Button("移入废纸篓（\(selectedPaths.count) 份）", role: .destructive) {
                cleanSelected()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("共 \(ByteCountFormatter.string(fromByteCount: selectedWastedBytes, countStyle: .file))，均先移入废纸篓，可随时找回。每组至少保留一份。")
        }
        .onChange(of: finder.phase) { _, new in
            guard case .done = new else { return }
            // 默认勾选每组除最新一份外的全部
            selectedPaths = Set(finder.groups.flatMap { $0.files.dropFirst().map(\.path) })
            expandedGroups = Set(finder.groups.prefix(3).map(\.id))
        }
        .onChange(of: config) { _, _ in
            // 配置变更：持久化并让缓存结果失效（恢复 idle 由用户重新扫描）
            if let data = try? JSONEncoder().encode(config) {
                UserDefaults.standard.set(data, forKey: "clean.duplicates.config")
            }
            selectedPaths = []
            expandedGroups = []
            feedback = nil
            if finder.phase != .idle, !finder.restoreIfAvailable(config: config) {
                finder.reset()
            }
        }
        .task {
            // 打开页面：有效缓存直接显示上次结果（不自动重扫）
            finder.restoreIfAvailable(config: config)
        }
    }

    /// 扫描范围与最小文件大小配置（扫描起始页）
    private static let minSizeOptions: [Int64] = [
        1_048_576, 10_485_760, 104_857_600, // 1MB / 10MB / 100MB
    ]

    private var scanConfigControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("目录")
                    .font(.system(size: 12))
                    .foregroundStyle(textSub)
                ForEach(DuplicateScanConfig.availableRoots, id: \.self) { root in
                    let display = Self.rootDisplayName(root)
                    let isActive = config.roots.contains(root)
                    Button {
                        config.roots = isActive
                            ? config.roots.filter { $0 != root }
                            : (DuplicateScanConfig.availableRoots.filter { config.roots.contains($0) || $0 == root })
                    } label: {
                        Text(display)
                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(isActive ? accentTop.opacity(0.65) : Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    // 最后一个目录不许取消：全不选时扫描会悄悄退回默认四目录，
                    // 界面上却显示「什么都没选」
                    .disabled(isActive && config.roots.count == 1)
                    .opacity(isActive && config.roots.count == 1 ? 0.6 : 1)
                    .accessibilityAddTraits(isActive ? .isSelected : AccessibilityTraits())
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Text("大于")
                    .font(.system(size: 12))
                    .foregroundStyle(textSub)
                ForEach(Self.minSizeOptions, id: \.self) { size in
                    let isActive = config.minSize == size
                    Button {
                        config.minSize = size
                    } label: {
                        Text(Self.minSizeLabel(size))
                            .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(isActive ? accentTop.opacity(0.65) : Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 8)
    }

    static func rootDisplayName(_ root: String) -> String {
        switch root {
        case "Downloads": return "下载"
        case "Documents": return "文稿"
        case "Desktop": return "桌面"
        case "Movies": return "影片"
        case "Pictures": return "图片"
        default: return root
        }
    }

    static func minSizeLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [accentTop, accentBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: accentTop.opacity(0.5), radius: 12, y: 3)
                    .accessibilityHidden(true)
                Text("重复文件")
                    .font(.system(size: 34, weight: .bold))
            }
            Text("在下载、文稿、桌面、影片等目录中查找内容完全相同的文件（逐字节校验），每组默认保留最新一份，其余可回收。")
                .font(.system(size: 14))
                .foregroundStyle(textSub)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch finder.phase {
        case .idle:
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.3))
                    .accessibilityHidden(true)
                Text("查找内容重复的文件")
                    .font(.system(size: 17, weight: .semibold))
                Text("大文件散落多份是磁盘空间的隐形杀手——安装包、视频、备份")
                    .font(.system(size: 13))
                    .foregroundStyle(textSub)
                scanConfigControls
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .scanning:
            VStack(spacing: 14) {
                Spacer()
                ProgressView().controlSize(.large).tint(.white)
                if case .scanning(let step) = finder.phase {
                    Text(step).font(.system(size: 14)).foregroundStyle(textSub)
                }
                if finder.wastedBytes > 0 {
                    Text("已确认可释放 \(ByteCountFormatter.string(fromByteCount: finder.wastedBytes, countStyle: .file))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .done:
            if finder.groups.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: finder.timedOut ? "clock.badge.exclamationmark" : "checkmark.seal.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(finder.timedOut ? .orange : Color.green.opacity(0.85))
                        .accessibilityHidden(true)
                    Text(finder.timedOut ? "目录太大，未在时限内扫完" : "没有发现重复文件")
                        .font(.system(size: 17, weight: .semibold))
                    Text(finder.timedOut
                        ? "已扫部分没有发现重复；可清理下载/文稿等大目录后重试"
                        : "内容完全相同的文件才会被认定，误报率为零")
                        .font(.system(size: 13))
                        .foregroundStyle(textSub)
                    Button("重新扫描") { finder.startScan(config: config) }
                        .font(.system(size: 13))
                        .buttonStyle(.link)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("\(finder.groups.count) 组重复 · 可释放 \(ByteCountFormatter.string(fromByteCount: finder.wastedBytes, countStyle: .file))")
                                .font(.system(size: 13, weight: .semibold))
                            if let scannedAt = finder.scannedAt {
                                Text("· 上次扫描 \(ScanAgeText.since(scannedAt))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(textSub)
                            }
                            Spacer()
                            Button("重新扫描") { finder.startScan(config: config) }
                                .font(.system(size: 12))
                                .buttonStyle(.link)
                        }
                        .padding(.horizontal, 4)

                        if finder.timedOut {
                            Label("目录较大未全部扫完，以上为部分结果", systemImage: "clock.badge.exclamationmark")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 4)
                                .padding(.bottom, 2)
                        }

                        ForEach(finder.groups) { group in
                            groupCard(group)
                        }

                        if let feedback {
                            Label(feedback, systemImage: "checkmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 4)
                        }
                    }
                    .padding(12)
                    .padding(.bottom, 120)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
            }
        }
    }

    private func groupCard(_ group: DuplicateGroup) -> some View {
        let expanded = expandedGroups.contains(group.id)
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded { expandedGroups.remove(group.id) } else { expandedGroups.insert(group.id) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "doc.on.doc.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 8).fill(accentTop.opacity(0.85)))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(group.files.count) 份 × \(ByteCountFormatter.string(fromByteCount: group.sizeBytes, countStyle: .file))")
                            .font(.system(size: 13, weight: .semibold))
                        Text("内容完全相同 · 按修改时间保留最新")
                            .font(.system(size: 11))
                            .foregroundStyle(textSub)
                    }
                    Spacer()
                    Text("可释放 \(ByteCountFormatter.string(fromByteCount: group.wastedBytes, countStyle: .file))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(textSub)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("重复组，\(group.files.count) 份，每组 \(ByteCountFormatter.string(fromByteCount: group.sizeBytes, countStyle: .file))")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(spacing: 0) {
                    ForEach(group.files) { file in
                        fileRow(file, group: group)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func fileRow(_ file: DuplicateFile, group: DuplicateGroup) -> some View {
        let isSelected = selectedPaths.contains(file.path)
        return HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isSelected {
                        selectedPaths.remove(file.path)
                    } else {
                        selectedPaths.insert(file.path)
                    }
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? accentTop : .white.opacity(0.35))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除重复文件 \(file.path)")
            .accessibilityValue(isSelected ? "已勾选" : "未勾选")
            Text(file.path)
                .font(.system(size: 11).monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(textSub)
            Spacer()
            Text(Self.dateText(file.modifiedAt))
                .font(.system(size: 11))
                .foregroundStyle(textSub)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.07) : Color.clear)
        )
    }

    // MARK: 底部大圆钮

    private var canAct: Bool {
        switch finder.phase {
        case .idle: return true
        case .scanning: return true // 扫描中圆钮是「取消」——原来这里给的是 false，按钮画着取消却按不动
        case .done: return !selectedPaths.isEmpty && !isCleaning
        }
    }

    private var bottomButton: some View {
        Button {
            switch finder.phase {
            case .idle: finder.startScan(config: config)
            case .scanning: finder.reset()
            case .done:
                if selectedPaths.isEmpty {
                    finder.startScan(config: config)
                } else {
                    showConfirm = true
                }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: canAct ? [accentTop, accentBottom] : [Color.white.opacity(0.14), Color.white.opacity(0.10)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                Circle()
                    .strokeBorder(Color.white.opacity(canAct ? 0.5 : 0.2), lineWidth: 2)
                VStack(spacing: 2) {
                    if isCleaning {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("清理中").font(.system(size: 11)).opacity(0.85)
                    } else {
                        Image(systemName: buttonIcon)
                            .font(.system(size: 17, weight: .semibold))
                        Text(buttonTitle)
                            .font(.system(size: 13, weight: .bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                    }
                }
                .foregroundStyle(.white)
            }
            .frame(width: 92, height: 92)
            .shadow(color: canAct ? accentTop.opacity(0.6) : .clear, radius: 20, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!canAct)
        .opacity(canAct ? 1 : 0.5)
        .dsAnimate(.easeInOut(duration: 0.2), value: canAct)
        .accessibilityLabel(accessibilityText)
        .padding(.bottom, 26)
    }

    private var buttonIcon: String {
        switch finder.phase {
        case .idle: return "magnifyingglass"
        case .scanning: return "xmark"
        case .done: return selectedPaths.isEmpty ? "arrow.counterclockwise" : "trash.fill"
        }
    }

    private var buttonTitle: String {
        switch finder.phase {
        case .idle: return "扫描"
        case .scanning: return "取消"
        case .done: return selectedPaths.isEmpty ? "重扫" : "清理 \(selectedPaths.count)"
        }
    }

    private var accessibilityText: String {
        switch finder.phase {
        case .idle: return "开始扫描重复文件"
        case .scanning: return "正在扫描"
        case .done: return selectedPaths.isEmpty ? "重新扫描" : "清理所选 \(selectedPaths.count) 份重复文件"
        }
    }

    // MARK: 数据

    private func cleanSelected() {
        isCleaning = true
        feedback = nil
        // 每组至少保留最新一份：整组全勾时自动豁免最新文件
        var effective: Set<String> = []
        for group in finder.groups {
            let selected = group.files.filter { selectedPaths.contains($0.path) }.map(\.path)
            if group.files.count - selected.count >= 1 {
                effective.formUnion(selected)
            } else {
                // files 按新→旧排序，dropFirst 豁免最新一份
                effective.formUnion(selected.dropFirst())
            }
        }
        selectedPaths = effective
        let paths = Array(effective)
        guard !paths.isEmpty else {
            isCleaning = false
            return
        }
        Task {
            let failed = await CleanExecutor.recyclePaths(paths)
            await MainActor.run {
                isCleaning = false
                let cleaned = paths.filter { !failed.contains($0) }
                var sizeByPath: [String: Int64] = [:]
                for group in finder.groups {
                    for file in group.files { sizeByPath[file.path] = file.sizeBytes }
                }
                let freed = cleaned.reduce(Int64(0)) { $0 + (sizeByPath[$1] ?? 0) }
                selectedPaths.subtract(cleaned)
                feedback = cleaned.isEmpty
                    ? "清理失败（文件可能被占用）"
                    : "已清理 \(cleaned.count) 份，释放 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))"
                finder.applyCleanup(removedPaths: Set(cleaned))
            }
        }
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd"
        return formatter.string(from: date)
    }
}
