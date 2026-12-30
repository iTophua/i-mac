/*
 * Atoll (DynamicIsland)
 * Original work Copyright (C) 2026 ZephyrCodesStuff (https://github.com/ZephyrCodesStuff/rtaudio)
 * Modified work Copyright (C) 2026 Atoll Contributors
 *
 * CoreAudio tap for capturing real-time audio from music applications.
 * Uses macOS 14.2+ Process Tap API for efficient audio capture.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This file is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import AudioToolbox
import CoreAudio
import Defaults
import simd
import os.log

private let audioTapLog = OSLog(subsystem: "com.atoll.dynamicisland", category: "AudioTap")

// Debug: track callback invocations
private var callbackCount: Int = 0

// CoreAudio fires this on a high-priority background real-time thread.
let audioIOProc: AudioDeviceIOProc = {
    inDevice, inNow, inInputData, inInputTime, outOutputData, inOutputTime, clientData in

    guard let clientData = clientData else { return noErr }
    let scanner = Unmanaged<AudioTap>.fromOpaque(clientData).takeUnretainedValue()

    if scanner.isPaused { return noErr }

    let mutableInputData = UnsafeMutablePointer(mutating: inInputData)
    let bufferList = UnsafeMutableAudioBufferListPointer(mutableInputData)

    if let firstBuffer = bufferList.first, let data = firstBuffer.mData {
        // CoreAudio gives us byte size, divide by 4 (Float size) to get array length
        let floatCount = Int32(firstBuffer.mDataByteSize) / Int32(MemoryLayout<Float>.size)

        let floatData = data.assumingMemoryBound(to: Float.self)

        // Pass the mono array directly to C++
        scanner.bridge.processBuffer(floatData, count: floatCount)
        // iMac：同一帧再喂给实时频谱（音乐可视化用；上面那套只有 6 个频带，是给
        // 应用音量电平表用的）
        scanner.spectrum.push(floatData, count: Int(floatCount))
        
        // Debug: log periodically with audio level info
        callbackCount += 1
        if callbackCount % 1000 == 0 {
            // Calculate max absolute value in buffer to check if audio is present
            var maxVal: Float = 0.0
            for i in 0..<Int(floatCount) {
                let absVal = abs(floatData[i])
                if absVal > maxVal { maxVal = absVal }
            }
            os_log(.debug, log: audioTapLog, "🔊 Audio callback fired %d times, buffer size: %d, max amplitude: %f", callbackCount, floatCount, maxVal)
        }
    }

    return noErr
}

// These four lookups moved to `AudioProcessQuery` when the per-app volume
// taps started needing the same reads. They stay here as thin wrappers so the
// call sites below read the way they always have.
private func getAudioObjectID(for pid: pid_t) -> AudioObjectID? {
    AudioProcessQuery.processObject(for: pid)
}

private func getAudioProcessObjectIDs() -> [AudioObjectID] {
    AudioProcessQuery.processObjectIDs()
}

private func getBundleIdentifier(for audioProcessObject: AudioObjectID) -> String? {
    AudioProcessQuery.bundleIdentifier(for: audioProcessObject)
}

private func getPID(for audioProcessObject: AudioObjectID) -> pid_t? {
    AudioProcessQuery.pid(for: audioProcessObject)
}

enum AudioTapTargetMatcher {
    /// CoreAudio exposes helper processes separately from their parent app. A
    /// player such as TIDAL therefore appears as `com.tidal.desktop.player`
    /// even though the app selected by the user is `com.tidal.desktop`.
    static func targetBundleIdentifier(
        for audioProcessBundleIdentifier: String,
        among targetBundleIdentifiers: [String]
    ) -> String? {
        let processIdentifier = audioProcessBundleIdentifier.lowercased()
        return targetBundleIdentifiers.first { targetIdentifier in
            let normalizedTarget = targetIdentifier.lowercased()
            return processIdentifier == normalizedTarget
                || processIdentifier.hasPrefix(normalizedTarget + ".")
        }
    }
}

/// Singleton class for real-time audio capture from music apps
class AudioTap: NSObject {
    static let shared = AudioTap()
    
    let bridge = AudioBridge()
    /// iMac：实时频谱（对数频带，给音乐可视化与波形进度条用）
    let spectrum = AudioSpectrumAnalyzer()
    /// iMac：自测用。开着时建「全局 tap」（采所有进程的声音），否则只采目标播放器。
    /// 由 Debug 启动参数 `-imac.audioTapAll` 置位，正式版恒为 false。注意全局 tap
    /// 可能触发系统的「录制系统音频」授权提示，自测优先用 `debugTapPID`
    static var debugCaptureAll = false
    /// iMac：自测用。指定一个 pid，把它的进程也纳入 tap（指定进程的 tap 不需要授权；
    /// 命令行工具 afplay 没有 bundle id，只能这样采）。由 `-imac.audioTapPID <pid>` 置位
    static var debugTapPID: pid_t?
    /// iMac：「正在播放」的那个 app 的 bundle id，由 AppDelegate 在曲目变化时写入——
    /// 目标进程解析时会把它算进去，这样不在固定名单里的播放器也能出可视化。
    /// 解析跑在 audioQueue 上，所以写入也排到同一个队列，避免两边同时碰它
    private var nowPlayingBundleID: String?

    func setNowPlayingBundleID(_ bundleIdentifier: String?) {
        audioQueue.async { [weak self] in
            self?.nowPlayingBundleID = bundleIdentifier
        }
    }
    var isPaused: Bool = false

    /// 需要采集的两个开关：波形进度条、音乐可视化，任一打开就要采
    static var captureWanted: Bool {
        Defaults[.enableRealTimeWaveform] || Defaults[.useMusicVisualizer]
            || debugCaptureAll || debugTapPID != nil
    }
    private var displayMagnitudes: [Float] = Array(repeating: 0, count: 6)

    // CoreAudio stuff
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID? = nil
    private var captureIsRunning = false
    private var updateTimer: Timer?
    
    // Serial queue to prevent race conditions
    private let audioQueue = DispatchQueue(label: "com.atoll.audiotap", qos: .userInitiated)
    
    // Debounce restart requests
    private var pendingRestartWorkItem: DispatchWorkItem?

    /// 会被采声的播放器。AppDelegate 观察应用启动时用的也是这一份
    static let targetBundleIDs = [
        "com.apple.Music",
        "com.spotify.client",
        "com.amazon.music",
        "com.netease.163music",
        "com.tencent.QQMusicMac",
        "sh.cider.genten.mac",
        "com.apple.Safari",
        "com.tidal.desktop",
        "tv.plex.plexamp",
        "com.roon.Roon",
        "com.audirvana.Audirvana-Studio",
        "com.vox.vox",
        "com.coppertino.Vox",
        // iMac：常见浏览器与视频播放器（网页里放音乐 / 视频时也要出可视化）
        "com.google.Chrome",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.colliderli.iina",
        "org.videolan.vlc",
        "io.mpv",
    ]
    private var targetBundleIDs: [String] {
        // 「正在播放」的 app 也算目标（它可能不在固定名单里，比如小众播放器）
        if let nowPlayingBundleID, !nowPlayingBundleID.isEmpty,
           !Self.targetBundleIDs.contains(nowPlayingBundleID) {
            return Self.targetBundleIDs + [nowPlayingBundleID]
        }
        return Self.targetBundleIDs
    }

    private override init() {
        super.init()
    }

    @objc private func updateSmoothedMagnitudes() {
        let nsMagnitudes = bridge.getSmoothedMagnitudes()
        let targetLevels = nsMagnitudes.map { $0.floatValue }
        
        let smoothingFactor: Float = 0.4
        
        for i in 0..<min(targetLevels.count, displayMagnitudes.count) {
            let difference = targetLevels[i] - displayMagnitudes[i]
            displayMagnitudes[i] += difference * smoothingFactor
        }
    }

    func getSmoothedMagnitudes() -> [Float] {
        return displayMagnitudes
    }

    /// iMac：`count` 个对数频带的实时能量（0…1）。没在采集时输出衰减到 0
    func spectrumBands(_ count: Int) -> [Float] {
        spectrum.bands(count: count, active: captureIsRunning && !isPaused)
    }

    #if DEBUG
    /// iMac：自测用，采集状态与是否收到过数据
    var debugCaptureStatus: String {
        let status = spectrum.debugStatus
        return "running=\(captureIsRunning) paused=\(isPaused) push=\(status.pushCount) samples=\(status.receivedSamples)"
    }
    #endif

    /// Bumped by every stop. A deferred start (waiting for the aggregate device to come
    /// alive) only proceeds if no stop or restart has happened since it was scheduled.
    /// Only touched on `audioQueue`.
    private var captureGeneration = 0
    private var aliveListener: AudioObjectPropertyListenerBlock?
    private var aliveListenerDeviceID: AudioObjectID = kAudioObjectUnknown

    /// Enqueued directly (not from a `Task`) so it stays ordered with `stopCapture()` on the
    /// serial queue: a start requested before a stop can never run after it.
    func startCapture() {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.installProcessListListener()
            self.syncOutputActivityListeners()
            self.reconcileCaptureWithOutput()
        }
    }

    /// The target process objects the last start attempt was built for. Only touched on
    /// `audioQueue`.
    private var attemptedProcessObjects = Set<AudioObjectID>()
    /// 上一次建 tap 时选了哪几个进程对象（就是当时在出声的那几个）。Only touched on `audioQueue`.
    private var activeCaptureObjects = Set<AudioObjectID>()
    private var processListListener: AudioObjectPropertyListenerBlock?
    /// 目标播放器进程对象的「正在出声」监听：只有真有声音在放才建 tap。
    /// process tap 的聚合设备会让系统把本进程当成音频输入一直在用（菜单栏亮麦 / 别的
    /// app 的麦克风提示），所以没在放歌时不能留着。Only touched on `audioQueue`.
    private var outputActivityListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    private static var processIsRunningOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// 这个进程对象此刻是不是在往输出设备送声音
    private static func isProcessOutputRunning(_ object: AudioObjectID) -> Bool {
        var address = processIsRunningOutputAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return status == noErr && value != 0
    }

    /// 自测入口（全局 tap / 指定 pid）不按「正在出声」过滤，保持原来无条件采集
    private var bypassPlaybackGate: Bool {
        Self.debugCaptureAll || Self.debugTapPID != nil
    }

    private static var processObjectListAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// A tap is bound to the process objects that existed when it was built. A player that
    /// only registers with CoreAudio when it first plays, a helper process spawned for
    /// playback, or a player relaunched after Atoll started would otherwise never be tapped
    /// and the waveform would stay as static dots. Rebuild when the set of target processes
    /// actually changes.
    private func installProcessListListener() {
        guard processListListener == nil else { return }
        var address = Self.processObjectListAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.processListListener != nil,
                  Self.captureWanted else { return }
            self.audioQueue.async { [weak self] in
                guard let self, self.processListListener != nil, Self.captureWanted else { return }
                let before = Set(self.outputActivityListeners.keys)
                self.syncOutputActivityListeners()
                let targets = Set(self.outputActivityListeners.keys)
                let difference = targets.symmetricDifference(before)
                if !difference.isEmpty {
                    var names: [String] = []
                    for object in difference {
                        let bundle = getBundleIdentifier(for: object) ?? "?"
                        let pidText = getPID(for: object).map { String($0) } ?? "?"
                        names.append("\(object)(\(bundle) pid \(pidText))")
                    }
                    print("🔄 [AudioTap] Target audio processes changed — 变化: \(names)")
                }
                self.reconcileCaptureWithOutput()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, listener
        )
        if status == noErr {
            processListListener = listener
        } else {
            print("⚠️ [AudioTap] Could not observe audio process list (\(status))")
        }
    }

    private func removeProcessListListener() {
        guard let processListListener else { return }
        var address = Self.processObjectListAddress
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, audioQueue, processListListener
        )
        self.processListListener = nil
    }

    /// 给当前的目标播放器进程对象挂上「正在出声」监听，摘掉已经不是目标的那些
    private func syncOutputActivityListeners() {
        let targets = Set(resolveTargetProcessObjects(verbose: false))
        for object in outputActivityListeners.keys where !targets.contains(object) {
            if let listener = outputActivityListeners.removeValue(forKey: object) {
                var address = Self.processIsRunningOutputAddress
                AudioObjectRemovePropertyListenerBlock(object, &address, audioQueue, listener)
            }
        }
        for object in targets where outputActivityListeners[object] == nil {
            var address = Self.processIsRunningOutputAddress
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.audioQueue.async { [weak self] in
                    self?.reconcileCaptureWithOutput()
                }
            }
            if AudioObjectAddPropertyListenerBlock(object, &address, audioQueue, listener) == noErr {
                outputActivityListeners[object] = listener
            }
        }
    }

    private func removeOutputActivityListeners() {
        for (object, listener) in outputActivityListeners {
            var address = Self.processIsRunningOutputAddress
            AudioObjectRemovePropertyListenerBlock(object, &address, audioQueue, listener)
        }
        outputActivityListeners.removeAll()
    }

    /// 按「此刻有没有目标播放器在出声」接上或拆掉采集：没在放歌就不建 tap——
    /// process tap 的聚合设备会让系统把本进程算成一直在用音频输入（菜单栏亮麦）。
    /// 挂着的输出监听会在有播放器开始出声时再叫回来。Only called on `audioQueue`.
    private func reconcileCaptureWithOutput() {
        guard Self.captureWanted else {
            if captureIsRunning { stopCaptureSync() }
            attemptedProcessObjects = []
            activeCaptureObjects = []
            return
        }
        let targets = resolveTargetProcessObjects(verbose: false)
        let active = bypassPlaybackGate ? targets : targets.filter { Self.isProcessOutputRunning($0) }
        let activeSet = Set(active)
        if activeSet.isEmpty, !Self.debugCaptureAll {
            attemptedProcessObjects = []
            activeCaptureObjects = []
            if captureIsRunning {
                print("⏸️ [AudioTap] No target app is playing audio — releasing capture")
                stopCaptureSync()
            }
            return
        }
        if captureIsRunning, activeSet == activeCaptureObjects { return }
        if captureIsRunning {
            print("🔄 [AudioTap] Playing targets changed — rebuilding tap")
            stopCaptureSync()
        }
        startCaptureSync(targets: active)
    }

    private func startCaptureSync(targets: [AudioObjectID]) {
        guard !captureIsRunning else {
            print("⚠️ [AudioTap] Capture already running, skipping start")
            return
        }

        let sortedTargetProcessObjects = targets
        attemptedProcessObjects = Set(resolveTargetProcessObjects(verbose: false))
        activeCaptureObjects = Set(sortedTargetProcessObjects)

        if sortedTargetProcessObjects.isEmpty, !Self.debugCaptureAll {
            print("⚠️ [AudioTap] None of our target apps is playing audio right now.")
            return
        }

        let description: CATapDescription
        if Self.debugCaptureAll {
            // 自测：全局 tap（Swift 侧的精简写法，见 CoreAudio 的 Swift 接口）
            description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        } else {
            description = CATapDescription()
            description.processes = sortedTargetProcessObjects
        }
        description.isMixdown = true
        description.isMono = true
        
        print("📋 [AudioTap] Creating tap for \(sortedTargetProcessObjects.count) processes: \(sortedTargetProcessObjects)")

        tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            print("🛑 [AudioTap] Tap Error: \(status) (\(fourCharCodeToString(status)))")
            return
        }
        print("✅ [AudioTap] Created process tap with ID: \(tapID)")

        // Get the tap's unique hardware UID
        var tapUID: CFString = "" as CFString
        var propertySize = UInt32(MemoryLayout<CFString>.stride)
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        status = withUnsafeMutablePointer(to: &tapUID) { uidPtr in
            AudioObjectGetPropertyData(tapID, &propertyAddress, 0, nil, &propertySize, uidPtr)
        }
        guard status == noErr else {
            print("🛑 [AudioTap] UID Error: \(status) (\(fourCharCodeToString(status)))")
            cleanupPartialSetup()
            return
        }
        print("✅ [AudioTap] Got tap UID: \(tapUID)")

        // Create the Aggregate Device (a "virtual microphone" that we can route the tap into)
        let tapList = [[kAudioSubTapUIDKey: tapUID]]
        let aggregateDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "iMac_Virtual_Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,  // Hides it from the user's sound settings
            kAudioAggregateDeviceTapListKey: tapList,
        ]

        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(
            aggregateDict as CFDictionary, &aggregateDeviceID)
        guard status == noErr else {
            print("🛑 [AudioTap] Aggregate Error: \(status) (\(fourCharCodeToString(status)))")
            cleanupPartialSetup()
            return
        }
        print("✅ [AudioTap] Created aggregate device with ID: \(aggregateDeviceID)")

        // Bind the Callback to the device
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        status = AudioDeviceCreateIOProcID(aggregateDeviceID, audioIOProc, selfPointer, &ioProcID)

        guard status == noErr, let validIOProcID = ioProcID else {
            print("🛑 [AudioTap] IOProc Error: \(status) (\(fourCharCodeToString(status)))")
            cleanupPartialSetup()
            return
        }
        print("✅ [AudioTap] Created IO proc")

        // From here on the tap, aggregate and IOProc exist, so a stop must tear them down
        // even if IO has not started yet.
        captureIsRunning = true

        // A freshly created aggregate is not necessarily alive yet, and starting IO before it
        // is yields silent buffers for as long as the tap lives: the waveform sits flat until
        // something happens to rebuild it. Start on the alive transition instead.
        if Self.isDeviceAlive(aggregateDeviceID) {
            startIO(validIOProcID)
        } else {
            startIOWhenAlive(validIOProcID)
        }
    }

    /// Process objects of the running target players, sorted so the same set always builds
    /// the same tap description.
    private func resolveTargetProcessObjects(verbose: Bool) -> [AudioObjectID] {
        var targetProcessObjects = Set<AudioObjectID>()
        var bundleIdentifierByProcessObject: [AudioObjectID: String] = [:]

        // AirPods/Bluetooth output + Spotify don't mix: process-tapping Spotify into our
        // private aggregate device disturbs the system Now Playing / AVRCP session, so the
        // AirPods pause gesture finds no target and macOS falls back to Siri. Spotify is
        // controlled via AppleScript and registers weakly with MediaRemote, which is why
        // only it is affected (Apple Music etc. stay registered). While a Bluetooth route is
        // active, skip tapping Spotify to preserve media control — the visualizer stays live
        // for Spotify on wired/built-in output and for every other app on any output.
        let bluetoothOutputActive = AudioRouteManager.shared.isDefaultOutputBluetooth()

        // Enumerate CoreAudio's process objects rather than relying only on
        // NSRunningApplication. Electron players commonly render and play from
        // nested helpers; TIDAL, for example, emits audio from
        // `com.tidal.desktop.player`, while its main app PID has no audio object.
        for processObject in getAudioProcessObjectIDs() {
            guard let processBundleIdentifier = getBundleIdentifier(for: processObject),
                  let targetBundleIdentifier = AudioTapTargetMatcher.targetBundleIdentifier(
                    for: processBundleIdentifier,
                    among: targetBundleIDs
                  ) else {
                continue
            }

            if shouldSkipSpotifyTap(
                bundleIdentifier: targetBundleIdentifier,
                bluetoothOutputActive: bluetoothOutputActive
            ) {
                if verbose { print("⏭️ [AudioTap] Bluetooth output active — skipping Spotify tap to preserve AirPods media control") }
                continue
            }

            targetProcessObjects.insert(processObject)
            bundleIdentifierByProcessObject[processObject] = processBundleIdentifier
            if verbose {
                let pidDescription = getPID(for: processObject).map(String.init) ?? "unknown"
                print("🎯 [AudioTap] Found audio process \(processBundleIdentifier) with PID: \(pidDescription), AudioObjectID: \(processObject)")
            }
        }

        // Preserve the previous PID translation as a fallback for applications
        // whose CoreAudio process does not publish a bundle identifier.
        // 自测：指定的 pid 无条件纳入（没有 bundle id 的命令行播放器）
        if let pid = Self.debugTapPID, let processObject = getAudioObjectID(for: pid) {
            targetProcessObjects.insert(processObject)
            if verbose { print("🎯 [AudioTap] Debug: tapping pid \(pid) (AudioObjectID: \(processObject))") }
        }

        for app in NSWorkspace.shared.runningApplications {
            guard let bundleIdentifier = app.bundleIdentifier,
                  targetBundleIDs.contains(bundleIdentifier) else { continue }
            if shouldSkipSpotifyTap(
                bundleIdentifier: bundleIdentifier,
                bluetoothOutputActive: bluetoothOutputActive
            ) {
                continue
            }
            if let processObject = getAudioObjectID(for: app.processIdentifier),
               targetProcessObjects.insert(processObject).inserted {
                bundleIdentifierByProcessObject[processObject] = bundleIdentifier
                if verbose { print("🎯 [AudioTap] Found \(app.localizedName ?? "App") with PID: \(app.processIdentifier), AudioObjectID: \(processObject)") }
            }
        }

        return targetProcessObjects.sorted { lhs, rhs in
            let lhsBundleIdentifier = bundleIdentifierByProcessObject[lhs]?.lowercased() ?? ""
            let rhsBundleIdentifier = bundleIdentifierByProcessObject[rhs]?.lowercased() ?? ""
            return lhsBundleIdentifier == rhsBundleIdentifier
                ? lhs < rhs
                : lhsBundleIdentifier < rhsBundleIdentifier
        }
    }

    private static var deviceIsAliveAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func isDeviceAlive(_ deviceID: AudioObjectID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var address = deviceIsAliveAddress
        var isAlive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isAlive)
        return status == noErr && isAlive != 0
    }

    private func startIOWhenAlive(_ ioProcID: AudioDeviceIOProcID) {
        let expectedGeneration = captureGeneration
        let deviceID = aggregateDeviceID
        var address = Self.deviceIsAliveAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self,
                  self.captureGeneration == expectedGeneration,
                  self.aggregateDeviceID == deviceID,
                  Self.isDeviceAlive(deviceID) else { return }
            self.removeAliveListener()
            self.startIO(ioProcID)
        }

        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, audioQueue, listener)
        guard status == noErr else {
            // Nothing else would start IO, so start now; flat buffers recover on the next rebuild.
            print("⚠️ [AudioTap] Could not observe aggregate readiness (\(status)), starting now")
            startIO(ioProcID)
            return
        }
        aliveListener = listener
        aliveListenerDeviceID = deviceID
        print("⏳ [AudioTap] Waiting for aggregate device to become alive")

        // It may have come alive between the first check and installing the listener.
        if Self.isDeviceAlive(deviceID) {
            removeAliveListener()
            startIO(ioProcID)
        }
    }

    private func removeAliveListener() {
        guard let aliveListener, aliveListenerDeviceID != kAudioObjectUnknown else { return }
        var address = Self.deviceIsAliveAddress
        AudioObjectRemovePropertyListenerBlock(aliveListenerDeviceID, &address, audioQueue, aliveListener)
        self.aliveListener = nil
        aliveListenerDeviceID = kAudioObjectUnknown
    }

    private func startIO(_ ioProcID: AudioDeviceIOProcID) {
        let status = AudioDeviceStart(aggregateDeviceID, ioProcID)
        guard status == noErr else {
            print("🛑 [AudioTap] Start Error: \(status) (\(fourCharCodeToString(status)))")
            stopCaptureSync()
            return
        }

        callbackCount = 0

        DispatchQueue.main.async { [weak self] in
            self?.updateTimer?.invalidate()
            let timer = Timer(timeInterval: 1.0 / 30.0, target: self as Any, selector: #selector(self?.updateSmoothedMagnitudes), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            self?.updateTimer = timer
        }

        print("🟢 [AudioTap] CoreAudio CATap flowing through Aggregate Device!")
    }

    private func shouldSkipSpotifyTap(
        bundleIdentifier: String,
        bluetoothOutputActive: Bool
    ) -> Bool {
        bluetoothOutputActive
            && bundleIdentifier.caseInsensitiveCompare(SpotifyController.bundleIdentifier) == .orderedSame
    }
    
    private func cleanupPartialSetup() {
        removeAliveListener()
        if let validIOProcID = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, validIOProcID)
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        tapID = kAudioObjectUnknown
        aggregateDeviceID = kAudioObjectUnknown
        ioProcID = nil
        
        DispatchQueue.main.async { [weak self] in
            self?.updateTimer?.invalidate()
            self?.updateTimer = nil
        }
    }

    func restartCapture() {
        // Cancel any pending restart
        pendingRestartWorkItem?.cancel()
        
        // Debounce: wait 500ms before actually restarting
        let workItem = DispatchWorkItem { [weak self] in
            self?.audioQueue.async {
                print("🔄 [AudioTap] Restarting capture...")
                self?.stopCaptureSync()
                // Small delay to let CoreAudio fully release resources
                Thread.sleep(forTimeInterval: 0.1)
                // Re-read the setting instead of trusting the state at scheduling time: the
                // waveform can be switched off during the debounce window, and a stale
                // restart must not bring capture back up behind the user's back.
                // iMac：采集条件改成 captureWanted（可视化开着也要采）——原来只看波形开关，
                // 只开可视化时一次重建就会把采集永久停掉
                guard Self.captureWanted else {
                    print("⏹️ [AudioTap] Capture switched off during restart, staying stopped")
                    return
                }
                // 按此刻有没有播放器在出声决定要不要重新建 tap（没在放歌就保持拆掉）
                self?.reconcileCaptureWithOutput()
            }
        }
        pendingRestartWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    func stopCapture() {
        // Drop a queued restart first, otherwise a debounced route/app change can resurrect
        // capture right after the caller asked us to stop.
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        audioQueue.sync { [weak self] in
            self?.removeProcessListListener()
            self?.removeOutputActivityListeners()
            self?.stopCaptureSync()
            self?.attemptedProcessObjects = []
            self?.activeCaptureObjects = []
        }
    }
    
    private func stopCaptureSync() {
        // Invalidate any start still waiting for the aggregate to come alive.
        captureGeneration &+= 1
        removeAliveListener()
        activeCaptureObjects = []

        guard captureIsRunning else { return }

        // Stop listening
        if let validIOProcID = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateDeviceID, validIOProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, validIOProcID)
        }

        // Destroy resources
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }

        tapID = kAudioObjectUnknown
        aggregateDeviceID = kAudioObjectUnknown
        ioProcID = nil
        captureIsRunning = false
        
        DispatchQueue.main.async { [weak self] in
            self?.updateTimer?.invalidate()
            self?.updateTimer = nil
            // Reset display magnitudes safely on main thread
            self?.displayMagnitudes = Array(repeating: 0, count: 6)
        }

        print("🔴 [AudioTap] CoreAudio CATap capture stopped")
    }
    
    var isCapturing: Bool {
        captureIsRunning
    }

    deinit {
        stopCaptureSync()
    }
}

// Helper to convert OSStatus to readable string
private func fourCharCodeToString(_ code: OSStatus) -> String {
    let bytes = [
        UInt8((code >> 24) & 0xFF),
        UInt8((code >> 16) & 0xFF),
        UInt8((code >> 8) & 0xFF),
        UInt8(code & 0xFF)
    ]
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }
    return String(code)
}
