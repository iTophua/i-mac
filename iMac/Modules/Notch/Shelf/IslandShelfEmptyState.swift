import AppKit
import Defaults
import SwiftUI

/// 文件暂存页签的空态（对标 NookX 真机实拍，2026-12-20）：面板正中一个灰色的托盘图标、一句话、一行更灰的说明，
/// 下面一颗小的次级按钮。
///
/// 上游这里是并排的两个虚线框：左边「快捷共享」的投递区（把文件拖上去直接发送，点一下选文件发送，框里写着
/// 所选共享服务的名字），右边「Drop files here / 拖放文件到这里」。设置里存的默认值是英文字面量 "AirDrop"，
/// 中文系统上这个服务的名字却是「隔空投送」，上游按字面量对不上，框里就退回成「System Share Menu」——
/// 也就是实拍看到的那个英文块。NookX 没有虚线框，这里照它换成居中的三件；
/// 「拖上去直接发送」由投放大厅的「隔空投送」那一块接了，「点一下选文件发送」挪成下面这颗按钮
struct IslandShelfEmptyState: View {
    /// 此刻正有东西拖着悬在这块上面
    let isTargeted: Bool

    @StateObject private var quickShare = QuickShareService.shared
    @Default(.quickShareProvider) private var quickShareProvider
    @State private var hostView: NSView?

    /// 所选的共享服务，取的是上游 FileShareView 同一个设置项；上游是按字面量比的，中文系统上默认值
    /// "AirDrop" 对不上服务的本地化名字，这里两种写法都认（见 `IslandQuickShareLookup`）
    private var selectedProvider: QuickShareProvider? {
        IslandQuickShareLookup.provider(matching: quickShareProvider, in: quickShare.availableProviders)
    }

    /// 按钮上写的服务名：找到了服务就写它在列表里的名字
    private var selectedProviderName: String {
        selectedProvider?.id ?? quickShareProvider
    }

    /// 文件选择器那条路只有隔空投送和 LocalSend 有（上游 FileShareView 点下去之前也只认这两个）
    private var canPickFiles: Bool {
        guard let id = selectedProvider?.id else { return false }
        return IslandQuickShareLookup.isAirDrop(id) || id == "LocalSend"
    }

    var body: some View {
        // 三件的中心线照 NookX 实拍：图标到标题 27pt、标题到副标题 20pt
        VStack(spacing: 0) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 24, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.white.opacity(isTargeted ? 1 : 0.62))
                .frame(height: 24)
            Text("把文件拖到灵动岛上，就会放进这里")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white.opacity(isTargeted ? 1 : 0.92))
                .padding(.top, 4)
                .frame(height: 26)
            Text("只记下文件的位置，不占用额外空间；从暂存区移除不会删除原文件")
                .font(.system(size: 12))
                .foregroundStyle(Color.white.opacity(isTargeted ? 0.6 : 0.42))
                .frame(height: 16)
                .multilineTextAlignment(.center)
            shareButton
                .padding(.top, 12)
        }
        // 下面比 NookX 多一颗按钮，居中的话三件会整体偏上：整组往下让一截（2026-12-20 冒烟实测 24pt 时
        // 三件的中心落在图标 91、标题 118、副标题 139，实拍是 89 / 116 / 136）
        .padding(.top, 24)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // 拖着东西悬在上面时给一点底色，让人知道松手会落在这儿
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(isTargeted ? 0.06 : 0))
        }
        .animation(.easeOut(duration: 0.12), value: isTargeted)
        // 上游那个投递区在的时候顺手发现系统里的共享服务，这里补上
        .onAppear {
            QuickShareService.shared.ensureDiscovered()
        }
    }

    /// 原来那个投递区「点一下选文件发送」的入口。文案跟着所选的共享服务走
    private var shareButton: some View {
        Button {
            guard let provider = selectedProvider else { return }
            Task { await quickShare.showFilePicker(for: provider, from: hostView) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 10, weight: .semibold))
                Text("选文件，用「\(Self.title(of: selectedProviderName))」发送")
                    .font(.system(size: 11))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(canPickFiles ? 0.75 : 0.35))
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(
                Capsule().fill(Color.white.opacity(0.08))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canPickFiles)
        .background(ShareAnchorReader(hostView: $hostView))
        .help(canPickFiles
              ? "选几个文件，直接用「\(Self.title(of: selectedProviderName))」发出去"
              : "共享服务选了隔空投送或 LocalSend，才能从这里选文件发送")
    }

    /// 常见的几个共享服务给中文名，别的照系统给的名字原样显示（和设置里「共享服务」那一段同一份）
    private static func title(of id: String) -> String {
        IslandShelfShareProviderSection.title(of: id)
    }
}

/// 把按钮所在的那个视图交出来：共享服务的文件选择器要挂在这块屏的岛窗口上。
/// 这个视图只当锚点，不接鼠标（`hitTest` 恒为 nil），按钮照样点得到
private struct ShareAnchorReader: NSViewRepresentable {
    @Binding var hostView: NSView?

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        // 上游取锚点的做法（FileShareView 里的 NSViewHost）：不在视图更新的当口改状态
        DispatchQueue.main.async { hostView = view }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        DispatchQueue.main.async { hostView = nsView }
    }

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
