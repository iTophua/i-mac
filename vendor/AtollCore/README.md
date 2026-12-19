# Atoll（内嵌副本）

本目录是 [Atoll (DynamicIsland)](https://github.com/Ebullioscopic/Atoll) 源码的副本，许可证是 GPL-3.0（见 [LICENSE](LICENSE)）；Atoll 的上游衍生自 boring.notch（见 [NOTICE](NOTICE)）。

这份副本为并入 iMac 做过改动：替换了应用入口、裁掉用不到的模块、接入 iMac 的主题和模块系统等。各文件的改动见 git 提交历史，源文件头部的版权与许可声明保持原样。

## 同步基线

当前对应上游 `dev@56be94a`（v3.1.0 发布之后，2026-12-19 同步）。从这次起不再整份合并上游的设置页：`components/Settings/SettingsView.swift` 是 iMac 自己维护的版本，上游其余部分按需摘取。

有意不带的：灵动岛自带的剪贴板、终端、系统统计、取色器（iMac 各有专门模块）、上游的防休眠与清洁模式、LLM 用量面板的上游更新、AI 密钥进钥匙串、Maccy 剪贴板来源、第三方扩展的纯内容页（上游 #817，需要升级 AtollExtensionKit）。
