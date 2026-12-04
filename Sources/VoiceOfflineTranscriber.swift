import AVFoundation
import CoreMedia
import Foundation
import Speech

struct VoiceTimedToken: Codable, Equatable, Sendable {
    let text: String
    let startTime: TimeInterval
    let endTime: TimeInterval
    let confidence: Float?
    let alternatives: [String]
}

enum VoiceTranscriberEngineKind: String, Codable, Equatable, Sendable {
    case speechTranscriber
    case dictationTranscriber
    case sfSpeechRecognizer

    var displayName: String {
        switch self {
        case .speechTranscriber: return "新一代端侧大模型 (SpeechTranscriber)"
        case .dictationTranscriber: return "端侧连续听写引擎"
        case .sfSpeechRecognizer: return "端侧长窗口听写引擎"
        }
    }
}

struct VoiceFullTranscriptionResult: Sendable {
    let fullText: String
    let tokens: [VoiceTimedToken]
    let engine: VoiceTranscriberEngineKind
    let averageConfidence: Float?
    let rescuedSegmentCount: Int
}

struct VoiceEngineCapability: Equatable, Sendable {
    let modernModelSupported: Bool
    let modernModelInstalled: Bool
    let legacyOfflineReady: Bool
    let speechAuthorized: Bool

    var anyEngineReady: Bool {
        modernModelInstalled || legacyOfflineReady
    }
}

struct VoiceTranscriptChunkResult: Sendable {
    let text: String
    let confidence: Float?
    let tokens: [VoiceTimedToken]
}

enum VoiceOfflineTranscriberError: LocalizedError, Equatable {
    case permissionDenied
    case recognizerUnavailable
    case onDeviceModelUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未开启「语音识别」权限，请到 设置 → 随手备忘 → 语音识别 中开启。"
        case .recognizerUnavailable:
            return "当前设备语音识别服务不可用。"
        case .onDeviceModelUnavailable:
            return "本机端侧离线中文听写模型尚未就绪。为严格保证录音不出手机，请先在「语音备忘设置」下载高精度离线模型，或到 iPhone 设置 → 通用 → 键盘 中开启「启用听写」后点「重新转写」。"
        }
    }
}

/// 线程安全的单次续体保护器，避免 Speech 回调同时触发 error 与 isFinal 导致重复 resume
private final class SingleShotResume<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

/// 严格纯端侧离线 Speech 转写器（绝不外发任何音频数据）
/// - iOS 26+ 优先启用 `SpeechAnalyzer` + `SpeechTranscriber` 全篇大模型
/// - 其余情况及超轻声拾遗使用「长上下文窗口 SFSpeechRecognizer + 弱声增强局部捞取」
enum VoiceOfflineTranscriber {

