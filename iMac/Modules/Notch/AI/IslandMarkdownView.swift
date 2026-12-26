import SwiftUI

/// 轻量 Markdown 渲染：标题 / 段落 / 列表 / 引用 / 代码块 / 行内粗斜体、行内代码、链接。
/// 不引第三方库；流式回复时按块重排，代码块用等宽字体 + 横向滚动
struct IslandMarkdownView: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(IslandMarkdownParser.blocks(from: text).enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: IslandMarkdownBlock) -> some View {
        switch block {
        case .paragraph(let content):
            Text(IslandMarkdownParser.inline(content))
                .font(IslandTheme.Typography.row)
                .foregroundStyle(IslandTheme.Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .heading(let level, let content):
            Text(IslandMarkdownParser.inline(content))
                .font(.system(size: level <= 1 ? 16 : (level == 2 ? 14.5 : 13.5), weight: .bold))
                .foregroundStyle(IslandTheme.Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .code(let language, let content):
            VStack(alignment: .leading, spacing: 4) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(IslandTheme.Palette.secondaryText)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(content)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(IslandTheme.Palette.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(IslandTheme.Palette.popup.opacity(0.75))
            )
        case .bullet(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                        Text(IslandMarkdownParser.inline(item))
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        case .numbered(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .top, spacing: 6) {
                        Text("\(index + 1).")
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.secondaryText)
                            .monospacedDigit()
                        Text(IslandMarkdownParser.inline(item))
                            .font(IslandTheme.Typography.row)
                            .foregroundStyle(IslandTheme.Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        case .quote(let content):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(IslandTheme.Palette.accent.opacity(0.6))
                    .frame(width: 3)
                Text(IslandMarkdownParser.inline(content))
                    .font(IslandTheme.Typography.row)
                    .foregroundStyle(IslandTheme.Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 1)
        }
    }
}

enum IslandMarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String)
    case bullet([String])
    case numbered([String])
    case quote(String)
}

enum IslandMarkdownParser {
    static func blocks(from raw: String) -> [IslandMarkdownBlock] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        var blocks: [IslandMarkdownBlock] = []
        var paragraph: [String] = []
        var index = 0

        func flushParagraph() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph.removeAll()
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 代码块
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                blocks.append(.code(language: language.isEmpty ? nil : language, text: codeLines.joined(separator: "\n")))
                continue
            }

            // 空行
            if trimmed.isEmpty {
                flushParagraph()
                index += 1
                continue
            }

            // 标题
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                let rest = trimmed.dropFirst(hashes)
                if hashes <= 6, rest.hasPrefix(" ") {
                    flushParagraph()
                    blocks.append(.heading(level: hashes, text: String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)))
                    index += 1
                    continue
                }
            }

            // 无序列表
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                var items: [String] = []
                while index < lines.count {
                    let item = lines[index].trimmingCharacters(in: .whitespaces)
                    guard item.hasPrefix("- ") || item.hasPrefix("* ") || item.hasPrefix("• ") else { break }
                    items.append(String(item.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                blocks.append(.bullet(items))
                continue
            }

            // 有序列表
            if let numbered = numberedItem(trimmed) {
                flushParagraph()
                var items: [String] = [numbered]
                index += 1
                while index < lines.count {
                    let item = lines[index].trimmingCharacters(in: .whitespaces)
                    guard let next = numberedItem(item) else { break }
                    items.append(next)
                    index += 1
                }
                blocks.append(.numbered(items))
                continue
            }

            // 引用
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var quoteLines: [String] = []
                while index < lines.count {
                    let item = lines[index].trimmingCharacters(in: .whitespaces)
                    guard item.hasPrefix("> ") || item == ">" else { break }
                    quoteLines.append(item == ">" ? "" : String(item.dropFirst(2)))
                    index += 1
                }
                blocks.append(.quote(quoteLines.joined(separator: "\n")))
                continue
            }

            paragraph.append(line)
            index += 1
        }
        flushParagraph()
        return blocks
    }

    private static func numberedItem(_ line: String) -> String? {
        guard let dot = line.firstIndex(of: ".") else { return nil }
        let prefix = line[..<dot]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return nil }
        let rest = line[line.index(after: dot)...]
        guard rest.hasPrefix(" ") else { return nil }
        return String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
