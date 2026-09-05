import AppKit
import SwiftUI

/// 应用卸载面板（清理中心紫主题专用）：页头图标 + 应用列表（图标/大小）
/// + 详情关联文件 + 底部中央大「卸载」圆钮 + 列表加载过渡动画。
/// ConsoleModule 的 UninstallerView 保持原样，二者共用 UninstallerService。
struct UninstallPane: View {
    let accentTop: Color
    let accentBottom: Color

    init(accentTop: Color, accentBottom: Color) {
        self.accentTop = accentTop
        self.accentBottom = accentBottom
    }

    @State private var apps: [UninstallerService.AppRecord] = []
    @State private var isLoadingApps = true
    @State private var search = ""
    /// 多选待卸载集合（bundleID）
    @State private var selectedIDs: Set<String> = []
    /// 详情面板展示的应用（最近点击）
    @State private var detailApp: UninstallerService.AppRecord?
    @State private var related: [UninstallerService.RelatedFile] = []
    @State private var scanningRelated = false
    @State private var showConfirm = false
    @State private var uninstallResult: UninstallerService.UninstallResult?
    @State private var isUninstalling = false
    @State private var uninstallProgressText = ""

    private let textSub = Color.white.opacity(0.6)

    /// 按勾选顺序展开的应用（批量卸载目标）
    private var selectedApps: [UninstallerService.AppRecord] {
        apps.filter { selectedIDs.contains($0.id) }
    }

