import Accelerate
import AVFoundation
import Foundation

/// 切分出的语音活动片段及其声学音量指标
struct VoiceSpeechSegment: Equatable {
    let startTime: TimeInterval
    let endTime: TimeInterval
    let rawRMSDB: Float
    let enhancedRMSDB: Float
    let appliedBoostDB: Float
    let isSoftVoice: Bool
}

/// 连续全篇识别长窗口（在能量谷底切分并带重叠边界）
struct VoiceTimeWindow: Equatable {
    let startTime: TimeInterval
    let endTime: TimeInterval
}

/// 增强处理结果摘要
struct VoiceEnhancementReport {
    let duration: TimeInterval
    let noiseFloorDB: Float
    let raw16k: [Float]
    let enhanced16k: [Float]
    let asr16k: [Float]
    let segments: [VoiceSpeechSegment]
}

/// 声学增强参数表
struct VoiceDSPParameters {
    let highPassHz: Double
    let presenceFreqHz: Double
    let presenceGainDB: Double
    let presenceQ: Double
    let targetRMSDB: Float
    let maxBoostDB: Float
    let noiseGateMarginDB: Float

    static func make(
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        extraHighSensitivity: Bool = false
    ) -> VoiceDSPParameters {
        let baseBoost = sensitivity.maxBoostDB
        let extraBoost: Float = extraHighSensitivity ? 5.0 : 0.0
        let extraPresence: Double = extraHighSensitivity ? 2.0 : 0.0
        let extraMargin: Float = extraHighSensitivity ? -1.0 : 0.0

        switch preset {
        case .handheldSoftVoice:
            return VoiceDSPParameters(
                highPassHz: 110.0,
                presenceFreqHz: 2400.0,
                presenceGainDB: 4.5 + extraPresence,
                presenceQ: 0.9,
                targetRMSDB: -15.0,
                maxBoostDB: min(29.0, baseBoost + extraBoost),
                noiseGateMarginDB: max(1.8, 3.2 + extraMargin)
            )
        case .tabletopFarField:
            return VoiceDSPParameters(
                highPassHz: 85.0,
                presenceFreqHz: 2500.0,
                presenceGainDB: 5.0 + extraPresence,
                presenceQ: 0.85,
                targetRMSDB: -14.5,
                maxBoostDB: min(30.0, baseBoost + 2.0 + extraBoost),
                noiseGateMarginDB: max(1.8, 3.0 + extraMargin)
            )
        case .balancedStandard:
            return VoiceDSPParameters(
                highPassHz: 80.0,
                presenceFreqHz: 2200.0,
                presenceGainDB: 2.0 + extraPresence,
                presenceQ: 1.0,
                targetRMSDB: -17.0,
                maxBoostDB: min(20.0, baseBoost * 0.65 + extraBoost),
                noiseGateMarginDB: max(2.2, 4.0 + extraMargin)
            )
        }
    }
}

enum VoiceAudioEnhancerError: LocalizedError {
    case unreadableAudio
    case emptyAudio
    case converterInitFailed
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unreadableAudio: return "无法读取音频文件，请确认文件未损坏且受 iOS 支持。"
        case .emptyAudio: return "录音内容为空或时长过短。"
        case .converterInitFailed: return "音频格式重采样初始化失败。"
        case .writeFailed: return "写入增强音频文件失败。"
        }
    }
}

/// 面向「手持近中场 + 弱声/气声领导」的双通声学前级处理器（纯 Accelerate/vDSP，零网络）
enum VoiceAudioEnhancer {

    // MARK: - Streaming Real-Time Processor

    /// 录音期间实时估计原声/增强后电平及即时提亮输出，用于实时双轨波形与前景字幕预览
    final class StreamingProcessor {
        private var params: VoiceDSPParameters
        private let sampleRate: Double
        private var biquad: vDSP.Biquad<Float>?
        private var smoothedNoiseDB: Float = -52.0
        private var currentGainDB: Float = 0.0

        init(sampleRate: Double, preset: VoiceCapturePreset, sensitivity: VoiceSensitivityLevel) {
            self.sampleRate = max(8000.0, sampleRate)
            self.params = VoiceDSPParameters.make(preset: preset, sensitivity: sensitivity)
            self.biquad = VoiceAudioEnhancer.makeVoiceBiquad(sampleRate: self.sampleRate, params: self.params)
        }

        func updateConfig(preset: VoiceCapturePreset, sensitivity: VoiceSensitivityLevel) {
            self.params = VoiceDSPParameters.make(preset: preset, sensitivity: sensitivity)
            self.biquad = VoiceAudioEnhancer.makeVoiceBiquad(sampleRate: self.sampleRate, params: self.params)
        }

