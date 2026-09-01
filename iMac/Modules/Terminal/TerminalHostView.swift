import AppKit
import SwiftTerm
import SwiftUI

/// 终端视图层（会话由 TerminalSessionsViewModel 管理，见 TerminalSessionsViewModel.swift）。
/// 抽屉与普通窗口共用 TerminalTabsView（各持独立 VM 实例）。
struct TerminalDrawerView: View {
    @ObservedObject var viewModel: TerminalSessionsViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("终端", systemImage: "terminal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("⌘T 新标签 · ⌘W 关闭 · ⌥⇧Space 隐藏保活")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding(.horizontal, DS.Space.s3)
            .padding(.top, DS.Space.s2)
            Divider().opacity(0.3)
            TerminalTabsView(viewModel: viewModel)
        }
        .panelChrome()
        .overlay {
            grabHandle()
        }
    }
}
