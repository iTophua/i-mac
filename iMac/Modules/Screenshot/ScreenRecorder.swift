import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI

/// 录屏引擎：ScreenCaptureKit 抓流 + AVAssetWriter 写 MP4。
/// 视频：显示器裁剪到选区（区域录制的标准做法），成图宽高对齐 16 像素；
/// 系统音频：SCStream 音频输出直写 AAC 轨；
/// 麦克风：AVAudioEngine tap 录成独立 m4a，停止后 AVMutableComposition 合并；
/// 掐头去尾：合成导出时应用 timeRange。
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {
    static let shared = ScreenRecorder()

    enum Phase: Equatable {
        case idle
        case requesting // 等待内容流授权/创建
        case recording
    }

    /// 停止录制的产物
    struct Recording {
        let url: URL
        /// 录制中途写入器出过错时的说明：出错之前的内容没写下来，文件从出错之后起算
        let note: String?
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    /// 需要系统音频（目标显示器）
    var captureSystemAudio = true
    /// 需要麦克风（停止后合并）
    var captureMicrophone = false

    // 流与写入
    private var stream: SCStream?
    private var sink: StreamSink?
    /// 当前写入会话（流起来之前建好；之后只在输出队列上被喂帧，见 RecorderWriterSession）
    private var session: RecorderWriterSession?
    private var outputURL: URL?

    // 麦克风
    private var audioEngine: AVAudioEngine?
    private var micFile: AVAudioFile?

    private var timer: Timer?
    /// 流已被系统/用户结束（delegate 通知过）：之后 stop() 不再等 stopCapture
    private var streamEnded = false
    private let outputQueue = DispatchQueue(label: "imac.recorder.output")

    private override init() {
        super.init()
    }

    // MARK: - 开始

    /// rect 为全局坐标（AppKit）；nil = 整个主屏
    func start(rect: CGRect?) async throws {
        // 不在 idle 却正常返回会让调用方以为已在录（假指示器）；改成抛错
        guard phase == .idle else { throw RecorderError.busy }
        phase = .requesting
        let rectText: String
        if let rect {
            rectText = "\(Int(rect.width))×\(Int(rect.height))@\(Int(rect.minX)),\(Int(rect.minY))"
        } else {
            rectText = "整屏"
        }
        shotLog("录屏：start rect=\(rectText)")
        do {
            try await beginSession(rect: rect)
            phase = .recording
            startTimer()
            shotLog("录屏：已开始 输出=\(outputURL?.lastPathComponent ?? "?")")
        } catch {
            // 启动中途失败必须回到 idle 并放掉半成品：此前任何一步抛错都停在
            // .requesting——流/写入器/麦克风还活着，「影片」里留一个 0 字节文件，
            // 之后每次录屏都直接返回（假指示器），停止时才报「没有进行中的录制」
            shotLog("录屏：启动失败 \(error.localizedDescription)（已清场）")
            await abortSession()
            throw error
        }
    }

    private func beginSession(rect: CGRect?) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        // 选区所在屏（nil = 主屏）。此前恒取 displays.first（主屏）：副屏上框选，
        // 录的是主屏同一位置的内容，sourceRect 还可能越界
        let screen = rect.flatMap { region in
            (NSScreen.screens ?? []).first(where: { $0.frame.contains(region) })
        } ?? NSScreen.screens.first ?? NSScreen.main
        guard let screen,
              let display = content.displays.first(where: { $0.displayID == CaptureEngine.displayID(for: screen) }) else {
            throw RecorderError.noDisplay
        }

        // 输出文件
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let url = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iMac 录屏 \(formatter.string(from: Date())).mp4")
        outputURL = url

        // 成图按选区所在屏的原生像素（Retina=2x、外接 1x 屏=1x），宽高对齐 16 像素
        // 网格（见 alignedCaptureRect）。此前只凑偶数：用户录 1161×809 的选区
        // （成图 2322×1618）第 45 帧写入器就报错（-16122，整段作废），而自检用过的
        // 1200×800 / 3024×1964 这些 4、16 的倍数都正常。16 也是编码宏块的边长，
        // 不给编码器留「补半行色度」的边角情形
        let scaleFactor = max(1, screen.backingScaleFactor)
        let captureRect = Self.alignedCaptureRect(
            rect?.intersection(screen.frame) ?? screen.frame,
            in: screen.frame,
            scale: scaleFactor
        )
        let pixelWidth = Int((captureRect.width * scaleFactor).rounded())
        let pixelHeight = Int((captureRect.height * scaleFactor).rounded())
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelWidth,
            AVVideoHeightKey: pixelHeight,
            AVVideoCompressionPropertiesKey: [
                // 与流的帧率一致：编码器按它排码率/关键帧间隔，不再自己猜
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ]

        // 写入会话（视频 H.264 兼容性最好；系统音频 AAC）
        let session = try RecorderWriterSession(
            outputURL: url,
            videoSettings: videoSettings,
            audioSettings: captureSystemAudio ? [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
            ] : nil
        )
        self.session = session
        let sink = StreamSink(session: session)
        self.sink = sink

        // SCStream 配置（区域 = 点坐标裁剪）。sourceRect 是**所录显示器内**、
        // 左上原点的点坐标：x = 选区相对该屏左缘，y = 选区上缘到该屏顶的距离
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(
            x: captureRect.minX - screen.frame.minX,
            y: screen.frame.maxY - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height
        )
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 6
        configuration.capturesAudio = captureSystemAudio
        configuration.sampleRate = 44_100
        configuration.channelCount = 2
        let sourceText = "\(Int(configuration.sourceRect.minX)),\(Int(configuration.sourceRect.minY)) \(Int(configuration.sourceRect.width))×\(Int(configuration.sourceRect.height))pt"
        shotLog("录屏：屏=\(Int(screen.frame.width))×\(Int(screen.frame.height)) scale=\(scaleFactor) display=\(display.displayID) 成图=\(pixelWidth)×\(pixelHeight) sourceRect=\(sourceText)")

        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(
            sink,
            type: .screen,
            sampleHandlerQueue: outputQueue
        )
        if captureSystemAudio {
            try stream.addStreamOutput(
                sink,
                type: .audio,
                sampleHandlerQueue: outputQueue
            )
        }
        self.stream = stream

        // 麦克风独立录音
        if captureMicrophone {
            try startMicrophoneRecording()
        }

        try await stream.startCapture()
    }

    /// 把选区边长对齐到 16 像素网格（见 beginSession）。优先外扩（每边多录不到
    /// 8pt），外扩会出屏就改为内收；位置居中后再收回屏内。画面像素与屏幕像素
    /// 仍 1:1——只是录的范围差几个点
    static func alignedCaptureRect(_ rect: CGRect, in screen: CGRect, scale: CGFloat) -> CGRect {
        func aligned(_ length: CGFloat, available: CGFloat) -> CGFloat {
            let pixels = max(16, (length * scale).rounded())
            let maximum = max(16, (available * scale).rounded())
            let expanded = ceil(pixels / 16) * 16
            let target = expanded <= maximum ? expanded : max(16, floor(pixels / 16) * 16)
            return target / scale
        }
        let width = aligned(rect.width, available: screen.width)
        let height = aligned(rect.height, available: screen.height)
        var origin = CGPoint(x: rect.midX - width / 2, y: rect.midY - height / 2)
        origin.x = min(max(origin.x, screen.minX), screen.maxX - width)
        origin.y = min(max(origin.y, screen.minY), screen.maxY - height)
        return CGRect(origin: origin, size: CGSize(width: width, height: height))
    }

    /// 启动失败后的清场：停流、取消写入、删半成品文件、状态回 idle
    private func abortSession() async {
        stopTimer()
        if let stream {
            try? await stream.stopCapture()
            if let sink {
                try? stream.removeStreamOutput(sink, type: .screen)
                try? stream.removeStreamOutput(sink, type: .audio)
            }
        }
        self.stream = nil
        sink = nil
        streamEnded = false
        session?.cancel()
        session = nil
        if let micFile {
            try? FileManager.default.removeItem(at: micFile.url)
        }
        micFile = nil
        stopMicrophone()
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
        phase = .idle
    }

    /// delegate 通知流已结束（主线程）
    func noteStreamEnded() {
        streamEnded = true
    }

    // MARK: - 停止

    /// 停止并完成写入；返回录屏文件 URL
    func stop() async throws -> Recording {
        // 流被系统提前结束（delegate 已通知）时状态仍是 .recording，照常收尾
        guard phase == .recording, let stream, let session else {
            phase = .idle
            throw RecorderError.notRecording
        }
        phase = .idle
        stopTimer()
        defer { outputURL = nil }

        // 流已经被系统/用户停掉时再调 stopCapture，完成回调可能永远不来——整条收尾
        // 链（完成写入 → 出处理窗）就卡死，录像因为没有收尾信息也打不开。
        // 即使还在跑也加超时：最多等 1.5 秒，等不到就直接收尾写入器
        if !streamEnded {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { try? await stream.stopCapture() }
                group.addTask { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                _ = await group.next()
                group.cancelAll()
            }
        }
        if let sink {
            try? stream.removeStreamOutput(sink, type: .screen)
            if captureSystemAudio {
                try? stream.removeStreamOutput(sink, type: .audio)
            }
        }
        self.sink = nil
        self.stream = nil
        streamEnded = false

        let micFile = self.micFile
        self.micFile = nil
        stopMicrophone()

        // 收尾在输出队列上做：万一 stopCapture 超时了流还没停，迟到的帧和
        // 收尾也不会同时碰写入器（会话先封口，之后的帧一律丢弃）
        let recording = try await session.finish(on: outputQueue)

        // 麦克风合并
        if let micFile, captureMicrophone {
            let merged = try await Self.mergeMic(trackURL: micFile.url, into: recording.url)
            return Recording(url: merged, note: recording.note)
        }
        return recording
    }

    // MARK: - 掐头去尾（合成导出）

    static func trim(source: URL, startSeconds: Double, endSeconds: Double, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        let clampedEnd = min(endSeconds, duration)
        guard clampedEnd > startSeconds else { throw RecorderError.invalidTrimRange }

        let composition = AVMutableComposition()
        let timeRange = CMTimeRange(
            start: CMTime(seconds: startSeconds, preferredTimescale: 600),
            end: CMTime(seconds: clampedEnd, preferredTimescale: 600)
        )
        // 拷贝全部轨道到指定时间段
        let tracks = try await asset.loadTracks(withMediaType: .video)
        for track in tracks {
            guard let compositionTrack = composition.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            try compositionTrack.insertTimeRange(timeRange, of: track, at: .zero)
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        for track in audioTracks {
            guard let compositionTrack = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            try compositionTrack.insertTimeRange(timeRange, of: track, at: .zero)
        }

        try? FileManager.default.removeItem(at: destination)
        guard let export = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw RecorderError.exportFailed }
        export.outputURL = destination
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else {
            throw RecorderError.exportFailed
        }
    }

    /// 麦克风轨合并进主文件（视频+系统音+麦克风三轨）
    private static func mergeMic(trackURL: URL, into mainURL: URL) async throws -> URL {
        let mainAsset = AVURLAsset(url: mainURL)
        let micAsset = AVURLAsset(url: trackURL)
        let composition = AVMutableComposition()

        // 按「视频 / 系统音 / 麦克风」逐条拷贝。此前写成字典字面量
        // [.video: main, .audio: main, .audio: mic]——重复的 .audio 键让麦克风
        // 顶掉系统音轨，系统音频永远不会被并进去
        for (mediaType, asset) in [(AVMediaType.video, mainAsset), (.audio, mainAsset), (.audio, micAsset)] {
            let tracks = try await asset.loadTracks(withMediaType: mediaType)
            for track in tracks {
                guard let compositionTrack = composition.addMutableTrack(
                    withMediaType: mediaType, preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }
                let duration = try await asset.load(.duration)
                try compositionTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: duration),
                    of: track,
                    at: .zero
                )
            }
        }

        let mergedURL = mainURL.deletingPathExtension()
            .appendingPathExtension("merged.mp4")
        try? FileManager.default.removeItem(at: mergedURL)
        guard let export = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality
        ) else { throw RecorderError.exportFailed }
        export.outputURL = mergedURL
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw RecorderError.exportFailed }

        // 用合并结果替换原文件，清理临时
        try? FileManager.default.removeItem(at: trackURL)
        try? FileManager.default.removeItem(at: mainURL)
        try? FileManager.default.moveItem(at: mergedURL, to: mainURL)
        return mainURL
    }

    // MARK: - 麦克风

    private func startMicrophoneRecording() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { return }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let micURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("imac-mic-\(formatter.string(from: Date())).m4a")
        micFile = try AVAudioFile(
            forWriting: micURL,
            settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: max(1, format.channelCount),
            ]
        )

        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, let file = self.micFile else { return }
            try? file.write(from: buffer)
        }
        engine.prepare()
        try engine.start()
        audioEngine = engine
    }

    private func stopMicrophone() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
    }

    // MARK: - 计时

    private func startTimer() {
        elapsed = 0
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.elapsed += 1
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    enum RecorderError: LocalizedError {
        case noDisplay
        case notRecording
        case busy
        case exportFailed
        case invalidTrimRange
        case writeFailed(String?)

        var errorDescription: String? {
            switch self {
            case .noDisplay: return "未找到可录制的显示器"
            case .notRecording: return "没有进行中的录制"
            case .busy: return "已有录制正在进行"
            case .exportFailed: return "导出失败"
            case .invalidTrimRange: return "无效的裁剪区间"
            case .writeFailed(let reason): return "录像写入失败\(reason.map { "：\($0)" } ?? "")"
            }
        }
    }
}

