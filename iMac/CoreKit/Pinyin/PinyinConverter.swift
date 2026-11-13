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

    /// 拉丁词缩写：词首字母 + 词内大写字母（英文名按缩写搜索用）。
    /// "DeepSeek Harness" → "dsh"、"iDBLink" → "idbl"、"微信 WeChat" → "wc"。
    /// 中文不进入缩写——那部分由 initials() 的拼音首字母覆盖
    static func acronym(_ text: String) -> String {
        var result = ""
        var atWordStart = true
        for scalar in text.unicodeScalars {
            guard scalar.isASCII else {
                // 中文等非 ASCII：视为词边界，本身不计入缩写
                atWordStart = true
                continue
            }
            let char = Character(scalar)
            if char.isLetter || char.isNumber {
                if atWordStart || char.isUppercase {
                    result.append(char)
                }
                atWordStart = false
            } else {
                atWordStart = true
            }
        }
        return result.lowercased()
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
