import AppKit
import SwiftUI

/// 启动项页面（监控维护中心）：登录时自动打开的应用 + 各应用装在后台的自启项目。
/// 结构同应用卸载页——左边列表（勾选 = 加入批量停用）、右边是选中项的详情、底部大圆钮。
/// 只有用户会话里的 LaunchAgent 能在这里停用 / 恢复；登录时打开的应用、系统级守护进程
/// 只列出来，改要到系统设置里去；配置文件坏了的标出来，可以移到废纸篓
/// （数据从哪来、为什么不用 sfltool，见 LoginItemsStore 文件头的说明）
struct LoginItemsPane: View {
    @StateObject private var store = LoginItemsStore()
    /// 进页才读、离开不读。这一页是常驻的透明度切换视图，onAppear 靠不住（同磁盘可视化页）
    @ObservedObject var router: CleanWindowRouter
    @State private var search = ""
    @State private var filter: LoginItemFilter = .all
    /// 勾选待停用的项目（id）
    @State private var selectedIDs: Set<String> = []
    /// 详情面板展示的项目（按 id 记：重读之后还停在同一项上）
    @State private var detailID: String?
    /// 点了「停用」等着确认的那一批（圆钮的批量，或详情里的单个）
    @State private var confirmTargets: [LoginItem]?
    @State private var showConfirm = false
    @State private var trashTarget: LoginItem?
    @State private var showTrashConfirm = false

    init(router: CleanWindowRouter) {
        self.router = router
    }

