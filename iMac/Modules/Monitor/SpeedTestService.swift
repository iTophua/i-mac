import Foundation

/// 网络测速：Cloudflare 公共端点（无需 key）。
/// 流程：3 次延迟 → 分块下载测下行 → 上传测上行。
enum SpeedTestService {
    struct Result: Codable, Identifiable {
        var id = UUID()
        var pingMillis: Double
        var downloadMbps: Double
        var uploadMbps: Double
        var testedAt: Date
    }

    private static let endpoint = URL(string: "https://speed.cloudflare.com/__down?bytes=")!
    private static let uploadEndpoint = URL(string: "https://speed.cloudflare.com/__up")!

    /// 执行完整测速；progress 回调 0–1
    static func run(progress: @escaping (Double) -> Void) async throws -> Result {
        // 1. 延迟 ×3
        var pings: [Double] = []
        for _ in 0..<3 {
            let start = Date()
            var request = URLRequest(url: endpoint.appending("1"))
            request.timeoutInterval = 5
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                pings.append(Date().timeIntervalSince(start) * 1000)
            }
            progress(0.05 + Double(pings.count) * 0.05)
        }
        let ping = pings.isEmpty ? -1 : pings.average()

        // 2. 下行 25MB
        let downloadBytes: Int = 25_000_000
        var downloadRequest = URLRequest(url: endpoint.appending("\(downloadBytes)"))
        downloadRequest.timeoutInterval = 60
        let downloadStart = Date()
        let (downloadData, _) = try await URLSession.shared.data(for: downloadRequest)
        let downloadSeconds = Date().timeIntervalSince(downloadStart)
        let downloadMbps = Double(downloadData.count) * 8 / downloadSeconds / 1_000_000
        progress(0.7)

        // 3. 上行 5MB
        let uploadBytes = Data(repeating: 0x61, count: 5_000_000)
        var uploadRequest = URLRequest(url: uploadEndpoint)
        uploadRequest.httpMethod = "POST"
        uploadRequest.httpBody = uploadBytes
        uploadRequest.timeoutInterval = 60
        let uploadStart = Date()
        let (_, _) = try await URLSession.shared.data(for: uploadRequest)
        let uploadSeconds = Date().timeIntervalSince(uploadStart)
        let uploadMbps = Double(uploadBytes.count) * 8 / uploadSeconds / 1_000_000
        progress(1.0)

        let result = Result(
            pingMillis: ping,
            downloadMbps: downloadMbps,
            uploadMbps: uploadMbps,
            testedAt: Date()
        )
        SpeedTestStore.shared.append(result)
        return result
    }
}

/// 测速历史（SQLite）
final class SpeedTestStore {
    static let shared = SpeedTestStore()

    private let database: SQLiteDatabase
    private let queue = DispatchQueue(label: "imac.speedtest.store")

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(
            at: support.appendingPathComponent("iMac", isDirectory: true),
            withIntermediateDirectories: true
        )
        database = (try? SQLiteDatabase(path: support.appendingPathComponent("iMac/speedtest.sqlite").path))
            ?? (try! SQLiteDatabase(path: NSTemporaryDirectory() + "iMac-speedtest-fallback.sqlite"))
        try? database.execute("""
        CREATE TABLE IF NOT EXISTS speed_tests (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ping REAL NOT NULL,
            download REAL NOT NULL,
            upload REAL NOT NULL,
            tested_at REAL NOT NULL
        );
        """)
    }

    func append(_ result: SpeedTestService.Result) {
        queue.sync {
            _ = try? database.insert(
                "INSERT INTO speed_tests (ping, download, upload, tested_at) VALUES (?, ?, ?, ?)",
                [.real(result.pingMillis), .real(result.downloadMbps), .real(result.uploadMbps), .real(result.testedAt.timeIntervalSince1970)]
            )
        }
    }

    func recent(limit: Int = 20) -> [SpeedTestService.Result] {
        queue.sync {
            var results: [SpeedTestService.Result] = []
            try? database.query(
                "SELECT * FROM speed_tests ORDER BY tested_at DESC LIMIT ?",
                [.int(Int64(limit))]
            ) { row in
                results.append(
                    SpeedTestService.Result(
                        pingMillis: row.double("ping") ?? 0,
                        downloadMbps: row.double("download") ?? 0,
                        uploadMbps: row.double("upload") ?? 0,
                        testedAt: Date(timeIntervalSince1970: row.double("tested_at") ?? 0)
                    )
                )
            }
            return results
        }
    }
}

private extension URL {
    func appending(_ query: String) -> URL {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        components.query = (components.query ?? "") + query
        return components.url!
    }
}

private extension Array where Element == Double {
    func average() -> Double {
        isEmpty ? 0 : reduce(0, +) / Double(count)
    }
}
