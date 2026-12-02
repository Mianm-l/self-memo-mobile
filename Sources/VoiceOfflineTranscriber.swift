import Foundation
import Speech

struct VoiceTranscriptChunkResult {
    let text: String
    let confidence: Float?
}

enum VoiceOfflineTranscriberError: LocalizedError {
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
            return "本机端侧离线中文听写模型尚未就绪。为严格保证录音不出手机，请先到 iPhone 设置 → 通用 → 键盘 中开启「启用听写」等待系统自动下载离线模型后再点「重新转写」。"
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

/// 严格纯端侧离线 Speech 转写器（硬性要求 requiresOnDeviceRecognition = true，绝不外发任何音频）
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

    /// 识别 16kHz 增强后的单段 Float 样本（严格纯端侧，绝不走网络）
    static func transcribeSamples16k(
        _ samples16k: [Float],
        contextualStrings: [String] = []
    ) async throws -> VoiceTranscriptChunkResult {
        guard !samples16k.isEmpty else {
            return VoiceTranscriptChunkResult(text: "", confidence: nil)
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
            contextualStrings: contextualStrings
        )
    }

    private static func transcribeWAVFile(
        at url: URL,
        recognizer: SFSpeechRecognizer,
        contextualStrings: [String]
    ) async throws -> VoiceTranscriptChunkResult {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        if !contextualStrings.isEmpty {
            request.contextualStrings = contextualStrings
        }

        return try await withCheckedThrowingContinuation { continuation in
            let shot = SingleShotResume(continuation)
            var taskRef: SFSpeechRecognitionTask?

            let timeoutTask = Task {
                try? await Task.sleep(for: .seconds(35))
                guard !Task.isCancelled else { return }
                taskRef?.cancel()
                shot.resume(returning: VoiceTranscriptChunkResult(text: "", confidence: nil))
            }

            taskRef = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    timeoutTask.cancel()
                    let text = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let validConfs = result.bestTranscription.segments
                        .map(\.confidence)
                        .filter { $0 > 0 }
                    let avgConf: Float? = validConfs.isEmpty
                        ? nil
                        : validConfs.reduce(0, +) / Float(validConfs.count)
                    shot.resume(returning: VoiceTranscriptChunkResult(text: text, confidence: avgConf))
                    return
                }

                if let error {
                    timeoutTask.cancel()
                    let nsErr = error as NSError
                    if isIgnorableNoSpeechError(nsErr) {
                        shot.resume(returning: VoiceTranscriptChunkResult(text: "", confidence: nil))
                    } else {
                        shot.resume(throwing: error)
                    }
                }
            }
        }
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
