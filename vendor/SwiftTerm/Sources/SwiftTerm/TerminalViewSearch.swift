//
//  TerminalViewSearch.swift
//  SwiftTerm
//
//  Search integration for TerminalView.
//

#if os(macOS) || os(iOS) || os(visionOS)
import Foundation

extension TerminalView {
    /// Search and selection state are guarded by `terminal.terminalLock`;
    /// public entry points acquire it before touching that state.
    /// Finds the next match for `term`, selects it, and optionally scrolls it into view.
    /// - Parameters:
    ///   - term: The search term.
    ///   - options: Search options (case sensitivity, regex, whole word).
    ///   - scrollToResult: Whether to scroll the result into view.
    /// - Returns: `true` if a match was found.
    @discardableResult
    public func findNext (_ term: String, options: SearchOptions = SearchOptions(), scrollToResult: Bool = true) -> Bool {
        let resultRow: Int? = withTerminal { _ in
            guard let search = search, let selection = selection else {
                return nil
            }

            search.updateLastSelection(currentSearchSelection(selection))
            if let result = search.findNext(term: term, options: options) {
                return applySearchResultLocked(result, selection: selection)
            }

            selection.selectNone()
            return nil
        }
        if let resultRow {
            if scrollToResult {
                scrollToReveal(row: resultRow)
            }
            return true
        }
        return false
    }

    /// Finds the previous match for `term`, selects it, and optionally scrolls it into view.
    /// - Parameters:
    ///   - term: The search term.
    ///   - options: Search options (case sensitivity, regex, whole word).
    ///   - scrollToResult: Whether to scroll the result into view.
    /// - Returns: `true` if a match was found.
    @discardableResult
    public func findPrevious (_ term: String, options: SearchOptions = SearchOptions(), scrollToResult: Bool = true) -> Bool {
        let resultRow: Int? = withTerminal { _ in
            guard let search = search, let selection = selection else {
                return nil
            }

            search.updateLastSelection(currentSearchSelection(selection))
            if let result = search.findPrevious(term: term, options: options) {
                return applySearchResultLocked(result, selection: selection)
            }

            selection.selectNone()
            return nil
        }
        if let resultRow {
            if scrollToResult {
                scrollToReveal(row: resultRow)
            }
            return true
        }
        return false
    }

    /// 从可视区顶部起找（新开一轮搜索 / 关键词变了时用），而不是 `findNext` 的
    /// 「没有选区就从回滚缓冲第一行找」——那会把视图拽到几千行之前最早的一处匹配。
    /// 可视区里没有时继续往下、再绕回滚动缓冲顶部；之后的 `findNext` 照常从这一处接着走。
    @discardableResult
    public func findNextFromViewport (_ term: String, options: SearchOptions = SearchOptions(), scrollToResult: Bool = true) -> Bool {
        let resultRow: Int? = withTerminal { terminal in
            guard let search = search, let selection = selection, !term.isEmpty else {
                return nil
            }
            // 引擎按「上一次选区」起步：搜索词没变从选区末尾起找、变了从选区起点起找。
            // 两端都设成可视区左上角，两种情况都从这里开始
            let anchor = Position(col: 0, row: terminal.displayBuffer.yDisp)
            search.updateLastSelection(SearchSelection(start: anchor, end: anchor))
            if let result = search.findNext(term: term, options: options) {
                return applySearchResultLocked(result, selection: selection)
            }
            selection.selectNone()
            return nil
        }
        if let resultRow {
            if scrollToResult {
                scrollToReveal(row: resultRow)
            }
            return true
        }
        return false
    }


    /// Position of the current match among all matches for `term`: a 1-based
    /// `index` (0 when there is no current match) and the `total` match count
    /// (capped at `limit`). Drives a "2/14" style counter in a search UI.
    public func searchMatchSummary (_ term: String, options: SearchOptions = SearchOptions(), limit: Int = 1000) -> (index: Int, total: Int) {
        withTerminal { _ in
            guard let search = search else {
                return (0, 0)
            }
            let all = search.findAll(term: term, options: options, limit: limit)
            guard let last = search.lastResult,
                  let i = all.firstIndex(where: { $0.row == last.row && $0.col == last.col }) else {
                return (0, all.count)
            }
            return (i + 1, all.count)
        }
    }

    /// Clears the current search state and selection.
    public func clearSearch () {
        withTerminal { _ in
            search?.reset()
            selection?.selectNone()
        }
    }

    private func applySearchResultLocked (_ result: SearchResult, selection: SelectionService) -> Int {
        terminal.terminalLock.preconditionLocked()
        let range = search?.selectionRange(for: result) ?? (start: Position(col: result.col, row: result.row),
                                                           end: Position(col: result.col, row: result.row))
        selection.setSelection(start: range.start, end: range.end)
        return result.row
    }

    private func currentSearchSelection (_ selection: SelectionService) -> SearchSelection? {
        terminal.terminalLock.preconditionLocked()
        guard selection.active else {
            return nil
        }
        let start = selection.start
        let end = selection.end
        switch Position.compare(start, end) {
        case .before, .equal:
            return SearchSelection(start: start, end: end)
        case .after:
            return SearchSelection(start: end, end: start)
        }
    }

    private func scrollToReveal (row: Int) {
        let target: Int? = withTerminal { terminal in
            let displayBuffer = terminal.displayBuffer
            let rows = displayBuffer.rows
            guard rows > 0 else {
                return nil
            }
            if terminal.isDisplayBufferAlternate {
                return nil
            }

            let upperVisible = displayBuffer.yDisp
            let lowerVisible = displayBuffer.yDisp + rows - 1
            if row >= upperVisible && row <= lowerVisible {
                return nil
            }

            let maxScrollback = max(0, displayBuffer.lines.count - rows)
            var target = row - rows / 2
            if target < 0 {
                target = 0
            }
            if target > maxScrollback {
                target = maxScrollback
            }
            return target
        }
        if let target {
            scrollTo(row: target)
        }
    }
}
#endif
