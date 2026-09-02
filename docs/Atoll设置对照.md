# Atoll 设置页对照账本（防静默缺失追踪表）

> 原则：Atoll 的 21 页设置逐页对照，已移植打 ✅，部分移植打 🟡（注明缺什么），未移植打 ⬜（注明依赖的 WP）。
> 每完成一个 WP 更新此表；用户验收时以本表为准核对，不允许无记录的缺失。

| # | Atoll 页面 | 状态 | 我方现状 / 缺口 → 补齐计划 |
|---|---|---|---|
| 1 | General 通用 | 🟡 | 有：开机启动、模块数展示。缺：语言切换、检查更新（Sparkle）、菜单栏替代、斜角角落→WP35 |
| 2 | Live Activities 实时活动 | 🟡 | 已有：充电指示（闭合态呼吸+磁贴环）。缺：专注模式/录屏隐私指示→WP35 |
| 3 | Appearance 外观 | 🟡 | 有：展开宽度/闭合宽度/圆角。缺：minimalistic 模式、notchHeightMode(自动/自定义/ULP)、主题色、enableShadow、glass 效果、showOnAllDisplays→WP34 |
| 4 | Lock Screen 锁屏 | ⬜ | 全缺：锁屏媒体/天气/专注/提醒/计时器小组件（SkyLightWindow）→WP35 |
| 5 | Media 媒体 | 🟡 | 已有：完整媒体卡（真实封面/拖拽 seek/随机循环三态/上一曲播放下一曲）+双指横滑切歌手势。缺：波形 scrubber、sneak peek、输出设备切换、歌词、Spotify 登录→WP35 |
| 6 | Devices 设备 | ⬜ | 全缺：蓝牙设备管理页（耳机/鼠标电量、连接 HUD）→WP34 |
| 7 | Extensions 扩展 | ❌ 声明不搬 | 用户定案（2026-09-02）：零生态（无第三方 app 集成 AtollExtensionKit）+ XPC/RPC 深水区成本畸高，无实际收益。音乐控制不受影响（MediaRemote 系统总线，独立机制）。将来生态出现可按本账本补 |
| 8 | Timer 计时器 | ✅ | 环形进度倒计时/预设胶囊（增删持久化）/自定义时长/完成通知+提示音 |
| 9 | Calendar 日历 | 🟡 | 今日日程时间线（日历色条/进行中高亮/过期置灰/TCC 引导）。缺：第三方日历 app 深度集成→WP35 评估 |
| 10 | Controls (HUD/OSD) | ⬜ | 全缺：音量/亮度 OSD 自定义（位置/样式）→WP35 |
| 11 | Battery 电池 | ⬡ | 监控面板有电池卡（健康/循环/温度/功率）。缺：灵动岛端电池活动/充电动画/低电通知开关→WP34 |
| 12 | Stats 统计 | 🟡 | 监控面板+灵动岛监控磁贴已有（CPU/内存/网速/电池+SMC 温度风扇）。缺：统计显示项自定义/刷新率设置→WP34 |
| 13 | Clipboard 剪贴板 | 🟡 | 有：容量/过期/黑名单/隐身。缺：刘海内剪贴板完整面板（Atoll ClipboardPanel）、固定项管理 UI→WP34 |
| 14 | Screen Assistant 屏幕助手 | ⬜ | 全缺：屏幕截图 AI 助手功能→评估（WP37 后与用户确认价值） |
| 15 | Color Picker 取色器 | ⬜ | 全缺：刘海取色器+历史→WP34（小功能，快） |
| 16 | Downloads 下载 | ⬜ | 全缺：下载暂存 Shelf 的下载监控→WP34 |
| 17 | Shelf 暂存架 | ✅ | 刘海拖放接收（文本/图片/文件）自动展开+网格暂存+点按取回剪贴板 |
| 18 | Shortcuts 快捷键 | 🟡 | 有：各功能热键（代码默认值）。缺：可视化改键 UI（KeyboardShortcuts 录制器）→WP35 |
| 19 | Notes 备注 | ⬜ | 全缺：速记功能→WP34 |
| 20 | Terminal 终端 | 🟡 | 有：字号+SSH 管理+标签分屏。缺：主题/颜色/光标/回滚/输入项（Atoll TerminalSettings 8 节）→WP35 |
| 21 | About 关于 | 🟡 | 有：版本+模块数。缺：更新检查/致谢/开源许可列表→WP35 |

## 立即补齐（不依赖功能移植，本次直接加）

- 外观页：hover 展开/关闭总开关（openNotchOnHover 同款）、阴影开关
- 灵动岛页：默认展开 tab 选择（媒体/监控/剪贴板）
- 通用页：版本号与构建信息完整化

## 附：Atoll 关键 Defaults 键迁移账本（WP34 迁 Constants.swift 时逐键核对）

openNotchOnHover / notchHeightMode / notchHeight / openNotchWidth(=640 原) / enableShadow /
showOnAllDisplays / enableGestures / enableHorizontalMusicGestures / enableSneakPeek /
showSneakPeekOnTrackChange / enableWaveformScrubber / enableRealTimeWaveform /
showShuffleAndRepeat / showMediaOutputControl / showStandardMediaControls /
enableLockScreen*Widget ×5 / showCalendar / showMirror / showEmojis / showNotHumanFace /
enableTimerFeature / timerDisplayMode / enableStatsFeature / enableNotes /
enableClipboardManager / clipboardDisplayMode / enableTerminalFeature / dynamicShelf /
showPowerStatusNotifications / showBatteryIndicator / progressBarStyle / enableGradient
