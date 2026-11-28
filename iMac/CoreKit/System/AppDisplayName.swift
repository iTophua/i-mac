import Foundation

/// 应用 bundle 的名字：显示名按**用户语言**取（和 Finder / 程序坞一致），
/// 另外给出这个应用可能有的全部名字，供搜索索引使用。
///
/// 很多 app 的 Info.plist 里 `CFBundleDisplayName` 写的是英文名
/// （WeChat.app → "WeChat"），中文显示名（"微信"）在 zh-Hans.lproj/
/// InfoPlist.strings 里。`Bundle.object(forInfoDictionaryKey:)` /
/// `localizedString` 按**进程**语言解析——iMac 自身声明英文时拿不到中文，
/// 启动台里就显示成 WeChat、拼音首字母搜索（wx）也随之失效。
enum AppDisplayName {
    private static let cacheLock = NSLock()   // NSLock 自身是 Sendable
    nonisolated(unsafe) private static var nameCache: [String: String] = [:]

    /// 用户语言下的显示名。取不到依次回退 Info.plist 原值（不少中文 app
    /// 直接在 plist 写中文名）、调用方给的 fallback。
    nonisolated static func localized(bundlePath: String, fallback: String) -> String {
        cacheLock.lock()
        if let cached = nameCache[bundlePath] {
            cacheLock.unlock()
            return cached.isEmpty ? fallback : cached
        }
        cacheLock.unlock()

        var resolved = ""
        if let bundle = Bundle(url: URL(fileURLWithPath: bundlePath)) {
            let infoKeys = ["CFBundleDisplayName", "CFBundleName"]
            // 系统首选语言 → bundle 内的本地化目录：先精确匹配
            // （zh-Hant 用户命中 zh-Hant），再按语言码前缀兜底
            // （zh-Hans-CN → zh-Hans）。forLocalization 要完整目录名，
            // 不能只给语言码
            let preferred = Locale.preferredLanguages
            let available = bundle.localizations
            let language = preferred.lazy
                .compactMap { pref in
                    available.first { $0.caseInsensitiveCompare(pref) == .orderedSame }
                }
                .first ?? preferred.lazy
                .compactMap { pref -> String? in
                    guard let code = Locale(identifier: pref).language.languageCode?.identifier else { return nil }
                    return available.first { $0.hasPrefix(code) }
                }
                .first

            if let language,
               let stringsPath = bundle.path(
                   forResource: "InfoPlist", ofType: "strings",
                   inDirectory: nil, forLocalization: language
               ),
               let table = NSDictionary(contentsOfFile: stringsPath) as? [String: String] {
                for key in infoKeys where resolved.isEmpty {
                    resolved = table[key] ?? ""
                }
            }
            for key in infoKeys where resolved.isEmpty {
                resolved = (bundle.object(forInfoDictionaryKey: key) as? String) ?? ""
            }
            // ${PRODUCT_NAME} 之类占位符当没拿到
            if resolved.hasPrefix("$") { resolved = "" }
        }

        cacheLock.lock()
        nameCache[bundlePath] = resolved
        cacheLock.unlock()
        return resolved.isEmpty ? fallback : resolved
    }

    /// 这个应用可能有的全部名字（去重、保序）：用户语言的显示名打头，其后是
    /// plist 里的显示名、包名与文件夹名。WeChat → ["微信", "WeChat"]。
    nonisolated static func allNames(bundlePath: String) -> [String] {
        let url = URL(fileURLWithPath: bundlePath)
        var names: [String] = []
        func push(_ value: String?) {
            guard let value else { return }
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("$") else { return }
            let alreadyListed = names.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            if !alreadyListed { names.append(trimmed) }
        }
        if let bundle = Bundle(url: url) {
            push(localized(bundlePath: bundlePath, fallback: ""))
            push(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            push(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
        }
        push(url.deletingPathExtension().lastPathComponent)
        return names
    }
}
