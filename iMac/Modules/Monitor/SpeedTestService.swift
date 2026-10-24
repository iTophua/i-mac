import Foundation
import os.lock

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
    /// 一次测速的下行总字节预算（250MB）。
    ///
    /// 为什么要有上限：窗口是按时间定的，6 路 × 6 秒在千兆线路上要吞掉
    /// 4GB 以上——测个速就把用户的月流量耗掉一截是不能接受的。到顶就提前
    /// 收工，速率改按**实际耗时**折算（见 `measureDownload`）：第一个 0.2 秒
    /// 里 TCP 还在慢启动，所以这条预算会在万兆线路上让测值偏低一两成，
    /// 这是"少耗流量"换来的误差，方向上是保守的
    private static let downloadByteBudget: Int64 = 250_000_000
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

    /// 并行下载测速：6 路同时开流，到窗口结束或字节预算耗尽即整体收手。
    ///
    /// 计数交给 `DownloadCounter` 而不是自己逐字节读，理由见那里。
    private static func measureDownload(progress: @escaping (Double) -> Void) async throws -> Double {
        let counter = DownloadCounter()
        // 独立 session：必须自己持有 delegate 才能按数据块计数；
        // ephemeral 避免这次测速的几百 MB 数据进 URLCache
        let session = URLSession(configuration: .ephemeral, delegate: counter, delegateQueue: nil)
        let start = DispatchTime.now().uptimeNanoseconds
        // 单路请求 100MB：足够大，6 秒内不会被"读完了没事干"的间隙打断
        var request = URLRequest(url: downEndpoint)
        request.timeoutInterval = TimeInterval(downloadWindow) + 10
        let tasks = (0..<downloadStreams).map { _ in session.dataTask(with: request) }
        tasks.forEach { $0.resume() }

        // 200ms 一跳：既能把进度推平，又能在预算耗尽时及时止损。
        // 预算最多会让这段时间缩到 1 秒出头（千兆），流量就止在 250MB
        while true {
            let seconds = elapsedSeconds(since: start)
            if seconds >= Double(downloadWindow) { break }
            if counter.total >= downloadByteBudget { break }
            progress(0.1 + min(1, seconds / Double(downloadWindow)) * 0.6)
            try await Task.sleep(for: .milliseconds(200))
        }
        let bytes = counter.total
        let seconds = elapsedSeconds(since: start)
        progress(0.7)
        // 窗口结束/预算打满后统一作废：剩下的流不必再收，也不必再占带宽
        session.invalidateAndCancel()
        // 一个字节都没收到 = 这 6 秒里网络根本没通（DNS/连接级失败），
        // 说"网速 0"是误导，交给调用方报失败
        guard bytes > 0 else { throw URLError(.cannotConnectToHost) }
        return Double(bytes) * 8 / max(0.2, seconds) / 1_000_000
    }

    private static func elapsedSeconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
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

/// 下行测速的字节累加器。
///
/// 为什么不用 `URLSession.bytes(for:)` 自己逐字节读：那是个 Element == UInt8
/// 的异步序列，千兆线路下每秒要经历上亿次 await 才能让数据过完——测出来
/// 的会是"读循环的速度"而不是网络速度，还会把 CPU 打满。这里改成让
/// URLSession 主动把数据块回调给 delegate，一次几十 KB 才动一次锁，
/// 计数开销与吞吐量无关。
private final class DownloadCounter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Int64(0))

    var total: Int64 { lock.withLock { $0 } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { $0 += Int64(data.count) }
    }
}

/// 测速历史（SQLite）
final class SpeedTestStore {
    static let shared = SpeedTestStore()

    /// 为什么是可选：打开失败（只读沙箱、磁盘满、临时目录被清）是真实会
    /// 发生的事，而测速历史只是个锦上添花的记录——原来在这里用 `try!`
    /// 做兜底，等于"备用路径也失败就整个崩掉"，代价完全不成比例
    private let database: SQLiteDatabase?
    private let queue = DispatchQueue(label: "imac.speedtest.store")

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(
            at: support.appendingPathComponent("iMac", isDirectory: true),
            withIntermediateDirectories: true
        )
        let primary = support.appendingPathComponent("iMac/speedtest.sqlite").path
        let fallback = NSTemporaryDirectory() + "iMac-speedtest-fallback.sqlite"
        database = (try? SQLiteDatabase(path: primary)) ?? (try? SQLiteDatabase(path: fallback))
        try? database?.execute("""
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
            guard let database else { return }
            _ = try? database.insert(
                "INSERT INTO speed_tests (ping, download, upload, tested_at) VALUES (?, ?, ?, ?)",
                [.real(result.pingMillis), .real(result.downloadMbps), .real(result.uploadMbps), .real(result.testedAt.timeIntervalSince1970)]
            )
        }
    }

    func recent(limit: Int = 20) -> [SpeedTestService.Result] {
        queue.sync {
            guard let database else { return [] }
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