// MARK: - SCStreamDelegate（流被提前结束）

extension ScreenRecorder: SCStreamDelegate {
    /// 流被系统结束（显示器休眠/拔出/分辨率切换、授权被收回）。不处理的话计时器
    /// 照走，停止时才拿到一个被截断的文件且毫无提示——按「停止」收尾并告知
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        shotLog("录屏：流被系统结束 \(error.localizedDescription)")
        Task { @MainActor in
            Self.shared.noteStreamEnded()
            RecordingController.shared.streamStopped(message: error.localizedDescription)
        }
    }

    /// 用户从系统的录制指示器里点了停止
    nonisolated func stream(_ stream: SCStream, userDidStopStream: SCStream) {
        shotLog("录屏：用户从系统指示器停止")
        Task { @MainActor in
            Self.shared.noteStreamEnded()
            RecordingController.shared.streamStopped(message: nil)
        }
    }
}

// MARK: - 帧接收与写入

/// 流帧的接收端：ScreenCaptureKit 在 sampleHandlerQueue（输出队列）上调它，
/// 它把帧直接交给写入会话——不绕主线程（此前每帧 `Task { @MainActor }` 转一圈，
/// 主线程一卡顿帧就堆积、成串晚到）
private final class StreamSink: NSObject, SCStreamOutput {
    private let session: RecorderWriterSession

