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
    private let outputQueue = DispatchQueue(label: "imac.recorder.output")

    private override init() {
        super.init()
    }

    // MARK: - 开始

    /// rect 为全局坐标（AppKit）；nil = 整个主屏
    func start(rect: CGRect?) async throws {
        guard phase == .idle else { return }
        phase = .requesting

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            phase = .idle
            throw RecorderError.noDisplay
        }

        // 输出文件
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let url = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iMac 录屏 \(formatter.string(from: Date())).mp4")
        outputURL = url

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.writer = writer

        // 视频输入（H.264 兼容性最好）
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int((rect?.width ?? CGFloat(display.width)) * 2),
            AVVideoHeightKey: Int((rect?.height ?? CGFloat(display.height)) * 2),
        ]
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

        // SCStream 配置（区域 = 点坐标裁剪）
        let configuration = SCStreamConfiguration()
        if let rect {
            // AppKit → CoreGraphics（左上原点）
            let mainFrame = NSScreen.screens.first?.frame ?? .zero
            let sourceRect = CGRect(
                x: rect.minX - display.frame.minX,
                y: display.frame.maxY - (rect.maxY) + (mainFrame.maxY - display.frame.maxY),
                width: rect.width,
                height: rect.height
            )
            configuration.sourceRect = sourceRect
            configuration.width = Int(rect.width * 2)
            configuration.height = Int(rect.height * 2)
        } else {
            configuration.width = display.width * 2
            configuration.height = display.height * 2
        }
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.queueDepth = 6
        configuration.capturesAudio = captureSystemAudio
        configuration.sampleRate = 44_100
        configuration.channelCount = 2

        let filter = SCContentFilter(
            display: display,
            excludingWindows: []
        )

        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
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
        sessionStartTime = CMTime.invalid
        try await stream.startCapture()

        phase = .recording
        startTimer()
    }

    // MARK: - 停止

    /// 停止并完成写入；返回录屏文件 URL
    func stop() async throws -> URL {
        guard phase == .recording, let stream, let writer else {
            phase = .idle
            throw RecorderError.notRecording
        }
        phase = .idle
        stopTimer()

        try await stream.stopCapture()
        try? stream.removeStreamOutput(self, type: .screen)
        if captureSystemAudio {
            try? stream.removeStreamOutput(self, type: .audio)
        }
        self.stream = nil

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

        guard let finalURL else { throw RecorderError.notRecording }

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

        for (mediaType, asset) in [AVMediaType.video: mainAsset, .audio: mainAsset, .audio: micAsset] {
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
        case exportFailed
        case invalidTrimRange

        var errorDescription: String? {
            switch self {
            case .noDisplay: return "未找到可录制的显示器"
            case .notRecording: return "没有进行中的录制"
            case .exportFailed: return "导出失败"
            case .invalidTrimRange: return "无效的裁剪区间"
            }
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
        guard let writer, writer.status == .writing else { return }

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
