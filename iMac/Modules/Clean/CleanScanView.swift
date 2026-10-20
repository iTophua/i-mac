import AppKit
import SwiftUI

/// 清理中心窗口（CleanMyMac 主界面式）：
/// 深紫渐变全屏背景 + 左栏主菜单（智能扫描/垃圾清理/应用卸载）
/// + 主区内容 + 底部中央发光扫描圆钮。
struct CleanScanView: View {
    /// 窗口主菜单
    enum Page: String, CaseIterable, Identifiable {
        case smartScan = "智能扫描"
        case junkClean = "垃圾清理"
        case appUninstall = "应用卸载"

        var id: String { rawValue }

        var symbolName: String {
            switch self {
            case .smartScan: return "sparkles"
            case .junkClean: return "trash.circle.fill"
            case .appUninstall: return "arrow.down.app.fill"
            }
        }
    }

    var initialPage: Page = .smartScan

    @ObservedObject var scanner: CleanScanner
    @State private var selectedPage: Page = .smartScan
    @State private var selectedIDs: Set<UUID> = []
    @State private var expandedCategory: CleanCategory?
    @State private var showConfirm = false
    @State private var cleanResult: CleanResult?
    @State private var isCleaning = false

    init(scanner: CleanScanner, initialPage: Page = .smartScan) {
        self.scanner = scanner
        self.initialPage = initialPage
        _selectedPage = State(initialValue: initialPage)
    }

    // MARK: 主题（CleanMyMac 紫系）

    private enum CM {
        static let bgTop = Color(red: 0.55, green: 0.18, blue: 0.82)
        static let bgMid = Color(red: 0.34, green: 0.10, blue: 0.62)
        static let bgBottom = Color(red: 0.12, green: 0.03, blue: 0.24)
        static let textSub = Color.white.opacity(0.6)
        static let buttonTop = Color(red: 0.76, green: 0.23, blue: 1.0)
        static let buttonBottom = Color(red: 0.48, green: 0.18, blue: 0.97)
    }

    /// 当前页生效的扫描类别（智能扫描=全部；垃圾清理=固定三类）
    private var effectiveCategories: [CleanCategory] {
        switch selectedPage {
        case .smartScan:
            return CleanCategory.allCases
        case .junkClean:
            return [.systemJunk, .devJunk, .trash]
        case .appUninstall:
            return []
        }
    }

    private var phase: CleanScanner.Phase { scanner.phase }

    // MARK: - findings 派生（一次遍历）

    /// findings 的一次遍历派生：按类别分组 + 每类字节 + 总字节 + 已选字节。
    /// 这些值在 body 里被多处需要（汇总行、每个类别卡片、扫描进度每行），
    /// 原来各算一遍 filter/reduce，扫描期间 body 每秒重建就退化成 4~6 次
    /// 全表遍历，这里合并成一次
    private struct FindingsSummary {
        /// 按类别分组（组内保持 findings 原顺序）
        var grouped: [CleanCategory: [CleanFinding]] = [:]
        var bytesByCategory: [CleanCategory: Int64] = [:]
        var totalBytes: Int64 = 0
        var selectedBytes: Int64 = 0
    }

    private var findingsSummary: FindingsSummary {
        var grouped: [CleanCategory: [CleanFinding]] = [:]
        var bytesByCategory: [CleanCategory: Int64] = [:]
        var total: Int64 = 0
        var selectedTotal: Int64 = 0
        for finding in scanner.findings {
            grouped[finding.category, default: []].append(finding)
            bytesByCategory[finding.category, default: 0] += finding.sizeBytes
            total += finding.sizeBytes
            if selectedIDs.contains(finding.id) {
                selectedTotal += finding.sizeBytes
            }
        }
        return FindingsSummary(
            grouped: grouped,
            bytesByCategory: bytesByCategory,
            totalBytes: total,
            selectedBytes: selectedTotal
        )
    }