    init(session: RecorderWriterSession) {
        self.session = session
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        session.append(sampleBuffer, type: type)
    }
}

/// 一次录制的写入会话：AVAssetWriter + 视频/系统音两路输入 + 时间戳簿记。
///
/// **append 只准在输出队列上调用**（ScreenCaptureKit 的 sampleHandlerQueue）；
/// init 在流起来之前、finish/cancel 在流停掉之后调，彼此没有并发。
///
/// 写入器中途出错（用户实测录到 1.5 秒报 -16122，合成数据复现不出触发条件）
/// 不再整段作废：丢掉出错的那一段，换一个新写入器把**之后**的内容接着录下来，
/// 停止时在处理窗里说明丢了前面的多少秒
final class RecorderWriterSession: @unchecked Sendable {
    /// 中途出错后最多续录几次
    private static let maxRestarts = 3

    let outputURL: URL
    private let videoSettings: [String: Any]
    private let audioSettings: [String: Any]?

    private var writer: AVAssetWriter
    private var videoInput: AVAssetWriterInput
    private var systemAudioInput: AVAssetWriterInput?
    /// 当前写入器实际在写的文件：首段 = outputURL，续段 = 临时文件（收尾时挪过去）
    private var segmentURL: URL

    /// 会话起点（首个完整视频帧的时间戳）；nil = 还没开会话。续录换段后重置
    private var sessionStartTime: CMTime?
    /// 整次录制最早的会话起点（续录后也不重置：算「丢了前面多少秒」用）
    private var recordingStartPTS: CMTime?
    private var lastVideoPTS: CMTime = .invalid
    private var segmentFirstPTS: CMTime = .invalid

