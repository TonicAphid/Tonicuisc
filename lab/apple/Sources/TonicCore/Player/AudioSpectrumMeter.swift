import AVFoundation
import Accelerate
import CoreFoundation
import Foundation
import MediaToolbox
import os

/// 基于 `MTAudioProcessingTap` + `vDSP` 512 点 FFT 的实时六频段音频频谱表。
///
/// 相比旧版一阶分频，FFT 把各频段能量彻底切干净、消除串音；
/// 配合紧动态窗口、瞬态增量增强与慢速基线回落，让响度高的歌也不再齐刷刷顶满，
/// 呈现出近似系统控制中心波形的高反差、轻盈灵动质感。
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
    }

    private static let fftSize = 512
    private static let halfSize = fftSize / 2
    private static let log2n = vDSP_Length(9) // 2^9 = 512
    /// 六频段（Hz）：超低音、低中频、核心中频、人声临场、中高频、高频空气感
    private static let bandEdgesHz: [Float] = [40, 150, 420, 1_100, 2_600, 5_500, 14_000]
    /// 频率倾斜补偿（dB）：抵消自然音乐频谱的高频滚降
    private static let bandTiltDB: [Float] = [0.0, 2.0, 5.0, 8.0, 11.0, 14.0]

    private let lock = OSAllocatedUnfairLock(initialState: Levels())

    // 预分配 FFT 资源（仅在 init/deinit 创建释放，音频渲染回调内零堆分配）
    private let fftSetup: FFTSetup?
    private let window: [Float]
    private var ringBuffer: [Float]
    private var windowed: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magnitudes: [Float]

    // 以下状态仅由 CoreAudio 单一音频渲染线程（prepare / unprepare / process）读写
    private var sampleRate: Float = 44_100
    private var isFloat: Bool = true
    private var isNonInterleaved: Bool = true
    private var channels: Int = 2
    /// 自动增益跟踪器（dB）：慢速追踪当前段落响度峰值
    private var agcCeilingDB: Float = -16
    /// 每频段慢速基线（用于提取瞬态鼓点/音节反差，避免高响度段落粘在高位）
    private var bandBaseline: [Float] = [0, 0, 0, 0, 0, 0]
    private var smooth: [Float] = [0, 0, 0, 0, 0, 0]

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
            bandBaseline[i] = 0
            smooth[i] = 0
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

        // 把最新单声道 PCM 滑入定长 512 采样窗口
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

        // 按实际采样率把 FFT bin 映射到 6 个互不重叠的频段
        let sr = max(sampleRate, 8_000)
        let normScale = 1.0 / Float(n * 2) // 匹配 vDSP_fft_zrip + vDSP_HANN_NORM 的幅度归一化
        let normScaleSq = normScale * normScale

        var bandDB = (Float(-120), Float(-120), Float(-120), Float(-120), Float(-120), Float(-120))
        var framePeakDB: Float = -120

        @inline(__always)
        func computeBandDB(_ index: Int) -> Float {
            let lowHz = Self.bandEdgesHz[index]
            let highHz = Self.bandEdgesHz[index + 1]
            let startBin = min(max(Int(floorf(lowHz * Float(n) / sr)), 1), half - 1)
            let endBin = min(max(Int(ceilf(highHz * Float(n) / sr)), startBin + 1), half)

            var sumPower: Float = 0
            var maxPower: Float = 0
            var binCount = 0
            for b in startBin..<endBin {
                let p = magnitudes[b] * normScaleSq
                sumPower += p
                if p > maxPower { maxPower = p }
                binCount += 1
            }
            let meanPower = binCount > 0 ? (sumPower / Float(binCount)) : 0
            // RMS 与峰值混合：既保留音段厚度，又让瞬态鼓点/人声泛音明显跳出
            let energy = 0.55 * sqrtf(max(meanPower, 0)) + 0.45 * sqrtf(max(maxPower, 0))
            let db = 20.0 * log10f(max(energy, 1e-6)) + Self.bandTiltDB[index]
            if db > framePeakDB { framePeakDB = db }
            return db
        }

        bandDB.0 = computeBandDB(0)
        bandDB.1 = computeBandDB(1)
        bandDB.2 = computeBandDB(2)
        bandDB.3 = computeBandDB(3)
        bandDB.4 = computeBandDB(4)
        bandDB.5 = computeBandDB(5)

        // 自动增益（AGC）：真静音不拉高底噪；响度大的歌快速抬顶防撞墙
        if framePeakDB > -62.0 {
            let targetCeil = min(max(framePeakDB + 0.8, -46.0), -2.0)
            let agcRate: Float = targetCeil > agcCeilingDB ? 0.22 : 0.025
            agcCeilingDB += (targetCeil - agcCeilingDB) * agcRate
        }

        // 紧动态窗口（15.5dB）+ 1.85 幂律对比曲线：拉开波峰与波谷落差
        let ceilDB = agcCeilingDB
        let floorDB = ceilDB - 15.5

        @inline(__always)
        func processBand(_ index: Int, db: Float) -> Float {
            let raw = Self.mapRelative(db, floorDB: floorDB, ceilDB: ceilDB)
            let base = bandBaseline[index]
            let baseRate: Float = raw > base ? 0.04 : 0.07
            let nextBase = base + (raw - base) * baseRate
            bandBaseline[index] = nextBase

            // 瞬态增量增强：压低持续高能量墙面（0.70），放大鼓点/音节瞬间跳变（+0.90 delta）
            let delta = max(raw - nextBase, 0)
            let target = min(max(raw * 0.70 + delta * 0.90, 0), 1)
            let coeff: Float = target > smooth[index] ? 0.58 : 0.28
            let next = smooth[index] + (target - smooth[index]) * coeff
            smooth[index] = next
            return next
        }

        let o0 = processBand(0, db: bandDB.0)
        let o1 = processBand(1, db: bandDB.1)
        let o2 = processBand(2, db: bandDB.2)
        let o3 = processBand(3, db: bandDB.3)
        let o4 = processBand(4, db: bandDB.4)
        let o5 = processBand(5, db: bandDB.5)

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
        guard db > -62.0 else { return 0 }
        let linear = min(max((db - floorDB) / max(ceilDB - floorDB, 6.0), 0), 1)
        return powf(linear, 1.85)
    }
}
