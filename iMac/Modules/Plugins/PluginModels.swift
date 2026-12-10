import AppKit
import Foundation

/// 宿主当前实现的桥 API 大版本。plugin.json 的 apiVersion 大于此值时
/// 拒绝打开（一次性弹窗说明，避免插件在未知 API 上行为错乱）。
/// v1：onQuery/onEnter/尺寸/剪贴板/db/notify/shellOpen
/// v2：+生命周期(enter/out/show/hide)、subInput、fetch 白名单代理、
///     OCR/LLM、图片剪贴板、dbList/dbClear、console 捕获、
///     hosts 读写 + 备份列表（权限 hosts；写入要过原生确认框 + 系统管理员授权）
enum PluginAPI {
    static let current = 2
}

/// 插件声明的命令入口：每个命令在启动台命令面板单独成一条
/// （多工具插件用它把每个工具都变成一个可搜/可导航的入口）
struct PluginCommandSpec: Codable, Hashable {
    /// 插件内唯一（与插件 id 拼接成全局命令 id）
    let id: String
    let title: String
    /// 搜索关键字（含拼音/缩写）
    let keywords: [String]
    /// 打开插件时传过去的触发关键字（工具 id，如 "json"）；nil = 用 id
    let keyword: String?
    /// SF Symbol（nil = 用插件图标）
    let symbol: String?
    /// 这条命令在启动台里的磁贴颜色（#RRGGBB；nil = 用插件的颜色）
    let color: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(keywords, forKey: .keywords)
        try c.encodeIfPresent(keyword, forKey: .keyword)
        try c.encodeIfPresent(symbol, forKey: .symbol)
        try c.encodeIfPresent(color, forKey: .color)
    }

    private enum CodingKeys: String, CodingKey { case id, title, keywords, keyword, symbol, color }

    /// 这条命令入口的配色：自己声明了用自己的，没有就跟插件的
    func accent(in manifest: PluginManifest) -> CommandAccent? {
        color.flatMap(CommandAccent.init(hex:)) ?? manifest.accent
    }
}

/// 插件声明的首选窗口尺寸（启动台据此自适应；缺省 = 默认 680 宽 / 320 高）
struct PluginWindowSize: Codable, Hashable {
    /// 面板宽度（pt；宿主按屏幕可视区 clamp）
    let width: CGFloat?
    /// 插件内容区高度（pt；不含搜索条/头部/底栏）
    let height: CGFloat?

    init(width: CGFloat? = nil, height: CGFloat? = nil) {
        self.width = width
        self.height = height
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decodeIfPresent(CGFloat.self, forKey: .width)
        height = try c.decodeIfPresent(CGFloat.self, forKey: .height)
    }

    private enum CodingKeys: String, CodingKey { case width, height }
}

/// 插件清单（plugin.json）——一个目录 + 一份 JSON 即插件，无构建链。
/// 前端任意技术栈，入口为 main 指向的 HTML。
struct PluginManifest: Codable, Hashable {
    /// 唯一标识（惯例反向域名，如 imac.json-tools；同时用作数据目录名）
    let id: String
    let name: String
    let version: String
    let description: String?
    let author: String?
    /// 入口页面（相对插件目录）
    let main: String
    /// 启动台触发词（拼音/英文缩写皆可；keyword + 空格 = 带参直达）
    let keywords: [String]
    /// SF Symbol 图标名（原生渲染，免图片资产；icon 二选一）
    let symbol: String?
    /// 图标文件名（相对插件目录，PNG）
    let icon: String?
    /// 入口磁贴的颜色（#RRGGBB）：启动台里插件的条目和它的命令都用它，没有图标文件时
    /// 才画磁贴。缺省 / 写错 = 插件的默认色
    let color: String?
    /// 声明的能力（clipboard / storage / notify），安装时展示、调用时校验
    let permissions: [String]
    /// 首选窗口尺寸（启动台自适应；插件内还可 imac.setWindowSize 动态改）
    let window: PluginWindowSize?
    /// 需要的桥 API 大版本（缺省 1 = 最初版；宿主低于此值拒绝打开）
    let apiVersion: Int
    /// fetch 允许访问的域名白名单（支持 "*.example.com" 子域通配）。
    /// 需配合 permissions 里的 "network"，安装时一并展示
    let allowNetwork: [String]
    /// 命令入口（每个在启动台命令面板单独成条；空 = 只有插件整体一个入口）
    let commands: [PluginCommandSpec]

