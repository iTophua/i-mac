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

    /// 展示口径换算：内部计算一律 Mbps（网络数学口径），用户界面统一
    /// 显示 MB/s（下载软件通用口径，1 MB/s = 8 Mbps）
    static func mbpsToMBText(_ mbps: Double) -> String {
        String(format: "%.1f", mbps / 8)
    }

    /// 测速阶段（实时速率/延迟随阶段携带，供 UI 展示当前数值；
    /// 中心展示从不用百分比——数字必须是速率或延迟本身）
    enum Phase: Equatable {
        case ping(latestMillis: Double?)
        case download(liveMbps: Double)
        case upload(liveMbps: Double)
    }

    /// 下行数据源：国内镜像优先。Cloudflare 在国内线路上经常只有几
    /// Mbps——那是国际链路的瓶颈，不是用户带宽（本机实测同一时刻：
    /// 清华镜像 60Mbps vs Cloudflare 10Mbps）。镜像站走 HTTP Range
    /// 分块拉取 ubuntu ISO 的片段，不会下载整个文件。
    /// 镜像文件被移除（404）或被网络拦截时自动落到 Cloudflare
    private static let mirrorFile = URL(
        string: "https://mirrors.tuna.tsinghua.edu.cn/ubuntu-releases/22.04/ubuntu-22.04.5-desktop-amd64.iso"
    )!
    /// 镜像文件大致大小（Range 偏移随机采样用，不要求精确）
    private static let mirrorFileLength: Int64 = 4_600_000_000
    private static let cloudflareDown = URL(string: "https://speed.cloudflare.com/__down")!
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
    /// 上行：4 路并行，单路数据量按探测速率自适应（见 measureUpload）
    private static let uploadStreams = 4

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
            var latest: Double? = nil
            let (_, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                let ms = Date().timeIntervalSince(start) * 1000
                pings.append(ms)
                latest = ms
            }
            await progress(.ping(latestMillis: latest),
                           pingSpan.0 + (pingSpan.1 - pingSpan.0) * Double(i + 1) / 2)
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
        // 镜像源先行；2 秒零字节（被拦/404）自动整体切到 Cloudflare 重测，
        // 窗口重新计时
        if let mbps = try await runDownloadWindow(useMirror: true, progress: progress) {
            return mbps
        }
        guard let mbps = try await runDownloadWindow(useMirror: false, progress: progress, allowFallback: false) else {
            throw URLError(.cannotConnectToHost)
        }
        return mbps
    }

    /// 一个完整下行窗口。返回 nil = 该源不可用（应切源重测）。
    ///
    /// 计时口径：从**首个数据字节到达**起算窗口——DNS/TCP/TLS 握手在
    /// 国内线路上要 0.5–1 秒，若从发请求起算，这段空转会被摊进平均速率，
    /// 把真实带宽系统性拉低一两成。快线路的精度优化：流读完由 delegate
    /// 回调即时补发（不等 200ms 轮询），消除分块间隙
    private static func runDownloadWindow(
        useMirror: Bool,
        progress: @escaping @MainActor (Phase, Double) -> Void,
        allowFallback: Bool = true
    ) async throws -> Double? {
        let counter = DownloadCounter()
        let session = URLSession(configuration: .ephemeral, delegate: counter, delegateQueue: nil)
        // 任何出口（含调用方取消时 Task.sleep 抛出）都放掉会话：
        // 留着的会话互相引用不释放，在途的下载也还会继续
        defer { session.invalidateAndCancel() }
        let launchedAt = DispatchTime.now().uptimeNanoseconds
        var firstByteAt: UInt64? = nil

        func launchStream() {
            let remaining = downloadByteBudget - counter.total
            guard remaining > 1_000_000 else { return }
            let length = min(downloadChunk, remaining)
            var request: URLRequest
            if useMirror {
                // 随机偏移采样镜像文件片段：避开 CDN 边缘的缓存热点，
                // 也让多路流各自拉不同片段
                let offset = Int64.random(in: 0..<(mirrorFileLength - length))
                request = URLRequest(url: mirrorFile)
                request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
            } else {
                request = URLRequest(url: URL(string: "\(cloudflareDown.absoluteString)?bytes=\(length)")!)
            }
            request.timeoutInterval = TimeInterval(downloadWindow) + 12
            session.dataTask(with: request).resume()
        }
        // 流读完即时补发（delegate 线程直接调，URLSession 线程安全）。
        // 已收到过数据才补：源不可用时的错误完成不补，防错误风暴
        counter.onFinish = { [counter] in
            guard counter.total > 0, counter.total < downloadByteBudget else { return }
            launchStream()
        }
        (0..<downloadStreams).forEach { _ in launchStream() }

        while true {
            let sinceLaunch = elapsedSeconds(since: launchedAt)
            // 源不可用的判据：4 秒仍零字节（DNS/被拦/404 都表现为收不到数据）
            if allowFallback, counter.total == 0, sinceLaunch > 4.0 {
                return nil
            }
            // 兜底源也长时间拿不到首字节（被拦 / 全部超时）：没有别的源可切，
            // 别无限等下去——原来这个分支只在镜像那一趟有。时限与请求超时一致
            if !allowFallback, counter.total == 0, sinceLaunch > Double(downloadWindow) + 12 {
                break
            }
            if firstByteAt == nil, counter.total > 0 {
                firstByteAt = DispatchTime.now().uptimeNanoseconds
            }
            // 窗口从首字节起算；首字节前只等待（不推进进度）
            let seconds = firstByteAt.map { elapsedSeconds(since: $0) } ?? 0
            if firstByteAt != nil, seconds >= Double(downloadWindow) { break }
            if counter.total >= downloadByteBudget { break }
            if firstByteAt != nil {
                let bytes = counter.total
                let live = Double(bytes) * 8 / max(0.2, seconds) / 1_000_000
                let frac = max(seconds / Double(downloadWindow), Double(bytes) / Double(downloadByteBudget))
                await progress(.download(liveMbps: live),
                               downloadSpan.0 + (downloadSpan.1 - downloadSpan.0) * min(1, frac))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        let bytes = counter.total
        let seconds = firstByteAt.map { max(0.2, elapsedSeconds(since: $0)) } ?? 0.2
        guard bytes > 0 else {
            // 兜底源也拿不到任何字节才是真失败；否则 throw 交给调用方报错
            if allowFallback { return nil }
            throw URLError(.cannotConnectToHost)
        }
        return Double(bytes) * 8 / seconds / 1_000_000
    }

    private static func elapsedSeconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    }

    /// 上行：先 1MB 探测速率，再按速率定总量（目标 6 秒左右发完，
    /// 4–32MB 之间）——固定 32MB 在慢上行（如 3Mbps）上要跑一分多钟，
    /// 超时收场就是"测到一半没了"。已发字节经 delegate 累计，
    /// ticker 200ms 汇报进度与实时速率
    private static func measureUpload(progress: @escaping @MainActor (Phase, Double) -> Void) async throws -> Double {
        // 探测：单路 1MB 的耗时 → 估总量
        let probeStart = Date()
        var probe = URLRequest(url: upEndpoint)
        probe.httpMethod = "POST"
        probe.httpBody = Data(repeating: 0x61, count: 1_000_000)
        probe.timeoutInterval = 30
        _ = try await URLSession.shared.data(for: probe)
        let probeSeconds = max(0.2, Date().timeIntervalSince(probeStart))
        let probeMbps = Double(1_000_000) * 8 / probeSeconds / 1_000_000
        let totalBytes = min(Int64(32_000_000),
                             max(Int64(4_000_000), Int64(probeMbps * 6.0) * 1_000_000 / 8))
        let perStream = Int(max(1_000_000, totalBytes / Int64(uploadStreams)))

        let counter = UploadCounter()
        let session = URLSession(configuration: .ephemeral, delegate: counter, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() } // 抛错 / 取消的出口同样要放掉会话
        let body = Data(repeating: 0x61, count: Int(perStream))
        let start = DispatchTime.now().uptimeNanoseconds

        let ticker = Task {
            while !Task.isCancelled {
                let sent = counter.sent
                let seconds = elapsedSeconds(since: start)
                let live = Double(sent) * 8 / max(0.2, seconds) / 1_000_000
                let frac = min(1, Double(sent) / Double(perStream * uploadStreams))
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
        let seconds = max(0.05, elapsedSeconds(since: start))
        return Double(perStream * uploadStreams) * 8 / seconds / 1_000_000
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
    /// 流读完的即时回调（delegate 线程调用；外层用来立刻补发新流，
    /// 消除等轮询造成的分块空隙）
    var onFinish: (() -> Void)?

    var total: Int64 { lock.withLock { $0.total } }

    /// 取走已完成（成功或失败）的 task 数，供轮询兜底补流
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
        onFinish?()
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