    private var receivedVideoFrames = 0
    private var appendedVideoFrames = 0
    private var droppedFrames = 0
    private(set) var restartCount = 0
    private var lastFailure: Error?
    /// 出错后不再续录：后面的帧全部丢弃，收尾时按失败处理
    private var failed = false
    private var loggedFirstFrame = false

    #if DEBUG
    /// 自检用：第 N 个视频帧注入时间戳异常，逼写入器出错，验证续录
    /// （`defaults write com.itophua.imac debug.recordFailAtFrame -int N`，试完删掉）
    private static let debugFailAtFrame = UserDefaults.standard.object(forKey: "debug.recordFailAtFrame") as? Int
    #endif

    init(outputURL: URL, videoSettings: [String: Any], audioSettings: [String: Any]?) throws {
        self.outputURL = outputURL
        self.videoSettings = videoSettings
        self.audioSettings = audioSettings
        segmentURL = outputURL
        // 同一秒内的上一次录制可能留下同名文件（文件名精确到秒）；没有也别报错
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        self.writer = writer
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        self.videoInput = videoInput
        if let audioSettings {
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = true
            writer.add(audioInput)
            systemAudioInput = audioInput
        }
        writer.startWriting()
        guard writer.status == .writing else {
            throw ScreenRecorder.RecorderError.writeFailed(writer.error?.localizedDescription)
        }
    }