    /// 宽松解码：keywords/symbol/icon/permissions 等可选字段缺省不炸
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        description = try c.decodeIfPresent(String.self, forKey: .description)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        main = try c.decodeIfPresent(String.self, forKey: .main) ?? "index.html"
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        // 颜色写错类型（比如填了数字）不该连累整个插件加载不出来：读不出就当没声明
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
        window = try c.decodeIfPresent(PluginWindowSize.self, forKey: .window)
        commands = try c.decodeIfPresent([PluginCommandSpec].self, forKey: .commands) ?? []
        apiVersion = try c.decodeIfPresent(Int.self, forKey: .apiVersion) ?? 1
        allowNetwork = try c.decodeIfPresent([String].self, forKey: .allowNetwork) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(author, forKey: .author)
        try c.encode(main, forKey: .main)
        try c.encode(keywords, forKey: .keywords)
        try c.encodeIfPresent(symbol, forKey: .symbol)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encode(permissions, forKey: .permissions)
        try c.encodeIfPresent(window, forKey: .window)
        try c.encode(commands, forKey: .commands)
        try c.encode(apiVersion, forKey: .apiVersion)
        try c.encode(allowNetwork, forKey: .allowNetwork)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, author, main
        case keywords, symbol, icon, color, permissions, window, commands, apiVersion, allowNetwork
    }

    /// 图标（SF Symbol 优先，其次 icon 文件，最后拼图兜底）
    var resolvedSymbol: String { symbol ?? "puzzlepiece.extension" }

    /// 清单给入口磁贴声明的配色：没声明或写不对都是 nil，启动台据此用默认色
    var accent: CommandAccent? { color.flatMap(CommandAccent.init(hex:)) }

    func iconImage(in directory: URL) -> NSImage? {
        guard let icon, Self.isInsideDirectory(icon, directory) else { return nil }
        return NSImage(contentsOf: directory.appendingPathComponent(icon))
    }

    // MARK: - 路径安全

    /// 标识的合法形式。它会被当作目录名、数据文件名和命令 id 的一部分，
    /// 所以只收字母 / 数字 / `.` `_` `-`，且不能以 `.` 开头（挡住 `..` 和隐藏目录）——
    /// 否则 `"../../x"` 这样的 id 能让安装把文件写进、甚至删掉插件目录之外的位置
    static func isSafeID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 100, !id.hasPrefix(".") else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII
                && (scalar.properties.isAlphabetic || (48...57).contains(scalar.value)
                    || scalar == "." || scalar == "_" || scalar == "-")
        }
    }

    /// 相对路径（清单里的入口页、图标）是否落在 `directory` 里面
    static func isInsideDirectory(_ relative: String, _ directory: URL) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.hasPrefix("~") else { return false }
        return isInsideDirectory(directory.appendingPathComponent(relative), directory)
    }

    /// 文件是否落在 `directory` 里面。两边都先解析符号链接再比：插件目录本身经
    /// 符号链接访问时（/tmp → /private/tmp）前缀才对得上；目录里指向外部的
    /// 符号链接也会被认出来
    static func isInsideDirectory(_ url: URL, _ directory: URL) -> Bool {
        guard url.isFileURL, directory.isFileURL else { return false }
        let root = directory.resolvingSymlinksInPath().path
        let path = url.resolvingSymlinksInPath().path
        return path == root || path.hasPrefix(root + "/")
    }
}

/// 已安装插件 = 清单 + 所在目录 + 是否开发目录加载
struct InstalledPlugin: Identifiable, Hashable {
    let manifest: PluginManifest
    /// 插件目录（含 plugin.json；WKWebView 的文件读取权限也限定在这里）
    let directory: URL
    /// 来自开发目录（卸载=直接移除登记，不动源码目录）
    let isDev: Bool

    var id: String { manifest.id }
    var name: String { manifest.name }
    var entryURL: URL { directory.appendingPathComponent(manifest.main) }
}
