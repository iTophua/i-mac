import AppKit
import SwiftUI

/// 深度卸载面板（清理中心主题专用）：双模式——
/// ① 应用卸载：应用列表 + 深度关联文件发现（可勾选保留）+ 底部大圆钮；
/// ② 残留清理：扫出已卸载应用仍躺在 ~/Library 的孤儿数据，勾选清除。
/// 清理中心窗口和主控制台用的是这同一个面板（后者经 UninstallPaneHost 套主题）。
struct UninstallPane: View {
    enum Mode: String, CaseIterable {
        case uninstall = "应用卸载"
        case leftovers = "残留清理"
    }

    let accentTop: Color
    let accentBottom: Color

    init(accentTop: Color, accentBottom: Color) {
        self.accentTop = accentTop
        self.accentBottom = accentBottom
    }

    @State private var mode: Mode = .uninstall

    // 应用卸载
    @State private var apps: [UninstallerService.AppRecord] = []
    /// 全量扫描结果（含 Apple 应用，残留排除判定用）
    @State private var allScannedApps: [UninstallerService.AppRecord] = []
    @State private var isLoadingApps = true
    @State private var appsLoadedAt: Date?
    @State private var search = ""
    /// 列表排序：名称 / 大小 / 最近使用
    @State private var sortMode: SortMode = .name
    /// 使用时长筛选：全部 / 未用 30 天 / 未用 90 天
    @State private var usageFilter: UsageFilter = .all
    /// 多选待卸载集合（bundleID）
    @State private var selectedIDs: Set<String> = []
    /// 详情面板展示的应用（最近点击）
    @State private var detailApp: UninstallerService.AppRecord?
    @State private var related: [UninstallerService.RelatedFile] = []
    /// 关联文件勾选（path）；默认全选，取消的可保留
    @State private var relatedSelected: Set<String> = []
    /// 保留偏好预设：取消勾选 偏好设置/窗口状态 类（卸载后可能重装的场景）
    @State private var keepPreferences = false
    @State private var scanningRelated = false
    /// 关联文件请求的票号：连点两个应用时，先点的结果可能后到
    @State private var relatedTicket = UUID()
    @State private var showConfirm = false
    @State private var uninstallResult: UninstallerService.UninstallResult?
    @State private var isUninstalling = false
    @State private var uninstallProgressText = ""

    // 残留清理
    @State private var leftovers: [UninstallerService.RelatedFile] = []
    @State private var leftoversSelected: Set<String> = []
    @State private var hasScannedLeftovers = false
    @State private var leftoversLoadedAt: Date?
    @State private var scanningLeftovers = false
    @State private var showLeftoverConfirm = false
    @State private var isCleaningLeftovers = false
    /// 残留清理的结果反馈（成功几项 / 哪些没移成）
    @State private var leftoverFeedback: String?

    private let textSub = Color.white.opacity(0.6)
    private let danger = Color(red: 0.95, green: 0.35, blue: 0.40)

    /// 按勾选顺序展开的应用（批量卸载目标）
    private var selectedApps: [UninstallerService.AppRecord] {
        apps.filter { selectedIDs.contains($0.id) }
    }

    enum SortMode: String, CaseIterable {
        case name = "名称"
        case size = "大小"
        case used = "最近使用"
    }

    enum UsageFilter: String, CaseIterable {
        case all = "全部"
        case unused30 = "30天未用"
        case unused90 = "90天未用"

        var days: Int? {
            switch self {
            case .all: return nil
            case .unused30: return 30
            case .unused90: return 90
            }
        }
    }

