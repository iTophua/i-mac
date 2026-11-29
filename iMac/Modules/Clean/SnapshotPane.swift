import AppKit
import SwiftUI

/// 快照空间面板（清理中心主题专用）：列出本地 Time Machine 快照，
/// 需要时提权清理（删快照会失去对应时间点的本地恢复能力，操作需管理员密码）。
struct SnapshotPane: View {
    let accentTop: Color
    let accentBottom: Color

    @StateObject private var store = SnapshotStore()
    @State private var showConfirm = false
    @State private var resultText: String?

    private let textSub = Color.white.opacity(0.6)

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                header
                content
            }
            bottomButton
        }
        .task { store.load() }
        .confirmationDialog("清理本地快照", isPresented: $showConfirm) {
            Button("删除 \(store.snapshots.count) 个快照（需要管理员密码）", role: .destructive) {
                deleteAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本地快照是 Time Machine 的自动备份点，删除后立即释放磁盘空间，但会失去对应时间点的本地恢复能力（外置备份盘上的备份不受影响）。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: "externaldrive.badge.timemachine")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [accentTop, accentBottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .shadow(color: accentTop.opacity(0.5), radius: 12, y: 3)
                    .accessibilityHidden(true)
                Text("快照空间")
                    .font(.system(size: 34, weight: .bold))
            }
            Text("macOS 会在备份与重大更新时自动创建本地 APFS 快照，空间紧张时它们悄悄占走几十 GB。这里可查看并按需清理。")
                .font(.system(size: 14))
                .foregroundStyle(textSub)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !store.supported {
            unavailableView(text: "此系统没有 tmutil（Time Machine 工具），无法管理快照")
        } else if store.isLoading {
            VStack(spacing: 14) {
                Spacer()
                ProgressView().controlSize(.large).tint(.white)
                Text("正在读取快照列表…").font(.system(size: 14)).foregroundStyle(textSub)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.snapshots.isEmpty, let error = store.lastError {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("无法读取快照列表")
                    .font(.system(size: 17, weight: .semibold))
                Text(error)
                    .font(.system(size: 13))
                    .foregroundStyle(textSub)
                Button("重试") { store.load(force: true) }
                    .font(.system(size: 13))
                    .buttonStyle(.link)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.snapshots.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.green.opacity(0.85))
                    .accessibilityHidden(true)
                Text("没有本地快照").font(.system(size: 17, weight: .semibold))
                Button("重新检测") { store.load(force: true) }
                    .font(.system(size: 13))
                    .buttonStyle(.link)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(store.snapshots.count) 个本地快照（最新在前）")
                            .font(.system(size: 13, weight: .semibold))
                        if let loadedAt = store.loadedAt {
                            Text("· \(ScanAgeText.since(loadedAt))检测")
                                .font(.system(size: 12))
                                .foregroundStyle(textSub)
                        }
                        Spacer()
                        Button("重新检测") { store.load(force: true) }
                            .font(.system(size: 12))
                            .buttonStyle(.link)
                    }
                    .padding(.horizontal, 4)

                    Text("快照大小由系统按需共享存储，无法逐个精确计量；空间紧张时清理通常能立即释放数 GB 至数十 GB。")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)

                    ForEach(store.snapshots) { snapshot in
                        snapshotRow(snapshot)
                    }

                    if let resultText {
                        Label(resultText, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 4)
                    }
                    if let error = store.lastError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.orange)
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

    private func snapshotRow(_ snapshot: SnapshotStore.Snapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(accentTop.opacity(0.85)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.dateText(snapshot.date))
                    .font(.system(size: 13, weight: .medium))
                Text(snapshot.name)
                    .font(.system(size: 10).monospaced())
                    .foregroundStyle(textSub)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text("启动磁盘")
                .font(.system(size: 11))
                .foregroundStyle(textSub)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.07))
        )
    }

    private func unavailableView(text: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "questionmark.folder")
                .font(.system(size: 40))
                .foregroundStyle(.white.opacity(0.3))
                .accessibilityHidden(true)
            Text(text).font(.system(size: 15, weight: .semibold))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 底部大圆钮

    private var canAct: Bool {
        !store.snapshots.isEmpty && !store.isDeleting && !store.isLoading
    }

    private var bottomButton: some View {
        Button {
            if canAct { showConfirm = true }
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
                    if store.isDeleting {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("删除中").font(.system(size: 11)).opacity(0.85)
                    } else {
                        Image(systemName: "timewaveform")
                            .font(.system(size: 17, weight: .semibold))
                        Text(store.snapshots.isEmpty ? "快照" : "清理 \(store.snapshots.count)")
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
        .accessibilityLabel(canAct ? "清理全部 \(store.snapshots.count) 个本地快照" : "无可清理快照")
        .padding(.bottom, 26)
    }

    // MARK: 数据

    private func deleteAll() {
        resultText = nil
        Task {
            let deleted = await store.deleteAll()
            await MainActor.run {
                resultText = deleted > 0
                    ? "已删除 \(deleted) 个快照，空间将逐步释放"
                    : (store.lastError != nil ? nil : "没有删除任何快照")
            }
        }
    }

    static func dateText(_ date: Date?) -> String {
        guard let date else { return "未知时间" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter.string(from: date)
    }
}
