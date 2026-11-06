import AppKit
import Foundation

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
    /// 声明的能力（clipboard / storage / notify），安装时展示、调用时校验
    let permissions: [String]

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
        permissions = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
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
        try c.encode(permissions, forKey: .permissions)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, author, main
        case keywords, symbol, icon, permissions
    }

    /// 图标（SF Symbol 优先，其次 icon 文件，最后拼图兜底）
    var resolvedSymbol: String { symbol ?? "puzzlepiece.extension" }

    func iconImage(in directory: URL) -> NSImage? {
        guard let icon else { return nil }
        return NSImage(contentsOf: directory.appendingPathComponent(icon))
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