    private var filtered: [LoginItem] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return store.items.filter { item in
            guard filter.matches(item) else { return false }
            guard !query.isEmpty else { return true }
            return item.title.lowercased().contains(query)
                || item.id.lowercased().contains(query)
                || item.owner.lowercased().contains(query)
        }
    }

    /// 勾选中、此刻还能停用的项目（保持列表顺序）
    private var selectedItems: [LoginItem] {
        store.items.filter { selectedIDs.contains($0.id) && $0.canSelect }
    }

    private var detailItem: LoginItem? {
        guard let detailID else { return nil }
        return store.items.first { $0.id == detailID }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                header
                content
            }
            // 卡片不贴着窗口的底边 / 右边框（同应用卸载页）。加在内容上而不是整个面板上——
            // 底部圆钮仍按窗口底边定位，和别的页同一高度
            .padding(.bottom, DS.Space.s3)
            .padding(.trailing, DS.Space.s4)
            bottomButton
        }
        .onChange(of: router.page, initial: true) { _, page in
            if page == .loginItems { store.loadIfNeeded() }
        }
        .confirmationDialog("停用启动项", isPresented: $showConfirm, presenting: confirmTargets) { targets in
            Button(targets.count == 1
                ? "停用「\(targets[0].title)」"
                : "停用 \(targets.count) 个启动项") {
                store.setEnabled(false, for: targets)
                selectedIDs.removeAll()
            }
            Button("取消", role: .cancel) {}
        } message: { targets in
            Text(targets.count == 1
                ? "会立即结束它的进程，下次登录起不再启动。不删除任何文件，可随时在这里恢复。"
                : "会立即结束这些项目的进程，下次登录起不再启动。不删除任何文件，可随时在这里恢复。")
        }
        .confirmationDialog("移到废纸篓", isPresented: $showTrashConfirm, presenting: trashTarget) { item in
            Button("把「\(item.title)」的配置文件移到废纸篓", role: .destructive) {
                store.moveToTrash(item)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("系统本来就不会加载这个文件。移到废纸篓后可随时找回。")
        }
    }

    // MARK: 页头

    private var header: some View {
        CarePageHeader(
            symbol: "arrow.up.forward.app.fill",
            title: "启动项",
            subtitle: "哪些应用和后台项目会随登录自动启动。用户级后台项目可勾选停用、随时恢复，其余到系统设置里修改。"
        )
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if store.isLoading {
            VStack(spacing: 14) {
                Spacer()
                ProgressView().controlSize(.large).tint(CMM.accent)
                Text("正在读取启动项…")
                    .font(.system(size: 14))
                    .foregroundStyle(CMM.textSub)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(spacing: 14) {
                listCard
                detailPane
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: 列表

    private var listCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.textSub)
                    .accessibilityHidden(true)
                TextField("搜索启动项…", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                Button {
                    store.load(force: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                        .foregroundStyle(CMM.textSub)
                }
                .buttonStyle(.plain)
                .help("重新检测")
                .accessibilityLabel("重新检测启动项")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().fill(CMM.card))
            .overlay(Capsule().strokeBorder(CMM.cardBorder, lineWidth: 1))

            Text("\(Self.loadedText(store.loadedAt)) · \(filtered.count) 项")
                .font(.system(size: 10))
                .foregroundStyle(CMM.textDim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 2)

            HStack(spacing: 6) {
                ForEach(LoginItemFilter.allCases, id: \.self) { item in
                    CareChip(title: item.rawValue, isSelected: filter == item, fontSize: 11, horizontalPadding: 9) {
                        filter = item
                    }
                }
                Spacer()
            }
            .padding(.top, 8)

            if let result = store.result {
                resultLine(result)
                    .padding(.top, 6)
            }

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(filtered) { item in
                        itemRow(item)
                    }
                }
                .padding(.vertical, 6)
            }
            .overlay {
                if filtered.isEmpty {
                    Text(search.isEmpty ? "没有启动项" : "没有匹配的启动项")
                        .font(.system(size: 13))
                        .foregroundStyle(CMM.textSub)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(10)
        .frame(width: 332)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CMM.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(CMM.cardBorder, lineWidth: 1)
        )
    }

    /// 最近一次动作的结论；有没成功的列出是哪个、为什么
    private func resultLine(_ result: LoginItemResult) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(result.message, systemImage: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(result.failures.isEmpty ? CMM.green : CMM.orange)
            ForEach(result.failures, id: \.self) { failure in
                Text(failure)
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.orange)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func itemRow(_ item: LoginItem) -> some View {
        let isSelected = selectedIDs.contains(item.id)
        let isDetail = detailID == item.id
        return HStack(spacing: 10) {
            // 勾选圈独立点按：只有点它才改变勾选。不能在这里停用的项目留同样宽的空位，图标对齐
            ZStack {
                if item.canSelect {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            store.clearResult()
                            if isSelected {
                                selectedIDs.remove(item.id)
                            } else {
                                selectedIDs.insert(item.id)
                            }
                        }
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16))
                            .foregroundStyle(isSelected ? CMM.accent : CMM.textDim)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选择启动项 \(item.title)")
                    .accessibilityValue(isSelected ? "已勾选" : "未勾选")
                    .accessibilityHint("勾选后加入待停用列表")
                }
            }
            .frame(width: 16)

            // 行身：仅定位详情
            Button {
                detailID = item.id
            } label: {
                HStack(spacing: 10) {
                    icon(item, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(item.isEnabled ? Color.primary : CMM.textSub)
                            .lineLimit(1)
                            // 失效项的标题是文件名：保两头比保一头认得出来
                            .truncationMode(item.brokenReason != nil ? .middle : .tail)
                        HStack(spacing: 5) {
                            Text(item.summary)
                            if item.brokenReason != nil {
                                Text("已失效")
                                    .foregroundStyle(CMM.orange)
                            } else if item.programMissing {
                                Text("程序不在了")
                                    .foregroundStyle(CMM.orange)
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(CMM.textSub)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    statusText(item)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("查看详情")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                // 勾选待停用 = 一层薄模块色；正在看详情的那一行更亮一档
                .fill(isDetail ? CMM.accent.opacity(0.14) : (isSelected ? CMM.halo.opacity(0.07) : Color.clear))
        )
    }

    /// 列表里图标位置：知道来源应用就用它的图标（和访达、程序坞里认得出来是同一个），
    /// 纯脚本启动的项目没有应用，退成模块色的符号磁贴
    @ViewBuilder
    private func icon(_ item: LoginItem, size: CGFloat) -> some View {
        if let appPath = item.appPath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: appPath))
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            GradientTile(systemImage: item.symbolName, colors: CMM.gradient, size: size)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func statusText(_ item: LoginItem) -> some View {
        // 失效项第二行已经标了「已失效」，右边不再写「已停用」
        if item.brokenReason != nil {
            EmptyView()
        } else if !item.isEnabled {
            Text("已停用")
                .font(.system(size: 11))
                .foregroundStyle(CMM.textDim)
        } else if item.pid != nil {
            HStack(spacing: 4) {
                Circle()
                    .fill(CMM.green)
                    .frame(width: 6, height: 6)
                Text("运行中")
                    .font(.system(size: 11))
                    .foregroundStyle(CMM.textSub)
            }
        }
    }

    // MARK: 详情

    @ViewBuilder
    private var detailPane: some View {
        if let item = detailItem {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    headCard(item)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("详情")
                            .font(.system(size: 13, weight: .semibold))
                        infoRow("状态", statusDetail(item))
                        // 触发方式读不出来（配置文件失效）就不摆一行空的
                        if !item.triggers.isEmpty {
                            infoRow("触发方式", item.triggers.joined(separator: " · "))
                        }
                        if let startedAt = item.startedAt {
                            infoRow("启动于", Self.timeText(startedAt))
                        }
                        if !item.executable.isEmpty {
                            infoRow("可执行文件", item.executable, monospaced: true)
                        }
                        if let plistPath = item.plistPath {
                            infoRow("配置文件", plistPath, monospaced: true)
                        }
                    }
                    if item.programMissing, item.canToggle {
                        Label("要运行的程序已经不在了，每次登录都会启动失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(CMM.orange)
                    }
                    actions(for: item)
                }
                .padding(.bottom, 120)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 40))
                    .foregroundStyle(CMM.textDim)
                    .accessibilityHidden(true)
                Text("选择一个启动项")
                    .font(.system(size: 17, weight: .semibold))
                Text("点击行身查看详情；勾选后可批量停用")
                    .font(.system(size: 13))
                    .foregroundStyle(CMM.textSub)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func headCard(_ item: LoginItem) -> some View {
        HStack(spacing: 14) {
            icon(item, size: 64)
                .shadow(radius: 4, y: 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 19, weight: .bold))
                Text(item.identifier)
                    .font(.system(size: 11).monospaced())
                    .foregroundStyle(CMM.textSub)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.owner.isEmpty
                    ? item.kind.rawValue
                    : "\(item.kind.rawValue) · 来自「\(item.owner)」")
                    .font(.system(size: 12))
                    .foregroundStyle(CMM.textSub)
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CMM.card)
        )
    }

    private func infoRow(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(CMM.textSub)
                .frame(width: 60, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 11).monospaced() : .system(size: 12))
                .lineLimit(monospaced ? 2 : 3)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(CMM.pill)
        )
    }

    private func statusDetail(_ item: LoginItem) -> String {
        if let reason = item.brokenReason {
            return "已失效：\(reason)"
        }
        if !item.isEnabled {
            return "已停用 · 下次登录不再启动"
        }
        if let pid = item.pid {
            var text = "运行中 · PID \(pid)"
            if let memory = item.memoryBytes {
                text += " · \(ByteCountFormatter.string(fromByteCount: memory, countStyle: .memory))"
            }
            return text
        }
        if item.programMissing { return "未运行 · 要运行的程序已经不在了" }
        if let code = item.lastExit, code != 0 { return "未运行 · 上次退出码 \(code)" }
        return "未运行"
    }

    @ViewBuilder
    private func actions(for item: LoginItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                switch item.control {
                case .toggleable:
                    if item.isEnabled {
                        // 停用会立刻结束它的进程：和批量的一样先确认
                        CareActionButton("停用", systemImage: "power", size: .regular) {
                            confirmTargets = [item]
                            showConfirm = true
                        }
                    } else {
                        CareActionButton("恢复", systemImage: "arrow.counterclockwise", size: .regular) {
                            store.setEnabled(true, for: [item])
                        }
                    }
                    revealButton(item)
                case .systemSettingsOnly:
                    CareActionButton("在系统设置中管理", systemImage: "arrow.up.forward.app", size: .regular) {
                        store.openSystemSettings()
                    }
                    revealButton(item)
                case .broken:
                    if item.canTrash {
                        CareActionButton("移到废纸篓", systemImage: "trash", tint: .danger, size: .regular) {
                            trashTarget = item
                            showTrashConfirm = true
                        }
                    }
                    revealButton(item)
                }
            }
            if store.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(CMM.accent)
                    Text("正在处理…")
                        .font(.system(size: 13))
                        .foregroundStyle(CMM.textSub)
                }
            }
            Text(Self.actionNote(item))
                .font(.system(size: 11))
                .foregroundStyle(CMM.textDim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 配置文件优先，没有就定位来源应用；两样都没有就不摆这个按钮
    @ViewBuilder
    private func revealButton(_ item: LoginItem) -> some View {
        let path = item.plistPath.map(LoginItemsReader.expandHome) ?? item.appPath
        if let path, FileManager.default.fileExists(atPath: path) {
            CareActionButton("在访达中显示", tint: .neutral, size: .regular) {
                store.reveal(item)
            }
        }
    }

    private static func actionNote(_ item: LoginItem) -> String {
        switch item.control {
        case .toggleable:
            return item.isEnabled
                ? "停用后会立即结束它的进程，下次登录起不再启动。不删除任何文件，可随时在这里恢复。"
                : "已停用：下次登录不再启动。配置文件仍在原处，随时可以恢复。"
        case .systemSettingsOnly:
            return "这一类项目由系统管理，只能在「系统设置 › 通用 › 登录项与扩展」里修改。"
        case .broken(let reason, let canTrash):
            return canTrash
                ? "配置文件\(reason)，系统不会加载它。移到废纸篓后可随时找回。"
                : "配置文件\(reason)。它不在你的用户目录下，改动需要管理员密码，请到系统设置里处理。"
        }
    }

    private static func loadedText(_ date: Date?) -> String {
        guard let date else { return "尚未检测" }
        return "\(ScanAgeText.since(date))检测"
    }

    private static func timeText(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "'今天' HH:mm"
        } else if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "'昨天' HH:mm"
        } else {
            formatter.dateFormat = "M月d日 HH:mm"
        }
        return formatter.string(from: date)
    }

    // MARK: 底部大圆钮

    private var canDisable: Bool {
        !selectedItems.isEmpty && !store.isWorking
    }

    private var bottomButton: some View {
        Button {
            if canDisable {
                confirmTargets = selectedItems
                showConfirm = true
            }
        } label: {
            CareOrb(enabled: canDisable) {
                VStack(spacing: 2) {
                    Image(systemName: "power")
                        .font(.system(size: 17, weight: .semibold))
                    Text(selectedItems.isEmpty ? "停用" : "停用 \(selectedItems.count)")
                        .font(.system(size: 13, weight: .bold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .buttonStyle(DSPressButtonStyle(scale: 0.92))
        .disabled(!canDisable)
        .opacity(canDisable ? 1 : 0.5)
        .accessibilityLabel(canDisable ? "停用选中的 \(selectedItems.count) 个启动项" : "没有勾选可停用的启动项")
        .padding(.bottom, 26)
    }
}