    private var filtered: [UninstallerService.AppRecord] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                header
                content
            }
            bigUninstallButton
        }
        .task { await loadApps() }
        .confirmationDialog("确认卸载", isPresented: $showConfirm, presenting: selectedApps) { apps in
            Button(apps.count == 1
                ? "卸载「\(apps[0].name)」（进废纸篓）"
                : "卸载 \(apps.count) 个应用（进废纸篓）", role: .destructive) {
                startUninstall(apps)
            }
            Button("取消", role: .cancel) {}
        } message: { apps in
            Text(apps.count == 1
                ? "应用本体与关联文件将移入废纸篓，可随时找回。运行中的应用会先被退出。"
                : "将依次卸载 \(apps.count) 个应用（含各自的关联文件）并移入废纸篓，可随时找回。")
        }
    }

    // MARK: 页头（CMM 式大标题 + 描述）

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [accentTop, accentBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: accentTop.opacity(0.5), radius: 12, y: 3)
                Text("应用卸载")
                    .font(.system(size: 34, weight: .bold))
            }
            Text("全面掌控你的应用程序：卸载应用并清除关联残留，均可从废纸篓找回。")
                .font(.system(size: 14))
                .foregroundStyle(textSub)
        }
    }

    // MARK: 主体（列表 + 详情）

    @ViewBuilder
    private var content: some View {
        if isLoadingApps {
            loadingView
        } else {
            HStack(spacing: 14) {
                appList
                detailPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// 加载态：转轮 + 骨架条（有节奏地呼吸）
    private var loadingView: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .controlSize(.large)
                .tint(.white)
            Text("正在扫描应用程序…")
                .font(.system(size: 14))
                .foregroundStyle(textSub)
            VStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 34)
                        .opacity(1 - Double(index) * 0.15)
                }
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: 520)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var appList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(textSub)
                TextField("搜索应用…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.white.opacity(0.10)))

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(filtered) { app in
                        appRow(app)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.vertical, 6)
            }
            .animation(.easeOut(duration: 0.2), value: filtered)
            .overlay {
                if filtered.isEmpty {
                    Text(search.isEmpty ? "没有找到应用程序" : "没有匹配的应用")
                        .font(.system(size: 13))
                        .foregroundStyle(textSub)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(10)
        .frame(width: 300)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func appRow(_ app: UninstallerService.AppRecord) -> some View {
        let isSelected = selectedIDs.contains(app.id)
        let isDetail = detailApp?.id == app.id
        return HStack(spacing: 10) {
            // 勾选圈独立点按：只有点它才改变勾选
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isSelected {
                        selectedIDs.remove(app.id)
                    } else {
                        selectedIDs.insert(app.id)
                    }
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color(red: 0.95, green: 0.35, blue: 0.40) : .white.opacity(0.35))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)

            // 行身：仅详情定位
            Button {
                if detailApp?.id != app.id {
                    detailApp = app
                    loadRelated(app)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                            .font(.system(size: 11))
                            .foregroundStyle(textSub)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isDetail ? Color.white.opacity(0.16) : (isSelected ? Color.white.opacity(0.07) : Color.clear))
        )
    }

    @ViewBuilder
    private var detailPane: some View {
        if let app = detailApp {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .shadow(radius: 4, y: 2)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.system(size: 19, weight: .bold))
                            Text(app.bundleID)
                                .font(.system(size: 11).monospaced())
                                .foregroundStyle(textSub)
                            Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                                .font(.system(size: 12))
                                .foregroundStyle(textSub)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.09))
                    )

                    if scanningRelated {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text("正在查找关联文件…")
                                .font(.system(size: 13))
                                .foregroundStyle(textSub)
                        }
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                        .transition(.opacity)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("关联文件（\(related.count)）")
                                    .font(.system(size: 13, weight: .semibold))
                                Spacer()
                                if !related.isEmpty {
                                    Text("共 \(ByteCountFormatter.string(fromByteCount: related.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file))")
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(textSub)
                                }
                            }
                            if related.isEmpty {
                                Text("没有发现关联残留")
                                    .font(.system(size: 13))
                                    .foregroundStyle(textSub)
                                    .padding(.vertical, 14)
                                    .frame(maxWidth: .infinity)
                            }
                            ForEach(related) { file in
                                HStack(spacing: 8) {
                                    Text(file.kind)
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.12)))
                                    Text(file.path)
                                        .font(.system(size: 11).monospaced())
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .foregroundStyle(textSub)
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(textSub)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.white.opacity(0.05))
                                )
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if isUninstalling {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text("正在卸载…")
                                .font(.system(size: 13))
                                .foregroundStyle(textSub)
                        }
                        .padding(.vertical, 10)
                    } else if let result = uninstallResult {
                        Label(
                            "已卸载（\(result.recycledCount) 项成功\(result.failedCount > 0 ? "，\(result.failedCount) 项失败" : "")），可在废纸篓找回",
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.system(size: 13))
                        .foregroundStyle(Color.green)
                        .padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 120)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.22), value: scanningRelated)
            .animation(.easeInOut(duration: 0.22), value: isUninstalling)
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.3))
                Text("选择要卸载的应用")
                    .font(.system(size: 17, weight: .semibold))
                Text("点击应用勾选，可多选批量卸载；查看它的关联残留文件")
                    .font(.system(size: 13))
                    .foregroundStyle(textSub)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 底部大圆钮（卸载）

    private var canUninstall: Bool {
        !selectedIDs.isEmpty && !isUninstalling && !scanningRelated && !isLoadingApps
    }

    private var bigUninstallButton: some View {
        Button {
            showConfirm = true
        } label: {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: canUninstall ? [Color(red: 0.95, green: 0.35, blue: 0.40), Color(red: 0.85, green: 0.20, blue: 0.35)] : [Color.white.opacity(0.14), Color.white.opacity(0.10)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                Circle()
                    .strokeBorder(Color.white.opacity(canUninstall ? 0.5 : 0.2), lineWidth: 2)
                if isUninstalling {
                    VStack(spacing: 3) {
                        Text(uninstallProgressText)
                            .font(.system(size: 13, weight: .bold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                        Text("请稍候").font(.system(size: 10)).opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                } else {
                    VStack(spacing: 2) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 17, weight: .semibold))
                        Text(selectedIDs.count > 1 ? "卸载 \(selectedIDs.count)" : "卸载")
                            .font(.system(size: 14, weight: .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 92, height: 92)
            .shadow(color: canUninstall ? Color(red: 0.95, green: 0.35, blue: 0.40).opacity(0.6) : .clear, radius: 20, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!canUninstall)
        .opacity(canUninstall ? 1 : 0.5)
        .animation(.easeInOut(duration: 0.2), value: canUninstall)
        .padding(.bottom, 26)
    }

    // MARK: 数据

    private func loadApps() async {
        isLoadingApps = true
        let result = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanApps()
        }.value
        withAnimation(.easeOut(duration: 0.35)) {
            // 系统应用不可卸载，不显示
            apps = result.filter { !$0.isAppleSystem }
            isLoadingApps = false
        }
    }

    private func loadRelated(_ app: UninstallerService.AppRecord) {
        scanningRelated = true
        uninstallResult = nil
        related = []
        let target = app
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                UninstallerService.findRelated(for: target)
            }.value
            withAnimation(.easeOut(duration: 0.25)) {
                related = result
                scanningRelated = false
            }
        }
    }

    /// 批量卸载：逐个查找关联文件并卸载，圆钮显示 i/N 进度
    private func startUninstall(_ targets: [UninstallerService.AppRecord]) {
        isUninstalling = true
        let detailID = detailApp?.id
        Task {
            var totalRecycled = 0
            var totalFailed = 0
            for (index, target) in targets.enumerated() {
                await MainActor.run { uninstallProgressText = "\(index + 1)/\(targets.count)" }
                let relatedFiles = target.id == detailID ? related : await Task.detached(priority: .userInitiated) {
                    UninstallerService.findRelated(for: target)
                }.value
                let result = await UninstallerService.uninstall(app: target, related: relatedFiles)
                totalRecycled += result.recycledCount
                totalFailed += result.failedCount
            }
            let refreshed = await Task.detached(priority: .userInitiated) {
                UninstallerService.scanApps()
            }.value
            withAnimation(.easeOut(duration: 0.25)) {
                isUninstalling = false
                uninstallProgressText = ""
                uninstallResult = UninstallerService.UninstallResult(
                    recycledCount: totalRecycled, failedCount: totalFailed
                )
                apps = refreshed.filter { !$0.isAppleSystem }
                selectedIDs.removeAll()
                detailApp = nil
                related = []
            }
        }
    }
}
