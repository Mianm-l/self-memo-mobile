import Accelerate
import Foundation

/// 声纹聚类输出：说话人列表 + 每段语音的说话人归属与估计基频
struct VoiceDiarizationResult {
    let speakers: [VoiceSpeakerProfile]
    let segmentSpeakerIDs: [UUID]
    let segmentPitchHz: [Float?]
}

/// 纯本地声学说话人聚簇引擎（100Hz 高通预处理后提取 MFCC + 基频 F0 + 频谱质心 + 近远场电平特征）
enum VoiceSpeakerClusterer {

    private struct SegmentEmbedding {
        let index: Int
        let duration: Double
        let mfcc: [Float]          // 12 维去能量 MFCC (c1...c12)
        let logF0: Float?          // log2(F0 / 150)
        let pitchHz: Float?
        let centroidHz: Float
        let rawRMSDB: Float
        let isVoiced: Bool
    }

    private struct Cluster {
        var memberIndices: [Int]
        var totalWeight: Float
        var mfccCenter: [Float]
        var logF0Sum: Float
        var logF0Weight: Float
        var centroidSum: Float
        var rawDBSum: Float

        var meanLogF0: Float? {
            logF0Weight > 0 ? logF0Sum / logF0Weight : nil
        }

        var meanCentroid: Float {
            centroidSum / max(totalWeight, 1e-4)
        }

        var meanRawDB: Float {
            rawDBSum / max(totalWeight, 1e-4)
        }
    }

    static func clusterSpeakers(
        raw16k: [Float],
        segments: [VoiceSpeechSegment],
        sensitivity: VoiceDiarizationSensitivity
    ) -> VoiceDiarizationResult {
        guard !segments.isEmpty else {
            return VoiceDiarizationResult(speakers: [], segmentSpeakerIDs: [], segmentPitchHz: [])
        }
        if segments.count == 1 {
            let speaker = VoiceSpeakerProfile(
                name: "说话人 A",
                colorHex: VoiceSpeakerProfile.paletteHexes[0]
            )
            let hp = VoiceAudioEnhancer.applyHighPassOnly(raw16k, sampleRate: 16000.0, cutoffHz: 100.0)
            let emb = extractEmbedding(from: hp, segment: segments[0], index: 0, sampleRate: 16000.0)
            return VoiceDiarizationResult(
                speakers: [speaker],
                segmentSpeakerIDs: [speaker.id],
                segmentPitchHz: [emb.pitchHz]
            )
        }

        let sampleRate: Double = 16000.0
        let filtered16k = VoiceAudioEnhancer.applyHighPassOnly(raw16k, sampleRate: sampleRate, cutoffHz: 100.0)
        let melBank = makeMelFilterbank(sampleRate: sampleRate, fftSize: 512, numFilters: 24, lowHz: 90.0, highHz: 7400.0)

        let embeddings = segments.enumerated().map { idx, seg in
            extractEmbedding(
                from: filtered16k,
                segment: seg,
                index: idx,
                sampleRate: sampleRate,
                melBank: melBank
            )
        }

        var clusters: [Cluster] = embeddings.map { emb in
            let w = Float(max(0.4, emb.duration))
            return Cluster(
                memberIndices: [emb.index],
                totalWeight: w,
                mfccCenter: emb.mfcc,
                logF0Sum: (emb.logF0 ?? 0) * (emb.logF0 != nil ? w : 0),
                logF0Weight: emb.logF0 != nil ? w : 0,
                centroidSum: emb.centroidHz * w,
                rawDBSum: emb.rawRMSDB * w
            )
        }

        let threshold = sensitivity.distanceThreshold
        while clusters.count > 1 {
            var bestPair: (Int, Int)? = nil
            var bestDist: Float = .greatestFiniteMagnitude

            for i in 0..<(clusters.count - 1) {
                for j in (i + 1)..<clusters.count {
                    let dist = clusterDistance(clusters[i], clusters[j])
                    if dist < bestDist {
                        bestDist = dist
                        bestPair = (i, j)
                    }
                }
            }

            let mustCapClusters = clusters.count > 6
            guard let (aIdx, bIdx) = bestPair, (bestDist <= threshold || mustCapClusters) else {
                break
            }

            let merged = mergeClusters(clusters[aIdx], clusters[bIdx])
            clusters[aIdx] = merged
            clusters.remove(at: bIdx)
        }

        // 按首次出场时间排序（更符合会议对话习惯），最多映射前 6 个调色板色
        clusters.sort { ($0.memberIndices.min() ?? 0) < ($1.memberIndices.min() ?? 0) }

        let letters = ["A", "B", "C", "D", "E", "F", "G", "H"]
        var speakers: [VoiceSpeakerProfile] = []
        var segmentSpeakerIDs = [UUID](repeating: UUID(), count: segments.count)

        for (cIdx, cluster) in clusters.enumerated() {
            let suffix = cIdx < letters.count ? letters[cIdx] : "\(cIdx + 1)"
            let color = VoiceSpeakerProfile.paletteHexes[cIdx % VoiceSpeakerProfile.paletteHexes.count]
            let profile = VoiceSpeakerProfile(
                name: "说话人 \(suffix)",
                colorHex: color,
                isPriority: false
            )
            speakers.append(profile)
            for segIdx in cluster.memberIndices {
                segmentSpeakerIDs[segIdx] = profile.id
            }
        }

        return VoiceDiarizationResult(
            speakers: speakers,
            segmentSpeakerIDs: segmentSpeakerIDs,
            segmentPitchHz: embeddings.map(\.pitchHz)
        )
    }

