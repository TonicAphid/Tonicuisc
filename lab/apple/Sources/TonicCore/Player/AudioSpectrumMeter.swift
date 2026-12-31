import AVFoundation
import Accelerate
import CoreFoundation
import Foundation
import MediaToolbox
import os

/// 基于 `MTAudioProcessingTap` + `vDSP` 1024 点 FFT 的实时六频段音频频谱表。
///
/// 设计原则：
/// - 1024 点 FFT（44.1kHz 下约 43Hz/bin），避免 512 点低频只有 1 个 bin 导致抖动失真；
/// - 音频线程仅做准确分频与归一化，**不做多层慢速平滑**（消除双层平滑带来的「乌龟滞后感」），
///   所有视觉阻尼统一交给 `SongRow` 120Hz 渲染层一次性完成；
/// - 去掉会放大噪底的逐频段基线差分，改用真实对数响度映射 + 轻度邻频耦合，
///   中心两根主锚定底鼓与人声核心，让整体波形紧跟真实鼓点与旋律、绝不「瞎跳」。
final class AudioSpectrumMeter: @unchecked Sendable {
    typealias LevelsTuple = (Float, Float, Float, Float, Float, Float)

    private struct Levels {
        var b0: Float = 0
        var b1: Float = 0
        var b2: Float = 0
        var b3: Float = 0
        var b4: Float = 0
        var b5: Float = 0
        var updatedAt: Double = 0
        /// 最近一次被 UI 轮询读取的时间戳；超过 0.5 秒没人看（如播放页/锁屏/后台）直接跳过 FFT 省电降温
        var lastPolledAt: Double = 0
    }

    private static let fftSize = 1024
    private static let halfSize = fftSize / 2
    private static let log2n = vDSP_Length(10) // 2^10 = 1024

    /// 6 个按音乐核心频段划分的真实区间（Hz）
    private static let bandRanges: [(Float, Float)] = [
        (3_600, 9_500),  // 0: 外左 — 空气感 / 镲片
        (160, 420),      // 1: 内左 — 贝斯 / 低中厚实度
        (50, 160),       // 2: 中心左 — 底鼓主拍（最醒目）
        (420, 1_300),    // 3: 中心右 — 人声核心 / 主旋律（最醒目）
        (1_300, 3_600),  // 4: 内右 — 咬字 / 军鼓临场感
        (240, 680),      // 5: 外右 — 伴奏律动 / 暖色中频
    ]
    /// 对应 6 频段的频率倾斜补偿（dB）
    private static let bandTiltDB: [Float] = [12.0, 1.5, 0.0, 4.5, 8.0, 2.5]

    private let lock = OSAllocatedUnfairLock(initialState: Levels())

    // 预分配 FFT 资源（仅在 init/deinit 创建释放，音频渲染回调内零堆分配）
    private let fftSetup: FFTSetup?
    private let window: [Float]
    private var ringBuffer: [Float]
    private var windowed: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magnitudes: [Float]

    // 以下状态仅由 CoreAudio 单一音频渲染线程读写
    private var sampleRate: Float = 44_100
    private var isFloat: Bool = true
    private var isNonInterleaved: Bool = true
    private var channels: Int = 2
    /// 自动增益天花板（dB）：慢速追踪当前段落响度峰值
    private var agcCeilingDB: Float = -16
    /// 极轻量防毛刺滤波（仅滤掉单帧极端尖刺，不引入拖慢感）
    private var prev: [Float] = [0, 0, 0, 0, 0, 0]
    // 预分配分析暂存区（保证音频渲染回调零堆分配）
    private var dbsBuffer: [Float] = [-120, -120, -120, -120, -120, -120]
    private var rawBuffer: [Float] = [0, 0, 0, 0, 0, 0]
    private var outBuffer: [Float] = [0, 0, 0, 0, 0, 0]

