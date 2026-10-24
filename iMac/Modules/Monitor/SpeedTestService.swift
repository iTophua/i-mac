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

    /// 测速阶段（实时速率随阶段携带，供 UI 展示当前速率）
    enum Phase: Equatable {
        case ping
        case download(liveMbps: Double)
        case upload(liveMbps: Double)
    }

    private static let upEndpoint = URL(string: "https://speed.cloudflare.com/__up")!

    /// 下行窗口：6 路并行 × 6 秒
    private static let downloadStreams = 6
    private static let downloadWindow: Int64 = 6
    /// 下行单请求块大小（25MB）：实测 2026-10 起 Cloudflare 对
    /// bytes=100000000 的单请求直接回 403（原实现每路固定 100MB，六路
    /// 全灭、零字节收场 →"测速不可用"）。25MB 实测放行；快线路把单块
    /// 读完就补发新块（见 measureDownload），管道保持满载
    private static let downloadChunk: Int64 = 25_000_000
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

    /// 整体进度分段：延迟 0–8%、下行 8–62%、上行 62–98%，收尾 100%
    private static let pingSpan = (0.0, 0.08)
    private static let downloadSpan = (0.08, 0.62)
    private static let uploadSpan = (0.62, 0.98)

    /// 执行完整测速；progress 在主线程回调（阶段 + 整体进度 0–1）。
    /// @MainActor 闭包由调用方直接写 @State——逐次回调天然有序，
    /// 不再需要每跳包一层非结构化 Task（上一次运行末尾的 1.0 可能
    /// 落在下一次运行的 0 之后，把整场进度顶到 100% 的竞态就出在那）
    static func run(progress: @escaping @MainActor (Phase, Double) -> Void) async throws -> Result {
        // 1. 延迟：两次小请求取均值
        var pings: [Double] = []
        for i in 0..<2 {
            let start = Date()
            var request = URLRequest(url: URL(string: "https://speed.cloudflare.com/__down?bytes=1")!)
            request.timeoutInterval = 5
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                pings.append(Date().timeIntervalSince(start) * 1000)
            }
            await progress(.ping, pingSpan.0 + (pingSpan.1 - pingSpan.0) * Double(i + 1) / 2)
        }
        let ping = pings.isEmpty ? -1 : pings.average()

        // 2. 下行：并行流式读取，固定窗口聚合
        let downloadMbps = try await measureDownload(progress: progress)

        // 3. 上行：并行 POST
        let uploadMbps = try await measureUpload(progress: progress)

        await progress(.upload(liveMbps: uploadMbps), 1.0)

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
    /// 进度取「时间占比」与「字节预算占比」的较大者：快线路按预算走满
    /// （时间窗口还没到就收工，纯按时间进度会卡在两成直接跳 70%），
    /// 慢线路按时间走满，两边都能平滑到段尾
    private static func measureDownload(progress: @escaping @MainActor (Phase, Double) -> Void) async throws -> Double {
        let counter = DownloadCounter()
        // 独立 session：必须自己持有 delegate 才能按数据块计数；
        // ephemeral 避免这次测速的几百 MB 数据进 URLCache
        let session = URLSession(configuration: .ephemeral, delegate: counter, delegateQueue: nil)
        let start = DispatchTime.now().uptimeNanoseconds

        /// 发一路下载请求：块大小取 min(单块, 剩余预算)
        func launchStream() {
            let remaining = downloadByteBudget - counter.total
            guard remaining > 1_000_000 else { return }
            var request = URLRequest(url: URL(
                string: "https://speed.cloudflare.com/__down?bytes=\(min(downloadChunk, remaining))"
            )!)
            request.timeoutInterval = TimeInterval(downloadWindow) + 10
            session.dataTask(with: request).resume()
        }
        (0..<downloadStreams).forEach { _ in launchStream() }

        // 200ms 一跳：既能把进度推平，又能在预算耗尽时及时止损。
        // 预算最多会让这段时间缩到 1 秒出头（千兆），流量就止在 250MB
        while true {
            let seconds = elapsedSeconds(since: start)
            if seconds >= Double(downloadWindow) { break }
            if counter.total >= downloadByteBudget { break }
            let bytes = counter.total
            let live = Double(bytes) * 8 / max(0.2, seconds) / 1_000_000
            let frac = max(seconds / Double(downloadWindow), Double(bytes) / Double(downloadByteBudget))
            await progress(.download(liveMbps: live),
                           downloadSpan.0 + (downloadSpan.1 - downloadSpan.0) * min(1, frac))
            try await Task.sleep(for: .milliseconds(200))
            // 补流：单块从 100MB 降到 25MB 后，快线路会在窗口内把单块读空，
            // 读完的流立即补发新块，保持 6 路满载
            if seconds < Double(downloadWindow), counter.total < downloadByteBudget {
                let finishedCount = counter.drainFinished().count
                for _ in 0..<finishedCount { launchStream() }
            }
        }
        let bytes = counter.total
        let seconds = elapsedSeconds(since: start)
        // 窗口结束/预算打满后统一作废：剩下的流不必再收，也不必再占带宽
        session.invalidateAndCancel()
        // 一个字节都没收到 = 这 6 秒里网络根本没通（DNS/连接级失败，
        // 或测速端点把请求全拒了）
        guard bytes > 0 else { throw URLError(.cannotConnectToHost) }
        return Double(bytes) * 8 / max(0.2, seconds) / 1_000_000
    }

    private static func elapsedSeconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    }

    /// 并行上传：每路 8MB，取聚合速率。已发字节经 delegate 累计，
    /// 进度与实时速率由 ticker 按 200ms 汇报（原先上传全程无进度回调，
    /// 慢上行时界面死停在上一段末尾直到瞬跳 100%）
    private static func measureUpload(progress: @escaping @MainActor (Phase, Double) -> Void) async throws -> Double {
        let counter = UploadCounter()
        let session = URLSession(configuration: .ephemeral, delegate: counter, delegateQueue: nil)
        let body = Data(repeating: 0x61, count: uploadBodySize)
        let totalBytes = Int64(uploadBodySize * uploadStreams)
        let start = DispatchTime.now().uptimeNanoseconds

        let ticker = Task {
            while !Task.isCancelled {
                let sent = counter.sent
                let seconds = elapsedSeconds(since: start)
                let live = Double(sent) * 8 / max(0.2, seconds) / 1_000_000
                let frac = min(1, Double(sent) / Double(totalBytes))
                await progress(.upload(liveMbps: live),
                               uploadSpan.0 + (uploadSpan.1 - uploadSpan.0) * frac)
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { ticker.cancel() }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<uploadStreams {
                group.addTask {
                    var request = URLRequest(url: upEndpoint)
                    request.httpMethod = "POST"
                    request.httpBody = body
                    request.timeoutInterval = 60
                    let (_, response) = try await session.data(for: request)
                    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                        throw URLError(.badServerResponse)
                    }
                }
            }
            try await group.waitForAll()
        }
        session.finishTasksAndInvalidate()
        let seconds = max(0.05, elapsedSeconds(since: start))
        return Double(totalBytes) * 8 / seconds / 1_000_000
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
    private let lock = OSAllocatedUnfairLock(initialState: (total: Int64(0), finished: [Int]()))

    var total: Int64 { lock.withLock { $0.total } }

    /// 取走已完成（成功或失败）的 task 数，供外层补发新流
    func drainFinished() -> [Int] {
        lock.withLock { state in
            let finished = state.finished
            state.finished = []
            return finished
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { $0.total += Int64(data.count) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.withLock { $0.finished.append(Int(task.taskIdentifier)) }
    }
}

/// 上行测速的已发字节累加器（与 DownloadCounter 同理：delegate 聚合，
/// 计数开销与吞吐量无关）
private final class UploadCounter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Int64(0))

    var sent: Int64 { lock.withLock { $0 } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.withLock { $0 += bytesSent }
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
