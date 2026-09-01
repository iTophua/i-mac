import AppKit
import SwiftUI

/// 智能扫描视图：扫描中（圆环+当前类别）→ 结果汇总（类别卡片）→ 明细勾选 → 确认清理 → 结果。
struct CleanScanView: View {
    @ObservedObject var scanner: CleanScanner
    @State private var selectedIDs: Set<UUID> = []
    @State private var expandedCategory: CleanCategory?
    @State private var showConfirm = false
    @State private var cleanResult: CleanResult?
    @State private var isCleaning = false

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                startPage
            case .scanning(let category):
                scanningPage(category)
            case .done:
                if let cleanResult {
                    resultPage(cleanResult)
                } else {
                    findingsPage
                }
            }
        }
        .frame(minWidth: 620, minHeight: 520)
        .padding(20)
    }

    // MARK: - 起始页

    private var startPage: some View {
        VStack(spacing: 16) {
            Image(systemName: "sparkles")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("智能扫描")
                .font(.title2.bold())
            Text("扫描系统垃圾、开发垃圾、废纸篓与大文件\n删除前逐项确认，一切可从废纸篓找回")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button {
                scanner.startScan()
            } label: {
                Label("开始扫描", systemImage: "magnifyingglass")
                    .padding(.horizontal, 20)
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 扫描中

    private func scanningPage(_ category: String) -> some View {
        VStack(spacing: 20) {
            ProgressView()
                .controlSize(.large)
            Text("正在扫描：\(category)")
                .font(.title3)
            Text("首次扫描大文件目录可能需要几十秒")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 结果汇总

    private var findingsPage: some View {
        VStack(spacing: 0) {
            header
            if scanner.findings.isEmpty {
                ContentUnavailableView(
                    "很干净",
                    systemImage: "checkmark.seal",
                    description: Text("没有发现可清理的内容")
                )
            } else {
                categoryList
                bottomBar
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("扫描完成")
                    .font(.title3.bold())
                Text("共 \(scanner.findings.count) 项，可回收 \(totalSelectedText)（已选）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重新扫描") {
                selectedIDs = []
                cleanResult = nil
                scanner.startScan()
            }
        }
        .padding(.bottom, 14)
    }

    private var categoryList: some View {
        List {
            ForEach(CleanCategory.allCases) { category in
                let items = scanner.findings.filter { $0.category == category }
                if !items.isEmpty {
                    Section {
                        if expandedCategory == category {
                            ForEach(items) { finding in
                                findingRow(finding)
                            }
                        }
                    } header: {
                        categoryHeader(category, items: items)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation {
                                    expandedCategory = expandedCategory == category ? nil : category
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.inset)
        .overlay {
            if let expanded = expandedCategory,
               scanner.findings.filter({ $0.category == expanded }).isEmpty {
                Text("无条目").foregroundStyle(.tertiary)
            }
        }
    }

    private func categoryHeader(_ category: CleanCategory, items: [CleanFinding]) -> some View {
        HStack {
            Label(category.rawValue, systemImage: category.symbolName)
                .font(.headline)
            Text(category.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: items.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file))
                .font(.callout.monospacedDigit())
            Text("\(items.count) 项")
                .font(.caption)
                .foregroundStyle(.secondary)
            Image(systemName: expandedCategory == category ? "chevron.up" : "chevron.down")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func findingRow(_ finding: CleanFinding) -> some View {
        HStack {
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
            VStack(alignment: .leading, spacing: 2) {
                Text(finding.title)
                    .lineLimit(1)
                Text(finding.path)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: finding.sizeBytes, countStyle: .file))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
    }

    private var bottomBar: some View {
        HStack {
            Button(selectedAll ? "取消全选" : "全选") {
                if selectedAll {
                    selectedIDs.removeAll()
                } else {
                    selectedIDs = Set(scanner.findings.map(\.id))
                }
            }
            Spacer()
            if isCleaning {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    showConfirm = true
                } label: {
                    Text("清理所选（\(totalSelectedText)）")
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedIDs.isEmpty)
            }
        }
        .padding(.top, 12)
        .confirmationDialog(
            "确认清理",
            isPresented: $showConfirm,
            presenting: scanner.findings
        ) { _ in
            Button("清理 \(selectedIDs.count) 项（可从废纸篓找回）", role: .destructive) {
                startClean()
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("所选条目将移入废纸篓；废纸篓内的条目将被永久移除。")
        }
    }

    private var selectedAll: Bool {
        selectedIDs.count == scanner.findings.count && !scanner.findings.isEmpty
    }

    private var selectedFindings: [CleanFinding] {
        scanner.findings.filter { selectedIDs.contains($0.id) }
    }

    private var totalSelectedText: String {
        ByteCountFormatter.string(
            fromByteCount: selectedFindings.reduce(0) { $0 + $1.sizeBytes },
            countStyle: .file
        )
    }

    // MARK: - 清理结果

    private func startClean() {
        isCleaning = true
        let targets = selectedFindings
        Task {
            let result = await CleanExecutor.clean(targets)
            await MainActor.run {
                isCleaning = false
                cleanResult = result
                // 从列表移除已删条目
                let deletedPaths = Set(targets.filter { _ in true }.map(\.id))
                selectedIDs.subtract(deletedPaths)
            }
        }
    }

    private func resultPage(_ result: CleanResult) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
            Text("已释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))")
                .font(.title2.bold())
            Text("成功 \(result.deletedCount) 项" + (result.failedCount > 0 ? "，失败 \(result.failedCount) 项（可能被占用）" : ""))
                .foregroundStyle(.secondary)
            HStack {
                Button("完成") {
                    window?.close()
                }
                Button("继续扫描") {
                    cleanResult = nil
                    selectedIDs.removeAll()
                    scanner.startScan()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var window: NSWindow? {
        NSApp.windows.first { $0.contentView is NSHostingView<CleanScanView> }
    }
}
