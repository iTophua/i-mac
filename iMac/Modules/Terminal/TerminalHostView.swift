import AppKit
import SwiftTerm
import SwiftUI

/// 抽屉容器视图：iTerm2 风格深色满铺——终端铺满整个窗口，
/// 标签栏与终端一体深色（见 TerminalTabsView），圆角由抽屉窗口层裁剪。
struct TerminalDrawerView: View {
    @ObservedObject var viewModel: TerminalSessionsViewModel
    /// 全部标签转独立窗口（TerminalModule.detachDrawer）
    var onDetach: () -> Void
    /// 仅当前标签转独立窗口（TerminalModule.detachCurrentTab）
    var onDetachCurrent: () -> Void

    var body: some View {
        TerminalTabsView(viewModel: viewModel, onDetach: onDetach, onDetachCurrent: onDetachCurrent)
            // 深色版把手（共享 grabHandle 的 primary 色在深底上不可见）
            .overlay(alignment: .top) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(width: 36, height: 4)
                    .padding(.top, 4)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
    }
}