        func process(samples: [Float]) -> (enhanced: [Float], rawDB: Float, enhancedDB: Float, boostDB: Float) {
            guard !samples.isEmpty else { return ([], -60, -60, 0) }
            let rawDB = VoiceAudioEnhancer.rmsDB(samples)

            var filtered = samples
            if var filter = biquad {
                filtered = filter.apply(input: samples)
                biquad = filter
            }

            let postFilterDB = VoiceAudioEnhancer.rmsDB(filtered)

            // 缓慢自适应更新底噪估计（向下快速跟随安静帧，向上缓慢抬升）
            if postFilterDB < smoothedNoiseDB {
                smoothedNoiseDB = smoothedNoiseDB * 0.85 + postFilterDB * 0.15
            } else if postFilterDB < smoothedNoiseDB + 5.0 {
                smoothedNoiseDB = smoothedNoiseDB * 0.985 + postFilterDB * 0.015
            }
            smoothedNoiseDB = min(max(smoothedNoiseDB, -64.0), -30.0)

            let snr = postFilterDB - smoothedNoiseDB
            let targetGainDB: Float
            if snr >= params.noiseGateMarginDB {
                targetGainDB = min(max(params.targetRMSDB - postFilterDB, 0.0), params.maxBoostDB)
            } else if snr > 0.5 {
                let ratio = snr / params.noiseGateMarginDB
                let softCap = params.maxBoostDB * 0.45 * ratio
                targetGainDB = min(max(params.targetRMSDB - postFilterDB, 0.0), softCap)
            } else {
                targetGainDB = 0.0
            }

            let alpha: Float = targetGainDB > currentGainDB ? 0.45 : 0.12
            currentGainDB = currentGainDB + alpha * (targetGainDB - currentGainDB)

            let linearGain = powf(10.0, currentGainDB / 20.0)
            var output = [Float](repeating: 0.0, count: filtered.count)
            var gainScalar = linearGain
            vDSP_vsmul(filtered, 1, &gainScalar, &output, 1, vDSP_Length(filtered.count))
            VoiceAudioEnhancer.applySoftLimiter(&output)

            let enhancedDB = VoiceAudioEnhancer.rmsDB(output)
            return (output, rawDB, enhancedDB, currentGainDB)
        }
    }

    // MARK: - Full Two-Pass Offline Processing

    /// 读取任意本地音频，生成 44.1kHz 规范化 raw.m4a（若需要）与弱声增强 enhanced.m4a，并返回 16kHz 分析信号与分段
    static func processAndEnhanceFile(
        sourceURL: URL,
        rawM4AOutputURL: URL?,
        enhancedM4AOutputURL: URL,
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        extraHighSensitivity: Bool = false
    ) throws -> VoiceEnhancementReport {
        // 1. 以 44.1kHz 读取用于人类高保真回放（保留辅音高频细节）
        let playbackRate: Double = 44100.0
        // 16kHz 通道供端点检测、声纹聚簇与端侧 Speech 识别（抗混叠重采样，防止高频噪声折返）
        let analysisRate: Double = 16000.0
        let params = VoiceDSPParameters.make(
            preset: preset,
            sensitivity: sensitivity,
            extraHighSensitivity: extraHighSensitivity
        )

        // 44.1kHz 的整段缓冲区每分钟录音约 10 MB，只在生成回放文件时需要。
        // 放进独立作用域，写完文件就释放，不与后面 16kHz 分析阶段同时占用内存；
        // 16kHz 降采样也在这里用同一份数据完成，结果与原来逐样本相同
        let raw16k: [Float]
        let duration: Double
        do {
            let raw44k = try loadMonoPCM(from: sourceURL, targetSampleRate: playbackRate)
            guard !raw44k.isEmpty else {
                throw VoiceAudioEnhancerError.emptyAudio
            }

            if let rawM4AOutputURL {
                try writeM4A(samples: raw44k, sampleRate: playbackRate, to: rawM4AOutputURL)
            }

            duration = Double(raw44k.count) / playbackRate
            raw16k = resampleMonoPCM(raw44k, from: playbackRate, to: analysisRate)

            // 2. 双遍离线增强生成 enhanced.m4a
            let enhanced44k = enhanceTwoPass(samples: raw44k, sampleRate: playbackRate, params: params).output
            try writeM4A(samples: enhanced44k, sampleRate: playbackRate, to: enhancedM4AOutputURL)
        }

        let enhancedResult16k = enhanceTwoPass(samples: raw16k, sampleRate: analysisRate, params: params)
        let asr16k = prepareASRFriendly16k(
            raw16k: raw16k,
            noiseFloorDB: enhancedResult16k.noiseFloorDB
        )

        let segments = detectSpeechSegments(
            raw16k: raw16k,
            enhanced16k: enhancedResult16k.output,
            sampleRate: analysisRate,
            noiseFloorDB: enhancedResult16k.noiseFloorDB,
            marginDB: params.noiseGateMarginDB
        )

        return VoiceEnhancementReport(
            duration: duration,
            noiseFloorDB: enhancedResult16k.noiseFloorDB,
            raw16k: raw16k,
            enhanced16k: enhancedResult16k.output,
            asr16k: asr16k,
            segments: segments
        )
    }