    var body: some View {
        ZStack {
            LinearGradient(colors: [CM.bgTop, CM.bgMid, CM.bgBottom], startPoint: .top, endPoint: .bottom)
            HStack(spacing: 0) {
                sidebar
                mainArea
            }
            .padding(.top, 28) // 红绿灯/标题栏区留白
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // 渐变铺满整窗（含标题栏区域）——否则 safe area 上方露出透明底
        .ignoresSafeArea()
        .confirmationDialog(
            "确认清理",
            isPresented: $showConfirm,
            titleVisibility: .visible,
            presenting: selectedTargets
        ) { targets in
            Button("移入废纸篓（\(targets.count) 项）", role: .destructive) {
                Task { await runClean(targets) }
            }
            Button("取消", role: .cancel) {}
        } message: { targets in
            Text(
                "共 \(ByteCountFormatter.string(fromByteCount: targets.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file))，均先移入废纸篓，可随时找回"
            )
        }
    }

    // MARK: - 清理执行

    /// 勾选中的条目（保持 findings 顺序，执行器按此顺序删除）
    private var selectedTargets: [CleanFinding] {
        scanner.findings.filter { selectedIDs.contains($0.id) }
    }

    /// 清理所选 → 结果页。
    /// 执行完必须 `scanner.reset()`：phase 停在 .done 的话 mainArea 走的是
    /// findingsPage，cleanedPage 永远不会被渲染（修这条之前按「清理」就是静默无反应）
    private func runClean(_ targets: [CleanFinding]) async {
        isCleaning = true
        defer { isCleaning = false }
        let result = await CleanExecutor.clean(targets)
        cleanResult = result
        selectedIDs.removeAll()
        scanner.reset()
    }

    // MARK: - 左栏（主菜单 + 智能扫描的范围选择）

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Page.allCases) { page in
                pageRow(page)
            }
            Spacer()
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .frame(width: 216)
    }

    private func pageRow(_ page: Page) -> some View {
        let isSelected = selectedPage == page
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedPage = page
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: page.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(pageTint(page).opacity(isSelected ? 0.85 : 0.3))
                    )
                Text(page.rawValue)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(isSelected ? 0.16 : 0.0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 行内图标是纯装饰：整行统一成一个可访问元素，选中态走 trait 而不是背景色
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : AccessibilityTraits())
    }

    private func pageTint(_ page: Page) -> Color {
        switch page {
        case .smartScan: return Color(red: 0.76, green: 0.23, blue: 1.0)
        case .junkClean: return Color(red: 0.30, green: 0.78, blue: 0.45)
        case .appUninstall: return Color(red: 0.30, green: 0.62, blue: 0.95)
        }
    }

    private var isScanning: Bool {
        if case .scanning = phase { return true }
        return false
    }

    private var currentCategory: String {
        if case .scanning(let name) = phase { return name }
        return ""
    }

    private func categoryColor(_ category: CleanCategory) -> Color {
        switch category {
        case .systemJunk: return Color(red: 0.30, green: 0.72, blue: 0.95)
        case .devJunk: return Color(red: 0.62, green: 0.40, blue: 0.95)
        case .trash: return Color(red: 0.98, green: 0.60, blue: 0.25)
        case .largeFiles: return Color(red: 0.95, green: 0.38, blue: 0.60)
        }
    }

    // MARK: - 主区

    @ViewBuilder
    private var mainArea: some View {
        if selectedPage == .appUninstall {
            UninstallPane(accentTop: CM.buttonTop, accentBottom: CM.buttonBottom)
                .padding(.leading, 8)
        } else {
            VStack(spacing: 0) {
                switch phase {
                case .idle:
                    if let cleanResult {
                        cleanedPage(cleanResult)
                    } else {
                        introPage
                    }
                case .scanning:
                    scanningPage
                case .done:
                    findingsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, 16)
            .padding(.trailing, 36)
        }
    }

    // MARK: - 起始页

    private var pageTitle: String {
        selectedPage == .smartScan ? "智能扫描" : "垃圾清理"
    }

    private var pageSubtitle: String {
        selectedPage == .smartScan
            ? "扫描系统垃圾、开发垃圾、废纸篓与大文件，\n删除前逐项确认，一切可从废纸篓找回。"
            : "清理系统冗余文件以释放更多可用空间：\n应用缓存日志、开发缓存与废纸篓。"
    }

    private var introPage: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    Text(pageTitle)
                        .font(.system(size: 34, weight: .bold))
                    Text(pageSubtitle)
                        .font(.system(size: 15))
                        .foregroundStyle(CM.textSub)
                        .lineSpacing(4)
                }
                .padding(.bottom, 30)
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(effectiveCategories) { category in
                        HStack(spacing: 12) {
                            Image(systemName: category.symbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 28, height: 28)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(categoryColor(category).opacity(0.9))
                                )
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.rawValue).font(.system(size: 14, weight: .semibold))
                                Text(category.summary).font(.system(size: 12)).foregroundStyle(CM.textSub)
                            }
                        }
                        .opacity(1)
                    }
                }
                Spacer()
                Spacer()
            }
            scanButton
        }
    }

    /// 底部中央发光圆钮（扫描 / 清理所选 / 完成反馈）
    private var scanButton: some View {
        Button {
            handleScanButton()
        } label: {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [CM.buttonTop, CM.buttonBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle()
                    .strokeBorder(Color.white.opacity(0.5), lineWidth: 2)
                buttonContent
            }
            .frame(width: 92, height: 92)
            .shadow(color: CM.buttonTop.opacity(0.65), radius: 22, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!scanButtonEnabled)
        .opacity(scanButtonEnabled ? 1 : 0.5)
        // 圆钮内容随阶段变化（扫描 / 已发现 X / 清理 / 完成），图标本身不表意：
        // 统一给一句可朗读的语义，避免只读到数字或 SF 符号名
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scanButtonSpokenLabel)
        .accessibilityAddTraits(.isButton)
        .padding(.bottom, 26)
    }

    @ViewBuilder
    private var buttonContent: some View {
        if isCleaning {
            VStack(spacing: 3) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
                Text("清理中").font(.system(size: 10)).opacity(0.8)
            }
        } else if isScanning {
            VStack(spacing: 3) {
                Text(ByteCountFormatter.string(fromByteCount: scanner.foundBytes, countStyle: .file))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                Text("已发现").font(.system(size: 10)).opacity(0.8)
            }
        } else if let result = cleanResult {
            VStack(spacing: 2) {
                Text("完成").font(.system(size: 15, weight: .bold))
                Text(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
            }
        } else if phase == .done {
            VStack(spacing: 2) {
                Image(systemName: "trash.fill").font(.system(size: 16, weight: .semibold))
                Text("清理").font(.system(size: 14, weight: .bold))
            }
        } else {
            Text("扫描").font(.system(size: 18, weight: .bold))
        }
    }

    private var scanButtonEnabled: Bool {
        if isCleaning || isScanning { return false }
        if case .done = phase { return !selectedIDs.isEmpty }
        return true
    }

    /// 圆钮的朗读文案：阶段不同动作不同，说清"按下去会发生什么"
    private var scanButtonSpokenLabel: String {
        if isCleaning { return "正在清理，请稍候" }
        if isScanning { return "正在扫描" }
        if let result = cleanResult {
            return "清理完成，已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))"
        }
        if case .done = phase {
            return "清理所选 \(selectedIDs.count) 项"
        }
        return "开始\(pageTitle)"
    }

    private func handleScanButton() {
        switch phase {
        case .idle:
            cleanResult = nil
            selectedIDs = []
            let categories = selectedPage == .junkClean
                ? [CleanCategory.systemJunk, .devJunk, .trash]
                : CleanCategory.allCases
            scanner.startScan(categories: categories)
        case .scanning:
            break
        case .done:
            showConfirm = true
        }
    }

    // MARK: - 扫描中

    private var scanningPage: some View {
        // 每行进度都要类别字节，这里一次遍历算好，避免每个类别各 filter 一遍
        let summary = findingsSummary
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    Text("正在扫描")
                        .font(.system(size: 34, weight: .bold))
                    Text("当前类别：\(currentCategory)")
                        .font(.system(size: 15))
                        .foregroundStyle(CM.textSub)
                }
                .padding(.bottom, 26)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(CleanCategory.allCases.enumerated()), id: \.element) { _, category in
                        scanningRow(category, bytes: summary.bytesByCategory[category] ?? 0)
                    }
                }
                Spacer()
                Spacer()
            }
            if !effectiveCategories.isEmpty {
                scanButton
            }
        }
    }

    private func scanningRow(_ category: CleanCategory, bytes: Int64) -> some View {
        let state = rowState(category)
        return HStack(spacing: 12) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                case .running: ProgressView().controlSize(.small).tint(.white)
                case .pending: Image(systemName: "circle.dashed").foregroundStyle(.white.opacity(0.35))
                case .skipped: Image(systemName: "minus.circle").foregroundStyle(.white.opacity(0.25))
                }
            }
            .frame(width: 22)
            // 图标形状/颜色单独不表意，补一句状态文案给 VoiceOver
            .accessibilityLabel(stateSpokenText(state))
            Text(category.rawValue)
                .font(.system(size: 14, weight: state == .running ? .semibold : .regular))
                .foregroundStyle(state == .skipped ? CM.textSub.opacity(0.5) : .white)
            Spacer()
            if bytes > 0 {
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(CM.textSub)
            }
        }
    }

    private enum RowState { case done, running, pending, skipped }

    /// 扫描行状态图标的朗读文案
    private func stateSpokenText(_ state: RowState) -> String {
        switch state {
        case .done: return "已完成"
        case .running: return "正在扫描"
        case .pending: return "等待扫描"
        case .skipped: return "本次跳过"
        }
    }

    private func rowState(_ category: CleanCategory) -> RowState {
        let active = effectiveCategories
        if !active.contains(category) { return .skipped }
        if case .scanning(let name) = phase {
            guard let current = active.first(where: { $0.rawValue == name }) else { return .pending }
            let currentIdx = active.firstIndex(of: current) ?? 0
            let thisIdx = active.firstIndex(of: category) ?? 0
            if thisIdx < currentIdx { return .done }
            if thisIdx == currentIdx { return .running }
            return .pending
        }
        return .done
    }

    // MARK: - 结果汇总

    private var findingsPage: some View {
        // 汇总行、每个类别卡片、已选字节都从这一份派生结果取值（一次遍历）
        let summary = findingsSummary
        return ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if scanner.findings.isEmpty {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(Color.green.opacity(0.9))
                        Text("很干净")
                            .font(.system(size: 26, weight: .bold))
                        Text("没有发现可清理的内容")
                            .font(.system(size: 14))
                            .foregroundStyle(CM.textSub)
                    }
                    .frame(maxWidth: .infinity)
                    Spacer()
                    Spacer()
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("扫描完成")
                            .font(.system(size: 30, weight: .bold))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file))
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                            Text("可回收 · \(scanner.findings.count) 项，已勾选 \(ByteCountFormatter.string(fromByteCount: summary.selectedBytes, countStyle: .file))")
                                .font(.system(size: 13))
                                .foregroundStyle(CM.textSub)
                        }
                    }
                    .padding(.bottom, 18)

                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 10) {
                            ForEach(CleanCategory.allCases, id: \.self) { category in
                                let items = summary.grouped[category] ?? []
                                if !items.isEmpty {
                                    resultCategoryCard(category, items: items)
                                }
                            }
                        }
                        .padding(.bottom, 110)
                    }
                }
            }
            if !scanner.findings.isEmpty {
                VStack(spacing: 8) {
                    Button("全选") {
                        selectedIDs = selectedAll ? [] : Set(scanner.findings.map(\.id))
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CM.textSub)
                    scanButton
                }
            }
        }
    }

    private var selectedAll: Bool {
        selectedIDs.count == scanner.findings.count && !scanner.findings.isEmpty
    }

    private func resultCategoryCard(_ category: CleanCategory, items: [CleanFinding]) -> some View {
        let bytes = items.reduce(0) { $0 + $1.sizeBytes }
        let expanded = expandedCategory == category
        return VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedCategory = expanded ? nil : category
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: category.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(categoryColor(category).gradient))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(category.rawValue).font(.system(size: 14, weight: .semibold))
                        Text("\(items.count) 项").font(.system(size: 12)).foregroundStyle(CM.textSub)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(CM.textSub)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // 展开箭头是装饰；折叠状态不能只靠箭头方向，走 accessibilityValue
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(category.rawValue)，\(items.count) 项，\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(spacing: 0) {
                    ForEach(items) { finding in
                        findingRow(finding)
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

    private func findingRow(_ finding: CleanFinding) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { selectedIDs.contains(finding.id) },
                set: { isEnabled in
                    if isEnabled {
                        selectedIDs.insert(finding.id)
                    } else {
                        selectedIDs.remove(finding.id)
                    }
                }
            ))
            .labelsHidden()
            .tint(CM.buttonTop)
            // labelsHidden 去掉了可见标题，VoiceOver 会读到一个无名开关，这里补回语义
            .accessibilityLabel("勾选 \(finding.title)")
            .accessibilityHint("所在路径：\(finding.path)")
            VStack(alignment: .leading, spacing: 1) {
                Text(finding.title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(finding.path)
                    .font(.system(size: 11))
                    .foregroundStyle(CM.textSub)
                    .lineLimit(1)
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: finding.sizeBytes, countStyle: .file))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(CM.textSub)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
    }

    // MARK: - 清理完成

    private func cleanedPage(_ result: CleanResult) -> some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.18))
                Circle()
                    .strokeBorder(Color.green.opacity(0.5), lineWidth: 2)
                Image(systemName: "checkmark")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(Color.green)
                    .accessibilityHidden(true)
            }
            .frame(width: 100, height: 100)
            .shadow(color: .green.opacity(0.4), radius: 20)
            VStack(spacing: 6) {
                Text("已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))")
                    .font(.system(size: 26, weight: .bold))
                Text("成功 \(result.deletedCount) 项" + (result.failedCount > 0 ? "，失败 \(result.failedCount) 项（可能被占用）" : ""))
                    .font(.system(size: 14))
                    .foregroundStyle(CM.textSub)
            }
            Spacer()
            Button {
                cleanResult = nil
                selectedIDs.removeAll()
                scanner.reset()
            } label: {
                Text("继续扫描")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 24).padding(.vertical, 10)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .padding(.bottom, 30)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