    static func preferredChineseRecognizer() -> SFSpeechRecognizer? {
        if let cn = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) {
            return cn
        }
        if let hans = SFSpeechRecognizer(locale: Locale(identifier: "zh-Hans-CN")) {
            return hans
        }
        return SFSpeechRecognizer()
    }

    static var authorizationStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static var isOnDeviceChineseReady: Bool {
        guard let recognizer = preferredChineseRecognizer() else { return false }
        return recognizer.supportsOnDeviceRecognition
    }

    static func requestSpeechAuthorization() async -> Bool {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current == .authorized { return true }
        if current == .denied || current == .restricted { return false }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    /// 检查系统是否支持或已下载新一代端侧 SpeechTranscriber 模型
    static func checkCapability() async -> VoiceEngineCapability {
        let auth = SFSpeechRecognizer.authorizationStatus() == .authorized
        let legacyReady = isOnDeviceChineseReady

        if #available(iOS 26.0, *) {
            let modern = await checkModernTranscriberCapability()
            return VoiceEngineCapability(
                modernModelSupported: modern.supported,
                modernModelInstalled: modern.installed,
                legacyOfflineReady: legacyReady,
                speechAuthorized: auth
            )
        }

        return VoiceEngineCapability(
            modernModelSupported: false,
            modernModelInstalled: false,
            legacyOfflineReady: legacyReady,
            speechAuthorized: auth
        )
    }

    /// 供用户在设置页显式触发下载 Apple 新一代端侧中文离线模型（仅下载系统模型，绝不上传录音）
    static func downloadModernChineseModelIfNeeded() async throws -> Bool {
        guard #available(iOS 26.0, *) else { return false }
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) else {
            return false
        }
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.alternativeTranscriptions],
            attributeOptions: [.audioTimeRange]
        )
        let status = await AssetInventory.status(forModules: [transcriber])
        if status == .installed {
            return true
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let postStatus = await AssetInventory.status(forModules: [transcriber])
        return postStatus == .installed
    }

    // MARK: - Full-Audio Continuous Transcription

    /// 对整段录音做连续上下文全篇转写，并对漏识别的弱声片段自动切换增强音轨补录
    static func transcribeFullAudio(
        asr16k: [Float],
        enhanced16k: [Float],
        segments: [VoiceSpeechSegment],
        contextualStrings: [String] = [],
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> VoiceFullTranscriptionResult {
        guard !asr16k.isEmpty else {
            return VoiceFullTranscriptionResult(
                fullText: "",
                tokens: [],
                engine: .sfSpeechRecognizer,
                averageConfidence: nil,
                rescuedSegmentCount: 0
            )
        }

        let authorized = await requestSpeechAuthorization()
        guard authorized else {
            throw VoiceOfflineTranscriberError.permissionDenied
        }

        var engineKind: VoiceTranscriberEngineKind = .sfSpeechRecognizer
        var rawTokens: [VoiceTimedToken] = []
        var usedModernEngine = false

        // 1. 优先尝试 iOS 26+ 新一代端侧大模型全篇连续识别
        if #available(iOS 26.0, *) {
            let cap = await checkModernTranscriberCapability()
            if cap.installed {
                onProgress(0.42, "正用新一代端侧模型全篇连续转写...")
                if let modernTokens = try? await transcribeWithModernSpeechAnalyzer(
                    samples16k: asr16k,
                    onProgress: { frac in
                        onProgress(0.42 + frac * 0.34, "端侧大模型全篇识别中...")
                    }
                ) {
                    rawTokens = modernTokens
                    engineKind = .speechTranscriber
                    usedModernEngine = true
                }
            }
        }

        // 2. 降级到长上下文窗口 SFSpeechRecognizer（26~46s 静音谷底切分 + 1.6s 重叠拼接）
        if !usedModernEngine {
            guard let recognizer = preferredChineseRecognizer() else {
                throw VoiceOfflineTranscriberError.recognizerUnavailable
            }
            guard recognizer.supportsOnDeviceRecognition else {
                throw VoiceOfflineTranscriberError.onDeviceModelUnavailable
            }
            guard recognizer.isAvailable else {
                throw VoiceOfflineTranscriberError.recognizerUnavailable
            }

            let windows = VoiceAudioEnhancer.buildLongASRWindows(samples: asr16k, sampleRate: 16000.0)
            let totalW = max(1, windows.count)
            let rate = 16000.0

            for (idx, win) in windows.enumerated() {
                if Task.isCancelled { break }
                onProgress(
                    0.40 + 0.34 * (Double(idx) / Double(totalW)),
                    "端侧长上下文连续识别中 (\(idx + 1)/\(totalW))..."
                )
                let startIdx = max(0, min(asr16k.count - 1, Int(win.startTime * rate)))
                let endIdx = max(startIdx + 1, min(asr16k.count, Int(win.endTime * rate)))
                let slice = Array(asr16k[startIdx..<endIdx])

                let chunk = try await transcribeSamples16k(
                    slice,
                    contextualStrings: contextualStrings,
                    timeOffset: win.startTime
                )

                let windowTokens = chunk.tokens.isEmpty && !chunk.text.isEmpty
                    ? [VoiceTimedToken(
                        text: chunk.text,
                        startTime: win.startTime,
                        endTime: win.endTime,
                        confidence: chunk.confidence,
                        alternatives: []
                    )]
                    : chunk.tokens

                rawTokens = mergeOverlappingTokens(existing: rawTokens, incoming: windowTokens)
            }
            engineKind = .sfSpeechRecognizer
        }

        // 3. 弱声局部捞取补全：针对全篇流中仍漏字的轻声/微弱片段，用 +24dB 增强音轨精准补转
        var rescuedCount = 0
        if isOnDeviceChineseReady, !enhanced16k.isEmpty, !segments.isEmpty {
            let rate = 16000.0
            let missedSegments = segments.filter { seg in
                let dur = seg.endTime - seg.startTime
                guard dur >= 1.1 else { return false }
                let coveredChars = rawTokens
                    .filter { $0.endTime > seg.startTime - 0.15 && $0.startTime < seg.endTime + 0.15 }
                    .reduce(0) { $0 + $1.text.count }
                return coveredChars == 0 || (seg.isSoftVoice && dur >= 2.2 && coveredChars <= 2)
            }

            if !missedSegments.isEmpty {
                for (mIdx, seg) in missedSegments.enumerated() {
                    if Task.isCancelled { break }
                    onProgress(
                        0.76 + 0.08 * (Double(mIdx) / Double(max(1, missedSegments.count))),
                        "正在用弱声增强轨补录轻声片段 (\(mIdx + 1)/\(missedSegments.count))..."
                    )
                    let padStart = max(0.0, seg.startTime - 0.25)
                    let padEnd = min(Double(enhanced16k.count) / rate, seg.endTime + 0.30)
                    let sIdx = max(0, min(enhanced16k.count - 1, Int(padStart * rate)))
                    let eIdx = max(sIdx + 1, min(enhanced16k.count, Int(padEnd * rate)))
                    let slice = Array(enhanced16k[sIdx..<eIdx])

                    if let rescued = try? await transcribeSamples16k(
                        slice,
                        contextualStrings: contextualStrings,
                        timeOffset: padStart
                    ), !rescued.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let newTokens = rescued.tokens.isEmpty
                            ? [VoiceTimedToken(
                                text: rescued.text,
                                startTime: seg.startTime,
                                endTime: seg.endTime,
                                confidence: rescued.confidence,
                                alternatives: []
                            )]
                            : rescued.tokens
                        rawTokens.removeAll { $0.startTime >= seg.startTime - 0.15 && $0.endTime <= seg.endTime + 0.15 }
                        rawTokens.append(contentsOf: newTokens)
                        rescuedCount += 1
                    }
                }
                rawTokens.sort { $0.startTime < $1.startTime }
            }
        }

        let fullText = joinTokensCleanly(rawTokens)
        let confValues = rawTokens.compactMap(\.confidence).filter { $0 > 0 }
        let avgConf = confValues.isEmpty ? nil : confValues.reduce(0, +) / Float(confValues.count)

        return VoiceFullTranscriptionResult(
            fullText: fullText,
            tokens: rawTokens,
            engine: engineKind,
            averageConfidence: avgConf,
            rescuedSegmentCount: rescuedCount
        )
    }

    // MARK: - Single-Slice Offline Recognition (Live Draft & Utterance Rescue)

    /// 识别 16kHz 单段 Float 样本（严格纯端侧，绝不走网络）
    static func transcribeSamples16k(
        _ samples16k: [Float],
        contextualStrings: [String] = [],
        timeOffset: TimeInterval = 0
    ) async throws -> VoiceTranscriptChunkResult {
        guard !samples16k.isEmpty else {
            return VoiceTranscriptChunkResult(text: "", confidence: nil, tokens: [])
        }

        let authorized = await requestSpeechAuthorization()
        guard authorized else {
            throw VoiceOfflineTranscriberError.permissionDenied
        }

        guard let recognizer = preferredChineseRecognizer() else {
            throw VoiceOfflineTranscriberError.recognizerUnavailable
        }
        guard recognizer.supportsOnDeviceRecognition else {
            throw VoiceOfflineTranscriberError.onDeviceModelUnavailable
        }
        guard recognizer.isAvailable else {
            throw VoiceOfflineTranscriberError.recognizerUnavailable
        }

        let tempWAV = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-chunk-\(UUID().uuidString).wav")
        try VoiceAudioEnhancer.writeWAV16k(samples: samples16k, sampleRate: 16000.0, to: tempWAV)
        defer {
            try? FileManager.default.removeItem(at: tempWAV)
        }

        return try await transcribeWAVFile(
            at: tempWAV,
            recognizer: recognizer,
            contextualStrings: contextualStrings,
            timeOffset: timeOffset
        )
    }

    private static func transcribeWAVFile(
        at url: URL,
        recognizer: SFSpeechRecognizer,
        contextualStrings: [String],
        timeOffset: TimeInterval
    ) async throws -> VoiceTranscriptChunkResult {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        if !contextualStrings.isEmpty {
            request.contextualStrings = Array(contextualStrings.prefix(100))
        }

        return try await withCheckedThrowingContinuation { continuation in
            let shot = SingleShotResume(continuation)
            var taskRef: SFSpeechRecognitionTask?

            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(55))
                guard !Task.isCancelled else { return }
                taskRef?.cancel()
                shot.resume(returning: VoiceTranscriptChunkResult(text: "", confidence: nil, tokens: []))
            }

            taskRef = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    timeoutTask.cancel()
                    let best = result.bestTranscription
                    let text = best.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    // 收集多候选文本并映射到带时间戳词元，便于后续同音热词纠偏
                    let tokens = extractTokensWithPunctuation(
                        formattedString: text,
                        segments: best.segments,
                        allTranscriptions: result.transcriptions,
                        timeOffset: timeOffset
                    )

                    let validConfs = best.segments.map(\.confidence).filter { $0 > 0 }
                    let avgConf: Float? = validConfs.isEmpty
                        ? nil
                        : validConfs.reduce(0, +) / Float(validConfs.count)

                    shot.resume(returning: VoiceTranscriptChunkResult(
                        text: text,
                        confidence: avgConf,
                        tokens: tokens
                    ))
                    return
                }

                if let error {
                    timeoutTask.cancel()
                    let nsErr = error as NSError
                    if isIgnorableNoSpeechError(nsErr) {
                        shot.resume(returning: VoiceTranscriptChunkResult(text: "", confidence: nil, tokens: []))
                    } else {
                        shot.resume(throwing: error)
                    }
                }
            }
        }
    }

    /// 结合 `formattedString`（含系统标点）与 `SFTranscriptionSegment`（含精确时间/置信度/候选词）构造时间轴词元
    private static func extractTokensWithPunctuation(
        formattedString: String,
        segments: [SFTranscriptionSegment],
        allTranscriptions: [SFTranscription],
        timeOffset: TimeInterval
    ) -> [VoiceTimedToken] {
        guard !segments.isEmpty else { return [] }

        var tokens: [VoiceTimedToken] = []
        tokens.reserveCapacity(segments.count)

        var cursor = formattedString.startIndex
        for (idx, seg) in segments.enumerated() {
            let sub = seg.substring
            var tokenText = sub

            if let matchRange = formattedString.range(of: sub, options: [], range: cursor..<formattedString.endIndex) {
                // 把上一个词之后到当前词结尾之间的标点保留到一起，确保全文保留完整标点
                let prefixGap = String(formattedString[cursor..<matchRange.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                var trailingPunct = ""
                var scan = matchRange.upperBound
                let punctSet = CharacterSet(charactersIn: "，。！？、；：,.!?;:")
                while scan < formattedString.endIndex {
                    let ch = formattedString[scan]
                    let scalars = ch.unicodeScalars
                    if scalars.allSatisfy({ punctSet.contains($0) }) {
                        trailingPunct.append(ch)
                        scan = formattedString.index(after: scan)
                    } else {
                        break
                    }
                }
                tokenText = prefixGap + sub + trailingPunct
                cursor = scan
            }

            var alts = seg.alternativeSubstrings
            // 补充 N-best 全句候选中同位置的词片段
            for altTrans in allTranscriptions.dropFirst().prefix(2) {
                if idx < altTrans.segments.count {
                    let cand = altTrans.segments[idx].substring
                    if !cand.isEmpty && cand != sub && !alts.contains(cand) {
                        alts.append(cand)
                    }
                }
            }

            let startT = timeOffset + max(0.0, seg.timestamp)
            let endT = startT + max(0.06, seg.duration)
            tokens.append(
                VoiceTimedToken(
                    text: tokenText,
                    startTime: startT,
                    endTime: endT,
                    confidence: seg.confidence > 0 ? seg.confidence : nil,
                    alternatives: alts
                )
            )
        }

        if cursor < formattedString.endIndex, !tokens.isEmpty {
            let rest = String(formattedString[cursor...]).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty {
                let last = tokens[tokens.count - 1]
                tokens[tokens.count - 1] = VoiceTimedToken(
                    text: last.text + rest,
                    startTime: last.startTime,
                    endTime: last.endTime,
                    confidence: last.confidence,
                    alternatives: last.alternatives
                )
            }
        }

        return tokens
    }

    // MARK: - iOS 26+ SpeechAnalyzer + SpeechTranscriber

    @available(iOS 26.0, *)
    private static func checkModernTranscriberCapability() async -> (supported: Bool, installed: Bool) {
        guard SpeechTranscriber.isAvailable else { return (false, false) }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) else {
            return (false, false)
        }
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.alternativeTranscriptions],
            attributeOptions: [.audioTimeRange]
        )
        let status = await AssetInventory.status(forModules: [transcriber])
        return (true, status == .installed)
    }

    @available(iOS 26.0, *)
    private static func transcribeWithModernSpeechAnalyzer(
        samples16k: [Float],
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> [VoiceTimedToken] {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "zh-CN")) else {
            throw VoiceOfflineTranscriberError.onDeviceModelUnavailable
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.alternativeTranscriptions],
            attributeOptions: [.audioTimeRange]
        )

        let status = await AssetInventory.status(forModules: [transcriber])
        guard status == .installed else {
            throw VoiceOfflineTranscriberError.onDeviceModelUnavailable
        }

        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw VoiceOfflineTranscriberError.recognizerUnavailable
        }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let (inputSequence, inputBuilder) = AsyncStream.makeStream(of: AnalyzerInput.self)

        let resultsTask = Task<[VoiceTimedToken], Error> {
            var collected: [VoiceTimedToken] = []
            for try await result in transcriber.results {
                guard result.isFinal else { continue }
                let attr = result.text
                let altStrings = result.alternatives.map {
                    String($0.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                }.filter { !$0.isEmpty }

                let fallbackStart = result.range.start.seconds.isFinite ? max(0.0, result.range.start.seconds) : 0.0
                let fallbackDur = result.range.duration.seconds.isFinite ? max(0.1, result.range.duration.seconds) : 0.3

                var phraseTokens: [VoiceTimedToken] = []
                var lastEnd = fallbackStart

                for run in attr.runs {
                    let piece = String(attr[run.range].characters)
                    guard !piece.isEmpty else { continue }

                    if let cmRange = run[AttributeScopes.SpeechAttributes.TimeRangeAttribute.self],
                       cmRange.start.seconds.isFinite {
                        let s = max(0.0, cmRange.start.seconds)
                        let d = cmRange.duration.seconds.isFinite ? max(0.05, cmRange.duration.seconds) : 0.15
                        lastEnd = s + d
                        phraseTokens.append(
                            VoiceTimedToken(
                                text: piece,
                                startTime: s,
                                endTime: lastEnd,
                                confidence: nil,
                                alternatives: []
                            )
                        )
                    } else if !phraseTokens.isEmpty {
                        // 无独立时间戳的标点或连接符直接拼接到上一词元末尾
                        let prev = phraseTokens[phraseTokens.count - 1]
                        phraseTokens[phraseTokens.count - 1] = VoiceTimedToken(
                            text: prev.text + piece,
                            startTime: prev.startTime,
                            endTime: prev.endTime,
                            confidence: prev.confidence,
                            alternatives: prev.alternatives
                        )
                    } else {
                        lastEnd = fallbackStart + fallbackDur
                        phraseTokens.append(
                            VoiceTimedToken(
                                text: piece,
                                startTime: fallbackStart,
                                endTime: lastEnd,
                                confidence: nil,
                                alternatives: []
                            )
                        )
                    }
                }

                // 若该句未拆分出词元则整体保留，并把整句备选挂在首个 token 上供热词纠偏
                if phraseTokens.isEmpty {
                    let plain = String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !plain.isEmpty {
                        phraseTokens.append(
                            VoiceTimedToken(
                                text: plain,
                                startTime: fallbackStart,
                                endTime: fallbackStart + fallbackDur,
                                confidence: nil,
                                alternatives: altStrings
                            )
                        )
                    }
                } else if !altStrings.isEmpty {
                    let first = phraseTokens[0]
                    phraseTokens[0] = VoiceTimedToken(
                        text: first.text,
                        startTime: first.startTime,
                        endTime: first.endTime,
                        confidence: first.confidence,
                        alternatives: altStrings
                    )
                }

                collected.append(contentsOf: phraseTokens)
            }
            return collected
        }

        // 将 PCM 预重采样至模型目标采样率，再转换为最适配格式流式喂给 SpeechAnalyzer（消除采样率转换丢帧）
        do {
            let targetRate = bestFormat.sampleRate > 0 ? bestFormat.sampleRate : 16000.0
            let preparedSamples = abs(targetRate - 16000.0) < 1.0
                ? samples16k
                : VoiceAudioEnhancer.resampleMonoPCM(samples16k, from: 16000.0, to: targetRate)

            guard let srcFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetRate,
                channels: 1,
                interleaved: false
            ), let converter = AVAudioConverter(from: srcFormat, to: bestFormat) else {
                inputBuilder.finish()
                resultsTask.cancel()
                throw VoiceAudioEnhancerError.converterInitFailed
            }

            let feedTask = Task {
                let chunkSize = max(1024, Int(targetRate)) // ~1s 每次
                var offset = 0
                let total = max(1, preparedSamples.count)

                while offset < preparedSamples.count {
                    if Task.isCancelled { break }
                    let count = min(chunkSize, preparedSamples.count - offset)
                    guard let inBuf = AVAudioPCMBuffer(
                        pcmFormat: srcFormat,
                        frameCapacity: AVAudioFrameCount(count)
                    ) else { break }
                    inBuf.frameLength = AVAudioFrameCount(count)
                    if let dst = inBuf.floatChannelData?[0] {
                        preparedSamples.withUnsafeBufferPointer { ptr in
                            if let base = ptr.baseAddress {
                                dst.update(from: base.advanced(by: offset), count: count)
                            }
                        }
                    }

                    let outCap = AVAudioFrameCount(count) + 128
                    guard let outBuf = AVAudioPCMBuffer(pcmFormat: bestFormat, frameCapacity: outCap) else {
                        break
                    }
                    var provided = false
                    var convErr: NSError?
                    converter.convert(to: outBuf, error: &convErr) { _, outStatus in
                        if provided {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        provided = true
                        outStatus.pointee = .haveData
                        return inBuf
                    }
                    if outBuf.frameLength > 0 {
                        inputBuilder.yield(AnalyzerInput(buffer: outBuf))
                    }
                    offset += count
                    onProgress(Double(offset) / Double(total))
                }
                inputBuilder.finish()
            }

            let _ = try await analyzer.analyzeSequence(inputSequence)
            await feedTask.value
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await resultsTask.value
        } catch {
            inputBuilder.finish()
            resultsTask.cancel()
            throw error
        }
    }

    // MARK: - Window Overlap Merging & Helpers

    /// 合并带 1.6s 重叠窗口的连续识别词元，消除边界重复词
    private static func mergeOverlappingTokens(
        existing: [VoiceTimedToken],
        incoming: [VoiceTimedToken]
    ) -> [VoiceTimedToken] {
        guard !existing.isEmpty else { return incoming }
        guard !incoming.isEmpty else { return existing }

        let prevTailTime = existing.last?.endTime ?? 0
        // 丢弃新窗口中严格落入上一窗口中点之前的重叠词（保留交界附近更完整的最新上下文）
        let cutoff = max(0.0, prevTailTime - 0.85)
        var result = existing.filter { $0.endTime <= cutoff + 0.35 }
        let keptTailText = result.suffix(6).map(\.text).joined()

        var skippingOverlap = true
        for token in incoming {
            if skippingOverlap {
                if token.startTime < cutoff - 0.2 {
                    continue
                }
                // 如果边界字面与上一窗口结尾重叠则跳过
                let cleanTok = stripPunctuation(token.text)
                if !cleanTok.isEmpty,
                   token.startTime <= prevTailTime + 0.35,
                   stripPunctuation(keptTailText).hasSuffix(cleanTok) {
                    continue
                }
                skippingOverlap = false
            }
            result.append(token)
        }
        return result
    }

    static func joinTokensCleanly(_ tokens: [VoiceTimedToken]) -> String {
        var combined = ""
        for token in tokens {
            let piece = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if combined.isEmpty {
                combined = piece
            } else if let lastScalar = combined.unicodeScalars.last,
                      let firstScalar = piece.unicodeScalars.first,
                      lastScalar.isASCII && CharacterSet.alphanumerics.contains(lastScalar),
                      firstScalar.isASCII && CharacterSet.alphanumerics.contains(firstScalar) {
                combined += " " + piece
            } else {
                combined += piece
            }
        }
        return combined
    }

    private static func stripPunctuation(_ text: String) -> String {
        let punct = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        return String(text.unicodeScalars.filter { !punct.contains($0) })
    }

    private static func isIgnorableNoSpeechError(_ error: NSError) -> Bool {
        // Apple Speech 对无语音或极短轻声片段常见返回 1110 / 203 / 216 / 301
        if error.domain == "kAFAssistantErrorDomain" && [1110, 203, 216, 1101].contains(error.code) {
            return true
        }
        if error.domain == "kLSRErrorDomain" && [201, 203, 301].contains(error.code) {
            return true
        }
        let desc = error.localizedDescription.lowercased()
        return desc.contains("no speech") || desc.contains("未检测到")
    }
}