    /// 喂一帧（输出队列）
    func append(_ sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard !failed, sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            receivedVideoFrames += 1
            if !loggedFirstFrame {
                loggedFirstFrame = true
                shotLog("录屏：首帧到达")
            }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            // 只收「新画面」帧：空闲帧（画面没变时流照发的旧帧）重复写进去没有
            // 意义，还可能带着不递增的时间戳
            guard Self.isFreshFrame(sampleBuffer), pts.isValid else {
                droppedFrames += 1
                return
            }
            // 会话从首个完整视频帧起算
            if sessionStartTime == nil {
                writer.startSession(atSourceTime: pts)
                sessionStartTime = pts
                if recordingStartPTS == nil { recordingStartPTS = pts }
            }
            // 时间戳不递增的帧写入器会直接判失败（实测 -16364）：丢帧不丢整段
            guard !lastVideoPTS.isValid || CMTimeCompare(pts, lastVideoPTS) > 0 else {
                droppedFrames += 1
                return
            }
            #if DEBUG
            if let at = Self.debugFailAtFrame, receivedVideoFrames == at, lastVideoPTS.isValid {
                var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: lastVideoPTS, decodeTimeStamp: .invalid)
                var bad: CMSampleBuffer?
                if CMSampleBufferCreateCopyWithNewTiming(
                    allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                    sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &bad
                ) == noErr, let bad {
                    shotLog("录屏自检：第 \(at) 帧注入重复时间戳（验证中途出错续录）")
                    videoInput.append(bad)
                    checkForFailure(sampleBuffer, type: type)
                }
                return
            }
            #endif
            guard videoInput.isReadyForMoreMediaData, videoInput.append(sampleBuffer) else {
                droppedFrames += 1
                checkForFailure(sampleBuffer, type: type)
                return
            }
            appendedVideoFrames += 1
            lastVideoPTS = pts
            if !segmentFirstPTS.isValid { segmentFirstPTS = pts }
        case .audio:
            // 会话没开（首个视频帧还没到）就不碰写入器——没 startSession 就 append
            // 会抛 ObjC 异常直接崩；空缓冲同样没有可写的内容
            guard sessionStartTime != nil, CMSampleBufferGetNumSamples(sampleBuffer) > 0,
                  let systemAudioInput, systemAudioInput.isReadyForMoreMediaData
            else { return }
            systemAudioInput.append(sampleBuffer)
            checkForFailure(sampleBuffer, type: type)
        case .microphone:
            break // 麦克风走 AVAudioEngine 单独录（见 startMicrophoneRecording）
        @unknown default:
            break
        }
    }

    /// 收尾：结束输入、完成写入。在输出队列上执行（见 append 的线程约定），
    /// 之后会话封口、不再收帧。写入器没完成（一帧都没写进去也会走到这里）
    /// 则抛错并清掉文件——不拦就会把空/坏文件当「录制完成」交给用户
    func finish(on queue: DispatchQueue) async throws -> ScreenRecorder.Recording {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.failed = true
                let writer = self.writer
                let complete = { self.conclude(writer: writer, continuation: continuation) }
                if writer.status == .writing {
                    self.videoInput.markAsFinished()
                    self.systemAudioInput?.markAsFinished()
                    writer.finishWriting { complete() }
                } else {
                    complete()
                }
            }
        }
    }

    private func conclude(writer: AVAssetWriter, continuation: CheckedContinuation<ScreenRecorder.Recording, Error>) {
        func fail(_ reason: String?) {
            try? FileManager.default.removeItem(at: segmentURL)
            if segmentURL != outputURL {
                try? FileManager.default.removeItem(at: outputURL)
            }
            continuation.resume(throwing: ScreenRecorder.RecorderError.writeFailed(reason))
        }
        let errorText = writer.error.map { "\($0)" } ?? "nil"
        shotLog("录屏：stop 收到视频帧=\(receivedVideoFrames) 写入=\(appendedVideoFrames) 丢弃=\(droppedFrames) 续录=\(restartCount) writer=\(writer.status.rawValue) error=\(errorText)")
        let size = (try? FileManager.default.attributesOfItem(atPath: segmentURL.path)[.size] as? NSNumber)?.intValue ?? 0
        guard writer.status == .completed, size > 0 else {
            fail(writer.error?.localizedDescription ?? lastFailure?.localizedDescription)
            return
        }
        guard restartCount > 0 else {
            continuation.resume(returning: ScreenRecorder.Recording(url: outputURL, note: nil))
            return
        }

        // 续段挪到正式位置，坏掉的首段文件删掉
        try? FileManager.default.removeItem(at: outputURL)
        do {
            try FileManager.default.moveItem(at: segmentURL, to: outputURL)
        } catch {
            try? FileManager.default.removeItem(at: segmentURL)
            fail("续录的文件保存失败（\(error.localizedDescription)）")
            return
        }
        let lost = max(0, CMTimeGetSeconds(segmentFirstPTS - (recordingStartPTS ?? segmentFirstPTS)))
        let kept = max(0, CMTimeGetSeconds(lastVideoPTS - segmentFirstPTS))
        let note = String(
            format: "录制中途写入出错：前 %.1f 秒没能录上，已保留之后的 %.1f 秒",
            lost, kept
        )
        shotLog("录屏：续录生效 \(note)")
        continuation.resume(returning: ScreenRecorder.Recording(url: outputURL, note: note))
    }

    /// 启动失败时清场：取消写入、删文件
    func cancel() {
        failed = true
        if writer.status == .writing {
            writer.cancelWriting()
        }
        try? FileManager.default.removeItem(at: segmentURL)
        if segmentURL != outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        failed = true
    }

    // MARK: - 出错续录

    /// 刚往写入器喂过一帧：没出错就直接返回（常态路径）
    private func checkForFailure(_ sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard writer.status == .failed else { return }
        let error = writer.error
        lastFailure = error
        let sinceStart = sessionStartTime.map { CMTimeGetSeconds(lastVideoPTS - $0) } ?? 0
        let segmentLength = segmentFirstPTS.isValid ? CMTimeGetSeconds(lastVideoPTS - segmentFirstPTS) : 0
        let kind = type == .screen ? "视频" : "音频"
        var detail = "类型=\(kind) t=\(String(format: "%.2f", sinceStart))s"
        if let image = CMSampleBufferGetImageBuffer(sampleBuffer) {
            detail += " 尺寸=\(CVPixelBufferGetWidth(image))×\(CVPixelBufferGetHeight(image))"
        }
        detail += " 采样=\(CMSampleBufferGetNumSamples(sampleBuffer))"
        shotLog("录屏：写入器出错 第\(restartCount + 1)段已录=\(String(format: "%.2f", segmentLength))s \(detail) error=\(error.map { "\($0)" } ?? "nil")")

        // 出错的这一段文件已经不完整（无法补救），只保得住之后的内容。这段真录到
        // 了东西才值得续；刚起头就出错说明配置本身有问题，续几次也是一样
        guard restartCount < Self.maxRestarts, appendedVideoFrames > 0, segmentLength >= 0.3 else {
            shotLog("录屏：不再续录（续录=\(restartCount) 写入帧=\(appendedVideoFrames) 段长=\(String(format: "%.2f", segmentLength))s），后续帧丢弃")
            failed = true
            return
        }
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: segmentURL)
        let next = FileManager.default.temporaryDirectory
            .appendingPathComponent("imac-rec-seg-\(UUID().uuidString).mp4")
        do {
            try startSegment(at: next)
            restartCount += 1
        } catch {
            try? FileManager.default.removeItem(at: next)
            failed = true
            shotLog("录屏：续录失败 \(error.localizedDescription)，后续帧丢弃")
        }
    }

    /// 起一个新的写入段（同样的编码设置；时间戳沿用流的时间线，会话从下一帧重开）
    private func startSegment(at url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if let audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audioInput = input
        }
        writer.startWriting()
        guard writer.status == .writing else {
            throw ScreenRecorder.RecorderError.writeFailed(writer.error?.localizedDescription)
        }
        self.writer = writer
        self.videoInput = videoInput
        systemAudioInput = audioInput
        segmentURL = url
        // 新段重新起算：下一帧重开会话、重新记段首时间戳
        sessionStartTime = nil
        lastVideoPTS = .invalid
        segmentFirstPTS = .invalid
        appendedVideoFrames = 0
    }

    /// 是否「画面有更新」的帧（见 append）。没带状态信息的缓冲按新帧处理
    private static func isFreshFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[SCStreamFrameInfo.status] as? Int,
              let status = SCFrameStatus(rawValue: raw)
        else { return true }
        return status == .complete
    }
}