    private var filtered: [UninstallerService.AppRecord] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        var result = apps
        if !query.isEmpty {
            result = result.filter {
                $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
            }
        }
        if let days = usageFilter.days {
            let threshold = Date().addingTimeInterval(-Double(days) * 86_400)
            result = result.filter { app in
                // 无使用记录的应用按"可能未用"对待（Spotlight 无记录 ≠ 常用）
                return app.lastUsedAt.map { $0 < threshold } ?? true
            }
        }
        switch sortMode {
        case .name:
            result.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            result.sort { $0.sizeBytes > $1.sizeBytes }
        case .used:
            // 最近使用新→旧；无记录的排最后
            result.sort { lhs, rhs in
                switch (lhs.lastUsedAt, rhs.lastUsedAt) {
                case let (l?, r?): return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.name < rhs.name
                }
            }
        }
        return result
    }

    private var selectedLeftovers: [UninstallerService.RelatedFile] {
        leftovers.filter { leftoversSelected.contains($0.id) }
    }

    private var selectedLeftoversBytes: Int64 {
        selectedLeftovers.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                header
                modePicker
                if mode == .uninstall {
                    uninstallContent
                } else {
                    leftoversContent
                }
            }
            bottomButton
        }
        .task { await loadApps() }
        .onReceive(NotificationCenter.default.publisher(for: CleanModule.prefillUninstallSearch)) { note in
            // 智能扫描"未用应用"跳转：定位到应用卸载模式并预填搜索词
            guard let name = note.object as? String else { return }
            mode = .uninstall
            search = name
        }
        .confirmationDialog("确认卸载", isPresented: $showConfirm, presenting: selectedApps) { apps in
            Button(apps.count == 1
                ? "卸载「\(apps[0].name)」（进废纸篓）"
                : "卸载 \(apps.count) 个应用（进废纸篓）", role: .destructive) {
                startUninstall(apps)
            }
            Button("取消", role: .cancel) {}
        } message: { apps in
            Text(apps.count == 1
                ? "应用本体与勾选的关联文件将移入废纸篓，可随时找回。运行中的应用会先被退出。"
                : "将依次卸载 \(apps.count) 个应用（含各自全部关联文件）并移入废纸篓，可随时找回。")
        }
        .confirmationDialog("清理残留", isPresented: $showLeftoverConfirm, presenting: selectedLeftovers) { files in
            Button("清理 \(files.count) 项残留（进废纸篓）", role: .destructive) {
                cleanLeftovers(files)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("勾选的残留文件将移入废纸篓。请确认没有仍需保留的数据（如登录态、离线缓存）。")
        }
    }

    // MARK: 页头 + 模式切换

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
                    .accessibilityHidden(true)
                Text(mode == .uninstall ? "应用卸载" : "残留清理")
                    .font(.system(size: 34, weight: .bold))
            }
            Text(mode == .uninstall
                ? "深度卸载：全面发现应用的缓存、容器、WebKit、启动项等关联文件，可勾选保留，均可从废纸篓找回。"
                : "扫描已卸载应用仍留在 ~/Library 的孤儿数据：缓存、容器、支持文件、启动项，勾选后一键清除。")
                .font(.system(size: 14))
                .foregroundStyle(textSub)
        }
        .dsAnimate(.easeInOut(duration: 0.2), value: mode)
    }

    private var modePicker: some View {
        HStack(spacing: 6) {
            ForEach(Mode.allCases, id: \.self) { item in
                let isActive = mode == item
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        mode = item
                    }
                    // 切到残留模式：只恢复缓存，不自动重扫（重新扫描须点按钮）
                    if item == .leftovers, !hasScannedLeftovers, !scanningLeftovers {
                        restoreLeftoversFromCache()
                    }
                } label: {
                    Text(item.rawValue)
                        .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(isActive ? danger.opacity(0.85) : Color.white.opacity(0.10))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isActive ? .isSelected : AccessibilityTraits())
            }
            Spacer()
        }
    }

    // MARK: 应用卸载模式

    @ViewBuilder
    private var uninstallContent: some View {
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
                    .accessibilityHidden(true)
                TextField("搜索应用…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                Button {
                    Task { await loadApps(force: true) }
                } label: {
                    Image(systemName: isLoadingApps ? "arrow.trianglehead.2.clockwise.rotate.90" : "arrow.clockwise")
                        .font(.system(size: 12))
                        .foregroundStyle(textSub)
                        .rotationEffect(.degrees(isLoadingApps ? 360 : 0))
                        .animation(
                            isLoadingApps
                                ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                                : .default,
                            value: isLoadingApps
                        )
                }
                .buttonStyle(.plain)
                .disabled(isLoadingApps)
                .help("重新扫描应用列表")
                .accessibilityLabel("重新扫描应用列表")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.white.opacity(0.10)))

            if let loadedAt = appsLoadedAt, !isLoadingApps {
                Text("列表更新于 \(ScanAgeText.since(loadedAt)) · \(apps.count) 个应用")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
            }

            // 排序 + 使用时长筛选
            HStack(spacing: 6) {
                Menu {
                    ForEach(SortMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { sortMode = mode }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 9))
                        Text(sortMode.rawValue)
                            .font(.system(size: 11))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("排序方式：\(sortMode.rawValue)")

                ForEach(UsageFilter.allCases, id: \.self) { filter in
                    let isActive = usageFilter == filter
                    Button {
                        usageFilter = filter
                    } label: {
                        Text(filter.rawValue)
                            .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(isActive ? danger.opacity(0.6) : Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isActive ? .isSelected : AccessibilityTraits())
                }
                Spacer()
            }
            .padding(.top, 8)

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(filtered) { app in
                        appRow(app)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.vertical, 6)
            }
            .dsAnimate(.easeOut(duration: 0.2), value: filtered)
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
                    .foregroundStyle(isSelected ? danger : .white.opacity(0.35))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("选择应用 \(app.name)")
            .accessibilityValue(isSelected ? "已勾选" : "未勾选")
            .accessibilityHint("勾选后加入待卸载列表")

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
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(app.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                            if let lastUsed = app.lastUsedAt {
                                Text("· 上次使用 \(Self.shortUsedText(lastUsed))")
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(textSub)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看详情与深度关联文件")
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
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(app.name).font(.system(size: 19, weight: .bold))
                            Text(app.bundleID)
                                .font(.system(size: 11).monospaced())
                                .foregroundStyle(textSub)
                            HStack(spacing: 5) {
                                Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
                                if let lastUsed = app.lastUsedAt {
                                    Text("· 上次使用 \(Self.usedDateText(lastUsed))")
                                }
                            }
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
                            Text("正在深度查找关联文件…")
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
                                if !related.isEmpty {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            if relatedSelected.count == related.count {
                                                relatedSelected.removeAll()
                                            } else {
                                                relatedSelected = Set(related.map(\.path))
                                            }
                                        }
                                    } label: {
                                        Text(relatedSelected.count == related.count ? "全不选" : "全选")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.white.opacity(0.7))
                                    }
                                    .buttonStyle(.plain)
                                    // 保留偏好预设：打算重装时留下偏好设置/窗口状态
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            keepPreferences.toggle()
                                            applyRelatedPreset()
                                        }
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: keepPreferences ? "checkmark.square.fill" : "square")
                                                .font(.system(size: 10))
                                            Text("保留偏好")
                                                .font(.system(size: 11))
                                        }
                                        .foregroundStyle(keepPreferences ? .white : .white.opacity(0.7))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(keepPreferences ? danger.opacity(0.55) : Color.white.opacity(0.10)))
                                    }
                                    .buttonStyle(.plain)
                                    .help("取消勾选偏好设置与窗口状态，卸载后重装可沿用原配置")
                                    .accessibilityLabel("保留偏好设置")
                                    .accessibilityValue(keepPreferences ? "已开启" : "已关闭")
                                }
                                Spacer()
                                if !related.isEmpty {
                                    Text("勾选 \(relatedSelected.count) 项 · 共 \(ByteCountFormatter.string(fromByteCount: related.reduce(0) { $0 + $1.sizeBytes }, countStyle: .file))")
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
                                relatedRow(file)
                            }
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    if isUninstalling {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(.white)
                            Text("正在卸载…（先注销服务与登录项，再退出进程，最后移入废纸篓）")
                                .font(.system(size: 13))
                                .foregroundStyle(textSub)
                        }
                        .padding(.vertical, 10)
                    } else if let result = uninstallResult {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                "已卸载（\(result.recycledCount) 项移入废纸篓\(result.failedCount > 0 ? "，\(result.failedCount) 项失败" : "")），可随时找回",
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(.system(size: 13))
                            .foregroundStyle(Color.green)
                            if result.freedBytes > 0 {
                                Text("释放约 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(textSub)
                            }
                            if !result.bootedOutLabels.isEmpty {
                                Label("已注销服务/登录项：\(result.bootedOutLabels.joined(separator: "、"))", systemImage: "bolt.badge.a")
                                    .font(.system(size: 11))
                                    .foregroundStyle(textSub)
                            }
                            if !result.needsAdminPaths.isEmpty {
                                Label("系统级守护进程需手动处理：\(result.needsAdminPaths.joined(separator: "、"))", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange)
                            }
                            if !result.failedPaths.isEmpty {
                                Label("未能移入废纸篓：\(result.failedPaths.joined(separator: "、"))", systemImage: "xmark.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.orange.opacity(0.9))
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.bottom, 120)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dsAnimate(.easeInOut(duration: 0.22), value: scanningRelated)
            .dsAnimate(.easeInOut(duration: 0.22), value: isUninstalling)
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 40))
                    .foregroundStyle(.white.opacity(0.3))
                    .accessibilityHidden(true)
                Text("选择要卸载的应用")
                    .font(.system(size: 17, weight: .semibold))
                Text("点击应用勾选，可多选批量卸载；点击行身查看它的深度关联文件")
                    .font(.system(size: 13))
                    .foregroundStyle(textSub)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func relatedRow(_ file: UninstallerService.RelatedFile) -> some View {
        let isSelected = relatedSelected.contains(file.path)
        return HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isSelected {
                        relatedSelected.remove(file.path)
                    } else {
                        relatedSelected.insert(file.path)
                    }
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? danger : .white.opacity(0.35))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除关联文件 \(file.kind)")
            .accessibilityValue(isSelected ? "已勾选" : "未勾选")
            .accessibilityHint("取消勾选可保留该文件")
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
                .fill(isSelected ? Color.white.opacity(0.07) : Color.white.opacity(0.05))
        )
    }

    // MARK: 残留清理模式

    private var leftoversContent: some View {
        VStack(spacing: 12) {
            if scanningLeftovers {
                VStack(spacing: 14) {
                    Spacer()
                    ProgressView().controlSize(.large).tint(.white)
                    Text("正在扫描 ~/Library 残留数据…")
                        .font(.system(size: 14))
                        .foregroundStyle(textSub)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !hasScannedLeftovers {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.3))
                        .accessibilityHidden(true)
                    Text("扫描已卸载应用的残留")
                        .font(.system(size: 17, weight: .semibold))
                    Text("找出不属于任何已安装应用的孤儿数据（缓存、容器、支持文件、启动项）")
                        .font(.system(size: 13))
                        .foregroundStyle(textSub)
                    Button {
                        scanLeftovers()
                    } label: {
                        Label("开始扫描", systemImage: "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(danger.opacity(0.85)))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if leftovers.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Color.green.opacity(0.85))
                        .accessibilityHidden(true)
                    Text("没有发现残留，很干净")
                        .font(.system(size: 17, weight: .semibold))
                    if let leftoverFeedback {
                        Text(leftoverFeedback)
                            .font(.system(size: 12))
                            .foregroundStyle(textSub)
                    }
                    Button("重新扫描") { scanLeftovers() }
                        .font(.system(size: 13))
                        .buttonStyle(.link)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 4) {
                        HStack {
                            Text("发现 \(leftovers.count) 项残留")
                                .font(.system(size: 13, weight: .semibold))
                            if let loadedAt = leftoversLoadedAt {
                                Text("· 上次扫描 \(ScanAgeText.since(loadedAt))")
                                    .font(.system(size: 12))
                                    .foregroundStyle(textSub)
                            }
                            Button {
                                scanLeftovers()
                            } label: {
                                Label("重新扫描", systemImage: "arrow.clockwise")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.link)
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) {
                                    if leftoversSelected.count == leftovers.count {
                                        leftoversSelected.removeAll()
                                    } else {
                                        leftoversSelected = Set(leftovers.map(\.path))
                                    }
                                }
                            } label: {
                                Text(leftoversSelected.count == leftovers.count ? "全不选" : "全选")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Text("勾选 \(leftoversSelected.count) 项 · 共 \(ByteCountFormatter.string(fromByteCount: selectedLeftoversBytes, countStyle: .file))")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(textSub)
                        }
                        .padding(.horizontal, 4)
                        .padding(.bottom, 6)

                        Text("以上均不属于任何已安装应用。默认未勾选——请确认是不再需要的数据后再勾选清除（共享厂商目录与系统组件已自动排除）。")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.horizontal, 4)
                            .padding(.bottom, 8)

                        if let leftoverFeedback {
                            Label(leftoverFeedback, systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.green)
                                .padding(.horizontal, 4)
                                .padding(.bottom, 8)
                        }

                        ForEach(leftovers) { file in
                            leftoverRow(file)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func leftoverRow(_ file: UninstallerService.RelatedFile) -> some View {
        let isSelected = leftoversSelected.contains(file.path)
        return HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if isSelected {
                        leftoversSelected.remove(file.path)
                    } else {
                        leftoversSelected.insert(file.path)
                    }
                }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? danger : .white.opacity(0.35))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清除残留文件 \(file.kind)")
            .accessibilityValue(isSelected ? "已勾选" : "未勾选")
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
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.07) : Color.clear)
        )
    }

    // MARK: 底部大圆钮

    private var canAct: Bool {
        switch mode {
        case .uninstall:
            return !selectedIDs.isEmpty && !isUninstalling && !scanningRelated && !isLoadingApps
        case .leftovers:
            return !leftoversSelected.isEmpty && !scanningLeftovers && !isCleaningLeftovers
        }
    }

    private var isBusy: Bool {
        isUninstalling || isCleaningLeftovers
    }

    private var bottomButton: some View {
        Button {
            switch mode {
            case .uninstall: showConfirm = true
            case .leftovers: showLeftoverConfirm = true
            }
        } label: {
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: canAct ? [danger, Color(red: 0.85, green: 0.20, blue: 0.35)] : [Color.white.opacity(0.14), Color.white.opacity(0.10)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                Circle()
                    .strokeBorder(Color.white.opacity(canAct ? 0.5 : 0.2), lineWidth: 2)
                if isBusy {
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
                        Image(systemName: mode == .uninstall ? "trash.fill" : "sparkles")
                            .font(.system(size: 17, weight: .semibold))
                        switch mode {
                        case .uninstall:
                            Text(selectedIDs.count > 1 ? "卸载 \(selectedIDs.count)" : "卸载")
                                .font(.system(size: 14, weight: .bold))
                                .monospacedDigit()
                        case .leftovers:
                            Text("清理 \(leftoversSelected.count)")
                                .font(.system(size: 13, weight: .bold))
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(.white)
                }
            }
            .frame(width: 92, height: 92)
            .shadow(color: canAct ? danger.opacity(0.6) : .clear, radius: 20, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!canAct)
        .opacity(canAct ? 1 : 0.5)
        .dsAnimate(.easeInOut(duration: 0.2), value: canAct)
        .accessibilityLabel(mode == .uninstall
                            ? (selectedIDs.count > 1 ? "卸载所选 \(selectedIDs.count) 个应用" : "卸载所选应用")
                            : "清理勾选的 \(leftoversSelected.count) 项残留")
        .accessibilityHint("应用与勾选文件将移入废纸篓，可随时找回")
        .padding(.bottom, 26)
    }

    // MARK: 数据

    /// 应用列表缓存 key（12h 内打开页面直接用缓存，不重扫）
    private static let appsCacheKey = "scan.apps"
    /// 残留扫描缓存 key
    private static let leftoversCacheKey = "scan.leftovers"

    /// 保留偏好预设覆盖的关联文件类别
    private static let preferenceKinds: Set<String> = ["偏好设置", "窗口状态"]

    /// 按「保留偏好」预设重算关联文件勾选
    private func applyRelatedPreset() {
        if keepPreferences {
            relatedSelected = Set(
                related
                    .filter { !Self.preferenceKinds.contains($0.kind) }
                    .map(\.path)
            )
        } else {
            relatedSelected = Set(related.map(\.path))
        }
    }

    /// 应用列表：有缓存（含已过期）立即显示，绝不自动重扫；
    /// 从未扫过才做首次扫描，force = true 一律重扫（刷新按钮/卸载完成后）。
    private func loadApps(force: Bool = false) async {
        if !force,
           let cached = ScanResultCache.shared.loadIgnoringTTL(
               [UninstallerService.AppRecord].self,
               key: Self.appsCacheKey
           ) {
            withAnimation(.easeOut(duration: 0.25)) {
                allScannedApps = cached.payload
                apps = cached.payload.filter { !$0.isAppleSystem }
                appsLoadedAt = cached.savedAt
                isLoadingApps = false
            }
            return
        }
        isLoadingApps = force ? isLoadingApps : true
        let result = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanApps()
        }.value
        withAnimation(.easeOut(duration: 0.35)) {
            allScannedApps = result
            // 系统应用不可卸载，列表不显示（残留排除仍用它）
            apps = result.filter { !$0.isAppleSystem }
            appsLoadedAt = Date()
            isLoadingApps = false
        }
        ScanResultCache.shared.save(result, key: Self.appsCacheKey)
    }

    private func loadRelated(_ app: UninstallerService.AppRecord) {
        scanningRelated = true
        uninstallResult = nil
        related = []
        relatedSelected = []
        let target = app
        let ticket = UUID()
        relatedTicket = ticket
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                UninstallerService.findRelated(for: target)
            }.value
            // 迟到的结果不能挂在别的应用名下——卸载时是按这份列表删文件的
            guard relatedTicket == ticket, detailApp?.id == target.id else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                related = result
                applyRelatedPreset() // 默认全选（保留偏好开启时排除偏好类）
                scanningRelated = false
            }
        }
    }

    /// 有效缓存直接显示上次残留结果
    private func restoreLeftoversFromCache() {
        guard let cached = ScanResultCache.shared.load(
            [UninstallerService.RelatedFile].self,
            key: Self.leftoversCacheKey
        ) else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            leftovers = cached.payload
            // 残留是启发式结果：默认不勾选，用户逐项确认
            leftoversSelected = []
            leftoversLoadedAt = cached.savedAt
            hasScannedLeftovers = true
            scanningLeftovers = false
        }
    }

    private func scanLeftovers() {
        scanningLeftovers = true
        let installed = allScannedApps
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                UninstallerService.scanLeftovers(installedApps: installed)
            }.value
            withAnimation(.easeOut(duration: 0.3)) {
                leftovers = result
                // 残留是启发式结果：默认不勾选，用户逐项确认
                leftoversSelected = []
                leftoversLoadedAt = Date()
                hasScannedLeftovers = true
                scanningLeftovers = false
            }
            ScanResultCache.shared.save(result, key: Self.leftoversCacheKey)
        }
    }

    private func cleanLeftovers(_ files: [UninstallerService.RelatedFile]) {
        isCleaningLeftovers = true
        leftoverFeedback = nil
        Task {
            let result = await UninstallerService.removeLeftovers(files)
            let failed = Set(result.failedPaths)
            withAnimation(.easeOut(duration: 0.25)) {
                isCleaningLeftovers = false
                // 只摘掉成功的：没移成的留在列表里，让人看得见、能重试
                let cleaned = files.filter { !failed.contains($0.path) }
                leftovers.removeAll { file in cleaned.contains { $0.path == file.path } }
                leftoversSelected.subtract(Set(cleaned.map(\.path)))
                leftoverFeedback = cleaned.isEmpty
                    ? "没有清理任何残留（文件可能被占用或没有权限）"
                    : "已清理 \(cleaned.count) 项，释放 \(ByteCountFormatter.string(fromByteCount: result.freedBytes, countStyle: .file))"
                        + (failed.isEmpty ? "" : "；\(failed.count) 项未能移入废纸篓")
            }
            // 同步缓存：剔除已清理项
            ScanResultCache.shared.save(leftovers, key: Self.leftoversCacheKey)
            CleanScanner.invalidateScanCaches()
            CleanModule.shared.refreshTrashSize()
        }
    }

    /// 相对时间短文案（如 "3 天" / "2 周" / "5 小时"）
    static func shortUsedText(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func usedDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/M/d"
        return formatter.string(from: date)
    }

    /// 批量卸载：逐个深度查找关联文件并卸载，圆钮显示 i/N 进度。
    /// 单选且详情正对目标时：尊重用户勾选（取消的可保留）。
    private func startUninstall(_ targets: [UninstallerService.AppRecord]) {
        isUninstalling = true
        let detailID = detailApp?.id
        let checkedPaths = relatedSelected
        Task {
            var totalRecycled = 0
            var totalFailed = 0
            var totalFreed: Int64 = 0
            var bootedOut: [String] = []
            var needsAdmin: [String] = []
            var failedPaths: [String] = []
            for (index, target) in targets.enumerated() {
                await MainActor.run { uninstallProgressText = "\(index + 1)/\(targets.count)" }
                let relatedFiles: [UninstallerService.RelatedFile]
                if targets.count == 1, target.id == detailID {
                    relatedFiles = related.filter { checkedPaths.contains($0.path) }
                } else {
                    var found = await Task.detached(priority: .userInitiated) {
                        UninstallerService.findRelated(for: target)
                    }.value
                    if keepPreferences {
                        found = found.filter { !Self.preferenceKinds.contains($0.kind) }
                    }
                    relatedFiles = found
                }
                let result = await UninstallerService.uninstall(app: target, related: relatedFiles)
                totalRecycled += result.recycledCount
                totalFailed += result.failedCount
                totalFreed += result.freedBytes
                bootedOut.append(contentsOf: result.bootedOutLabels)
                needsAdmin.append(contentsOf: result.needsAdminPaths)
                failedPaths.append(contentsOf: result.failedPaths)
            }
            let refreshed = await Task.detached(priority: .userInitiated) {
                UninstallerService.scanApps()
            }.value
            withAnimation(.easeOut(duration: 0.25)) {
                isUninstalling = false
                uninstallProgressText = ""
                uninstallResult = UninstallerService.UninstallResult(
                    recycledCount: totalRecycled,
                    failedCount: totalFailed,
                    freedBytes: totalFreed,
                    bootedOutLabels: bootedOut,
                    needsAdminPaths: needsAdmin,
                    failedPaths: failedPaths
                )
                allScannedApps = refreshed
                apps = refreshed.filter { !$0.isAppleSystem }
                appsLoadedAt = Date()
                selectedIDs.removeAll()
                // 详情留着：卸载结果显示在详情页里，清空了就什么都看不到
                related = []
                relatedSelected = []
                hasScannedLeftovers = false // 应用集变了，残留结果作废
                leftoversLoadedAt = nil
                leftovers = []
            }
            // 卸载改变了应用集：两个缓存都要更新（残留作废清掉）
            ScanResultCache.shared.save(refreshed, key: Self.appsCacheKey)
            ScanResultCache.shared.clear(key: Self.leftoversCacheKey)
            CleanScanner.invalidateScanCaches()
            CleanModule.shared.refreshTrashSize()
        }
    }
}
