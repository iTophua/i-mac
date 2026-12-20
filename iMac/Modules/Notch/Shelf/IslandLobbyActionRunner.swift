import AppKit
import Defaults
import SwiftUI

/// 投放大厅松手之后各块做的事。四个入口都只认「文件地址数组」，不依赖拖放会话
@MainActor
enum IslandLobbyActionRunner {

    // MARK: 放进暂存

    /// 和上游「拖到刘海上松手」是同一条路：`ShelfDropService` 建项，`ShelfStateViewModel.add` 收下（去重、
    /// 存盘、通知扩展都在它里面）。只记文件的位置，不拷贝
    static func addToShelf(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let items = await ShelfDropService.items(from: urls)
        ShelfStateViewModel.shared.add(items)
    }

    // MARK: 隔空投送

    /// 上游快捷共享那条路：`QuickShareService.shareFilesOrText`。共享服务的发现、发送期间对文件的挂起访问、
    /// 「共享界面开着的时候岛不收」都是它在管；这台机器上没有隔空投送服务时它会退回系统的共享菜单。
    /// 这一块就叫「隔空投送」，不看设置里选的是哪个共享服务
    static func airDrop(_ urls: [URL], anchor: NSView?) async {
        guard !urls.isEmpty else { return }
        let service = QuickShareService.shared
        service.ensureDiscovered()
        // 服务列表是惰性发现的。大厅开着的时候已经叫它发现过，万一还没发现完，稍等它一下
        for _ in 0..<15 where service.availableProviders.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // 上游列表里的 id 是本地化的服务名（中文系统上叫「隔空投送」），不能按字面量 "AirDrop" 找；
        // 列表里真没有这一项时也用它本地的名字去问，找不到上游自然会退回系统的共享菜单
        let provider = IslandQuickShareLookup.provider(matching: "AirDrop", in: service.availableProviders)
            ?? QuickShareProvider(id: IslandQuickShareLookup.airDropID, imageData: nil, supportsRawText: false)
        await service.shareFilesOrText(urls, using: provider, from: anchor)
    }

    // MARK: 压缩

    /// 每个文件 / 文件夹各打成一个 zip，写在临时目录，再把包放进暂存。源文件只读，一个字节都不动。
    /// 失败的在岛上出一条通知（统一通知中心，「系统」类）
    static func compress(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let result = await IslandLobbyActions.compressEach(urls)
        guard !result.archives.isEmpty else {
            IslandNotificationCenter.shared.post(IslandNotification(
                category: .system,
                title: urls.count == 1 ? "「\(urls[0].lastPathComponent)」没能压缩" : "这 \(urls.count) 项没能压缩",
                body: "多半是没有读取权限，或者东西已经不在原来的地方了。原文件没有动。",
                symbolName: "doc.zipper"
            ))
            return
        }

        // 和上游右键菜单的「压缩」一样收成临时项：从暂存区移除时连带把包删掉。带上路径，省得每次都解书签
        var items: [ShelfItem] = []
        var unbookmarked = 0
        for archive in result.archives {
            if let bookmark = try? Bookmark(url: archive) {
                items.append(ShelfItem(
                    kind: .file(bookmark: bookmark.data),
                    isTemporary: true,
                    cachedPath: archive.standardizedFileURL.path
                ))
            } else {
                unbookmarked += 1
            }
        }
        ShelfStateViewModel.shared.add(items)

        let failed = result.failures.count + unbookmarked
        let title: String
        var body = "压缩包放进了暂存，原文件没有动"
        if failed == 0 {
            title = items.count == 1 ? "已压缩，放进了暂存" : "已压缩 \(items.count) 项，放进了暂存"
        } else {
            title = "已压缩 \(items.count) 项，\(failed) 项没能压缩"
            body = "打好的包放进了暂存；没压成的多半没有读取权限，或者已经不在原来的地方。原文件没有动。"
        }
        IslandNotificationCenter.shared.post(IslandNotification(
            category: .system, title: title, body: body, symbolName: "doc.zipper"
        ))
    }

    // MARK: 转换格式

