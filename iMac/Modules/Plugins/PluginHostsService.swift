import AppKit
import CryptoKit
import Foundation

// MARK: - 纯逻辑（无界面；离线测试把这一段原样编译进去）

/// 系统 hosts 文件的读取、校验、差异和提权命令的拼装。全是纯函数，不碰界面。
enum HostsFile {
    /// 系统 hosts 的真实路径：见 canonicalURL
    static let systemURL = canonicalURL("/etc/hosts")

    /// 解析成真实路径（realpath）。被用户链到别处时，换掉的是它指向的真实文件，
    /// 而不是拿一个新文件顶掉那条链接
    static func canonicalURL(_ path: String) -> URL {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path) }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    /// 内容上限：hosts 一般只有几 KB，几十万行的屏蔽列表也才几 MB——
    /// 再大多半是插件算错了，不该原样写进系统
    static let maxBytes = 8 * 1024 * 1024

    /// 中段走 LCS 的规模上限（两边行数之积）。超过就退回「旧的全删、新的全加」，
    /// 免得 O(n·m) 的表吃掉几百 MB
    private static let lcsCellLimit = 2_250_000

    struct Snapshot: Equatable {
        /// 文件原文。字节级保真：换行、BOM、行尾空白都原样，没动过的行写回去逐字节不变
        let content: String
        /// content 的 SHA-256（十六进制）。插件回传它作为写入基线：文件在这期间
        /// 被别的程序动过就对不上，写入作废
        let digest: String
        let modifiedAt: Date?
        /// 字节数
        let size: Int
    }

    enum Failure: LocalizedError, Equatable {
        case unreadable(String)
        case notUTF8
        case tooLarge(Int)

        var errorDescription: String? {
            switch self {
            case .unreadable(let reason):
                return "读不到 hosts 文件（\(reason)）"
            case .notUTF8:
                return "hosts 文件不是 UTF-8 文本，无法安全编辑"
            case .tooLarge(let bytes):
                return "hosts 文件过大（\(bytes) 字节）"
            }
        }
    }

    static func digest(of content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 严格按字节校验后再解码：不是合法 UTF-8 就报错，而不是让解码器悄悄把坏字节
    /// 换成替换符——那样写回去就改了用户的文件
    static func read(_ url: URL) throws -> Snapshot {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw Failure.unreadable(error.localizedDescription)
        }
        guard data.count <= maxBytes else { throw Failure.tooLarge(data.count) }
        guard let content = String(validating: data, as: UTF8.self) else {
            throw Failure.notUTF8
        }
        let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return Snapshot(
            content: content,
            digest: digest(of: content),
            modifiedAt: modified,
            size: data.count
        )
    }

    /// 按行拆开（不含换行符；行内其余字符——包括 \r——原样）。
    /// 「a\nb\n」算两行：末尾那个换行是最后一行的结束，不是多出来的一行
    static func lines(of content: String) -> [String] {
        guard !content.isEmpty else { return [] }
        // 按字节切：Swift 把 \r\n 当成一个字符，按字符 split("\n") 切不开 CRLF 文件
        var pieces = content.utf8
            .split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        if pieces.last == "" { pieces.removeLast() }
        return pieces
    }

    // MARK: 写入前的检查

    struct Check: Equatable {
        /// 必须拦下的原因（nil = 可以写）
        let problem: String?
        /// 不拦、但要写进确认框的提醒
        let warnings: [String]
        let lines: Int
        /// 生效的条目数（非注释行里以地址开头的）
        let activeEntries: Int
    }

    static func check(_ content: String) -> Check {
        var problem: String?
        if content.utf8.count > maxBytes {
            problem = "内容超过上限（\(maxBytes / 1024 / 1024) MB），已拒绝写入"
        } else if content.contains("\0") {
            problem = "内容里有 NUL 字符，已拒绝写入"
        }
        var active = 0
        var keepsLoopback = false
        for raw in lines(of: content) {
            let text = raw.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, !text.hasPrefix("#") else { continue }
            let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
            guard let address = tokens.first, isAddress(address) else { continue }
            active += 1
            if address == "127.0.0.1", tokens.dropFirst().contains("localhost") {
                keepsLoopback = true
            }
        }
        var warnings: [String] = []
        if !keepsLoopback {
            warnings.append("新内容里没有「127.0.0.1 localhost」——回环地址会解析不了，sudo 和本地服务都可能出问题。")
        }
        if active == 0 {
            warnings.append("新内容里没有任何生效的 hosts 条目。")
        }
        return Check(problem: problem, warnings: warnings, lines: lines(of: content).count, activeEntries: active)
    }

    /// hosts 行首的地址长什么样：点分四段 IPv4，或带冒号的 IPv6（方括号写法也算）。
    /// 只为计数和回环检查服务，不追求和系统解析器一样严
    static func isAddress(_ token: String) -> Bool {
        if token.contains(":") {
            return token
                .dropFirst(token.hasPrefix("[") ? 1 : 0)
                .dropLast(token.hasSuffix("]") ? 1 : 0)
                .contains(":")
        }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    // MARK: 行级差异

    enum DiffLine: Equatable {
        case same(String)
        case removed(String)
        case added(String)

        var text: String {
            switch self {
            case .same(let text), .removed(let text), .added(let text): text
            }
        }

        var isChanged: Bool {
            switch self {
            case .same: false
            case .removed, .added: true
            }
        }
    }

    /// 两头相同的部分先整体摘掉，只对中间不同的那段做 LCS——hosts 的改动几乎
    /// 都是局部的（开关一行、末尾加几条），中间段很短
    static func diff(old: String, new: String) -> [DiffLine] {
        let lhs = lines(of: old)
        let rhs = lines(of: new)
        var head = 0
        while head < lhs.count, head < rhs.count, lhs[head] == rhs[head] { head += 1 }
        var tail = 0
        while tail < lhs.count - head, tail < rhs.count - head,
              lhs[lhs.count - 1 - tail] == rhs[rhs.count - 1 - tail] { tail += 1 }
        let oldMiddle = Array(lhs[head..<(lhs.count - tail)])
        let newMiddle = Array(rhs[head..<(rhs.count - tail)])

        var result: [DiffLine] = lhs[..<head].map(DiffLine.same)
        if !oldMiddle.isEmpty || !newMiddle.isEmpty {
            if oldMiddle.count * newMiddle.count <= lcsCellLimit {
                result += longestCommonSubsequence(oldMiddle, newMiddle)
            } else {
                // 整份屏蔽列表被整体替换这一类：不值得为一张巨大的表等
                result += oldMiddle.map(DiffLine.removed) + newMiddle.map(DiffLine.added)
            }
        }
        if tail > 0 { result += lhs[(lhs.count - tail)...].map(DiffLine.same) }
        return result
    }

    private static func longestCommonSubsequence(_ lhs: [String], _ rhs: [String]) -> [DiffLine] {
        let n = lhs.count
        let m = rhs.count
        // lengths[i * (m + 1) + j] = lhs[i..<n] 与 rhs[j..<m] 的最长公共子序列长度
        var lengths = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lengths[i * (m + 1) + j] = lhs[i] == rhs[j]
                    ? lengths[(i + 1) * (m + 1) + (j + 1)] + 1
                    : max(lengths[(i + 1) * (m + 1) + j], lengths[i * (m + 1) + (j + 1)])
            }
        }
        var i = 0
        var j = 0
        var result: [DiffLine] = []
        while i < n, j < m {
            if lhs[i] == rhs[j] {
                result.append(.same(lhs[i]))
                i += 1
                j += 1
            } else if lengths[(i + 1) * (m + 1) + j] >= lengths[i * (m + 1) + (j + 1)] {
                result.append(.removed(lhs[i]))
                i += 1
            } else {
                result.append(.added(rhs[j]))
                j += 1
            }
        }
        while i < n {
            result.append(.removed(lhs[i]))
            i += 1
        }
        while j < m {
            result.append(.added(rhs[j]))
            j += 1
        }
        return result
    }

    /// 确认框里的一行
    enum DiffRow: Equatable {
        case same(String)
        case removed(String)
        case added(String)
        /// 省略掉的未改动行数
        case gap(Int)

        init(_ line: DiffLine) {
            switch line {
            case .same(let text): self = .same(text)
            case .removed(let text): self = .removed(text)
            case .added(let text): self = .added(text)
            }
        }
    }

    /// 把对齐结果压成确认框里看的样子：每处改动前后各留 context 行，中间没改动的
    /// 长段落折成一行省略（短段落照列，比一个省略提示还省地方）。改动行最多列
    /// limit 行，其余的只在正文里报个数
    static func displayRows(_ diff: [DiffLine], context: Int, limit: Int) -> (rows: [DiffRow], omitted: Int) {
        guard !diff.isEmpty else { return ([], 0) }
        var keep = [Bool](repeating: false, count: diff.count)
        var hasChanges = false
        for (index, line) in diff.enumerated() where line.isChanged {
            hasChanges = true
            for slot in max(0, index - context)...min(diff.count - 1, index + context) {
                keep[slot] = true
            }
        }
        // 一处改动都没有：没什么可列的
        guard hasChanges else { return ([], 0) }

        /// CRLF 文件的行尾带着 \r，摆出来前去掉（只影响展示）
        func display(_ slot: Int) -> DiffRow {
            let raw = diff[slot].text
            let text = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            switch diff[slot] {
            case .same: return .same(text)
            case .removed: return .removed(text)
            case .added: return .added(text)
            }
        }

        var rows: [DiffRow] = []
        var omitted = 0
        var changesShown = 0
        var index = 0
        while index < diff.count {
            if !keep[index] {
                let start = index
                while index < diff.count, !keep[index] { index += 1 }
                let run = index - start
                if run <= context * 2 {
                    for slot in start..<index { rows.append(display(slot)) }
                } else {
                    rows.append(.gap(run))
                }
                continue
            }
            if diff[index].isChanged {
                if changesShown >= limit {
                    for slot in index..<diff.count where diff[slot].isChanged { omitted += 1 }
                    break
                }
                changesShown += 1
            }
            rows.append(display(index))
            index += 1
        }
        return (rows, omitted)
    }

    // MARK: 提权命令

    /// 路径进命令行的唯一形式：单引号包住，且只收这些字符。路径来自系统目录和我们
    /// 自己生成的随机名，冒出别的字符就不拼命令（写入直接拒绝），不做转义
    static func shellWord(_ path: String) -> String? {
        let isAllowed: (UInt8) -> Bool = { byte in
            // 字母、数字，以及 + - . / _
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                || byte == 43 || byte == 45 || byte == 46 || byte == 47 || byte == 95
        }
        guard !path.isEmpty, path.utf8.allSatisfy(isAllowed) else { return nil }
        return "'" + path + "'"
    }

    /// 归属只认「数字:数字」——它要拼进 root 命令，别的形式一律不收
    static func isNumericOwner(_ owner: String) -> Bool {
        let parts = owner.split(separator: ":", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    /// 权限只认三到四位八进制
    static func isOctalMode(_ mode: String) -> Bool {
        (3...4).contains(mode.count) && mode.allSatisfy { ($0.asciiValue.map { (48...55).contains($0) } ?? false) }
    }

    /// 提权后交给 /bin/sh 的那一条命令：核对系统文件还是读取时的那一版 → 核对暂存
    /// 文件的摘要 → 复制成同目录的新文件 → 还原归属和权限 → 原子换名 → 刷新 DNS 缓存。
    ///
    /// 命令里只有路径和摘要，hosts 内容从不进命令行，也就没有转义和注入的问题。
    /// 暂存摘要对不上就整条中止（退出码 3）：落盘的字节必然是确认框里展示过的那些。
    /// expectedTargetDigest 是「比对再替换」的那次比对（退出码 4）：确认框和授权框
    /// 可能被搁上几分钟，这期间别的工具改过 hosts 的话，这里不盖上去。
    /// owner / mode 为 nil 时跳过对应那一步（离线测试没有 root 可 chown）
    static func privilegedCommand(
        staging: URL,
        target: URL,
        digest: String,
        expectedTargetDigest: String?,
        owner: String?,
        mode: String?,
        flushDNS: Bool
    ) -> String? {
        let isDigest: (String) -> Bool = { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
        guard let staged = shellWord(staging.path), let destination = shellWord(target.path),
              isDigest(digest)
        else { return nil }
        if let expectedTargetDigest, !isDigest(expectedTargetDigest) { return nil }
        if let owner, !isNumericOwner(owner) { return nil }
        if let mode, !isOctalMode(mode) { return nil }
        // 换名前的落点：和目标同目录，mv 才是同一卷内的原子操作；名字带随机数，
        // 并发的两次写入、上次中途失败的残留都撞不上
        let incoming = target.deletingLastPathComponent()
            .appendingPathComponent(".imac-hosts-\(UUID().uuidString)")
        guard let incomingWord = shellWord(incoming.path) else { return nil }

        func digestGuard(_ file: String, _ expected: String, _ exitCode: Int) -> String {
            "[ \"$(/usr/bin/shasum -a 256 < \(file) | /usr/bin/cut -d ' ' -f 1)\" = '\(expected)' ] || exit \(exitCode)"
        }
        var guards = [digestGuard(staged, digest, 3)]
        if let expectedTargetDigest { guards.append(digestGuard(destination, expectedTargetDigest, 4)) }
        var chain = ["/bin/cp \(staged) \(incomingWord)"]
        if let owner { chain.append("/usr/sbin/chown \(owner) \(incomingWord)") }
        if let mode { chain.append("/bin/chmod \(mode) \(incomingWord)") }
        chain.append("/bin/mv -f \(incomingWord) \(destination)")
        var parts = guards
        parts.append(chain.joined(separator: " && ") + " || { /bin/rm -f \(incomingWord); exit 1; }")
        if flushDNS {
            // 刷新缓存是尽力而为：hosts 已经换好了，这一步失败不算写入失败
            parts.append("{ /usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder; true; }")
        }
        return parts.joined(separator: "; ")
    }

    /// AppleScript 字符串字面量（这门语言只认反斜杠和双引号两种转义）
    static func appleScriptString(_ text: String) -> String {
        let flat = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return "\"" + flat + "\""
    }

    /// 以管理员身份执行一条 shell 命令的 osascript 源码（系统授权框，带一句来意
    /// 说明）。与清理 Time Machine 快照同一条提权路径，不装常驻的特权助手
    static func elevationScript(command: String, prompt: String) -> String {
        "do shell script \(appleScriptString(command)) with administrator privileges with prompt \(appleScriptString(prompt))"
    }

    enum ElevationOutcome: Equatable, Sendable {
        case success
        /// 用户在系统授权框点了取消
        case authCancelled
        /// 暂存文件的摘要对不上：内容在确认之后被动过
        case digestMismatch
        /// 授权框一直没人理会，超过时限后进程被收掉了。磁盘上有没有变化由调用方核对
        case timedOut
        /// 系统文件在确认之后被别的程序改过（命令开头那次比对没过）：什么都没写
        case staleTarget
        case failed(String)
    }

    /// 授权框最多等这么久。等的期间启动台的「点外部收起 / Esc」是暂停的，
    /// 不能让一个被晾着的授权框把它们无限期扣住
    static let authorizationLimit: TimeInterval = 600

    /// 跨线程收一段文本（读管道的线程写、等进程的线程读）
    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = ""

        var text: String {
            get {
                lock.lock()
                defer { lock.unlock() }
                return stored
            }
            set {
                lock.lock()
                defer { lock.unlock() }
                stored = newValue
            }
        }
    }

    /// 跑一条 osascript，把结果归成上面几类。阻塞到进程结束（上限 limit）——
    /// 授权框想等用户多久都行，调用方放到后台线程去等
    static func runOSA(_ source: String, limit: TimeInterval = authorizationLimit) -> ElevationOutcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
        } catch {
            return .failed(error.localizedDescription)
        }
        // 输出另开一个线程读到 EOF，这边才能一边等一边看表。（不能先等退出再读：
        // 输出一过管道缓冲，两边就互相卡死了）
        let collected = Collected()
        let readerDone = DispatchSemaphore(value: 0)
        let handle = output.fileHandleForReading
        Thread.detachNewThread {
            collected.text = String(data: handle.readDataToEndOfFile(), encoding: .utf8) ?? ""
            readerDone.signal()
        }
        let deadline = Date().addingTimeInterval(limit)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            // 先礼后兵：SIGTERM 不理就 SIGKILL
            process.terminate()
            let grace = Date().addingTimeInterval(5)
            while process.isRunning, Date() < grace {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            return .timedOut
        }
        process.waitUntilExit()
        _ = readerDone.wait(timeout: .now() + 2)
        return classify(status: process.terminationStatus, stderr: collected.text)
    }

    /// osascript 自己恒以 1 退出，真正的错误号在 stderr 末尾的括号里（「… (-128)」）。
    /// 括号前那句说明随系统语言变，只有这个数字哪儿都一样
    static func trailingErrorNumber(in stderr: String) -> Int? {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix(")"), let open = text.lastIndex(of: "(") else { return nil }
        return Int(text[text.index(after: open)..<text.index(before: text.endIndex)])
    }

    static func classify(status: Int32, stderr: String) -> ElevationOutcome {
        if status == 0 { return .success }
        switch trailingErrorNumber(in: stderr) {
        case -128: return .authCancelled
        case 3: return .digestMismatch
        case 4: return .staleTarget
        default: break
        }
        if stderr.contains("User canceled") { return .authCancelled }
        return .failed(readableError(stderr, status: status))
    }

    /// 给人看的错误原文：去掉 osascript 的位置前缀、「execution error:」和结尾的错误号
    static func readableError(_ stderr: String, status: Int32) -> String {
        var text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        // 位置前缀形如「0:55: 」或「131:133: 」
        if let space = text.firstIndex(of: " ") {
            let head = text[..<space]
            if head.allSatisfy({ $0.isNumber || $0 == ":" }), head.contains(":") {
                text = String(text[text.index(after: space)...])
            }
        }
        if let range = text.range(of: "execution error: ") {
            text = String(text[range.upperBound...])
        }
        if text.hasSuffix(")"), let open = text.lastIndex(of: "(") {
            text = String(text[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return text.isEmpty ? "未知错误（退出码 \(status)）" : text
    }
}

// MARK: - 桥的实现：确认框 + 提权流程

/// `imac.hostsRead` / `imac.hostsWrite` 的落地（清单权限 hosts）。
///
/// hosts 决定全机的域名解析，写它是高危动作。权限只说明「这个插件会请求改
/// hosts」，真正放行靠用户亲手过的两道闸：原生确认框（是哪个插件、逐行差异，
/// 回车默认落在取消）→ 系统管理员授权。两道都过了才写，写之前先备份。
@MainActor
enum PluginHostsAccess {
    /// 同一时刻只放行一次写入：确认框是模态的，但页面脚本照样在跑
    private static var inFlight = false

    /// 备份保留份数
    private static let backupsKept = 30
    /// 确认框里最多列出的改动行数（其余折成一句「另有 N 处」）
    private static let diffLineLimit = 400

    /// 确认框要展示的内容
    struct Prompt {
        let pluginName: String
        let summary: String
        let rows: [HostsFile.DiffRow]
        /// 尽量摆在它上面（插件所在的面板 / 独立窗口）
        let anchor: NSWindow?
    }

    #if DEBUG
    /// 离线测试的注入点：目标文件、备份 / 暂存目录、DNS 刷新都指到临时环境，
    /// 确认框和提权换成桩——测试环境没有 root，也绝不该弹系统授权框
    nonisolated(unsafe) static var targetOverride: URL?
    nonisolated(unsafe) static var backupDirectoryOverride: URL?
    nonisolated(unsafe) static var stagingRootOverride: URL?
    nonisolated(unsafe) static var flushDNSOverride: Bool?
    nonisolated(unsafe) static var confirmOverride: ((Prompt) -> Bool)?
    nonisolated(unsafe) static var elevateOverride: ((String) async -> HostsFile.ElevationOutcome)?
    nonisolated(unsafe) static var failureAlertOverride: ((String, String) -> Void)?
    #endif

    private static var target: URL {
        #if DEBUG
        if let targetOverride { return targetOverride }
        #endif
        return HostsFile.systemURL
    }

    private static var backupDirectory: URL {
        #if DEBUG
        if let backupDirectoryOverride { return backupDirectoryOverride }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("iMac/HostsBackups", isDirectory: true)
    }

    private static var stagingRoot: URL {
        #if DEBUG
        if let stagingRootOverride { return stagingRootOverride }
        #endif
        return FileManager.default.temporaryDirectory
    }

    private static var flushesDNS: Bool {
        #if DEBUG
        if let flushDNSOverride { return flushDNSOverride }
        #endif
        return true
    }

    // MARK: 读

    /// hostsRead：/etc/hosts 本来就是全员可读，读取不需要任何确认。
    /// 返回 { value } 或 { error }，桥据此回填
    static func read() -> [String: Any] {
        do {
            return ["value": payload(try HostsFile.read(Self.target))]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    /// 读回给页面的样子。时间用 1970 起的毫秒（JS 的 Date 直接吃）
    private static func payload(_ snapshot: HostsFile.Snapshot) -> [String: Any] {
        [
            "content": snapshot.content,
            "digest": snapshot.digest,
            "modifiedAt": (snapshot.modifiedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? NSNull()) as Any,
            "size": snapshot.size,
        ]
    }

    /// hostsBackups：列出每次写 hosts 前自动留下的备份（最新在前），连同原文一起带回，
    /// 插件据此做「从备份还原」。备份在 Application Support/iMac/HostsBackups 里，
    /// 插件沙箱读不到，只能由宿主代读。只认本功能建的 hosts-*.bak，目录里别的文件不碰；
    /// 读不了的（非 UTF-8 / 超大）跳过。目录还不存在（从没写过）= 空列表，不是错误。
    static func backups() -> [String: Any] {
        let directory = backupDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var entries: [(name: String, snapshot: HostsFile.Snapshot)] = []
        for name in names where name.hasPrefix("hosts-") && name.hasSuffix(".bak") {
            if let snapshot = try? HostsFile.read(directory.appendingPathComponent(name)) {
                entries.append((name, snapshot))
            }
        }
        entries.sort { lhs, rhs in
            let left = lhs.snapshot.modifiedAt ?? .distantPast
            let right = rhs.snapshot.modifiedAt ?? .distantPast
            if left != right { return left > right }
            return lhs.name > rhs.name
        }
        let list = entries.prefix(backupsKept).map { entry in
            [
                "name": entry.name,
                "content": entry.snapshot.content,
                "digest": entry.snapshot.digest,
                "modifiedAt": (entry.snapshot.modifiedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? NSNull()) as Any,
                "size": entry.snapshot.size,
            ] as [String: Any]
        }
        return ["value": list]
    }

    // MARK: 写

    /// hostsWrite 的全流程。结果总是回给页面（不 reject），用 code 区分：
    /// applied = true 写好了；否则 code 是 unchanged / stale / invalid / busy /
    /// cancelled（原生确认框取消）/ authCancelled（系统授权取消）/ failed
    static func write(
        _ content: String,
        expectedDigest: String?,
        pluginName: String,
        returnWindow: NSWindow?
    ) async -> [String: Any] {
        guard !inFlight else { return rejected("busy", "已有一次写入正在进行") }
        inFlight = true
        defer { inFlight = false }

        let check = HostsFile.check(content)
        if let problem = check.problem { return rejected("invalid", problem) }

        let current: HostsFile.Snapshot
        do {
            current = try HostsFile.read(Self.target)
        } catch {
            return rejected("failed", error.localizedDescription)
        }
        let newDigest = HostsFile.digest(of: content)
        if newDigest == current.digest {
            return rejected("unchanged", "内容与当前系统 hosts 一致，无需写入")
        }
        // 基线对不上：插件编辑期间文件被别的程序改过。拿旧底稿盖上去会把别人的
        // 改动悄悄抹掉，只能作废重来（把磁盘上的现状一并带回，省页面一次读取）
        if let expectedDigest, !expectedDigest.isEmpty, expectedDigest != current.digest {
            var result = rejected("stale", "系统 hosts 在编辑期间被其它程序修改，写入已作废。请重新加载后再改")
            result["current"] = payload(current)
            return result
        }

        let diff = HostsFile.diff(old: current.content, new: content)
        let (rows, omitted) = HostsFile.displayRows(diff, context: 2, limit: diffLineLimit)
        let prompt = Prompt(
            pluginName: pluginName,
            summary: summary(check: check, diff: diff, omitted: omitted),
            rows: rows,
            anchor: returnWindow
        )
        // 确认框和系统授权框都落在面板之外：流程期间面板不因外部点击 / Esc 收起
        return await LauncherModule.shared.withModalFlow {
            await performWrite(
                content,
                digest: newDigest,
                currentDigest: current.digest,
                prompt: prompt,
                returnWindow: returnWindow
            )
        }
    }

    private static func performWrite(
        _ content: String,
        digest newDigest: String,
        currentDigest: String,
        prompt: Prompt,
        returnWindow: NSWindow?
    ) async -> [String: Any] {
        defer {
            // 确认框和授权框先后拿走了键盘焦点，还回插件窗口
            if let returnWindow, returnWindow.isVisible { returnWindow.makeKey() }
        }

        var approved: Bool
        #if DEBUG
        if let confirmOverride {
            approved = confirmOverride(prompt)
        } else {
            approved = confirmAlert(prompt)
        }
        #else
        approved = confirmAlert(prompt)
        #endif
        guard approved else { return rejected("cancelled", "已取消，hosts 没有改动") }

        let staging: URL
        do {
            staging = try stage(content)
        } catch {
            return rejected("failed", "无法暂存新内容，已放弃写入：\(error.localizedDescription)")
        }
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }

        let attributes = existingAttributes(of: target)
        guard let command = HostsFile.privilegedCommand(
            staging: staging,
            target: target,
            digest: newDigest,
            expectedTargetDigest: currentDigest,
            owner: attributes.owner,
            mode: attributes.mode,
            flushDNS: flushesDNS
        ) else {
            return rejected("failed", "路径或文件属性里有无法处理的内容，已放弃写入")
        }

        // 备份在提权之前、由 app 自己完成：备份不了就不写
        let backup: URL
        do {
            backup = try backUp(target)
        } catch {
            return rejected("failed", "无法备份当前 hosts，已放弃写入：\(error.localizedDescription)")
        }

        let outcome: HostsFile.ElevationOutcome
        #if DEBUG
        if let elevateOverride {
            outcome = await elevateOverride(command)
        } else {
            outcome = await elevateForReal(command, pluginName: prompt.pluginName)
        }
        #else
        outcome = await elevateForReal(command, pluginName: prompt.pluginName)
        #endif
        switch outcome {
        case .success, .timedOut:
            break
        case .authCancelled:
            return rejected("authCancelled", "已取消系统授权，hosts 没有改动")
        case .digestMismatch:
            return rejected("failed", "待写入的内容与确认时不一致，写入已中止（hosts 没有改动）")
        case .staleTarget:
            // 确认框 / 授权框开着的那段时间里别的工具改了 hosts：把现状带回去，
            // 页面提醒重新加载。旧底稿不去盖别人的改动
            var result = rejected("stale", "系统 hosts 在确认期间被其它程序修改，写入已作废。请重新加载后再改")
            if let now = try? HostsFile.read(target) { result["current"] = payload(now) }
            return result
        case .failed(let message):
            return rejected("failed", "写入失败：\(message)")
        }

        // 落盘核对：磁盘上的字节必须就是确认过的那些。超时那一路也走这里——万一
        // 时限正好卡在命令执行中途，换名是原子的，磁盘上只能是新旧两者之一
        let written = try? HostsFile.read(target)
        if let written, written.digest == newDigest {
            pruneBackups()
            return [
                "applied": true,
                "digest": written.digest,
                "content": written.content,
                "modifiedAt": (written.modifiedAt.map { Int64($0.timeIntervalSince1970 * 1000) } ?? NSNull()) as Any,
                "backup": backup.lastPathComponent,
            ]
        }
        if case .timedOut = outcome, written?.digest == currentDigest {
            return rejected("failed", "等待系统授权超时，写入已取消（hosts 没有改动）")
        }
        let message = "写入后的内容与确认的不一致，请立即检查 /etc/hosts（原文件备份：\(backup.lastPathComponent)）"
        reportFailure("hosts 写入结果异常", message)
        return rejected("failed", message)
    }

    private static func rejected(_ code: String, _ message: String) -> [String: Any] {
        ["applied": false, "code": code, "message": message]
    }

    /// 提权执行。授权框想等用户多久都行，所以放后台线程等进程，主线程照常转
    private static func elevateForReal(
        _ command: String,
        pluginName: String
    ) async -> HostsFile.ElevationOutcome {
        let script = HostsFile.elevationScript(
            command: command,
            prompt: "iMac 要写入插件「\(pluginName)」请求的 hosts 修改"
        )
        return await Task.detached(priority: .userInitiated) {
            HostsFile.runOSA(script)
        }.value
    }

    // MARK: 确认框

    /// 原生确认框。这是唯一能替用户把关的地方：谁在改、改了哪些行，都摆在这里。
    /// previewSeconds 只给自检预览用：不激活 app（不抢用户当前的键盘焦点），到点自动收起
    private static func confirmAlert(_ prompt: Prompt, previewSeconds: TimeInterval? = nil) -> Bool {
        if previewSeconds == nil { NSApp.activate() }
        let alert = NSAlert()
        alert.messageText = "允许「\(prompt.pluginName)」修改系统 hosts？"
        alert.informativeText = prompt.summary
        alert.alertStyle = .warning
        // 第一个按钮是回车的默认落点——放「取消」，不能做成一路回车就放行
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "写入 hosts")
        alert.accessoryView = diffView(prompt.rows)
        // 启动台面板在 floating 层，确认框得压在它上面才点得到
        alert.window.level = .modalPanel
        if let anchor = prompt.anchor, anchor.isVisible {
            let frame = alert.window.frame
            alert.window.setFrameOrigin(NSPoint(
                x: anchor.frame.midX - frame.width / 2,
                y: anchor.frame.midY - frame.height / 2
            ))
        } else {
            alert.window.center()
        }
        if let previewSeconds {
            // runModal 期间定时器得挂在 common 模式上才会走
            let timer = Timer(timeInterval: previewSeconds, repeats: false) { _ in
                NSApp.abortModal()
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        return alert.runModal() == .alertSecondButtonReturn
    }

    #if DEBUG
    /// 自检（imac://plugins-debugconfirm）：把确认框原样摆出来，但不写入。
    /// 拿真实 hosts 和「停用其中一条」的假改动，几秒后自动收起——用来在真进程里
    /// 核对它确实压在浮层的启动台面板之上、差异区排得对
    static func debugPreviewConfirm(seconds: TimeInterval = 8) {
        guard let current = try? HostsFile.read(target),
              let victim = HostsFile.lines(of: current.content).first(where: {
                  !$0.hasPrefix("#") && $0.rangeOfCharacter(from: .whitespaces) != nil
                      && !$0.contains("localhost") && !$0.contains("broadcasthost")
              })
        else { return }
        let content = current.content.replacingOccurrences(of: victim, with: "# " + victim)
        let diff = HostsFile.diff(old: current.content, new: content)
        let (rows, omitted) = HostsFile.displayRows(diff, context: 2, limit: diffLineLimit)
        let prompt = Prompt(
            pluginName: "Hosts 管理（自检预览，不会写入）",
            summary: summary(check: HostsFile.check(content), diff: diff, omitted: omitted),
            rows: rows,
            anchor: LauncherModule.shared.debugPanelWindow
        )
        Task { @MainActor in
            _ = await LauncherModule.shared.withModalFlow {
                confirmAlert(prompt, previewSeconds: seconds)
            }
        }
    }
    #endif

    /// 确认框正文：规模、改动量、提醒、备份与授权说明
    static func summary(check: HostsFile.Check, diff: [HostsFile.DiffLine], omitted: Int) -> String {
        var added = 0
        var removed = 0
        for line in diff {
            if case .added = line { added += 1 }
            if case .removed = line { removed += 1 }
        }
        var lines = [
            "写入后共 \(check.lines) 行，其中生效 \(check.activeEntries) 条。",
            "本次改动：新增 \(added) 行、移除 \(removed) 行。",
        ]
        lines += check.warnings
        if omitted > 0 { lines.append("另有 \(omitted) 行改动没有在下方列出。") }
        lines.append("写入前会把当前文件备份到 iMac 的数据目录，写入后刷新 DNS 缓存；随后系统会要求管理员授权。")
        return lines.joined(separator: "\n")
    }

    /// 差异区：只读的等宽文本——新增绿、移除红、省略掉的未改动段灰
    private static func diffView(_ rows: [HostsFile.DiffRow]) -> NSView {
        let width: CGFloat = 540
        let height: CGFloat = 220
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.maxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        text.minSize = NSSize(width: 0, height: 0)
        text.backgroundColor = .textBackgroundColor

        let attributed = NSMutableAttributedString()
        for row in rows {
            let mark: String
            let color: NSColor
            switch row {
            case .same:
                mark = "  "
                color = .textColor
            case .removed:
                mark = "- "
                color = .systemRed
            case .added:
                mark = "+ "
                color = .systemGreen
            case .gap:
                mark = ""
                color = .secondaryLabelColor
            }
            let line: String
            switch row {
            case .same(let value), .removed(let value), .added(let value):
                line = mark + value
            case .gap(let count):
                line = "⋯ 中间 \(count) 行未改动 ⋯"
            }
            attributed.append(NSAttributedString(
                string: line + "\n",
                attributes: [.font: mono, .foregroundColor: color]
            ))
        }
        text.textStorage?.setAttributedString(attributed)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        return scroll
    }

    /// 写入结果对不上时的大声报告：这种事不该只躺在插件页面的状态行里
    private static func reportFailure(_ title: String, _ message: String) {
        #if DEBUG
        if let failureAlertOverride {
            failureAlertOverride(title, message)
            return
        }
        #endif
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.window.level = .modalPanel
        alert.runModal()
    }

    // MARK: 备份 / 暂存 / 文件属性

    /// 把当前文件原样复制一份（连同属性）。同一秒内写两次也不重名
    static func backUp(_ target: URL) throws -> URL {
        let directory = backupDirectory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var name = "hosts-\(stamp).bak"
        var suffix = 2
        while FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) {
            name = "hosts-\(stamp)-\(suffix).bak"
            suffix += 1
        }
        let destination = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: target, to: destination)
        return destination
    }

    /// 只留最近 backupsKept 份。只认本功能建的那一种文件名，目录里别的都不碰
    static func pruneBackups() {
        let directory = backupDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let mine = names
            .filter { $0.hasPrefix("hosts-") && $0.hasSuffix(".bak") }
            .sorted(by: >)
        for name in mine.dropFirst(backupsKept) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    /// 新内容落到只有本用户能进的临时目录，提权命令从这里取。放文件而不是拼进
    /// 命令行：几 MB 的内容不受参数长度限制，也没有转义问题
    static func stage(_ content: String) throws -> URL {
        let directory = stagingRoot.appendingPathComponent("imac-hosts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file = directory.appendingPathComponent("hosts.new")
        try Data(content.utf8).write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// 目标文件现有的归属和权限。换的是内容，不动文件属性——比如用户特意把 hosts
    /// 放宽成组内可写，不该被一次写入悄悄收回。读不到就按系统缺省的 root:wheel 644
    static func existingAttributes(of target: URL) -> (owner: String, mode: String) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: target.path)
        let uid = (attributes?[.ownerAccountID] as? NSNumber)?.intValue ?? 0
        let gid = (attributes?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? 0
        let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        return (owner: "\(uid):\(gid)", mode: String(format: "%03o", mode & 0o7777))
    }
}
