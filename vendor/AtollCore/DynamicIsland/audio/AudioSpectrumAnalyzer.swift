//
//  AudioSpectrumAnalyzer.swift
//  iMac 新增文件（放在 Atoll 的 audio/ 目录里，和 AudioTap 一起工作）
//
//  实时频谱：吃 AudioTap 的 IOProc 送来的单声道采样，按需求出 N 个对数分布的
//  频带能量（0…1），给音乐可视化和波形进度条用。
//
//  IOProc 跑在 CoreAudio 的实时线程上，`push` 里不能加锁等待、不能分配内存：
//  只往预分配的环形缓冲里拷贝并推进写指针；拿不到锁（读方正在拷窗口）就丢
//  这一帧——几毫秒后下一帧就来了，可视化上看不出来。FFT 与归一化都在取数的
//  一方（UI 的定时器，主线程）做：2048 点实数 FFT 一次约几十微秒，60 Hz 下
//  可以忽略。
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//

import Accelerate
import Foundation
import os

final class AudioSpectrumAnalyzer {
    /// FFT 窗口：2048 个采样（48 kHz 下约 43 ms）
    private let windowSize = 2048
    /// 环形缓冲容量：窗口的两倍，读方总能取到一整个最新窗口
    private let capacity = 4096
    /// 频带分布的上下限（赫兹）。采样率按 48 kHz 估——聚合设备跟着输出设备走，
    /// 44.1k 或 96k 时边界会有偏移，只影响观感
    private let lowestBandHz = 35.0
    private let highestBandHz = 16000.0
    private let assumedSampleRate = 48000.0

    private var samples: [Float]
    private var writeIndex = 0
    private var receivedCount = 0
    /// `os_unfair_lock` 不能被移动，所以用指针持有
    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // 预分配的 FFT 工作区
    private let fftSetup: FFTSetup
    private var hannWindow: [Float]
    private var frame: [Float]
    private var windowed: [Float]
    private var splitReal: [Float]
    private var splitImag: [Float]
    private var magnitudes: [Float]

    /// 上一帧的输出，做快起慢落的平滑。按频带数分开存：频谱柱和波形进度条
    /// 要的频带数不同，共用一份会互相清零
    private var smoothed: [Int: [Float]] = [:]

    #if DEBUG
    /// 自测用：IOProc 调 push 的次数（实时线程上自增，读方只做粗略观察）
    private(set) var pushCount = 0
    #endif

    init() {
        samples = [Float](repeating: 0, count: capacity)
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        let half = windowSize / 2
        hannWindow = [Float](repeating: 0, count: windowSize)
        vDSP_hann_window(&hannWindow, vDSP_Length(windowSize), Int32(vDSP_HANN_NORM))
        frame = [Float](repeating: 0, count: windowSize)
        windowed = [Float](repeating: 0, count: windowSize)
        splitReal = [Float](repeating: 0, count: half)
        splitImag = [Float](repeating: 0, count: half)
        magnitudes = [Float](repeating: 0, count: half)
        fftSetup = vDSP_create_fftsetup(vDSP_Length(log2(Float(windowSize))), FFTRadix(kFFTRadix2))!
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    /// 实时线程上调用：把一帧采样写进环形缓冲。永不阻塞、永不分配
    func push(_ input: UnsafePointer<Float>, count: Int) {
        guard count > 0, os_unfair_lock_trylock(lock) else { return }
        defer { os_unfair_lock_unlock(lock) }

        var source = input
        var remaining = min(count, capacity)
        samples.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            while remaining > 0 {
                let room = capacity - writeIndex
                let chunk = min(room, remaining)
                base.advanced(by: writeIndex).update(from: source, count: chunk)
                writeIndex = (writeIndex + chunk) % capacity
                source += chunk
                remaining -= chunk
            }
        }
        receivedCount = min(receivedCount + count, Int.max / 2)
        #if DEBUG
        pushCount &+= 1
        #endif
    }

    #if DEBUG
    /// 自测用：到目前为止收到了多少帧、多少采样（不加锁的粗略读数）
    var debugStatus: (pushCount: Int, receivedSamples: Int) {
        (pushCount, receivedCount)
    }
    #endif