    /// 先把这几项放进暂存，再对其中第一项转得成的弹上游那个「转换为」菜单（暂存区右键菜单里的那一格，
    /// 选了之后的结果也照那边的来）。上游的转换一次只转一项，所以多项能转时只弹第一项，
    /// 其余的留在暂存区里，要转再右键。
    ///
    /// `lobby` 那头还攥着「先别自动收起」的令牌（见 `IslandDropLobby.conclude`）：放文件要等磁盘，这段时间
    /// 指针要是离开了岛，岛不能先收走。到弹菜单前那一刻才还（`finishConvertHandoff`）；岛已经收了、
    /// 或者文件等得太久，就不弹了，只把令牌还回去
    static func convert(_ urls: [URL], anchor: NSView?, lobby: IslandDropLobby) async {
        guard !urls.isEmpty else {
            lobby.finishConvertHandoff()
            return
        }
        let convertible = await IslandLobbyActions.convertibleFiles(in: urls)
        guard let first = convertible.first else {
            lobby.finishConvertHandoff()
            return
        }
        let started = Date()
        let items = await ShelfDropService.items(from: urls)
        ShelfStateViewModel.shared.add(items)
        // 刚放进去、对应第一个能转的那一项（没建得上书签的话就找不到，这时什么都不弹）
        let wanted = first.url.standardizedFileURL.path
        guard let item = items.first(where: { $0.fileURL?.standardizedFileURL.path == wanted }),
              // 放文件等得太久就不再弹了：菜单是从指针此刻的位置弹出来的，隔好几秒再冒出来太突然
              //（文件已经在暂存区里，要转可以右键）
              Date().timeIntervalSince(started) < 1.5,
              let anchor, anchor.window != nil,
              lobby.viewModel?.notchState == .open else {
            lobby.finishConvertHandoff()
            return
        }
        // 这个视图模型不是哪个格子建的：弹菜单这一路（同步到菜单关掉才返回）是它唯一的持有者，
        // 菜单项点了之后发起的转换自己攥着它
        let viewModel = ShelfItemViewModel(item: item)
        // 令牌在这一刻还：再早，指针离开岛会把岛收走；再晚，菜单关掉之后的那次悬停复查会被它拦住，岛就收不掉了
        lobby.finishConvertHandoff()
        viewModel.presentConvertToMenu(in: anchor)
    }

    #if DEBUG
    // MARK: - 自测（`notch.shelf name=lobbytest`）

    /// 把松手之后每一块「会做什么」写成一页报告：不放进暂存、不发送、不弹菜单，什么用户数据都不碰。
    /// 只有压缩是真的压——压出来的包核对过确实在临时目录里之后，当场用上游的清理方法删掉
    static func dryRunReport(for urls: [URL], lobby: IslandDropLobby) async -> [String] {
        guard !urls.isEmpty else { return ["lobbytest：目录里没有东西"] }
        var lines = ["输入：" + urls.map(\.lastPathComponent).joined(separator: "、")]

        lines.append("放进暂存：将把 \(urls.count) 个文件经 ShelfDropService.items(from:) → ShelfStateViewModel.shared.add 放进暂存（未执行）")

        let service = QuickShareService.shared
        service.ensureDiscovered()
        for _ in 0..<15 where service.availableProviders.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let provider = IslandQuickShareLookup.provider(matching: "AirDrop", in: service.availableProviders)
        let readiness = IslandLobbyActions.airDropReadiness(for: urls)
        let readinessText: String
        switch readiness {
        case .ready: readinessText = "在，肯接"
        case .refuses: readinessText = "在，但不接这些文件"
        case .unavailable: readinessText = "没有"
        }
        lines.append("隔空投送：将调用 QuickShareService.shareFilesOrText(\(urls.count) 个文件, provider: "
            + (provider?.id ?? IslandQuickShareLookup.airDropID) + ")；系统的隔空投送服务此刻：" + readinessText + "（未执行）")
        lines.append("共享服务的名字：NSSharingService(named: .sendViaAirDrop)?.title = "
            + (NSSharingService(named: .sendViaAirDrop)?.title ?? "（没有这个服务）")
            + "；上游已发现的服务 = [" + service.availableProviders.map(\.id).joined(separator: " | ") + "]")

        let result = await IslandLobbyActions.compressEach(urls)
        lines.append("压缩：\(urls.count) 个源压出 \(result.archives.count) 个包，\(result.failures.count) 个没压成（没放进暂存）")
        for archive in result.archives {
            let existed = FileManager.default.fileExists(atPath: archive.path)
            TemporaryFileStorageService.shared.removeTemporaryFileIfNeeded(at: archive)
            let folderGone = !FileManager.default.fileExists(atPath: archive.deletingLastPathComponent().path)
            lines.append("  " + archive.lastPathComponent + "：" + (existed ? "临时目录里确有这个包" : "没找到这个包")
                + "，" + (folderGone ? "已连同它所在的临时目录删掉" : "它所在的临时目录还在"))
        }
        for failure in result.failures {
            lines.append("  没压成：" + failure.lastPathComponent)
        }

        let convertible = await IslandLobbyActions.convertibleFiles(in: urls)
        if let first = convertible.first {
            let detail = convertible.map { entry in
                entry.url.lastPathComponent + "→[" + entry.targets.map(\.title).joined(separator: ", ") + "]"
            }.joined(separator: "；")
            lines.append("转换格式：将放进暂存 \(urls.count) 项，再对 \(first.url.lastPathComponent) 弹「转换为」菜单：" + detail + "（未执行）")
        } else {
            lines.append("转换格式：这几项里没有转得成格式的，这一块用不上")
        }

        lines += lobby.debugCoordinateReport()
        return lines
    }
    #endif
}