    // MARK: - Feature Extraction

    private static func extractEmbedding(
        from samples: [Float],
        segment: VoiceSpeechSegment,
        index: Int,
        sampleRate: Double,
        melBank: [[Float]]? = nil
    ) -> SegmentEmbedding {
        let startIdx = max(0, min(samples.count - 1, Int(segment.startTime * sampleRate)))
        let endIdx = max(startIdx + 1, min(samples.count, Int(segment.endTime * sampleRate)))
        let segSamples = Array(samples[startIdx..<endIdx])
        let bank = melBank ?? makeMelFilterbank(sampleRate: sampleRate, fftSize: 512, numFilters: 24, lowHz: 90.0, highHz: 7400.0)

        let frameSize = 512
        let hopSize = 256
        guard segSamples.count >= frameSize else {
            return SegmentEmbedding(
                index: index,
                duration: max(0.3, segment.endTime - segment.startTime),
                mfcc: [Float](repeating: 0, count: 12),
                logF0: nil,
                pitchHz: nil,
                centroidHz: 1200,
                rawRMSDB: segment.rawRMSDB,
                isVoiced: false
            )
        }

        var window = [Float](repeating: 0, count: frameSize)
        vDSP_hamm_window(&window, vDSP_Length(frameSize), 0)

        let log2n = vDSP_Length(9) // 512 = 2^9
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SegmentEmbedding(
                index: index,
                duration: max(0.3, segment.endTime - segment.startTime),
                mfcc: [Float](repeating: 0, count: 12),
                logF0: nil,
                pitchHz: nil,
                centroidHz: 1200,
                rawRMSDB: segment.rawRMSDB,
                isVoiced: false
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        // 先筛选能量落在段内峰值 -20dB 以内的有效语音帧
        var frameStarts: [Int] = []
        var frameRMSs: [Float] = []
        var pos = 0
        while pos + frameSize <= segSamples.count {
            let db = VoiceAudioEnhancer.rmsDBSlice(segSamples, start: pos, end: pos + frameSize)
            frameStarts.append(pos)
            frameRMSs.append(db)
            pos += hopSize
        }

        let maxFrameDB = frameRMSs.max() ?? -60.0
        let activeCutoff = max(-62.0, maxFrameDB - 18.0)

        var mfccAccum = [Float](repeating: 0, count: 12)
        var centroidAccum: Float = 0
        var activeCount = 0
        var pitchCandidates: [Float] = []

        var windowed = [Float](repeating: 0, count: frameSize)
        var realBuf = [Float](repeating: 0, count: frameSize / 2)
        var imagBuf = [Float](repeating: 0, count: frameSize / 2)
        var squaredMags = [Float](repeating: 0, count: frameSize / 2)
        let dctMatrix = makeDCTMatrix(numMFCC: 12, numFilters: bank.count)

        for i in frameStarts.indices where frameRMSs[i] >= activeCutoff {
            let s = frameStarts[i]
            let frameSlice = Array(segSamples[s..<(s + frameSize)])

            if let f0 = estimatePitchHz(frame: frameSlice, sampleRate: sampleRate) {
                pitchCandidates.append(f0)
            }

            vDSP_vmul(frameSlice, 1, window, 1, &windowed, 1, vDSP_Length(frameSize))

            realBuf.withUnsafeMutableBufferPointer { rPtr in
                imagBuf.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    windowed.withUnsafeBytes { rawBytes in
                        let cPtr = rawBytes.bindMemory(to: DSPComplex.self)
                        if let base = cPtr.baseAddress {
                            vDSP_ctoz(base, 2, &split, 1, vDSP_Length(frameSize / 2))
                        }
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &squaredMags, 1, vDSP_Length(frameSize / 2))
                }
            }

            // DC / Nyquist 混叠置零后计算频谱质心与 Mel 能量
            squaredMags[0] = 0
            var magSum: Float = 0
            var weightedFreqSum: Float = 0
            let binHz = Float(sampleRate) / Float(frameSize)
            for bin in 1..<squaredMags.count {
                let mag = sqrtf(max(0, squaredMags[bin]))
                magSum += mag
                weightedFreqSum += mag * (Float(bin) * binHz)
            }
            if magSum > 1e-6 {
                centroidAccum += weightedFreqSum / magSum
            }

            var logMel = [Float](repeating: 0, count: bank.count)
            for m in 0..<bank.count {
                var bandEnergy: Float = 0
                vDSP_dotpr(squaredMags, 1, bank[m], 1, &bandEnergy, vDSP_Length(squaredMags.count))
                logMel[m] = logf(max(bandEnergy, 1e-7))
            }

            for c in 0..<12 {
                var val: Float = 0
                vDSP_dotpr(logMel, 1, dctMatrix[c], 1, &val, vDSP_Length(bank.count))
                mfccAccum[c] += val
            }

            activeCount += 1
        }

        let denom = Float(max(1, activeCount))
        let meanMFCC = mfccAccum.map { $0 / denom }
        let meanCentroid = activeCount > 0 ? centroidAccum / denom : 1200.0

        let medianPitch: Float?
        let logF0: Float?
        if pitchCandidates.count >= 3 {
            let sorted = pitchCandidates.sorted()
            let med = sorted[sorted.count / 2]
            medianPitch = med
            logF0 = log2f(med / 150.0)
        } else {
            medianPitch = nil
            logF0 = nil
        }

        return SegmentEmbedding(
            index: index,
            duration: max(0.3, segment.endTime - segment.startTime),
            mfcc: meanMFCC,
            logF0: logF0,
            pitchHz: medianPitch,
            centroidHz: meanCentroid,
            rawRMSDB: segment.rawRMSDB,
            isVoiced: medianPitch != nil
        )
    }

