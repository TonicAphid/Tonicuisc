import AVFoundation
import CoreFoundation
import Foundation
import MediaToolbox
import os

/// 基于 `MTAudioProcessingTap` 的实时四频段音频能量表（低音 / 中低频 / 人声中高频 / 高频）。
///
/// 在 CoreAudio 渲染回调里直接对解码后的 PCM 做零分配一阶分频 + RMS 检测，
/// 配合非线性动态压缩曲线，让平时段落保持中低起伏、仅在鼓点与强拍瞬间冲顶，绝不常年顶满。
final class AudioSpectrumMeter: @unchecked Sendable {
    private struct Levels {
        var b0: Float = 0
        var b1: Float = 0
        var b2: Float = 0
        var b3: Float = 0
        var updatedAt: Double = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: Levels())

    // 以下状态仅由 CoreAudio 单一音频渲染线程（prepare / unprepare / process）读写
    private var sampleRate: Float = 44_100
    private var isFloat: Bool = true
    private var isNonInterleaved: Bool = true
    private var channels: Int = 2
    private var lp1: Float = 0
    private var lp2: Float = 0
    private var lp3: Float = 0
    /// 自动增益跟踪器（dB）：慢速追踪当前段落响度峰值，轻声前奏自动抬敏、副歌高潮自动抬顶不顶满。
    private var agcCeilingDB: Float = -14
    private var smooth0: Float = 0
    private var smooth1: Float = 0
    private var smooth2: Float = 0
    private var smooth3: Float = 0

