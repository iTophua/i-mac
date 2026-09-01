import Foundation

/// 中文 → 拼音转换（系统 CFStringTransform 实现，零依赖）。
/// "微信" → 全拼 "weixin" / 首字母 "wx"
enum PinyinConverter {
    /// 全拼（无声调、无空格），非中文字符保留原样
    static func fullPinyin(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        guard CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false),
              CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        else { return text.lowercased() }
        return (mutable as String)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .joined()
    }

    /// 拼音首字母（按音节取首字母），非中文字符取原字符
    static func initials(_ text: String) -> String {
        let mutable = NSMutableString(string: text)
        guard CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false),
              CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        else { return text.lowercased() }
        let syllables = (mutable as String).lowercased().split(whereSeparator: \.isWhitespace)
        return syllables.compactMap(\.first).map(String.init).joined()
    }
}