    /// 归一化自相关基频估计算法（65Hz ~ 360Hz）
    private static func estimatePitchHz(frame: [Float], sampleRate: Double) -> Float? {
        let minLag = max(20, Int(sampleRate / 360.0)) // ~44
        let maxLag = min(frame.count / 2, Int(sampleRate / 65.0)) // ~246
        guard minLag < maxLag else { return nil }

        let windowLen = frame.count - maxLag
        guard windowLen >= 64 else { return nil }

        var refEnergy: Float = 0
        vDSP_dotpr(frame, 1, frame, 1, &refEnergy, vDSP_Length(windowLen))
        guard refEnergy > 1e-6 else { return nil }

        var bestLag = 0
        var bestCorr: Float = 0

        frame.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            for lag in minLag...maxLag {
                var cross: Float = 0
                var shiftedEnergy: Float = 0
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &cross, vDSP_Length(windowLen))
                vDSP_dotpr(base.advanced(by: lag), 1, base.advanced(by: lag), 1, &shiftedEnergy, vDSP_Length(windowLen))
                let norm = sqrtf(refEnergy * max(shiftedEnergy, 1e-9))
                let corr = norm > 0 ? cross / norm : 0
                if corr > bestCorr {
                    bestCorr = corr
                    bestLag = lag
                }
            }
        }

        guard bestCorr >= 0.56, bestLag > 0 else { return nil }
        return Float(sampleRate) / Float(bestLag)
    }

    // MARK: - Cluster Distance & Merge

    /// 采用固定物理标尺计算跨段声纹距离，避免单人发言被过度拆分
    private static func clusterDistance(_ a: Cluster, _ b: Cluster) -> Float {
        // 1. MFCC 音色距离（主特征）
        var mfccSq: Float = 0
        let mfccScale: Float = 3.6
        for k in 0..<min(a.mfccCenter.count, b.mfccCenter.count) {
            let diff = (a.mfccCenter[k] - b.mfccCenter[k]) / mfccScale
            mfccSq += diff * diff
        }
        let mfccDist = sqrtf(mfccSq / Float(max(1, a.mfccCenter.count))) * 1.45

        // 2. 基频 F0 差异（清亮 vs 低沉性别/声线差；无浊音帧时不惩罚）
        let pitchDist: Float
        if let fA = a.meanLogF0, let fB = b.meanLogF0 {
            pitchDist = abs(fA - fB) / 0.34 * 1.30
        } else {
            pitchDist = 0
        }

        // 3. 频谱质心差异（明亮度/气声比）
        let centroidDist = abs(a.meanCentroid - b.meanCentroid) / 520.0 * 0.75

        // 4. 原始响度差异（仅作为近场手持「我」与远场「领导」的轻辅助线索）
        let levelDist = min(1.8, abs(a.meanRawDB - b.meanRawDB) / 14.0) * 0.45

        return mfccDist + pitchDist + centroidDist + levelDist
    }

    private static func mergeClusters(_ a: Cluster, _ b: Cluster) -> Cluster {
        let totalW = a.totalWeight + b.totalWeight
        var mergedMFCC = [Float](repeating: 0, count: a.mfccCenter.count)
        for k in mergedMFCC.indices {
            mergedMFCC[k] = (a.mfccCenter[k] * a.totalWeight + b.mfccCenter[k] * b.totalWeight) / max(totalW, 1e-4)
        }
        return Cluster(
            memberIndices: a.memberIndices + b.memberIndices,
            totalWeight: totalW,
            mfccCenter: mergedMFCC,
            logF0Sum: a.logF0Sum + b.logF0Sum,
            logF0Weight: a.logF0Weight + b.logF0Weight,
            centroidSum: a.centroidSum + b.centroidSum,
            rawDBSum: a.rawDBSum + b.rawDBSum
        )
    }

    // MARK: - Mel Filterbank & DCT Matrix

    private static func makeMelFilterbank(
        sampleRate: Double,
        fftSize: Int,
        numFilters: Int,
        lowHz: Double,
        highHz: Double
    ) -> [[Float]] {
        let halfBins = fftSize / 2
        let melLow = hzToMel(lowHz)
        let melHigh = hzToMel(min(highHz, sampleRate * 0.48))

        let melPoints = (0...(numFilters + 1)).map { i in
            melLow + Double(i) * (melHigh - melLow) / Double(numFilters + 1)
        }
        let binIndices = melPoints.map { mel -> Int in
            let hz = melToHz(mel)
            return min(halfBins - 1, max(1, Int(floor((Double(fftSize) + 1.0) * hz / sampleRate))))
        }

        var bank = [[Float]](repeating: [Float](repeating: 0, count: halfBins), count: numFilters)
        for m in 1...numFilters {
            let left = binIndices[m - 1]
            let center = binIndices[m]
            let right = binIndices[m + 1]

            if center > left {
                for k in left..<center {
                    bank[m - 1][k] = Float(k - left) / Float(center - left)
                }
            }
            if right > center {
                for k in center...right where k < halfBins {
                    bank[m - 1][k] = Float(right - k) / Float(right - center)
                }
            }
        }
        return bank
    }

    private static func makeDCTMatrix(numMFCC: Int, numFilters: Int) -> [[Float]] {
        var matrix: [[Float]] = []
        let scale = sqrtf(2.0 / Float(numFilters))
        for c in 1...numMFCC {
            var row = [Float](repeating: 0, count: numFilters)
            for n in 0..<numFilters {
                row[n] = scale * cosf(Float.pi * Float(c) * (Float(n) + 0.5) / Float(numFilters))
            }
            matrix.append(row)
        }
        return matrix
    }

    private static func hzToMel(_ hz: Double) -> Double {
        2595.0 * log10(1.0 + hz / 700.0)
    }

    private static func melToHz(_ mel: Double) -> Double {
        700.0 * (pow(10.0, mel / 2595.0) - 1.0)
    }
}
