import SwiftUI

/// 启动台设置页（设置中心 → 启动台）：快捷键 + 外观主题 + 使用说明。
struct LauncherSettingsView: View {
    @AppStorage(LauncherTheme.storageKey) private var themeRaw = LauncherTheme.classic.rawValue
    /// 选中视觉镜像：macOS 26 实测 @AppStorage 在本视图内写入后**状态翻转了
    /// 但视图不重渲染**（面板等其它观察者正常更新，唯独写它的这个 Form 页
    /// 选中态不动，用户看到「点了没反应」）。@State 写入必然重渲染——
    /// 选中视觉由它驱动，落盘仍走 themeRaw（面板经 KVO 即时换装）
    @State private var selectedTheme: LauncherTheme = .classic

    var body: some View {
        Form {
            ModuleHotkeySection(moduleID: "launcher", entries: ModuleHotkeys.entries(for: "launcher"))
            Section {
                ForEach(LauncherTheme.allCases) { theme in
                    themeRow(theme)
                }
            } header: {
                Text("外观")
            } footer: {
                Text("两套主题均自动跟随系统浅色 / 深色外观，切换即时生效。")
            }
            Section("使用说明") {
                Text("用上方的快捷键呼出；默认显示 2 行最近使用，悬停底栏展开全部（可滚动），输入即搜索（支持拼音/首字母/文件/命令/网页）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("启动台")
        .onAppear {
            selectedTheme = LauncherTheme(rawValue: themeRaw) ?? .classic
        }
    }

    // MARK: 主题行（一格一行 Button——Form 行按钮是设置页的原生可点模式；
    // 此前的「同排两磁贴」无论 Button 还是 tap 手势都只有选中项可点，见 a96203e）

    private func themeRow(_ theme: LauncherTheme) -> some View {
        let isSelected = selectedTheme == theme
        return Button {
            selectedTheme = theme          // 先驱本视图选中视觉（@State 必然重渲染）
            themeRaw = theme.rawValue      // 再落盘（面板经 KVO 即时换装）
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    swatch(theme, scheme: .light)
                    swatch(theme, scheme: .dark)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    Text(theme.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("主题：\(theme.displayName)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// 主题缩略样片：面板底色 + 光晕 + 「伞点护苹果」微缩母题，浅色 / 深色各一枚
    private func swatch(_ theme: LauncherTheme, scheme: ColorScheme) -> some View {
        let p = theme.palette(for: scheme)
        return RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(p.panelBase)
            .overlay {
                if let tint = p.panelTint {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint)
                }
            }
            .overlay {
                // 迷你光晕：与真实面板同一组 glows（深空的霓虹性格）
                ZStack {
                    ForEach(p.glows) { glow in
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [glow.color.opacity(min(glow.opacity * 2.5, 0.45)), .clear],
                                    center: .center, startRadius: 0, endRadius: 14
                                )
                            )
                            .frame(width: 24, height: 24)
                            .position(x: 40 * glow.center.x, y: 26 * glow.center.y)
                    }
                }
                .frame(width: 40, height: 26)
            }
            .overlay {
                VStack(spacing: 3) {
                    HStack(spacing: 2.5) {
                        Circle().fill(p.swatchCanopy[0]).frame(width: 3.5, height: 3.5)
                        Circle().fill(p.swatchCanopy[1]).frame(width: 4.5, height: 4.5)
                        Circle().fill(p.swatchCanopy[2]).frame(width: 3.5, height: 3.5)
                    }
                    Circle().fill(p.swatchApple).frame(width: 5, height: 5)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(DS.hairline, lineWidth: 1)
            }
            .frame(width: 40, height: 26)
    }
}
