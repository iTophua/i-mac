import Foundation

/// 应用 bundle 的名字：显示名按**用户语言**取（和 Finder / 程序坞一致），
/// 另外给出这个应用可能有的全部名字，供搜索索引使用。
///
/// 一律现读磁盘，不经过 `Bundle(url:)`：Bundle 按路径在进程内缓存，包在磁盘上
/// 变了（装到一半、原地升级）它不知道——只要在半成品时读过一次，之后
/// Info.plist 到了、中文名资源到了，读到的还是旧的，直到进程重启；iMac 常驻，
/// 等不到重启。
///
/// 很多 app 的 Info.plist 里 `CFBundleDisplayName` 写的是英文名
/// （WeChat.app → "WeChat"），中文显示名（"微信"）在 zh-Hans.lproj/
/// InfoPlist.strings 里；系统应用放在 InfoPlist.loctable（Xcode 15 起的默认
/// 格式）。按用户语言挑一张表来读，取不到回退 Info.plist 原值（不少中文 app
/// 直接在 plist 写中文名）。
enum AppDisplayName {
    private static let cacheLock = NSLock()   // NSLock 自身是 Sendable
    nonisolated(unsafe) private static var nameCache: [String: String] = [:]

    private static let nameKeys = ["CFBundleDisplayName", "CFBundleName"]

    /// 现读磁盘得到的应用身份：bundle ID + 全部可搜索的名字（去重、保序，
    /// 用户语言的显示名打头，其后是 plist 里的显示名 / 包名与文件夹名：
    /// WeChat → ["微信", "WeChat"]）。Info.plist 读不到 / 没有 bundle ID
    /// （没装完、不是应用包）返回 nil
    nonisolated static func identify(bundlePath: String) -> (bundleID: String, names: [String])? {
        let info = readPlist(bundlePath + "/Contents/Info.plist") ?? [:]
        guard let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }

        var names: [String] = []
        func push(_ value: Any?) {
            guard let string = value as? String else { return }
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            // ${PRODUCT_NAME} 之类占位符当没拿到
            guard !trimmed.isEmpty, !trimmed.hasPrefix("$") else { return }
            let alreadyListed = names.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
            if !alreadyListed { names.append(trimmed) }
        }
        let name = displayName(bundlePath: bundlePath, info: info)
        // 顺手刷新缓存：监控 / 启动项页读显示名走的是缓存，索引每次重扫
        // 都现读，读到的一定比缓存里的新
        cacheLock.lock()
        nameCache[bundlePath] = name
        cacheLock.unlock()
        push(name)
        for key in nameKeys { push(info[key]) }
        push(URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent)
        return (bundleID, names)
    }

    /// 用户语言下的显示名。取不到依次回退 Info.plist 原值、调用方给的 fallback。
    /// `refresh`：跳过缓存现读，读到的结果回填缓存
    nonisolated static func localized(bundlePath: String, fallback: String, refresh: Bool = false) -> String {
        cacheLock.lock()
        if !refresh, let cached = nameCache[bundlePath] {
            cacheLock.unlock()
            return cached.isEmpty ? fallback : cached
        }
        cacheLock.unlock()

        let resolved = displayName(
            bundlePath: bundlePath,
            info: readPlist(bundlePath + "/Contents/Info.plist") ?? [:]
        )

        cacheLock.lock()
        nameCache[bundlePath] = resolved
        cacheLock.unlock()
        return resolved.isEmpty ? fallback : resolved
    }

    // MARK: - 现读磁盘

    /// plist 文件读成字典（二进制 / XML / 老式文本格式都认），读不到返回 nil
    nonisolated private static func readPlist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var format: PropertyListSerialization.PropertyListFormat = .xml
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: &format)) as? [String: Any]
    }

    /// 用户语言下的显示名：本地化表里的 CFBundleDisplayName / CFBundleName，
    /// 没有就取 Info.plist 原值
    nonisolated private static func displayName(bundlePath: String, info: [String: Any]) -> String {
        var resolved = ""
        let loctable = readPlist(bundlePath + "/Contents/Resources/InfoPlist.loctable")
        if let language = preferredLanguage(bundlePath: bundlePath, info: info, loctable: loctable) {
            let table = readPlist(bundlePath + "/Contents/Resources/\(language).lproj/InfoPlist.strings")
                ?? loctable?[language] as? [String: Any]
            for key in nameKeys where resolved.isEmpty {
                resolved = table?[key] as? String ?? ""
            }
        }
        for key in nameKeys where resolved.isEmpty {
            resolved = info[key] as? String ?? ""
        }
        // ${PRODUCT_NAME} 之类占位符当没拿到
        if resolved.hasPrefix("$") { resolved = "" }
        return resolved
    }

    /// 这个包有的语言：Resources 下的 *.lproj、InfoPlist.loctable 里的语言段、
    /// plist 声明的 CFBundleLocalizations。按用户语言偏好挑最合适的一个——
    /// 匹配规则交给系统（和 Bundle 挑本地化目录是同一套）：zh-Hans-CN 的用户
    /// 面对 zh_CN / zh_HK / zh_TW 能挑对，不会看目录顺序碰运气
    nonisolated private static func preferredLanguage(
        bundlePath: String,
        info: [String: Any],
        loctable: [String: Any]?
    ) -> String? {
        var available: [String] = []
        if let items = try? FileManager.default.contentsOfDirectory(atPath: bundlePath + "/Contents/Resources") {
            available += items.filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(".lproj".count)) }
        }
        // loctable 里除了语言段还有 LocProvenance 这类元数据：只认带 CFBundle 键的那段
        for (language, section) in loctable ?? [:] {
            if let strings = section as? [String: Any],
               strings.keys.contains(where: { $0.hasPrefix("CFBundle") }) {
                available.append(language)
            }
        }
        available += info["CFBundleLocalizations"] as? [String] ?? []
        guard !available.isEmpty else { return nil }
        return Bundle.preferredLocalizations(from: available, forPreferences: Locale.preferredLanguages).first
    }
}
