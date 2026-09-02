import AppKit
import CoreFoundation
import Foundation
import os

/// MediaRemote 私有框架桥接（Atoll 同源路线：CFBundle 加载 + 函数指针）。
/// 控制：MRMediaRemoteSendCommand；信息：MRMediaRemoteGetNowPlayingInfoDispatchQueue。
/// 框架加载失败时优雅降级（返回 nil，UI 隐藏媒体入口）。
final class MediaRemoteBridge {
    static let shared = MediaRemoteBridge()

    struct NowPlaying: Equatable {
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double?
        var elapsed: Double?
        var isPlaying: Bool
        /// 封面（kMRMediaRemoteNowPlayingInfoArtwork）
        var artwork: NSImage?
        /// 随机播放开启（shuffleMode != 1 为开，Atoll 同约定）
        var isShuffled: Bool
        /// 0 关 / 2 单曲 / 3 列表（Atoll RepeatMode）
        var repeatMode: Int

        static func == (lhs: NowPlaying, rhs: NowPlaying) -> Bool {
            lhs.title == rhs.title && lhs.artist == rhs.artist
                && lhs.album == rhs.album && lhs.duration == rhs.duration
                && lhs.elapsed == rhs.elapsed && lhs.isPlaying == rhs.isPlaying
                && lhs.isShuffled == rhs.isShuffled && lhs.repeatMode == rhs.repeatMode
        }
    }

    private var sendCommandFunction: (@convention(c) (Int, AnyObject?) -> Void)?
    private var getNowPlayingFunction: (@convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void)?
    private var setElapsedTimeFunction: (@convention(c) (Double) -> Void)?
    private var setShuffleModeFunction: (@convention(c) (Int) -> Void)?
    private var setRepeatModeFunction: (@convention(c) (Int) -> Void)?
    private let lock = OSAllocatedUnfairLock()

    private init() {
        loadFramework()
    }

    private func loadFramework() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework" as CFString
        guard let url = CFURLCreateWithString(nil, path, nil),
              let bundle = CFBundleCreate(nil, url)
        else {
            NSLog("[iMac] MediaRemote 框架加载失败")
            return
        }

        if let pointer = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSendCommand" as CFString) {
            sendCommandFunction = unsafeBitCast(
                pointer, to: (@convention(c) (Int, AnyObject?) -> Void).self
            )
        }
        if let pointer = CFBundleGetFunctionPointerForName(
            bundle, "MRMediaRemoteGetNowPlayingInfoDispatchQueue" as CFString
        ) {
            getNowPlayingFunction = unsafeBitCast(
                pointer,
                to: (@convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void).self
            )
        }
        if let pointer = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSetElapsedTime" as CFString) {
            setElapsedTimeFunction = unsafeBitCast(pointer, to: (@convention(c) (Double) -> Void).self)
        }
        if let pointer = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSetShuffleMode" as CFString) {
            setShuffleModeFunction = unsafeBitCast(pointer, to: (@convention(c) (Int) -> Void).self)
        }
        if let pointer = CFBundleGetFunctionPointerForName(bundle, "MRMediaRemoteSetRepeatMode" as CFString) {
            setRepeatModeFunction = unsafeBitCast(pointer, to: (@convention(c) (Int) -> Void).self)
        }
    }

    var isAvailable: Bool {
        sendCommandFunction != nil
    }

    // MARK: - 命令（Atoll 同款常量）

    enum Command {
        case play       // 0
        case pause      // 1
        case toggle     // 2
        case next       // 4
        case previous   // 5
    }

    func send(_ command: Command) {
        let value: Int
        switch command {
        case .play: value = 0
        case .pause: value = 1
        case .toggle: value = 2
        case .next: value = 4
        case .previous: value = 5
        }
        let function = lock.withLock { self.sendCommandFunction }
        function?(value, nil)
    }

    // MARK: - 进度/模式控制（Atoll 同款函数）

    /// 拖拽进度跳转
    func seek(to seconds: Double) {
        let function = lock.withLock { self.setElapsedTimeFunction }
        function?(seconds)
    }

    /// 随机播放（Atoll 约定：1=关 3=开）
    func setShuffle(_ on: Bool) {
        let function = lock.withLock { self.setShuffleModeFunction }
        function?(on ? 3 : 1)
    }

    /// 循环模式（0 关 / 2 单曲 / 3 列表）
    func setRepeat(_ mode: Int) {
        let function = lock.withLock { self.setRepeatModeFunction }
        function?(mode)
    }

    // MARK: - Now Playing 信息

    func nowPlaying() async -> NowPlaying? {
        guard let function = lock.withLock({ self.getNowPlayingFunction }) else { return nil }

        return await withCheckedContinuation { (continuation: CheckedContinuation<NowPlaying?, Never>) in
            var resumed = false
            function(DispatchQueue.global(qos: .utility)) { info in
                // 回调可能异步到达；保证 continuation 只恢复一次
                let parsed = Self.parse(info)
                DispatchQueue.main.async {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: parsed)
                }
            }
            // 框架无播放会话时可能不回调：1s 超时兜底
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                DispatchQueue.main.async {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func parse(_ info: [String: Any]) -> NowPlaying? {
        let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String
        let artist = info["kMRMediaRemoteNowPlayingInfoArtist"] as? String
        let album = info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String
        guard title != nil || artist != nil || album != nil else { return nil }

        let duration = info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double
        let elapsed = info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double
        let rate = info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double
        var artwork: NSImage?
        if let data = info["kMRMediaRemoteNowPlayingInfoArtwork"] as? Data {
            artwork = NSImage(data: data)
        } else if let image = info["kMRMediaRemoteNowPlayingInfoArtwork"] as? NSImage {
            artwork = image
        }
        let shuffle = info["kMRMediaRemoteNowPlayingInfoShuffle"] as? Int
        let repeatMode = info["kMRMediaRemoteNowPlayingInfoRepeatMode"] as? Int
        return NowPlaying(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsed: elapsed,
            isPlaying: (rate ?? 0) > 0,
            artwork: artwork,
            isShuffled: shuffle == nil ? false : shuffle != 1,
            repeatMode: repeatMode ?? 0
        )
    }
}
