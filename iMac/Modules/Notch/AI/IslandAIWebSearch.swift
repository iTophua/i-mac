import Foundation

/// 轻量联网搜索：用 DuckDuckGo 的 HTML 结果页（不需要 API Key），取前几条标题 / 摘要 / 链接
/// 交给模型当参考；失败就返回空数组，对话照常进行
enum IslandAIWebSearch {
    struct Result: Equatable {
        let title: String
        let snippet: String
        let url: String
    }

    static func search(query: String, limit: Int = 5) async -> [Result] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Task.isCancelled else { return [] }
        if let html = await fetchHTML(query: trimmed) {
            let parsed = parse(html: html, limit: limit)
            if !parsed.isEmpty { return parsed }
        }
        guard !Task.isCancelled else { return [] }
        return await instantAnswer(query: trimmed, limit: limit)
    }

    private static func fetchHTML(query: String) async -> String? {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func parse(html: String, limit: Int) -> [Result] {
        let linkPattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#
        let snippetPattern = #"<(?:a|div)[^>]*class="result__snippet"[^>]*>(.*?)</(?:a|div)>"#
        let links = matches(pattern: linkPattern, in: html)
        let snippets = matches(pattern: snippetPattern, in: html)
        var results: [Result] = []
        for (index, link) in links.enumerated() where index < limit {
            let url = decodeRedirect(link[0])
            let title = clean(link[1])
            let snippet = index < snippets.count ? clean(snippets[index][0]) : ""
            if title.isEmpty || url.isEmpty { continue }
            results.append(Result(title: title, snippet: snippet, url: url))
        }
        return results
    }

    private static func matches(pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (1..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
        }
    }

    private static func decodeRedirect(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("//") { text = "https:" + text }
        if let components = URLComponents(string: text),
           let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value {
            return target
        }
        return text
    }

    private static func clean(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let entities: [(String, String)] = [
            ("&amp;", "&"), ("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"),
            ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&hellip;", "…"),
        ]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func instantAnswer(query: String, limit: Int) async -> [Result] {
        var components = URLComponents(string: "https://api.duckduckgo.com/")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "no_html", value: "1"),
            URLQueryItem(name: "skip_disambig", value: "1"),
        ]
        guard let url = components?.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard !Task.isCancelled, let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var results: [Result] = []
        if let abstract = json["AbstractText"] as? String, !abstract.isEmpty,
           let url = json["AbstractURL"] as? String {
            results.append(Result(title: json["Heading"] as? String ?? "摘要", snippet: abstract, url: url))
        }
        if let topics = json["RelatedTopics"] as? [[String: Any]] {
            for topic in topics {
                guard results.count < limit, let text = topic["Text"] as? String,
                      let url = topic["FirstURL"] as? String else { continue }
                results.append(Result(title: String(text.prefix(40)), snippet: text, url: url))
            }
        }
        return results
    }
}
