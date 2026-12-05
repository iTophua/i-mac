import SwiftUI

/// 启动台设置页（设置中心 → 启动台）：快捷键 + 外观主题 + 使用说明。
struct LauncherSettingsView: View {
    @AppStorage(LauncherTheme.storageKey) private var themeRaw = LauncherTheme.classic.rawValue

    var body: some View {
        Form {
            ModuleHotkeySection(moduleID: "launcher", entries: ModuleHotkeys.entries(for: "launcher"))
            Section {
                HStack(alignment: .top, spacing: DS.Space.s3) {
                    ForEach(LauncherTheme.allCases) { theme in
                        themeOption(theme)
                    }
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
    }

    private var selectedTheme: LauncherTheme {
        LauncherTheme(rawValue: themeRaw) ?? .classic
    }

    // MARK: 主题选项（样片 + 名称，选中描 accent 边）

    private func themeOption(_ theme: LauncherTheme) -> some View {
        let isSelected = selectedTheme == theme
        // 不用 Button：grouped Form 对行内 Button 有自己的点击路由，且透明底
        // 不参与命中——直接在整个合成后的磁贴上挂 tap 手势，命中形状最后声明
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                swatch(theme, scheme: .light)
                swatch(theme, scheme: .dark)
            }
            HStack(spacing: 4) {
                Text(theme.displayName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Text(theme.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : .clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.5) : DS.hairline,
                    lineWidth: isSelected ? 1.5 : 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            themeRaw = theme.rawValue
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("主题：\(theme.displayName)")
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
