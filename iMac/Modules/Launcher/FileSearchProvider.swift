import Foundation

/// 文件搜索 Provider（Spotlight 元数据，启动台二期扩展点）。
/// 防抖 300ms；查询完成通知取前 N 条。
@MainActor
final class FileSearchProvider: ObservableObject {
    struct FileHit: Identifiable, Hashable {
        var id: String { path }
        let name: String
        let path: String
        let isDirectory: Bool
    }

    @Published private(set) var results: [FileHit] = []

    private var query: NSMetadataQuery?
    private var observerToken: NSObjectProtocol?
    private var debounceTask: Task<Void, Never>?
    private let maxResults = 6

    func search(_ text: String) {
        debounceTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else {
            cancel()
            results = []
            return
        }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.runQuery(trimmed)
        }
    }

    func cancel() {
        debounceTask?.cancel()
        stopQuery()
    }

    private func runQuery(_ text: String) {
        stopQuery()

        let metadataQuery = NSMetadataQuery()
        metadataQuery.predicate = NSPredicate(format: "kMDItemFSName CONTAINS[cd] %@", text)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        metadataQuery.searchScopes = [home]
        metadataQuery.valueListAttributes = [kMDItemPath as String]

        observerToken = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: metadataQuery,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let finished = notification.object as? NSMetadataQuery
            finished?.disableUpdates()
            var hits: [FileHit] = []
            if let finished {
                for index in 0..<min(finished.resultCount, self.maxResults) {
                    guard let item = finished.result(at: index) as? NSMetadataItem,
                          let path = item.value(forAttribute: kMDItemPath as String) as? String
                    else { continue }
                    let url = URL(fileURLWithPath: path)
                    var isDirectory: ObjCBool = false
                    FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    hits.append(
                        FileHit(
                            name: url.lastPathComponent,
                            path: path,
                            isDirectory: isDirectory.boolValue
                        )
                    )
                }
            }
            self.results = hits
        }

        metadataQuery.start()
        query = metadataQuery
    }

    private func stopQuery() {
        if let observerToken {
            NotificationCenter.default.removeObserver(observerToken)
        }
        observerToken = nil
        query?.stop()
        query = nil
    }
}
