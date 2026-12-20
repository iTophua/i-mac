import AppKit
import Foundation
import UniformTypeIdentifiers

/// 投放大厅「压缩」「转换格式」两块里不碰 app 状态的那一部分：进来的是文件地址，出去的是结果。
/// 把东西放进暂存、发出去、弹菜单这些碰状态的事在 `IslandLobbyActionRunner`。
///
/// 要磁盘的地方都在后台线程上做：拖放回调里是主线程，网络卷、没挂载的盘问一句类型就能把整个 app 卡住
enum IslandLobbyActions {
    // MARK: 压缩

    struct CompressionResult: Equatable, Sendable {
        /// 打好的压缩包，每个源一个，顺序同传进来的
        var archives: [URL]
        /// 没能压缩的那几个源
        var failures: [URL]
    }

    /// 每个文件 / 文件夹各打成一个 zip，保留原名（`报告.pdf` → `报告.pdf.zip`；文件夹连最外层的文件夹名一起
    /// 打进去，解开还是原来那一层）。包写在临时目录里，只读源文件，不动它们一个字节。
    ///
    /// 打包本身用上游的 `TemporaryFileStorageService.createZip(from:)`——暂存区右键菜单里的「压缩」就是它，
    /// 单独传一项时它就是「一个源一个包、文件夹保留最外层」的做法，和 `ditto -c -k --keepParent` 同一个结果
    static func compressEach(_ urls: [URL]) async -> CompressionResult {
        var archives: [URL] = []
        var failures: [URL] = []
        for url in urls {
            // createZip 要等 zip 跑完才返回：放到后台线程上等，别占着主线程。一个一个来，
            // 一次拖进几十项也不同时起几十个进程
            let archive = await Task.detached(priority: .userInitiated) {
                await TemporaryFileStorageService.shared.createZip(from: [url])
            }.value
            if let archive {
                archives.append(archive)
            } else {
                failures.append(url)
            }
        }
        return CompressionResult(archives: archives, failures: failures)
    }

    // MARK: 转换格式

    struct ConvertibleFile: Equatable, Sendable {
        let url: URL
        let targets: [ShelfConversionTarget]
    }

    /// 这几个里转得成格式的，各能转成什么。给得出哪些格式是上游的 `ShelfConversionMatrix` 决定的，
    /// 文件的类型也问的上游（`ShelfItemViewModel.contentType(of:)`）——和暂存区右键菜单里那一格是同一套判断：
    /// 图片、视频、音频，还有它一并算进去的富文本（纯文本、RTF、HTML、DOCX）。
    /// 类型要到磁盘上问，所以在后台线程上做
    static func convertibleFiles(in urls: [URL], limit: Int? = nil) async -> [ConvertibleFile] {
        let prefix = Array(urls.prefix(limit ?? urls.count))
        return await Task.detached(priority: .userInitiated) {
            prefix.compactMap { url in
                let targets = ShelfConversionMatrix.targets(for: ShelfItemViewModel.contentType(of: url))
                return targets.isEmpty ? nil : ConvertibleFile(url: url, targets: targets)
            }
        }.value
    }

    /// 这几个里有没有转得成格式的。最多看到第 `limit` 个：拖进来一大堆时看到有一个就够了，找到就停
    static func hasConvertible(in urls: [URL], limit: Int) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            for url in urls.prefix(limit) {
                if !ShelfConversionMatrix.targets(for: ShelfItemViewModel.contentType(of: url)).isEmpty {
                    return true
                }
            }
            return false
        }.value
    }

    #if DEBUG
    // MARK: 隔空投送（只给自测的干跑写报告用；真发送走上游 `QuickShareService`，它自己会判断）

    enum AirDropReadiness: Equatable {
        /// 系统的隔空投送服务在，也肯接这些文件
        case ready
        /// 服务在，可是不接这些文件（隔空投送关着，或者这些东西它发不了）
        case refuses
        /// 这台机器上没有隔空投送服务
        case unavailable
    }

    /// 此刻系统的隔空投送服务肯不肯接这几个文件
    static func airDropReadiness(for urls: [URL]) -> AirDropReadiness {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else {
            return .unavailable
        }
        return service.canPerform(withItems: urls as [Any]) ? .ready : .refuses
    }
    #endif
}

// MARK: - 在上游的共享服务列表里找隔空投送

/// 上游的共享服务（`QuickShareProvider`）拿 `NSSharingService.title` 当 id，这个名字跟着 app 的语言走
///（中文系统上叫「隔空投送」）；设置里存的默认值却是英文字面量 "AirDrop"，上游 FileShareView 自己也是
/// 按字面量比的——中文系统上两头对不上，它就退回「系统共享菜单」。这里两种写法都认
enum IslandQuickShareLookup {
    /// 系统的隔空投送服务在这台机器上叫什么（按这个 app 的语言）；没有这个服务时退回英文字面量
    static let airDropID: String = NSSharingService(named: .sendViaAirDrop)?.title ?? "AirDrop"

    /// 这个 id 是不是指隔空投送
    static func isAirDrop(_ id: String) -> Bool {
        id == "AirDrop" || id == airDropID
    }

    /// 列表里的 id 给人看的名字（上游视图直接把 id 当标题显示，英文的 id 在中文界面里就是英文残留）
    static func displayName(for id: String) -> String {
        if isAirDrop(id) { return "隔空投送" }
        switch id {
        case "System Share Menu": return "系统共享菜单"
        default: return id
        }
    }

    /// 设置里存的 id 对应列表里的哪一项：先原样找；它要是隔空投送的另一种写法，再按系统的名字找
    static func provider(matching storedID: String, in providers: [QuickShareProvider]) -> QuickShareProvider? {
        if let exact = providers.first(where: { $0.id == storedID }) {
            return exact
        }
        guard isAirDrop(storedID) else { return nil }
        return providers.first { isAirDrop($0.id) }
    }
}
