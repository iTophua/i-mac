import Foundation

/// 网络测速：Cloudflare 公共端点（无需 key）。
/// 测量法与主流测速工具一致：多路并行流 + 固定时间窗口聚合字节，
/// 避免 TCP 慢启动和单流吞吐上限导致测值偏低（单流小文件在
/// 300Mbps+ 线路上会测出几十 Mbps 的假低值）。
enum SpeedTestService {
    struct Result: Codable, Identifiable {
        var id = UUID()
        var pingMillis: Double
        var downloadMbps: Double
        var uploadMbps: Double
        var testedAt: Date
    }

    private static let downEndpoint = URL(string: "https://speed.cloudflare.com/__down?bytes=100000000")!
    private static let upEndpoint = URL(string: "https://speed.cloudflare.com/__up")!

    /// 下行窗口：6 路并行 × 6 秒
    private static let downloadStreams = 6
    private static let downloadWindow: Int64 = 6
    /// 上行：4 路并行 × 8MB
    private static let uploadStreams = 4
    private static let uploadBodySize = 8_000_000

    /// 执行完整测速；progress 回调 0–1
    static func run(progress: @escaping (Double) -> Void) async throws -> Result {
        // 1. 延迟：两次小请求取均值
        var pings: [Double] = []
        for _ in 0..<2 {
            let start = Date()
            var request = URLRequest(url: URL(string: "https://speed.cloudflare.com/__down?bytes=1")!)
            request.timeoutInterval = 5
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                pings.append(Date().timeIntervalSince(start) * 1000)
            }
            progress(0.05 * Double(pings.count))
        }
        let ping = pings.isEmpty ? -1 : pings.average()

        // 2. 下行：并行流式读取，固定窗口聚合
        let downloadMbps = try await measureDownload(progress: progress)
        progress(0.7)

        // 3. 上行：并行 POST
        let uploadMbps = try await measureUpload()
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

    /// 并行下载测速：每路流式读块计数，窗口结束即断。
    /// 流提前读完（快线路）会自动重开新流，保证窗口内持续打满。
    private static func measureDownload(progress: @escaping (Double) -> Void) async throws -> Double {
        try await withThrowingTaskGroup(of: Int64.self) { group in
            let clock = ContinuousClock()
            let start = clock.now
            let deadline = start + .seconds(downloadWindow)

            for _ in 0..<downloadStreams {
                group.addTask {
                    var total: Int64 = 0
                    while true {
                        let now = clock.now
                        guard now < deadline else { return total }
                        total += try await streamOneDownload(maximumBytes: 100_000_000)
                    }
                }
            }

            // 进度按窗口时间推进（0.1 → 0.7）
            let progressTask = Task {
                while !Task.isCancelled {
                    let elapsed = clock.now - start
                    let fraction = min(1, Double(elapsed.components.seconds) / Double(downloadWindow))
                    progress(0.1 + fraction * 0.6)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }

            var total: Int64 = 0
            for try await bytes in group {
                total += bytes
            }
            progressTask.cancel()
            return Double(total) * 8 / Double(downloadWindow) / 1_000_000
        }
    }

    /// 下载单个响应并流式计数（256KB 块）
    private static func streamOneDownload(maximumBytes: Int64) async throws -> Int64 {
        var request = URLRequest(url: downEndpoint)
        request.timeoutInterval = 15
        let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            return 0
        }
        var total: Int64 = 0
        var buffer = Data()
        buffer.reserveCapacity(262_144)
        for try await byte in asyncBytes {
            buffer.append(byte)
            if buffer.count >= 262_144 {
                total += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
            }
            if total >= maximumBytes { break }
        }
        total += Int64(buffer.count)
        return total
    }

    /// 并行上传：每路 8MB，取聚合速率
    private static func measureUpload() async throws -> Double {
        let body = Data(repeating: 0x61, count: uploadBodySize)
        let start = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<uploadStreams {
                group.addTask {
                    var request = URLRequest(url: upEndpoint)
                    request.httpMethod = "POST"
                    request.httpBody = body
                    request.timeoutInterval = 60
                    let (_, response) = try await URLSession.shared.data(for: request)
                    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                        throw URLError(.badServerResponse)
                    }
                }
            }
            try await group.waitForAll()
        }
        let seconds = max(0.05, Date().timeIntervalSince(start))
        return Double(uploadBodySize * uploadStreams) * 8 / seconds / 1_000_000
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

private extension Array where Element == Double {
    func average() -> Double {
        isEmpty ? 0 : reduce(0, +) / Double(count)
    }
}