    /// 把实时音频分析 Tap 挂到 `AVPlayerItem` 的音轨上（异步加载音轨，不阻塞起播）。
    @MainActor
    func attach(to item: AVPlayerItem, isCurrentItem: @escaping @MainActor () -> Bool) {
        reset()
        Task { [weak self, weak item] in
            guard let self, let item else { return }
            guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio),
                  let track = tracks.first else {
                return
            }
            guard !Task.isCancelled, isCurrentItem() else { return }
            guard let tap = self.createTap() else { return }

            let params = AVMutableAudioMixInputParameters(track: track)
            params.audioTapProcessor = tap
            let mix = AVMutableAudioMix()
            mix.inputParameters = [params]
            item.audioMix = mix
        }
    }

    /// 切歌 / 停止时清零残留电平。
    func reset() {
        lock.withLock { state in
            state.b0 = 0
            state.b1 = 0
            state.b2 = 0
            state.b3 = 0
            state.updatedAt = 0
        }
    }

    /// 返回最新四频段归一化电平 `(bass, lowMid, highMid, treble)`，范围 `0...1`；
    /// 若当前音频流尚未产出数据（或超过 0.35 秒无更新）返回 `nil`。
    func currentLevels() -> (Float, Float, Float, Float)? {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { state in
            guard state.updatedAt > 0, now - state.updatedAt <= 0.35 else {
                return nil
            }
            return (state.b0, state.b1, state.b2, state.b3)
        }
    }

    // MARK: - MTAudioProcessingTap

    private func createTap() -> MTAudioProcessingTap? {
        let retainedSelf = Unmanaged.passRetained(self).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retainedSelf,
            init: Self.tapInit,
            finalize: Self.tapFinalize,
            prepare: Self.tapPrepare,
            unprepare: Self.tapUnprepare,
            process: Self.tapProcess
        )

        var tapOut: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        guard status == noErr, let tap = tapOut else {
            Unmanaged<AudioSpectrumMeter>.fromOpaque(retainedSelf).release()
            return nil
        }
        return tap
    }

    private static let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
        tapStorageOut.pointee = clientInfo
    }

    private static let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
        let storage = MTAudioProcessingTapGetStorage(tap)
        Unmanaged<AudioSpectrumMeter>.fromOpaque(storage).release()
    }

    private static let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, processingFormat in
        let meter = Unmanaged<AudioSpectrumMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        let asbd = processingFormat.pointee
        meter.sampleRate = asbd.mSampleRate > 0 ? Float(asbd.mSampleRate) : 44_100
        meter.isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        meter.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        meter.channels = max(Int(asbd.mChannelsPerFrame), 1)
        meter.lp1 = 0
        meter.lp2 = 0
        meter.lp3 = 0
        meter.agcCeilingDB = -14
        meter.smooth0 = 0
        meter.smooth1 = 0
        meter.smooth2 = 0
        meter.smooth3 = 0
    }

    private static let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
        let meter = Unmanaged<AudioSpectrumMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        meter.lp1 = 0
        meter.lp2 = 0
        meter.lp3 = 0
        meter.agcCeilingDB = -14
        meter.smooth0 = 0
        meter.smooth1 = 0
        meter.smooth2 = 0
        meter.smooth3 = 0
    }

    private static let tapProcess: MTAudioProcessingTapProcessCallback = {
        tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
        var timeRange = CMTimeRange.zero
        let status = MTAudioProcessingTapGetSourceAudio(
            tap,
            numberFrames,
            bufferListInOut,
            flagsOut,
            &timeRange,
            numberFramesOut
        )
        guard status == noErr else { return }

        let frames = Int(numberFramesOut.pointee)
        guard frames > 0 else { return }

        let meter = Unmanaged<AudioSpectrumMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        meter.analyze(bufferList: bufferListInOut, frameCount: frames)
    }

    private func analyze(bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard isFloat else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard let first = buffers.first, let rawData = first.mData else { return }

        let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        guard totalFloats > 0 else { return }

        let stride = isNonInterleaved ? 1 : channels
        let count = min(frameCount, totalFloats / max(stride, 1))
        guard count > 0 else { return }

        let samples = rawData.assumingMemoryBound(to: Float.self)
        // 若为双声道非交错格式，顺带把右声道混成单声道，避免单侧乐器漏检
        let rightSamples: UnsafeMutablePointer<Float>? = (isNonInterleaved && buffers.count > 1)
            ? buffers[1].mData?.assumingMemoryBound(to: Float.self)
            : nil

        let sr = max(sampleRate, 8_000)
        // 四频段分频点：低音 < 180Hz（底鼓/贝斯），中低 180~750Hz（节奏/厚实度），
        // 中高 750~2800Hz（人声/主旋律），高频 > 2800Hz（镲片/气声泛音）
        let a1 = 1.0 - expf(-2.0 * Float.pi * 180.0 / sr)
        let a2 = 1.0 - expf(-2.0 * Float.pi * 750.0 / sr)
        let a3 = 1.0 - expf(-2.0 * Float.pi * 2800.0 / sr)

        var y1 = lp1
        var y2 = lp2
        var y3 = lp3
        var sum0: Float = 0
        var sum1: Float = 0
        var sum2: Float = 0
        var sum3: Float = 0

        for i in 0..<count {
            let x: Float
            if let rightSamples {
                x = 0.5 * (samples[i] + rightSamples[i])
            } else if stride > 1 && i * stride + 1 < totalFloats {
                x = 0.5 * (samples[i * stride] + samples[i * stride + 1])
            } else {
                x = samples[i * stride]
            }

            y1 += a1 * (x - y1)
            y2 += a2 * (x - y2)
            y3 += a3 * (x - y3)

            let band0 = y1
            let band1 = y2 - y1
            let band2 = y3 - y2
            let band3 = x - y3

            sum0 += band0 * band0
            sum1 += band1 * band1
            sum2 += band2 * band2
            sum3 += band3 * band3
        }

        lp1 = y1
        lp2 = y2
        lp3 = y3

        let invN = 1.0 / Float(count)
        let db0 = 20.0 * log10f(max(sqrtf(sum0 * invN), 1e-6))
        let db1 = 20.0 * log10f(max(sqrtf(sum1 * invN), 1e-6))
        let db2 = 20.0 * log10f(max(sqrtf(sum2 * invN), 1e-6))
        // 高频天然能量偏低，补偿 +7dB 让四根柱子视觉平衡
        let db3 = 20.0 * log10f(max(sqrtf(sum3 * invN), 1e-6)) + 7.0

        let framePeakDB = max(max(db0, db1), max(db2, db3))
        // 自动增益（AGC）：
        // - 真静音（< -58dB）不拉高底噪，让音柱自然落成点；
        // - 轻声段落（如 -40dB 钢琴/轻唱）慢速下调天花板，保证仍有细腻波动；
        // - 副歌强拍（如 -6dB）快速上调天花板，避免顶满撞墙。
        if framePeakDB > -58.0 {
            let targetCeil = min(max(framePeakDB + 1.5, -42.0), -3.0)
            let agcRate: Float = targetCeil > agcCeilingDB ? 0.16 : 0.018
            agcCeilingDB += (targetCeil - agcCeilingDB) * agcRate
        }

        // 相对当前段落天花板保留 22dB 活态窗口，叠加 1.35 轻幂律增强拍点层次
        let ceilDB = agcCeilingDB
        let floorDB = ceilDB - 22.0
        let raw0 = Self.mapRelative(db0, floorDB: floorDB, ceilDB: ceilDB)
        let raw1 = Self.mapRelative(db1, floorDB: floorDB - 1.0, ceilDB: ceilDB - 0.5)
        let raw2 = Self.mapRelative(db2, floorDB: floorDB - 1.5, ceilDB: ceilDB - 1.0)
        let raw3 = Self.mapRelative(db3, floorDB: floorDB - 2.0, ceilDB: ceilDB - 1.5)

        smooth0 = Self.envelope(current: smooth0, target: raw0)
        smooth1 = Self.envelope(current: smooth1, target: raw1)
        smooth2 = Self.envelope(current: smooth2, target: raw2)
        smooth3 = Self.envelope(current: smooth3, target: raw3)

        let now = CFAbsoluteTimeGetCurrent()
        let o0 = smooth0
        let o1 = smooth1
        let o2 = smooth2
        let o3 = smooth3
        lock.withLock { state in
            state.b0 = o0
            state.b1 = o1
            state.b2 = o2
            state.b3 = o3
            state.updatedAt = now
        }
    }

    private static func mapRelative(_ db: Float, floorDB: Float, ceilDB: Float) -> Float {
        guard db > -58.0 else { return 0 }
        let linear = min(max((db - floorDB) / max(ceilDB - floorDB, 6.0), 0), 1)
        return powf(linear, 1.35)
    }

    private static func envelope(current: Float, target: Float) -> Float {
        // 顺滑跟拍：快起不突兀、回落丝滑不抽搐
        let coeff: Float = target > current ? 0.42 : 0.24
        return current + (target - current) * coeff
    }
}