    /// 取 `count` 个频带的当前能量（0…1）。`active` 为 false（没有在采集）时输出
    /// 衰减到 0
    func bands(count: Int, active: Bool) -> [Float] {
        let bandCount = max(count, 1)
        var output = smoothed[bandCount] ?? [Float](repeating: 0, count: bandCount)
        guard active, let frame = latestWindow() else {
            decay(&output)
            smoothed[bandCount] = output
            return output
        }

        // 加窗 → 打包成 N/2 个拆分复数（偶数位为实部、奇数位为虚部）→ 实数 FFT 就地进行 → 各 bin 的模
        vDSP_vmul(frame, 1, hannWindow, 1, &windowed, 1, vDSP_Length(windowSize))
        let log2n = vDSP_Length(log2(Float(windowSize)))
        windowed.withUnsafeBytes { raw in
            splitReal.withUnsafeMutableBufferPointer { realBuffer in
                splitImag.withUnsafeMutableBufferPointer { imagBuffer in
                    var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                    vDSP_ctoz(UnsafeRawPointer(raw.baseAddress!).assumingMemoryBound(to: DSPComplex.self),
                              2, &split, 1, vDSP_Length(windowSize / 2))
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(windowSize / 2))
                }
            }
        }

        // 频带按对数分布在 lowestBandHz…highestBandHz 之间；满幅正弦经过汉宁窗后的模约为 windowSize / 4
        let binCount = windowSize / 2
        let binHz = assumedSampleRate / Double(windowSize)
        let lowBin = max(1, Int(lowestBandHz / binHz))
        let highBin = min(binCount - 1, Int(highestBandHz / binHz))
        let ratio = Double(highBin + 1) / Double(lowBin)
        for band in 0..<bandCount {
            let fromBin = max(lowBin, min(highBin, Int((Double(lowBin) * pow(ratio, Double(band) / Double(bandCount))).rounded(.down))))
            let toBin = max(fromBin + 1, min(highBin + 1, Int((Double(lowBin) * pow(ratio, Double(band + 1) / Double(bandCount))).rounded(.down))))
            var sum: Float = 0
            for bin in fromBin..<toBin { sum += magnitudes[bin] }
            var level = sum / Float(toBin - fromBin)
            // 音乐能量随频率约每倍频程跌 4–5 dB，这里抬 3 dB/倍频程把中高频拉起来
            let centerHz = binHz * Double(fromBin + toBin) / 2
            level *= Float(pow(centerHz / 125.0, 0.5))
            // 模 → 相对满幅的分贝值，再压到 0…1
            let decibels = 20 * log10(max(Double(level) / Double(windowSize) * 4, 1e-7))
            let value = Float(max(0, min(1, (decibels + 64) / 46)))
            // 快起慢落
            output[band] = value > output[band] ? output[band] + (value - output[band]) * 0.55 : max(value, output[band] - 0.045)
        }
        smoothed[bandCount] = output
        return output
    }

    /// 在锁内拷出最新的一个窗口；还没攒够一个窗口、或读方拿不到锁时返回 nil
    private func latestWindow() -> [Float]? {
        guard os_unfair_lock_trylock(lock) else { return nil }
        defer { os_unfair_lock_unlock(lock) }
        guard receivedCount >= windowSize else { return nil }
        let start = (writeIndex - windowSize + capacity) % capacity
        samples.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            if start + windowSize <= capacity {
                frame.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: base.advanced(by: start), count: windowSize) }
            } else {
                let first = capacity - start
                frame.withUnsafeMutableBufferPointer { target in
                    target.baseAddress!.update(from: base.advanced(by: start), count: first)
                    target.baseAddress!.advanced(by: first).update(from: base, count: windowSize - first)
                }
            }
        }
        return frame
    }

    /// 不在采集时让各频带落回 0。全部归零后顺手把收到的采样数清掉——
    /// 下次开始采集时要重新攒满一个窗口才出数；这一步要拿锁，拿不到就跳过
    private func decay(_ output: inout [Float]) {
        for index in output.indices where output[index] > 0 {
            output[index] = max(0, output[index] - 0.08)
        }
        guard output.allSatisfy({ $0 == 0 }), os_unfair_lock_trylock(lock) else { return }
        receivedCount = 0
        os_unfair_lock_unlock(lock)
    }
}