    /// 为语音识别准备低失真 16kHz 连续音轨（按 2.5s 局部窗口平滑均衡响度，避免近场一句响就把整段远场小声压住）
    static func prepareASRFriendly16k(raw16k: [Float], noiseFloorDB: Float) -> [Float] {
        guard !raw16k.isEmpty else { return [] }
        let sampleRate: Double = 16000.0
        let cleaned = applyHighPassOnly(raw16k, sampleRate: sampleRate, cutoffHz: 80.0)

        let hopSize = 160 // 10ms
        let frameSize = 320 // 20ms
        let frameCount = max(1, cleaned.count / hopSize)
        var frameDBs = [Float](repeating: -80.0, count: frameCount)
        for f in 0..<frameCount {
            let start = f * hopSize
            let end = min(cleaned.count, start + frameSize)
            frameDBs[f] = rmsDBSlice(cleaned, start: start, end: end)
        }

        // 对每帧在前后 ±1.25s（2.5s 窗口）内统计局部活跃人声能量，独立决定温和抬升量
        let targetRMS: Float = -17.5
        let radiusFrames = 125
        var blockGainDBs = [Float](repeating: 0.0, count: frameCount)
        for f in 0..<frameCount {
            let lo = max(0, f - radiusFrames)
            let hi = min(frameCount - 1, f + radiusFrames)
            // 只抽样步长 5（每 50ms 采样一点）保持毫秒级耗时
            var localPeak: Float = -80.0
            var activeSamples: [Float] = []
            var k = lo
            while k <= hi {
                let db = frameDBs[k]
                if db > localPeak { localPeak = db }
                if db > noiseFloorDB + 2.5 && db > -68.0 {
                    activeSamples.append(db)
                }
                k += 5
            }
            if activeSamples.isEmpty {
                blockGainDBs[f] = 0.0
            } else {
                activeSamples.sort()
                let p75 = activeSamples[min(activeSamples.count - 1, Int(Double(activeSamples.count) * 0.75))]
                let desired = min(22.0, max(0.0, targetRMS - p75))
                // 避免局部已有响亮帧时被整体顶爆
                let headroomCap = max(0.0, -3.5 - localPeak)
                blockGainDBs[f] = min(desired, headroomCap)
            }
        }

        // 超慢攻慢放平滑（~250ms 级），完全消除呼吸抽搐与谐波失真
        let attackCoeff: Float = 0.04
        let releaseCoeff: Float = 0.012
        var currentGainDB: Float = blockGainDBs.first ?? 0.0
        var prevLinear: Float = powf(10.0, currentGainDB / 20.0)
        var output = [Float](repeating: 0.0, count: cleaned.count)

        for f in 0..<frameCount {
            let start = f * hopSize
            let end = min(cleaned.count, start + hopSize)
            guard start < end else { break }

            let desired = blockGainDBs[f]
            let coeff = desired > currentGainDB ? attackCoeff : releaseCoeff
            currentGainDB += coeff * (desired - currentGainDB)
            let nextLinear = powf(10.0, currentGainDB / 20.0)

            let n = end - start
            let denom = Float(max(1, n))
            for i in 0..<n {
                let g = prevLinear + (nextLinear - prevLinear) * (Float(i) / denom)
                output[start + i] = cleaned[start + i] * g
            }
            prevLinear = nextLinear
        }

        applySoftLimiter(&output, threshold: 0.85, ceiling: 0.96)
        return output
    }

    /// 针对单个独立切片执行线性响度归一化到 targetRMSDB（供 SenseVoice / 苹果分段识别使用，绝不互相压制）
    static func normalizeSegmentForASR(
        _ samples: [Float],
        noiseFloorDB: Float,
        targetRMSDB: Float = -16.5,
        maxBoostDB: Float = 26.0
    ) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let hp = applyHighPassOnly(samples, sampleRate: 16000.0, cutoffHz: 80.0)

        let hopSize = 160
        let frameSize = 320
        let frameCount = max(1, hp.count / hopSize)
        var activeDBs: [Float] = []
        activeDBs.reserveCapacity(frameCount)

        for f in 0..<frameCount {
            let s = f * hopSize
            let e = min(hp.count, s + frameSize)
            let db = rmsDBSlice(hp, start: s, end: e)
            if db > noiseFloorDB + 2.0 && db > -70.0 {
                activeDBs.append(db)
            }
        }

        let segActiveDB: Float
        if activeDBs.isEmpty {
            segActiveDB = rmsDB(hp)
        } else {
            activeDBs.sort()
            segActiveDB = activeDBs[min(activeDBs.count - 1, Int(Double(activeDBs.count) * 0.72))]
        }

        var peak: Float = 0.0
        vDSP_maxmgv(hp, 1, &peak, vDSP_Length(hp.count))
        let desiredGainDB = min(maxBoostDB, max(0.0, targetRMSDB - segActiveDB))
        var linearGain = powf(10.0, desiredGainDB / 20.0)
        if peak * linearGain > 0.92 && peak > 1e-4 {
            linearGain = max(1.0, min(linearGain, 0.92 / peak))
        }

