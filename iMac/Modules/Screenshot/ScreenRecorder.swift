import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI

/// 录屏引擎：ScreenCaptureKit 抓流 + AVAssetWriter 写 MP4。
/// 视频：显示器裁剪到选区（区域录制的标准做法）；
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

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    /// 需要系统音频（目标显示器）
    var captureSystemAudio = true
    /// 需要麦克风（停止后合并）
    var captureMicrophone = false

    // 流与写入
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var outputURL: URL?

    // 麦克风
    private var audioEngine: AVAudioEngine?
    private var micFile: AVAudioFile?

    private var timer: Timer?
    private var sessionStartTime: CMTime?
    /// 流已被系统/用户结束（delegate 通知过）：之后 stop() 不再等 stopCapture
    private var streamEnded = false
    /// 诊断：首帧/写入器异常只记一次，收到的视频帧计数
    private var loggedFirstFrame = false
    private var loggedWriterFailure = false
    private var receivedVideoFrames = 0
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

        // 成图按选区所在屏的原生像素（Retina=2x、外接 1x 屏=1x）；H.264 要求宽高
        // 为偶数（奇数会让写入器启动即失败，帧被静默丢弃）
        let scaleFactor = max(1, screen.backingScaleFactor)
        let captureRect = rect?.intersection(screen.frame) ?? screen.frame
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Self.evenDimension(captureRect.width * scaleFactor),
            AVVideoHeightKey: Self.evenDimension(captureRect.height * scaleFactor),
        ]
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.writer = writer

        // 视频输入（H.264 兼容性最好）
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)
        self.videoInput = videoInput

        // 系统音频输入（AAC）
        if captureSystemAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 44100,
            ]
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audioInput.expectsMediaDataInRealTime = true
            writer.add(audioInput)
            systemAudioInput = audioInput
        }

        // SCStream 配置（区域 = 点坐标裁剪）。sourceRect 是**所录显示器内**、
        // 左上原点的点坐标：x = 选区相对该屏左缘，y = 选区上缘到该屏顶的距离
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(
            x: captureRect.minX - screen.frame.minX,
            y: screen.frame.maxY - captureRect.maxY,
            width: captureRect.width,
            height: captureRect.height
        )
        configuration.width = Self.evenDimension(captureRect.width * scaleFactor)
        configuration.height = Self.evenDimension(captureRect.height * scaleFactor)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 6
        configuration.capturesAudio = captureSystemAudio
        configuration.sampleRate = 44_100
        configuration.channelCount = 2
        shotLog("录屏：屏=\(Int(screen.frame.width))×\(Int(screen.frame.height)) scale=\(scaleFactor) display=\(display.displayID) 成图=\(configuration.width)×\(configuration.height) sourceRect=\(configuration.sourceRect)")

        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(
            self,
            type: .screen,
            sampleHandlerQueue: outputQueue
        )
        if captureSystemAudio {
            try stream.addStreamOutput(
                self,
                type: .audio,
                sampleHandlerQueue: outputQueue
            )
        }
        self.stream = stream

        // 麦克风独立录音
        if captureMicrophone {
            try startMicrophoneRecording()
        }

        writer.startWriting()
        guard writer.status == .writing else {
            throw RecorderError.writeFailed(writer.error?.localizedDescription)
        }
        // 每次录制都从「尚未开会话」起算（handle 以它判断首帧）
        sessionStartTime = nil
        try await stream.startCapture()
    }

    /// 启动失败后的清场：停流、取消写入、删半成品文件、状态回 idle
    private func abortSession() async {
        stopTimer()
        if let stream {
            try? await stream.stopCapture()
            try? stream.removeStreamOutput(self, type: .screen)
            try? stream.removeStreamOutput(self, type: .audio)
        }
        self.stream = nil
        streamEnded = false
        if writer?.status == .writing {
            writer?.cancelWriting()
        }
        writer = nil
        videoInput = nil
        systemAudioInput = nil
        if let micFile {
            try? FileManager.default.removeItem(at: micFile.url)
        }
        micFile = nil
        stopMicrophone()
        if let outputURL {
            try? FileManager.default.removeItem(at: outputURL)
        }
        outputURL = nil
        sessionStartTime = nil
        loggedFirstFrame = false
        loggedWriterFailure = false
        receivedVideoFrames = 0
        streamEnded = false
        phase = .idle
    }

    /// delegate 通知流已结束（主线程）
    func noteStreamEnded() {
        streamEnded = true
    }

    /// H.264 要求偶数尺寸
    private static func evenDimension(_ value: CGFloat) -> Int {
        max(2, Int(value.rounded()) / 2 * 2)
    }

    // MARK: - 停止

    /// 停止并完成写入；返回录屏文件 URL
    func stop() async throws -> URL {
        // 流被系统提前结束（delegate 已通知）时状态仍是 .recording，照常收尾
        guard phase == .recording, let stream, let writer else {
            phase = .idle
            throw RecorderError.notRecording
        }
        phase = .idle
        stopTimer()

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
        try? stream.removeStreamOutput(self, type: .screen)
        if captureSystemAudio {
            try? stream.removeStreamOutput(self, type: .audio)
        }
        self.stream = nil
        streamEnded = false

        videoInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        let micFile = self.micFile
        self.micFile = nil
        stopMicrophone()

        let finalURL = outputURL
        outputURL = nil

        if writer.status == .writing {
            await writer.finishWriting()
        }
        self.writer = nil
        videoInput = nil
        systemAudioInput = nil
        loggedFirstFrame = false
        loggedWriterFailure = false

        // 写入器中途失败（一帧都没进来也会走这里）时帧是被静默丢弃的——不拦
        // 就会把一个空/坏文件当「录制完成」交给用户
        shotLog("录屏：stop 收到视频帧=\(receivedVideoFrames) writer=\(writer.status.rawValue) error=\(writer.error.map { "\($0)" } ?? "nil")")
        guard let finalURL, writer.status == .completed else {
            if let finalURL {
                try? FileManager.default.removeItem(at: finalURL)
            }
            throw RecorderError.writeFailed(writer.error?.localizedDescription)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: finalURL.path)
        guard (attributes?[.size] as? NSNumber)?.intValue ?? 0 > 0 else {
            try? FileManager.default.removeItem(at: finalURL)
            throw RecorderError.writeFailed("没有写入任何画面")
        }

        // 麦克风合并
        if let micFile, captureMicrophone {
            let merged = try await Self.mergeMic(trackURL: micFile.url, into: finalURL)
            return merged
        }
        return finalURL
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
        try FileManager.default.moveItem(at: mergedURL, to: mainURL)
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

// MARK: - SCStreamOutput（帧回调）

extension ScreenRecorder: SCStreamOutput {
    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard sampleBuffer.isValid else { return }
        Task { @MainActor in
            self.handle(sampleBuffer: sampleBuffer, type: type)
        }
    }

    private func handle(sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard let writer else { return }
        if writer.status != .writing {
            if !loggedWriterFailure {
                loggedWriterFailure = true
                shotLog("录屏：写入器状态=\(writer.status.rawValue) error=\(writer.error.map { "\($0)" } ?? "nil")（后续帧丢弃）")
            }
            return
        }
        if type == .screen {
            receivedVideoFrames += 1
            if !loggedFirstFrame {
                loggedFirstFrame = true
                shotLog("录屏：首帧到达")
            }
        }

        switch type {
        case .screen:
            if sessionStartTime?.isValid != true {
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                sessionStartTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            }
            if let videoInput, videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
            }
        case .audio:
            if let systemAudioInput, systemAudioInput.isReadyForMoreMediaData {
                systemAudioInput.append(sampleBuffer)
            }
        @unknown default:
            break
        }
    }
}