    init() {
        fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))
        var hann = [Float](repeating: 0, count: Self.fftSize)
        vDSP_hann_window(&hann, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        window = hann
        ringBuffer = [Float](repeating: 0, count: Self.fftSize)
        windowed = [Float](repeating: 0, count: Self.fftSize)
        realPart = [Float](repeating: 0, count: Self.halfSize)
        imagPart = [Float](repeating: 0, count: Self.halfSize)
        magnitudes = [Float](repeating: 0, count: Self.halfSize)
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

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
            state.b4 = 0
            state.b5 = 0
            state.updatedAt = 0
        }
    }

    /// 返回最新六频段归一化电平，范围 `0...1`；
    /// 若当前音频流尚未产出数据（或超过 0.35 秒无更新）返回 `nil`。
    func currentLevels() -> LevelsTuple? {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { state in
            state.lastPolledAt = now
            guard state.updatedAt > 0, now - state.updatedAt <= 0.35 else {
                return nil
            }
            return (state.b0, state.b1, state.b2, state.b3, state.b4, state.b5)
        }
    }

    private func resetRenderState() {
        agcCeilingDB = -16
        for i in 0..<Self.fftSize {
            ringBuffer[i] = 0
        }
        for i in 0..<6 {
            prev[i] = 0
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
        meter.resetRenderState()
    }

    private static let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
        let meter = Unmanaged<AudioSpectrumMeter>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
        meter.resetRenderState()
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
        guard isFloat, let fftSetup else { return }
        // 按需计算：若最近 0.5 秒没有可见音柱视图读取频谱（例如在播放页/锁屏/后台），直接跳过 FFT
        let nowCheck = CFAbsoluteTimeGetCurrent()
        let isDemandActive = lock.withLock { state in
            state.lastPolledAt > 0 && nowCheck - state.lastPolledAt <= 0.5
        }
        guard isDemandActive else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard let first = buffers.first, let rawData = first.mData else { return }

        let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        guard totalFloats > 0 else { return }

        let stride = isNonInterleaved ? 1 : channels
        let count = min(frameCount, totalFloats / max(stride, 1))
        guard count > 0 else { return }

        let samples = rawData.assumingMemoryBound(to: Float.self)
        let rightSamples: UnsafeMutablePointer<Float>? = (isNonInterleaved && buffers.count > 1)
            ? buffers[1].mData?.assumingMemoryBound(to: Float.self)
            : nil

        // 滑入定长 1024 采样窗口
        let n = Self.fftSize
        if count >= n {
            let offset = count - n
            for i in 0..<n {
                let idx = offset + i
                if let rightSamples {
                    ringBuffer[i] = 0.5 * (samples[idx] + rightSamples[idx])
                } else if stride > 1 && idx * stride + 1 < totalFloats {
                    ringBuffer[i] = 0.5 * (samples[idx * stride] + samples[idx * stride + 1])
                } else {
                    ringBuffer[i] = samples[idx * stride]
                }
            }
        } else {
            let keep = n - count
            for i in 0..<keep {
                ringBuffer[i] = ringBuffer[i + count]
            }
            for i in 0..<count {
                if let rightSamples {
                    ringBuffer[keep + i] = 0.5 * (samples[i] + rightSamples[i])
                } else if stride > 1 && i * stride + 1 < totalFloats {
                    ringBuffer[keep + i] = 0.5 * (samples[i * stride] + samples[i * stride + 1])
                } else {
                    ringBuffer[keep + i] = samples[i * stride]
                }
            }
        }

        // Hann 加窗 + Real FFT
        vDSP_vmul(ringBuffer, 1, window, 1, &windowed, 1, vDSP_Length(n))

        let half = Self.halfSize
        realPart.withUnsafeMutableBufferPointer { realBuf in
            imagPart.withUnsafeMutableBufferPointer { imagBuf in
                guard let realBase = realBuf.baseAddress, let imagBase = imagBuf.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)

                windowed.withUnsafeBufferPointer { winBuf in
                    guard let winBase = winBuf.baseAddress else { return }
                    winBase.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }

                vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }

        // 按实际采样率提取 6 个音乐频段的真实 RMS 能量（dB）
        let sr = max(sampleRate, 8_000)
        let normScale = 1.0 / Float(n * 2)
        let normScaleSq = normScale * normScale

        var framePeakDB: Float = -120

        for idx in 0..<6 {
            let (lowHz, highHz) = Self.bandRanges[idx]
            let startBin = min(max(Int(floorf(lowHz * Float(n) / sr)), 1), half - 1)
            let endBin = min(max(Int(ceilf(highHz * Float(n) / sr)), startBin + 1), half)

            var sumPower: Float = 0
            var binCount = 0
            for b in startBin..<endBin {
                sumPower += magnitudes[b] * normScaleSq
                binCount += 1
            }
            let rms = sqrtf(max(binCount > 0 ? (sumPower / Float(binCount)) : 0, 0))
            let db = 20.0 * log10f(max(rms, 1e-6)) + Self.bandTiltDB[idx]
            dbsBuffer[idx] = db
            if db > framePeakDB { framePeakDB = db }
        }

        // 自动增益（AGC）：真静音不抬底噪，强拍快速抬顶
        if framePeakDB > -60.0 {
            let targetCeil = min(max(framePeakDB + 1.0, -44.0), -2.0)
            let agcRate: Float = targetCeil > agcCeilingDB ? 0.25 : 0.025
            agcCeilingDB += (targetCeil - agcCeilingDB) * agcRate
        }

        let ceilDB = agcCeilingDB
        let floorDB = ceilDB - 18.0

        // 真实对数响度映射（不做逐频段噪声差分，杜绝「瞎跳」）
        for i in 0..<6 {
            rawBuffer[i] = Self.mapRelative(dbsBuffer[i], floorDB: floorDB, ceilDB: ceilDB)
        }

        // 轻度邻频耦合 + 极速包络（保留瞬态脆感，把视觉平滑全交给 120Hz UI 层）
        for i in 0..<6 {
            let left = i > 0 ? rawBuffer[i - 1] : rawBuffer[i]
            let right = i < 5 ? rawBuffer[i + 1] : rawBuffer[i]
            let coupled = 0.78 * rawBuffer[i] + 0.11 * left + 0.11 * right
            let coeff: Float = coupled > prev[i] ? 0.88 : 0.56
            let next = prev[i] + (coupled - prev[i]) * coeff
            prev[i] = next
            outBuffer[i] = next
        }

        let o0 = outBuffer[0]
        let o1 = outBuffer[1]
        let o2 = outBuffer[2]
        let o3 = outBuffer[3]
        let o4 = outBuffer[4]
        let o5 = outBuffer[5]
        let now = CFAbsoluteTimeGetCurrent()
        lock.withLock { state in
            state.b0 = o0
            state.b1 = o1
            state.b2 = o2
            state.b3 = o3
            state.b4 = o4
            state.b5 = o5
            state.updatedAt = now
        }
    }

    private static func mapRelative(_ db: Float, floorDB: Float, ceilDB: Float) -> Float {
        guard db > -60.0 else { return 0 }
        let linear = min(max((db - floorDB) / max(ceilDB - floorDB, 6.0), 0), 1)
        return powf(linear, 1.45)
    }
}
