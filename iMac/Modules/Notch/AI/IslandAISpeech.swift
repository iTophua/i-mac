import AVFoundation
import Foundation
import Speech
import SwiftUI

/// 朗读助手回复：AVSpeechSynthesizer，点同一颗按钮停止，点另一条切过去
@MainActor
final class IslandAISpeech: ObservableObject {
    static let shared = IslandAISpeech()

    @Published private(set) var speakingMessageID: UUID?
    private let synthesizer = AVSpeechSynthesizer()
    private var pollTask: Task<Void, Never>?
    private var generation = 0

    private init() {}

    func toggle(messageID: UUID, text: String) {
        if speakingMessageID == messageID {
            stop()
            return
        }
        let wasSpeaking = synthesizer.isSpeaking
        stop()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let gen = generation
        let start = { [weak self] in
            guard let self, self.generation == gen else { return }
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            self.synthesizer.speak(utterance)
            self.speakingMessageID = messageID
            self.pollTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, !Task.isCancelled else { return }
                    if !self.synthesizer.isSpeaking {
                        self.speakingMessageID = nil
                        return
                    }
                }
            }
        }
        // stopSpeaking(.immediate) 之后立刻 speak 新句子可能被合成器忽略，等一小下再开口
        if wasSpeaking {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: start)
        } else {
            start()
        }
    }

    func stop() {
        generation &+= 1
        pollTask?.cancel()
        pollTask = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speakingMessageID = nil
    }
}

/// 语音听写：Speech 框架 + AVAudioEngine，把识别到的文字实时写进输入框
@MainActor
final class IslandAIDictation: ObservableObject {
    static let shared = IslandAIDictation()

    @Published private(set) var isRecording = false
    @Published private(set) var transcript = ""
    @Published private(set) var errorText: String?

    private let audioEngine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var hasTap = false
    private var isStarting = false
    /// 每次开始 / 停止加一：旧授权回调 / 旧识别回调回来发现代数变了就不碰新录音
    private var generation = 0

    private init() {}

    func toggle() {
        if isRecording || isStarting { stop() } else { start() }
    }

    func start() {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        generation &+= 1
        let gen = generation
        errorText = nil
        transcript = ""
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.isStarting = false
                guard status == .authorized else {
                    self.errorText = "没有语音识别权限，请在系统设置里允许 iMac 使用语音识别"
                    return
                }
                self.beginRecording(generation: gen)
            }
        }
    }

    private func beginRecording(generation gen: Int) {
        guard generation == gen, !isRecording else { return }
        guard let recognizer, recognizer.isAvailable else {
            errorText = "当前语音识别服务不可用，请稍后重试"
            return
        }
        do {
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                errorText = "没有可用的麦克风输入"
                return
            }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
                request?.append(buffer)
            }
            hasTap = true
            audioEngine.prepare()
            try audioEngine.start()
            recognitionRequest = request
            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                    }
                    if error != nil {
                        self.stop()
                    }
                }
            }
            isRecording = true
        } catch {
            errorText = "麦克风启动失败：\(error.localizedDescription)"
            stop()
        }
    }

    func stop() {
        generation &+= 1
        isStarting = false
        if audioEngine.isRunning { audioEngine.stop() }
        if hasTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        isRecording = false
    }
}
