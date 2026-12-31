import AVFoundation
import CoreFoundation
import Foundation
import MediaToolbox
import os

/// 基于 `MTAudioProcessingTap` 的实时三频段音频能量表（低音 / 中频人声 / 高频）。
///
/// 在 CoreAudio 渲染回调里直接对解码后的 PCM 做零分配一阶分频 + RMS 检测，
/// 驱动列表中当前播放曲目的三根动态音柱，真实跟随歌曲鼓点、人声与高音起伏（安静段自动落下）。
final class AudioSpectrumMeter: @unchecked Sendable {
    private struct Levels {
        var low: Float = 0
        var mid: Float = 0
        var high: Float = 0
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
    private var smoothLow: Float = 0
    private var smoothMid: Float = 0
    private var smoothHigh: Float = 0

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
            state.low = 0
            state.mid = 0
            state.high = 0
            state.updatedAt = 0
        }
    }

    /// 返回最新三频段归一化电平 `(low, mid, high)`，范围 `0...1`；
    /// 若当前音频流尚未产出数据（或超过 0.35 秒无更新）返回 `nil`。
    func currentLevels() -> (Float, Float, Float)? {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { state in
            guard state.updatedAt > 0, now - state.updatedAt <= 0.35 else {
                return nil
            }
            return (state.low, state.mid, state.high)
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

        var unmanagedTap: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &unmanagedTap
        )
        guard status == noErr, let tap = unmanagedTap?.takeRetainedValue() else {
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
        meter.smoothLow = 0
        meter.smoothMid = 0
        meter.smoothHigh = 0
    }

    private static let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
        let meter = Unmanaged<AudioSpectrumMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        meter.lp1 = 0
        meter.lp2 = 0
        meter.smoothLow = 0
        meter.smoothMid = 0
        meter.smoothHigh = 0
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
        // 三频段分频点：低音 < 260Hz（鼓点/贝斯），中频 260~2200Hz（人声/主旋律），高频 > 2200Hz（镲片/泛音）
        let aLow = 1.0 - expf(-2.0 * Float.pi * 260.0 / sr)
        let aMid = 1.0 - expf(-2.0 * Float.pi * 2200.0 / sr)

        var y1 = lp1
        var y2 = lp2
        var sumLow: Float = 0
        var sumMid: Float = 0
        var sumHigh: Float = 0

        for i in 0..<count {
            let x: Float
            if let rightSamples {
                x = 0.5 * (samples[i] + rightSamples[i])
            } else if stride > 1 && i * stride + 1 < totalFloats {
                x = 0.5 * (samples[i * stride] + samples[i * stride + 1])
            } else {
                x = samples[i * stride]
            }

            y1 += aLow * (x - y1)
            y2 += aMid * (x - y2)

            let low = y1
            let mid = y2 - y1
            let high = x - y2

            sumLow += low * low
            sumMid += mid * mid
            sumHigh += high * high
        }

        lp1 = y1
        lp2 = y2

        let invN = 1.0 / Float(count)
        let rmsLow = sqrtf(sumLow * invN)
        let rmsMid = sqrtf(sumMid * invN)
        let rmsHigh = sqrtf(sumHigh * invN)

        let rawLow = Self.normalizeDB(rmsLow, floorDB: -44, ceilDB: -6)
        let rawMid = Self.normalizeDB(rmsMid, floorDB: -46, ceilDB: -8)
        let rawHigh = Self.normalizeDB(rmsHigh, floorDB: -54, ceilDB: -14)

        // 快起慢落包络：鼓点和重音瞬间顶起，尾音顺滑回落不抖动
        smoothLow = Self.envelope(current: smoothLow, target: rawLow)
        smoothMid = Self.envelope(current: smoothMid, target: rawMid)
        smoothHigh = Self.envelope(current: smoothHigh, target: rawHigh)

        let now = CFAbsoluteTimeGetCurrent()
        let outLow = smoothLow
        let outMid = smoothMid
        let outHigh = smoothHigh
        lock.withLock { state in
            state.low = outLow
            state.mid = outMid
            state.high = outHigh
            state.updatedAt = now
        }
    }

    private static func normalizeDB(_ rms: Float, floorDB: Float, ceilDB: Float) -> Float {
        let db = 20.0 * log10f(max(rms, 1e-6))
        let norm = (db - floorDB) / max(ceilDB - floorDB, 1.0)
        return min(max(norm, 0), 1)
    }

    private static func envelope(current: Float, target: Float) -> Float {
        let coeff: Float = target > current ? 0.55 : 0.22
        return current + (target - current) * coeff
    }
}
