import AppKit
import SwiftUI

/// 深度卸载面板（清理中心主题专用）：双模式——
/// ① 应用卸载：应用列表 + 深度关联文件发现（可勾选保留）+ 底部大圆钮；
/// ② 残留清理：扫出已卸载应用仍躺在 ~/Library 的孤儿数据，勾选清除。
/// ConsoleModule 的 UninstallerView 保持原样，二者共用 UninstallerService。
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
    @State private var search = ""
    /// 多选待卸载集合（bundleID）
    @State private var selectedIDs: Set<String> = []
    /// 详情面板展示的应用（最近点击）
    @State private var detailApp: UninstallerService.AppRecord?
    @State private var related: [UninstallerService.RelatedFile] = []
    /// 关联文件勾选（path）；默认全选，取消的可保留
    @State private var relatedSelected: Set<String> = []
    @State private var scanningRelated = false
    @State private var showConfirm = false
    @State private var uninstallResult: UninstallerService.UninstallResult?
    @State private var isUninstalling = false
    @State private var uninstallProgressText = ""

    // 残留清理
    @State private var leftovers: [UninstallerService.RelatedFile] = []
    @State private var leftoversSelected: Set<String> = []
    @State private var hasScannedLeftovers = false
    @State private var scanningLeftovers = false
    @State private var showLeftoverConfirm = false
    @State private var isCleaningLeftovers = false

    private let textSub = Color.white.opacity(0.6)
    private let danger = Color(red: 0.95, green: 0.35, blue: 0.40)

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
                        if item == .leftovers && !hasScannedLeftovers && !scanningLeftovers {
                            scanLeftovers()
                        }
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
                        Text(ByteCountFormatter.string(fromByteCount: app.sizeBytes, countStyle: .file))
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

    private func loadApps() async {
        isLoadingApps = true
        let result = await Task.detached(priority: .userInitiated) {
            UninstallerService.scanApps()
        }.value
        withAnimation(.easeOut(duration: 0.35)) {
            allScannedApps = result
            // 系统应用不可卸载，列表不显示（残留排除仍用它）
            apps = result.filter { !$0.isAppleSystem }
            isLoadingApps = false
        }
    }

    private func loadRelated(_ app: UninstallerService.AppRecord) {
        scanningRelated = true
        uninstallResult = nil
        related = []
        relatedSelected = []
        let target = app
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                UninstallerService.findRelated(for: target)
            }.value
            withAnimation(.easeOut(duration: 0.25)) {
                related = result
                relatedSelected = Set(result.map(\.path)) // 默认全选
                scanningRelated = false
            }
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
                hasScannedLeftovers = true
                scanningLeftovers = false
            }
        }
    }

    private func cleanLeftovers(_ files: [UninstallerService.RelatedFile]) {
        isCleaningLeftovers = true
        uninstallProgressText = ""
        Task {
            let result = await UninstallerService.removeLeftovers(files)
            withAnimation(.easeOut(duration: 0.25)) {
                isCleaningLeftovers = false
                let cleaned = Set(files.map(\.path))
                leftovers.removeAll { cleaned.contains($0.path) }
                leftoversSelected.subtract(cleaned)
                uninstallResult = result
            }
        }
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
            for (index, target) in targets.enumerated() {
                await MainActor.run { uninstallProgressText = "\(index + 1)/\(targets.count)" }
                let relatedFiles: [UninstallerService.RelatedFile]
                if targets.count == 1, target.id == detailID {
                    relatedFiles = related.filter { checkedPaths.contains($0.path) }
                } else {
                    relatedFiles = await Task.detached(priority: .userInitiated) {
                        UninstallerService.findRelated(for: target)
                    }.value
                }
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
                allScannedApps = refreshed
                apps = refreshed.filter { !$0.isAppleSystem }
                selectedIDs.removeAll()
                detailApp = nil
                related = []
                relatedSelected = []
                hasScannedLeftovers = false // 应用集变了，残留结果作废
                leftovers = []
            }
        }
    }
}
