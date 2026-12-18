# iMac

一体化 macOS 效率工具箱（自用项目）。剪贴板、截图、翻译、全局终端、启动台、系统清理、系统监控整合为一个原生 Swift/SwiftUI 应用，替代 Atoll + Thaw + Maccy/Paste + iTerm2 + uTools + CleanShot X + Bob + CleanMyMac 组合。

**当前状态**：v0.5——Atoll/Thaw 真·移植完成。灵动岛六 tab（完整媒体卡+横滑切歌+换歌预览/计时器/日历/Shelf 拖放/监控/剪贴板）、充电实时活动、可视化快捷键改键、菜单栏管理面板（三段+重隐藏策略）、Atoll 式分组设置窗口。设置对照账本见 [docs/Atoll设置对照.md](docs/Atoll设置对照.md)。

## 构建与运行

```bash
brew install xcodegen        # 工程生成器（一次性）
xcodegen generate            # 从 project.yml 生成 Xcode 工程
open iMac.xcodeproj          # Xcode 中 ⌘R 运行
# 或命令行构建：
xcodebuild -project iMac.xcodeproj -scheme iMac -configuration Debug build
```

- 部署目标 macOS 15+；SwiftTerm 以本地包形式内嵌于 `vendor/SwiftTerm`（无需网络拉取依赖）
- 首次运行需在系统设置授权（app 菜单栏图标 → 设置 → 权限，或按功能触发时引导）：
  - **辅助功能**：剪贴板回贴（合成 ⌘V）、翻译划词取词
  - **屏幕录制**：截图、截图翻译、监控
  - **通知**：监控告警（可选）
- 注意：开发签名重建后，系统可能要求重新勾选辅助功能授权

## 功能与默认快捷键（全部可在热键层面自定义规划中，当前为代码内默认值）

| 功能 | 默认键 | 说明 |
|---|---|---|
| 启动台 | ⌥Space | 横向卡片流，拼音/首字母搜索（wx→微信），frecency 排序，命令面板；装 / 删应用后索引自动更新 |
| 剪贴板 | ⌘⇧V | 底部横向卡片架，OCR/收藏/批量拼接，⏎ 回贴 ⇧⏎ 纯文本 ⌘1-9 快选 |
| 截图 | ⌘⇧A | 选区/窗口悬停/空格全屏 → 标注工具条（七工具+马赛克+序号）→ 复制/保存/贴图/OCR |
| 划词翻译 | ⌥D | 选中文字按键即译（AX 取词 + 驼峰拆分），AI/DeepL 双引擎自动降级 |
| 截图翻译 | ⌥S | 框选 → OCR → 翻译 |
| 输入翻译 | ⌥A | 浮动输入窗 |
| 翻译历史 | ⌥H | 底部抽屉，可搜索 / 复制 / 重查；托盘菜单与启动台搜"翻译历史"亦可 |
| 终端 | ⌥⇧Space | 底部抽屉（隐藏会话保活），⌘N 普通窗口（Dock 动态显隐） |
| 监控 | 菜单栏仪表图标（左键） | 卡片面板（CleanMyMac Menu 式）：CPU/内存/网络测速/存储清理/电池报告/蓝牙管理 + 告警；右键=应用菜单 |
| 监控维护中心 | 托盘右键第一项 / 面板右下角 / 启动台搜"监控维护中心" | 一个窗口八页：仪表盘/监控中心（全量进程表，CPU·内存·网络·磁盘四视角）/智能扫描/垃圾清理/应用卸载（关联残留清理）/重复文件/快照空间/磁盘可视化（squarified 树图下钻） |
| 灵动岛 | 刘海悬停 | 展开面板：监控四磁贴 + 最近剪贴板点按回贴（媒体控制二期） |
| 菜单栏管理 | 分隔图标点击 | 三段式隐藏（机制版，项枚举二期） |

## 模块架构

```
CoreKit（共享层）        Feature Modules
├── 模块系统 AppModule   ├── Clipboard  剪贴板
├── 热键中心 (Carbon)    ├── Screenshot 截图
├── 权限管理             ├── Translate  翻译
├── SQLite 封装          ├── Terminal   终端（SwiftTerm）
├── BottomDrawer 容器    ├── Launcher   启动台
├── OCR 引擎 (Vision)    ├── Clean      系统清理
├── LLM 客户端 (SSE流式)  └── Monitor    系统监控
└── CommandRegistry
```

每个模块实现 `AppModule` 协议并注册到 `ModuleRegistry`（设置 → 模块 可开关）；功能入口统一注册到 `CommandRegistry` 供启动台命令面板消费。

## 数据位置

- SQLite：`~/Library/Application Support/iMac/`（clipboard / translate / speedtest）
- 图片资产：`~/Library/Application Support/iMac/ClipboardData/`（hash 去重）
- 截图保存：`~/Pictures/iMac/Screenshots`（保存动作默认目录）

## 性能（实测 vs 预算）

| 指标 | 预算 | 实测（7 模块全载） |
|---|---|---|
| 空闲内存 | ≤120MB | **84MB（全模块全载）** |
| 空闲 CPU | <1% | **≈0%**（监控后台 15s 低速轮询） |

## 许可

GPL-3.0（衍生自 Atoll/boring.notch 与 Thaw/Ice 的参考实现，自用）。SwiftTerm 内嵌于 vendor/（遵循其原许可）。