        var out = [Float](repeating: 0.0, count: hp.count)
        vDSP_vsmul(hp, 1, &linearGain, &out, 1, vDSP_Length(hp.count))
        applySoftLimiter(&out, threshold: 0.86, ceiling: 0.96)
        return out
    }

    /// 按时间窗从 16kHz 信号中裁剪并独立归一化单段语音
    static func extractNormalizedSlice16k(
        from raw16k: [Float],
        startTime: TimeInterval,
        endTime: TimeInterval,
        noiseFloorDB: Float,
        padBefore: TimeInterval = 0.18,
        padAfter: TimeInterval = 0.24
    ) -> [Float] {
        guard !raw16k.isEmpty else { return [] }
        let rate = 16000.0
        let sTime = max(0.0, startTime - padBefore)
        let eTime = min(Double(raw16k.count) / rate, endTime + padAfter)
        let sIdx = max(0, min(raw16k.count - 1, Int(sTime * rate)))
        let eIdx = max(sIdx + 1, min(raw16k.count, Int(eTime * rate)))
        let rawSlice = Array(raw16k[sIdx..<eIdx])
        return normalizeSegmentForASR(rawSlice, noiseFloorDB: noiseFloorDB)
    }

    /// 将整段音频按「最小 26s ~ 最大 46s」在最安静停顿谷底切分为带 1.6s 重叠的长上下文窗口
    static func buildLongASRWindows(
        samples: [Float],
        sampleRate: Double = 16000.0,
        minWindowSec: Double = 26.0,
        maxWindowSec: Double = 46.0,
        overlapSec: Double = 1.6
    ) -> [VoiceTimeWindow] {
        let totalDuration = Double(samples.count) / max(1.0, sampleRate)
        guard totalDuration > 0.1 else { return [] }
        if totalDuration <= maxWindowSec {
            return [VoiceTimeWindow(startTime: 0.0, endTime: totalDuration)]
        }

        let hopSize = max(1, Int(sampleRate * 0.02)) // 20ms hop
        let frameSize = max(hopSize, Int(sampleRate * 0.04)) // 40ms frame
        let frameCount = max(1, samples.count / hopSize)
        var frameDBs = [Float](repeating: -80.0, count: frameCount)
        for f in 0..<frameCount {
            let s = f * hopSize
            let e = min(samples.count, s + frameSize)
            frameDBs[f] = rmsDBSlice(samples, start: s, end: e)
        }

        // 用 ~280ms 滑动均值找真正持续安静的句子停顿谷底，避免切在辅音间隙
        let smoothRadius = 7
        var smoothDBs = [Float](repeating: -80.0, count: frameCount)
        for f in 0..<frameCount {
            let lo = max(0, f - smoothRadius)
            let hi = min(frameCount - 1, f + smoothRadius)
            var sum: Float = 0
            for k in lo...hi { sum += frameDBs[k] }
            smoothDBs[f] = sum / Float(hi - lo + 1)
        }

        let hopSec = Double(hopSize) / sampleRate
        var windows: [VoiceTimeWindow] = []
        var cursorSec = 0.0

        while cursorSec < totalDuration - 0.15 {
            if totalDuration - cursorSec <= maxWindowSec {
                windows.append(VoiceTimeWindow(startTime: cursorSec, endTime: totalDuration))
                break
            }

            let minSplitSec = min(totalDuration - 0.5, cursorSec + minWindowSec)
            let maxSplitSec = min(totalDuration - 0.2, cursorSec + maxWindowSec)
            let loFrame = max(0, min(frameCount - 1, Int(minSplitSec / hopSec)))
            let hiFrame = max(loFrame, min(frameCount - 1, Int(maxSplitSec / hopSec)))

            var bestFrame = hiFrame
            var bestDB: Float = .greatestFiniteMagnitude
            for f in loFrame...hiFrame {
                if smoothDBs[f] < bestDB {
                    bestDB = smoothDBs[f]
                    bestFrame = f
                }
            }

            let splitSec = min(totalDuration, max(cursorSec + minWindowSec * 0.6, Double(bestFrame) * hopSec))
            windows.append(VoiceTimeWindow(startTime: cursorSec, endTime: splitSec))
            cursorSec = max(cursorSec + 5.0, splitSec - overlapSec)
        }

        return windows
    }

    /// 仅在内存中提取局部时间窗口的高敏增强 16kHz 片段，供「单句高敏重转」使用
    static func extractExtraBoostedSlice16k(
        from rawAudioURL: URL,
        startTime: TimeInterval,
        endTime: TimeInterval,
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel
    ) throws -> [Float] {
        let rate: Double = 16000.0
        let raw16k = try loadMonoPCM(from: rawAudioURL, targetSampleRate: rate)
        guard !raw16k.isEmpty else { throw VoiceAudioEnhancerError.emptyAudio }

        let params = VoiceDSPParameters.make(
            preset: preset,
            sensitivity: sensitivity,
            extraHighSensitivity: true
        )
        let paddedStart = max(0.0, startTime - 0.35)
        let paddedEnd = min(Double(raw16k.count) / rate, endTime + 0.40)
        let startIdx = max(0, min(raw16k.count - 1, Int(paddedStart * rate)))
        let endIdx = max(startIdx + 1, min(raw16k.count, Int(paddedEnd * rate)))
        let slice = Array(raw16k[startIdx..<endIdx])
        return enhanceTwoPass(samples: slice, sampleRate: rate, params: params).output
    }

    /// 仅施加强力高通滤波（去除握持摩擦低噪，保留原始相对频谱形态供说话人聚簇）
    static func applyHighPassOnly(_ samples: [Float], sampleRate: Double, cutoffHz: Double = 100.0) -> [Float] {
        guard !samples.isEmpty else { return [] }
        let hp = biquadHighPassCoefficients(sampleRate: sampleRate, frequency: cutoffHz, q: 0.7071)
        guard var filter = vDSP.Biquad(
            coefficients: hp,
            channelCount: 1,
            sectionCount: 1,
            ofType: Float.self
        ) else {
            return samples
        }
        return filter.apply(input: samples)
    }

    // MARK: - Two-Pass Adaptive Upward Compression

    private static func enhanceTwoPass(
        samples: [Float],
        sampleRate: Double,
        params: VoiceDSPParameters
    ) -> (output: [Float], noiseFloorDB: Float) {
        guard !samples.isEmpty else { return ([], -55.0) }

        var working = samples
        if var biquad = makeVoiceBiquad(sampleRate: sampleRate, params: params) {
            working = biquad.apply(input: samples)
        }

        let hopSize = max(1, Int(sampleRate * 0.01)) // 10ms hop
        let frameSize = max(hopSize * 2, Int(sampleRate * 0.02)) // 20ms frame
        var frameDBs: [Float] = []
        frameDBs.reserveCapacity(working.count / hopSize + 1)

        var idx = 0
        while idx < working.count {
            let end = min(working.count, idx + frameSize)
            let frame = Array(working[idx..<end])
            frameDBs.append(rmsDB(frame))
            idx += hopSize
        }

        // Pass 1：取非静音帧 12% 分位数估算本底噪声（防止首秒底噪估计失真）
        let nonZeroDBs = frameDBs.filter { $0 > -85.0 }.sorted()
        let noiseFloorDB: Float
        if nonZeroDBs.isEmpty {
            noiseFloorDB = -55.0
        } else {
            let pIndex = min(nonZeroDBs.count - 1, max(0, Int(Double(nonZeroDBs.count) * 0.12)))
            noiseFloorDB = min(max(nonZeroDBs[pIndex], -64.0), -30.0)
        }

        // Pass 2：前瞻快攻平滑包络 + 动态向上压缩 + 软限幅防炸麦
        let attackCoeff: Float = 0.52  // 约 18ms 快速抓起首个弱音辅音
        let releaseCoeff: Float = 0.06 // 约 220ms 柔和释放，避免字间呼吸感抽搐
        var currentGainDB: Float = 0.0

        let totalFrames = frameDBs.count
        var previousLinearGain: Float = 1.0

        // 增益直接乘回 working，不另开一份整段输出缓冲区：长录音时每份整段缓冲区都是几十到上千 MB。
        // 每个采样点只被读一次、写一次，结果与另开缓冲区逐样本相同
        for f in 0..<totalFrames {
            let start = f * hopSize
            let end = min(working.count, start + hopSize)
            guard start < end else { break }

            // 10ms 前瞻峰值平滑，防止句首起音被削
            let lookAhead = f + 1 < totalFrames ? max(frameDBs[f], frameDBs[f + 1]) : frameDBs[f]
            let snr = lookAhead - noiseFloorDB

            let desiredGainDB: Float
            if snr >= params.noiseGateMarginDB {
                desiredGainDB = min(max(params.targetRMSDB - lookAhead, 0.0), params.maxBoostDB)
            } else if snr > 0.6 {
                let weight = snr / params.noiseGateMarginDB
                desiredGainDB = min(max(params.targetRMSDB - lookAhead, 0.0), params.maxBoostDB * 0.45 * weight)
            } else {
                desiredGainDB = 0.0
            }

            let coeff = desiredGainDB > currentGainDB ? attackCoeff : releaseCoeff
            currentGainDB += coeff * (desiredGainDB - currentGainDB)

            let targetLinearGain = powf(10.0, currentGainDB / 20.0)
            let count = end - start
            let denom = Float(max(1, count))
            for i in 0..<count {
                let t = Float(i) / denom
                let interpGain = previousLinearGain + (targetLinearGain - previousLinearGain) * t
                working[start + i] *= interpGain
            }
            previousLinearGain = targetLinearGain
        }

        applySoftLimiter(&working)
        return (working, noiseFloorDB)
    }

    // MARK: - Voice Activity & Soft-Voice Segmentation

    static func detectSpeechSegments(
        raw16k: [Float],
        enhanced16k: [Float],
        sampleRate: Double,
        noiseFloorDB: Float,
        marginDB: Float
    ) -> [VoiceSpeechSegment] {
        guard !enhanced16k.isEmpty, raw16k.count == enhanced16k.count else { return [] }

        let hopSize = max(1, Int(sampleRate * 0.01)) // 10ms
        let frameSize = max(hopSize * 2, Int(sampleRate * 0.02)) // 20ms
        let frameCount = max(1, enhanced16k.count / hopSize)

        var enhancedFrameDBs = [Float](repeating: -80.0, count: frameCount)
        var rawFrameDBs = [Float](repeating: -80.0, count: frameCount)

        for f in 0..<frameCount {
            let start = f * hopSize
            let end = min(enhanced16k.count, start + frameSize)
            enhancedFrameDBs[f] = rmsDBSlice(enhanced16k, start: start, end: end)
            rawFrameDBs[f] = rmsDBSlice(raw16k, start: start, end: end)
        }

        // 在增强前底噪+门限与增强后底噪之间做双阈值滞回 VAD
        let enhancedSorted = enhancedFrameDBs.filter { $0 > -85.0 }.sorted()
        let enhFloor: Float
        if enhancedSorted.isEmpty {
            enhFloor = -50.0
        } else {
            let p = min(enhancedSorted.count - 1, max(0, Int(Double(enhancedSorted.count) * 0.14)))
            enhFloor = min(max(enhancedSorted[p], -60.0), -26.0)
        }

        let onsetThreshold = max(enhFloor + 4.2, -37.0)
        let holdThreshold = max(enhFloor + 1.8, -42.0)
        let rawSoftFloor = noiseFloorDB + max(1.4, marginDB * 0.55)

        var active = [Bool](repeating: false, count: frameCount)
        var inSpeech = false
        var hangoverRemaining = 0
        let hangoverFrames = 32 // 320ms 尾音拖尾保护，防止气声尾字被截断

        for f in 0..<frameCount {
            let eDB = enhancedFrameDBs[f]
            let rDB = rawFrameDBs[f]
            let hasEnergy = inSpeech
                ? (eDB > holdThreshold || rDB > rawSoftFloor)
                : (eDB > onsetThreshold || rDB > noiseFloorDB + marginDB)

            if hasEnergy {
                inSpeech = true
                hangoverRemaining = hangoverFrames
                active[f] = true
            } else if inSpeech && hangoverRemaining > 0 {
                hangoverRemaining -= 1
                active[f] = true
            } else {
                inSpeech = false
                active[f] = false
            }
        }

        // 合并间隔小于 0.55s 的相邻语音段
        let minGapFrames = 55
        var rawSpans: [(startFrame: Int, endFrame: Int)] = []
        var spanStart: Int? = nil

        for f in 0..<frameCount {
            if active[f] {
                if spanStart == nil { spanStart = f }
            } else if let s = spanStart {
                rawSpans.append((s, f))
                spanStart = nil
            }
        }
        if let s = spanStart {
            rawSpans.append((s, frameCount))
        }

        var mergedSpans: [(startFrame: Int, endFrame: Int)] = []
        for span in rawSpans {
            if let last = mergedSpans.last, span.startFrame - last.endFrame <= minGapFrames {
                mergedSpans[mergedSpans.count - 1].endFrame = span.endFrame
            } else {
                mergedSpans.append(span)
            }
        }

        // 过滤极短杂音（< 0.32s），并按 <= 18s 在能量最低谷切分长独白，匹配 SenseVoice/苹果端侧识别黄金时长
        let minDurationFrames = 32
        let maxChunkFrames = 1800 // 18s
        let preferredMinChunkFrames = 950 // 9.5s

        var finalSpans: [(startFrame: Int, endFrame: Int)] = []
        for span in mergedSpans where (span.endFrame - span.startFrame) >= minDurationFrames {
            var cursor = span.startFrame
            while (span.endFrame - cursor) > maxChunkFrames {
                let searchStart = min(span.endFrame - 1, cursor + preferredMinChunkFrames)
                let searchEnd = min(span.endFrame - 1, cursor + maxChunkFrames)
                var bestSplit = searchEnd
                var minEnergy: Float = .greatestFiniteMagnitude
                if searchStart < searchEnd {
                    for f in searchStart...searchEnd {
                        if enhancedFrameDBs[f] < minEnergy {
                            minEnergy = enhancedFrameDBs[f]
                            bestSplit = f
                        }
                    }
                }
                if bestSplit <= cursor + minDurationFrames {
                    bestSplit = min(span.endFrame, cursor + maxChunkFrames)
                }
                finalSpans.append((cursor, bestSplit))
                cursor = bestSplit
            }
            if (span.endFrame - cursor) >= minDurationFrames {
                finalSpans.append((cursor, span.endFrame))
            }
        }

        // 若整段录音全被判定静默但实际有声音，兜底切为一个完整片段以便端侧识别尝试
        if finalSpans.isEmpty && frameCount >= 20 {
            let chunkFrames = 2400
            var cursor = 0
            while cursor < frameCount {
                let end = min(frameCount, cursor + chunkFrames)
                if end - cursor >= 20 {
                    finalSpans.append((cursor, end))
                }
                cursor = end
            }
        }

        let hopSeconds = Double(hopSize) / sampleRate
        let totalDuration = Double(enhanced16k.count) / sampleRate

        return finalSpans.map { span in
            let startT = Double(span.startFrame) * hopSeconds
            let endT = min(totalDuration, Double(span.endFrame) * hopSeconds)
            let sampleStart = min(raw16k.count - 1, max(0, span.startFrame * hopSize))
            let sampleEnd = min(raw16k.count, max(sampleStart + 1, span.endFrame * hopSize))
            let rDB = rmsDBSlice(raw16k, start: sampleStart, end: sampleEnd)
            let eDB = rmsDBSlice(enhanced16k, start: sampleStart, end: sampleEnd)
            let boostDB = max(0.0, eDB - rDB)
            let isSoft = (rDB < -27.5 && boostDB >= 6.0) || rDB < -31.0

            return VoiceSpeechSegment(
                startTime: startT,
                endTime: endT,
                rawRMSDB: rDB,
                enhancedRMSDB: eDB,
                appliedBoostDB: boostDB,
                isSoftVoice: isSoft
            )
        }
    }

    // MARK: - Audio I/O & Resampling

    /// 读取任意可解码音频并转为单声道 Float32 PCM
    static func loadMonoPCM(from url: URL, targetSampleRate: Double) throws -> [Float] {
        guard let inputFile = try? AVAudioFile(forReading: url) else {
            throw VoiceAudioEnhancerError.unreadableAudio
        }
        let sourceFormat = inputFile.processingFormat
        guard sourceFormat.sampleRate > 0, sourceFormat.channelCount > 0 else {
            throw VoiceAudioEnhancerError.unreadableAudio
        }

        if abs(sourceFormat.sampleRate - targetSampleRate) < 1.0 && sourceFormat.channelCount == 1 {
            return try readAllMonoFrames(from: inputFile)
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw VoiceAudioEnhancerError.converterInitFailed
        }

        let readCapacity: AVAudioFrameCount = 8192
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: readCapacity) else {
            throw VoiceAudioEnhancerError.converterInitFailed
        }

        let ratio = targetSampleRate / sourceFormat.sampleRate
        let outCapacity = max(AVAudioFrameCount(8192), AVAudioFrameCount(Double(readCapacity) * ratio) + 512)
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            throw VoiceAudioEnhancerError.converterInitFailed
        }

        let totalExpected = Int(Double(inputFile.length) * ratio) + 1024
        var result: [Float] = []
        result.reserveCapacity(max(0, totalExpected))

        var reachedEOF = false
        while true {
            var convError: NSError?
            let status = converter.convert(to: outputBuffer, error: &convError) { _, outStatus in
                if reachedEOF {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    inputBuffer.frameLength = 0
                    try inputFile.read(into: inputBuffer, frameCount: readCapacity)
                    if inputBuffer.frameLength == 0 {
                        reachedEOF = true
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inputBuffer
                } catch {
                    reachedEOF = true
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }

            if status == .error {
                break
            }

            let count = Int(outputBuffer.frameLength)
            if count > 0, let channelData = outputBuffer.floatChannelData?[0] {
                result.append(contentsOf: UnsafeBufferPointer(start: channelData, count: count))
            }
            outputBuffer.frameLength = 0

            if status == .endOfStream || ((reachedEOF || status == .inputRanDry) && count == 0) {
                break
            }
        }

        return result
    }

    static func writeM4A(samples: [Float], sampleRate: Double, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]
        try writeAudioFile(samples: samples, settings: settings, to: url)
    }

    static func writeWAV16k(samples: [Float], sampleRate: Double = 16000.0, to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        try writeAudioFile(samples: samples, settings: settings, to: url)
    }

    private static func writeAudioFile(samples: [Float], settings: [String: Any], to url: URL) throws {
        guard !samples.isEmpty else { throw VoiceAudioEnhancerError.emptyAudio }
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        guard let outFile = try? AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        ) else {
            throw VoiceAudioEnhancerError.writeFailed
        }

        let chunkSize = 8192
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: outFile.processingFormat,
            frameCapacity: AVAudioFrameCount(chunkSize)
        ) else {
            throw VoiceAudioEnhancerError.writeFailed
        }

        var offset = 0
        while offset < samples.count {
            let count = min(chunkSize, samples.count - offset)
            buffer.frameLength = AVAudioFrameCount(count)
            if let dst = buffer.floatChannelData?[0] {
                samples.withUnsafeBufferPointer { srcPtr in
                    if let base = srcPtr.baseAddress {
                        dst.update(from: base.advanced(by: offset), count: count)
                    }
                }
            }
            try outFile.write(from: buffer)
            offset += count
        }
    }

    // MARK: - Math & Filter Helpers

    static func rmsDB(_ samples: [Float]) -> Float {
        rmsDBSlice(samples, start: 0, end: samples.count)
    }

    static func rmsDBSlice(_ samples: [Float], start: Int, end: Int) -> Float {
        let count = end - start
        guard count > 0, start >= 0, end <= samples.count else { return -80.0 }
        var rms: Float = 0.0
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                vDSP_rmsqv(base.advanced(by: start), 1, &rms, vDSP_Length(count))
            }
        }
        return 20.0 * log10f(max(rms, 1e-5))
    }

    static func applySoftLimiter(_ samples: inout [Float], threshold: Float = 0.72, ceiling: Float = 0.92) {
        let kneeRange = max(0.05, ceiling - threshold)
        for i in samples.indices {
            let x = samples[i]
            let absX = abs(x)
            if absX > threshold {
                let sign: Float = x >= 0 ? 1.0 : -1.0
                let excess = (absX - threshold) / kneeRange
                let compressed = threshold + kneeRange * tanhf(excess)
                samples[i] = sign * min(ceiling, compressed)
            }
        }
    }

    private static func makeVoiceBiquad(sampleRate: Double, params: VoiceDSPParameters) -> vDSP.Biquad<Float>? {
        let hp = biquadHighPassCoefficients(
            sampleRate: sampleRate,
            frequency: min(params.highPassHz, sampleRate * 0.2),
            q: 0.7071
        )
        let presenceFreq = min(params.presenceFreqHz, sampleRate * 0.42)
        let presence = biquadPeakingCoefficients(
            sampleRate: sampleRate,
            frequency: presenceFreq,
            q: params.presenceQ,
            gainDB: params.presenceGainDB
        )
        return vDSP.Biquad(
            coefficients: hp + presence,
            channelCount: 1,
            sectionCount: 2,
            ofType: Float.self
        )
    }

    private static func biquadHighPassCoefficients(sampleRate: Double, frequency: Double, q: Double) -> [Double] {
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2.0 * q)
        let cosW0 = cos(w0)
        let a0 = 1.0 + alpha
        return [
            ((1.0 + cosW0) / 2.0) / a0,
            (-(1.0 + cosW0)) / a0,
            ((1.0 + cosW0) / 2.0) / a0,
            (-2.0 * cosW0) / a0,
            (1.0 - alpha) / a0
        ]
    }

    private static func biquadPeakingCoefficients(sampleRate: Double, frequency: Double, q: Double, gainDB: Double) -> [Double] {
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2.0 * q)
        let cosW0 = cos(w0)
        let a0 = 1.0 + alpha / a
        return [
            (1.0 + alpha * a) / a0,
            (-2.0 * cosW0) / a0,
            (1.0 - alpha * a) / a0,
            (-2.0 * cosW0) / a0,
            (1.0 - alpha / a) / a0
        ]
    }

    private static func readAllMonoFrames(from file: AVAudioFile) throws -> [Float] {
        let format = file.processingFormat
        let chunkSize: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkSize) else {
            throw VoiceAudioEnhancerError.unreadableAudio
        }
        var output: [Float] = []
        if file.length > 0 {
            output.reserveCapacity(Int(file.length))
        }
        let knownLength = file.length
        while true {
            let framesToRead: AVAudioFrameCount
            if knownLength > 0 {
                let remaining = knownLength - file.framePosition
                if remaining <= 0 { break }
                framesToRead = AVAudioFrameCount(min(Int64(chunkSize), remaining))
            } else {
                framesToRead = chunkSize
            }

            buffer.frameLength = 0
            do {
                try file.read(into: buffer, frameCount: framesToRead)
            } catch let err as NSError where err.domain == NSOSStatusErrorDomain && err.code == -39 {
                let partialCount = Int(buffer.frameLength)
                if partialCount > 0, let ch = buffer.floatChannelData?[0] {
                    output.append(contentsOf: UnsafeBufferPointer(start: ch, count: partialCount))
                }
                break
            }

            let count = Int(buffer.frameLength)
            if count == 0 { break }
            if let ch = buffer.floatChannelData?[0] {
                output.append(contentsOf: UnsafeBufferPointer(start: ch, count: count))
            }
        }
        return output
    }

    static func resampleMonoPCM(_ samples: [Float], from sourceRate: Double, to targetRate: Double) -> [Float] {
        guard !samples.isEmpty, sourceRate > 0, targetRate > 0 else { return [] }
        if abs(sourceRate - targetRate) < 1.0 { return samples }

        if let srcFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceRate, channels: 1, interleaved: false),
           let dstFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false),
           let converter = AVAudioConverter(from: srcFormat, to: dstFormat) {
            let chunkFrames = 16384
            let ratio = targetRate / sourceRate
            let outCapacity = max(AVAudioFrameCount(4096), AVAudioFrameCount(Double(chunkFrames) * ratio) + 512)
            if let inBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(chunkFrames)),
               let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCapacity) {
                var offset = 0
                var output: [Float] = []
                output.reserveCapacity(Int(Double(samples.count) * ratio) + 256)

                while true {
                    var convError: NSError?
                    let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
                        if offset >= samples.count {
                            outStatus.pointee = .endOfStream
                            return nil
                        }
                        let count = min(chunkFrames, samples.count - offset)
                        inBuf.frameLength = AVAudioFrameCount(count)
                        if let ptr = inBuf.floatChannelData?[0] {
                            samples.withUnsafeBufferPointer { srcPtr in
                                if let base = srcPtr.baseAddress {
                                    ptr.update(from: base.advanced(by: offset), count: count)
                                }
                            }
                        }
                        offset += count
                        outStatus.pointee = .haveData
                        return inBuf
                    }

                    if status == .error { break }
                    let outCount = Int(outBuf.frameLength)
                    if outCount > 0, let ch = outBuf.floatChannelData?[0] {
                        output.append(contentsOf: UnsafeBufferPointer(start: ch, count: outCount))
                    }
                    outBuf.frameLength = 0
                    if status == .endOfStream || (offset >= samples.count && outCount == 0) {
                        break
                    }
                }

                if !output.isEmpty {
                    return output
                }
            }
        }

        // 兜底：降采样前先做二阶低通滤波消除混叠，再线性插值
        var antiAliased = samples
        if targetRate < sourceRate {
            let cutoff = targetRate * 0.43
            let w0 = 2.0 * Double.pi * cutoff / sourceRate
            let alpha = sin(w0) / (2.0 * 0.7071)
            let cosW0 = cos(w0)
            let a0 = 1.0 + alpha
            let lp = [
                ((1.0 - cosW0) / 2.0) / a0,
                (1.0 - cosW0) / a0,
                ((1.0 - cosW0) / 2.0) / a0,
                (-2.0 * cosW0) / a0,
                (1.0 - alpha) / a0
            ]
            if var filter = vDSP.Biquad(coefficients: lp, channelCount: 1, sectionCount: 1, ofType: Float.self) {
                antiAliased = filter.apply(input: samples)
            }
        }

        let step = sourceRate / targetRate
        let outCount = max(1, Int(Double(antiAliased.count) / step))
        var result = [Float](repeating: 0.0, count: outCount)
        for i in 0..<outCount {
            let pos = Double(i) * step
            let idx0 = min(antiAliased.count - 1, Int(pos))
            let idx1 = min(antiAliased.count - 1, idx0 + 1)
            let frac = Float(pos - Double(idx0))
            result[i] = antiAliased[idx0] * (1.0 - frac) + antiAliased[idx1] * frac
        }
        return result
    }
}
