<div align="center">

<img src="docs/images/icon.png" width="128" height="128" alt="iMac 图标">

# iMac

**一体化 macOS 效率工具箱**

剪贴板 · 截图 · 翻译 · 全局终端 · 启动台 · 监控与清理 · 灵动岛

[![Release](https://img.shields.io/github/v/release/iTophua/i-mac?style=flat-square&label=%E6%9C%80%E6%96%B0%E7%89%88)](https://github.com/iTophua/i-mac/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/iTophua/i-mac/total?style=flat-square&label=%E4%B8%8B%E8%BD%BD%E9%87%8F)](https://github.com/iTophua/i-mac/releases/latest)
[![Platform](https://img.shields.io/badge/macOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white)](https://support.apple.com/macos)
[![License](https://img.shields.io/badge/License-GPL--3.0-0ea5e9?style=flat-square)](LICENSE)

[下载](https://github.com/iTophua/i-mac/releases/latest) · [功能](#功能) · [界面](#界面) · [安装](#安装) · [从源码构建](#从源码构建)

</div>

![启动台](docs/images/launcher.webp)

## 简介

iMac 是一个常驻菜单栏的原生 macOS 工具，把日常要用的一组小工具收进同一个 app，全部用 ⌥ / ⇧ 加个别键位的全局快捷键呼出，随手开关，不打断手头的事。所有数据都留在本机。

它是给自己写的工具：功能取舍、界面和默认键位都按一个人的使用习惯来，代码开源出来是给有同样需求的人省点事。

## 功能

| 模块 | 默认快捷键 | 能做什么 |
|---|---|---|
| 启动台 | ⌥Space | 应用与命令面板：拼音 / 首字母 / 缩写搜索（wx → 微信），按使用频率排序，搜文件、搜网页；装 / 删应用后索引自动更新 |
| 剪贴板 | ⌘⇧V | 历史剪贴板，搜索、收藏、OCR、批量拼接；⏎ 回贴，⇧⏎ 纯文本，⌘1–9 快选 |
| 截图 | ⌘⇧A | 选区 / 窗口 / 全屏，滚动长截图、录屏；标注工具条（箭头、文字、马赛克、序号等）→ 复制 / 保存 / 贴图 / OCR |
| 划词翻译 | ⌥D | 选中文字按键即译，自动识别语种，AI 与 DeepL 双引擎自动降级 |
| 截图翻译 | ⌥S | 框选 → OCR → 翻译 |
| 输入翻译 | ⌥A | 浮动输入窗，想译什么打什么 |
| 翻译历史 | ⌥H | 底部抽屉，可搜索、复制、重查 |
| 终端 | ⌥⇧Space | 底部抽屉式终端，多标签、分屏、SSH 直连、AI 命令助手；隐藏时会话保活；⌘N 开独立窗口 |
| 监控 | 菜单栏仪表左键 | CPU / 内存 / 存储 / 电池 / 网络 / 蓝牙设备一屏看完，网速测试，告警 |
| 监控维护中心 | 托盘右键第一项 | 仪表盘、进程监控、智能扫描、垃圾清理、应用卸载、重复文件、快照空间、磁盘可视化 |
| 灵动岛 | 刘海悬停 | 媒体控制、计时器、日历、提醒、Shelf 拖放、最近剪贴板 |
| 插件 | — | 用网页写小工具，打包成 `.imacpkg` 双击安装；插件自带图标与入口颜色 |

几条贯穿全局的设计：

- **不做任何自动清理**：监控维护中心到点只提醒，清不清理由你进了页面再决定。
- **一个 app 一套主题**：浅色 / 深色各自一套配色，每个模块有自己的身份色。
- **键位都能改**：所有全局快捷键都可以在设置里重新绑定。

## 界面

| | |
|---|---|
| ![监控面板](docs/images/monitor.webp) | ![监控维护中心](docs/images/clean-center.webp) |
| 监控面板：一屏看清这台机器的状态 | 监控维护中心：八个维护页面在一个窗口里 |
| ![输入翻译](docs/images/translate.webp) | ![关于与更新](docs/images/settings-about.webp) |
| 输入翻译：⌥A 浮动输入窗 | 设置 → 关于与更新：在线更新的开关和入口 |

## 安装

**系统要求**：macOS 26 或更高版本。在 Apple Silicon 上日常使用；Intel 架构随包一起构建，但没有实机验证。

1. 到 [Releases](https://github.com/iTophua/i-mac/releases/latest) 下载 `iMac-<版本>.zip`，解压，把 `iMac.app` 拖进「应用程序」。
2. 第一次打开：这个 app 没有 Apple 的开发者证书，系统会拦一下。在 `iMac.app` 上右键选「打开」，或到「系统设置 → 隐私与安全性」点「仍要打开」。只需要这一次。
3. 启动后按需授权（见下表）。
4. 开机自启、模块开关都在设置里。

**在线更新**：装在「应用程序」里的副本每天在后台静默检查一次 GitHub Release。有新版本时不弹窗，只在「设置 → 关于与更新」和托盘菜单上标记；下载、安装、重新启动都由你点了才开始。更新包带 EdDSA 签名，并要求代码签名与当前版本一致，所以辅助功能 / 屏幕录制授权在更新后不会丢。

### 需要的权限

| 权限 | 用在哪 | 是否必需 |
|---|---|---|
| 辅助功能 | 剪贴板回贴（合成 ⌘V）、划词翻译取词 | 用这两项才需要 |
| 屏幕录制 | 截图、录屏、滚动截图、监控 | 用这几项才需要 |
| 通知 | 监控告警 | 可选 |
| 蓝牙 | 监控里显示已连接设备的电量 | 可选 |
| 自动化（Apple 事件） | 灵动岛控制音乐播放 | 可选 |
| 日历 / 提醒事项 | 灵动岛日历与提醒小组件 | 可选 |
| 相机 / 麦克风 | 灵动岛 Mirror 模式、带声音的录屏 | 可选 |
| 桌面 / 文稿 / 下载文件夹 | 保存截图与录屏 | 按需 |

### 默认快捷键

| 功能 | 默认键 |
|---|---|
| 启动台 | ⌥Space |
| 剪贴板 | ⌘⇧V |
| 截图 | ⌘⇧A |
| 划词翻译 | ⌥D |
| 截图翻译 | ⌥S |
| 输入翻译 | ⌥A |
| 翻译历史 | ⌥H |
| 终端 | ⌥⇧Space |
| 终端新窗口 | ⌘N |
| 设置 | ⌘, |

## 数据位置

全部在本机，不上传：

- SQLite 数据库：`~/Library/Application Support/iMac/`（剪贴板、翻译历史、网速记录等）
- 剪贴板图片：`~/Library/Application Support/iMac/ClipboardData/`
- 截图默认保存到：`~/Pictures/iMac/Screenshots`

## 从源码构建

```bash
brew install xcodegen        # 工程生成器，一次性
xcodegen generate            # 从 project.yml 生成 Xcode 工程
open iMac.xcodeproj          # 在 Xcode 里 ⌘R

./build.sh                   # 命令行：Debug 构建 + 签名 + 启动
./release.sh                 # 命令行：Release 构建 + 安装到 /Applications
./release.sh dmg             # 另出一份分发用的 DMG（dist/iMac.dmg）
```

- 部署目标 macOS 26；依赖以 Swift Package 引入，SwiftTerm、Atoll 等以本地包形式内嵌在 `vendor/`，不需要另外拉取。
- **签名**固定用一把本地自签证书 `iMac Local Signing`：系统按签名身份认 app，身份不变，辅助功能 / 屏幕录制授权就一直在。证书在 `.certs/` 里，不入库；丢了按 `build.sh` 开头的注释重建。
- **版本号**只有一个来源：`vX.Y.Z` 的 git tag 加提交数（`scripts/version.sh`）。CI 发的包和本机 `release.sh` 装的包用同一套算法。

### 发版

```bash
git tag -a v0.2.0 -m "这次更新做了什么"   # 注释正文就是版本说明；不写正文则用提交标题自动生成
git push origin v0.2.0
```

推送 tag 后 [GitHub Actions](.github/workflows/release.yml) 自动完成：构建 → 签名 → 打成 Sparkle 更新包并做 EdDSA 签名 → 生成 `appcast.xml` 和版本说明 → 创建 Release。已经在用的 iMac 会在下一次后台检查时发现它。

CI 需要三个仓库 Secrets：`MACOS_SIGNING_P12`（签名证书的 base64）、`MACOS_SIGNING_PASSWORD`、`SPARKLE_PRIVATE_KEY`（EdDSA 私钥）。**EdDSA 私钥一旦用来发过版就不能换**：换了，已经装出去的副本会拒绝之后的更新。

## 架构

```
CoreKit（共享层）            Feature Modules
├── 模块系统 AppModule       ├── Clipboard   剪贴板
├── 热键中心 (Carbon)        ├── Screenshot  截图
├── 权限管理                 ├── Translate   翻译
├── SQLite 封装              ├── Terminal    终端（SwiftTerm）
├── BottomDrawer 容器        ├── Launcher    启动台
├── OCR 引擎 (Vision)        ├── Clean       系统清理
├── LLM 客户端 (SSE 流式)    └── Monitor     系统监控
└── CommandRegistry
```

每个模块实现 `AppModule` 协议并注册到 `ModuleRegistry`（设置 → 模块，可随时开关）；功能入口统一注册到 `CommandRegistry`，供启动台的命令面板消费。模块停用时整批摘掉自己的热键、菜单项和启动台命令，下次启用再挂回来。

在线更新基于 [Sparkle 2](https://sparkle-project.org/)：`UpdateCoordinator` 负责静默探测、关于页 / 托盘 / 启动台上的标记，以及重启前对终端会话的确认；下载、校验、替换、重启交给 Sparkle 的标准流程。

## 性能

| 指标 | 预算 | 实测（全部模块开启） |
|---|---|---|
| 空闲内存 | ≤ 120 MB | 约 84 MB |
| 空闲 CPU | < 1% | ≈ 0%（监控后台 15 秒低速轮询） |

## 致谢与许可

灵动岛部分直接内嵌了 [Atoll](https://github.com/Ebullioscopic/Atoll)（DynamicIsland）的代码；Atoll 本身衍生自 [boring.notch](https://github.com/TheBoredTeam/boring.notch)。这两个项目都是 GPL-3.0，许可证和声明原样保留在 `vendor/AtollCore/`（[LICENSE](vendor/AtollCore/LICENSE)、[NOTICE](vendor/AtollCore/NOTICE)）。

内嵌在仓库里的第三方代码：

| 组件 | 用在哪 | 许可 |
|---|---|---|
| Atoll（含衍生自 boring.notch 的部分） | 灵动岛 | GPL-3.0 |
| AtollExtensionKit | 灵动岛扩展 | LGPL-3.0 |
| SwiftTerm | 终端 | MIT |
| SwiftUIIntrospect | 取 SwiftUI 背后的 AppKit 视图 | MIT |

其余依赖（Sparkle、Lottie、Pow、Defaults、KeyboardShortcuts 等）以 Swift Package 引入，遵循各自的开源许可。

本项目的代码以 [GPL-3.0](LICENSE) 发布。
