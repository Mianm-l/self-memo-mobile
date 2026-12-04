import AVFoundation
import Foundation
import UIKit

/// 实时草稿字幕条目（前台可见，切后台/熄屏时自动静默缓冲不打断录音）
struct VoiceLiveDraftLine: Identifiable, Equatable {
    let id = UUID()
    let timestamp: TimeInterval
    let text: String
    let isSoftVoice: Bool
    let boostDB: Float
}

enum VoiceRecorderError: LocalizedError {
    case permissionDenied
    case audioEngineFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未开启麦克风权限，请到 设置 → 随手备忘 → 麦克风 中允许访问。"
        case .audioEngineFailed(let detail):
            return "录音启动失败：\(detail)"
        }
    }
}

/// 仅在串行音频队列上读写的后台音频管线状态，与 MainActor 彻底解耦
private final class VoiceAudioPipelineState: @unchecked Sendable {
    var outputFile: AVAudioFile?
    var outputURL: URL?
    var streamingEnhancer: VoiceAudioEnhancer.StreamingProcessor?
    var tapToOutputConverter: AVAudioConverter?
    var tapSourceFormat: AVAudioFormat?
    var recordedSamplesCount: Int64 = 0
    let targetSampleRate: Double = 44100.0

    var draftBuffer16k: [Float] = []
    var draftSegmentStartTime: TimeInterval = 0
    var draftPeakBoostDB: Float = 0
    var draftSilenceFrames: Int = 0
    var isTranscribingDraft = false
    var isAppInBackground = false
    var customHotwords: [String] = []
    var wordCorrections: [VoiceWordCorrectionRule] = []

    func reset() {
        outputFile = nil
        outputURL = nil
        streamingEnhancer = nil
        tapToOutputConverter = nil
        tapSourceFormat = nil
        recordedSamplesCount = 0
        draftBuffer16k.removeAll(keepingCapacity: false)
        draftSegmentStartTime = 0
        draftPeakBoostDB = 0
        draftSilenceFrames = 0
        isTranscribingDraft = false
    }
}

/// 面向手持会议场景的高可靠录音引擎：支持熄屏/切后台继续录、实时弱声双轨电平与前景滚屏预览
@MainActor
final class VoiceRecorderEngine: ObservableObject {
    @Published var isRecording = false
    @Published var isPaused = false
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var rawDB: Float = -60
    @Published var enhancedDB: Float = -60
    @Published var appliedBoostDB: Float = 0
    @Published var activeInputName: String = "内置麦克风"
    @Published var markedTimestamps: [TimeInterval] = []
    @Published var liveDraftLines: [VoiceLiveDraftLine] = []
    @Published var interruptionNotice: String? = nil
    @Published var errorMessage: String? = nil

    @Published var preset: VoiceCapturePreset = .handheldSoftVoice
    @Published var sensitivity: VoiceSensitivityLevel = .strong

    private var audioEngine: AVAudioEngine?
    private let audioQueue = DispatchQueue(label: "com.mouse.memo.voiceRecorder", qos: .userInitiated)
    private let pipeline = VoiceAudioPipelineState()

    private var pausedByInterruption = false
    private var timerTask: Task<Void, Never>?
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []
    private var preferBuiltInMic = true

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func startRecording(
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        preferBuiltInMic: Bool,
        customHotwords: [String],
        wordCorrections: [VoiceWordCorrectionRule] = []
    ) async -> Bool {
        guard !isRecording else { return true }
        self.preset = preset
        self.sensitivity = sensitivity
        self.preferBuiltInMic = preferBuiltInMic
        self.errorMessage = nil
        self.interruptionNotice = nil

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            errorMessage = VoiceRecorderError.permissionDenied.localizedDescription
            return false
        }

        // 若尚未授权语音识别，顺便申请（即便被拒绝仍可正常保存本地录音）
        _ = await VoiceOfflineTranscriber.requestSpeechAuthorization()

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-rec-\(UUID().uuidString).caf")
        if FileManager.default.fileExists(atPath: tempURL.path) {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let inBackground = UIApplication.shared.applicationState == .background
        do {
            try configureAudioSession()
            try prepareAndStartEngine(
                writingTo: tempURL,
                inBackground: inBackground,
                customHotwords: customHotwords,
                wordCorrections: wordCorrections
            )
        } catch {
            errorMessage = VoiceRecorderError.audioEngineFailed(error.localizedDescription).localizedDescription
            cleanupSessionAndEngine()
            return false
        }

        isRecording = true
        isPaused = false
        elapsedSeconds = 0
        markedTimestamps = []
        liveDraftLines = []
        registerNotifications()
        startElapsedTimer()
        return true
    }

    func updateLiveConfig(preset: VoiceCapturePreset, sensitivity: VoiceSensitivityLevel) {
        self.preset = preset
        self.sensitivity = sensitivity
        let newPreset = preset
        let newSensitivity = sensitivity
        let state = pipeline
        audioQueue.async {
            state.streamingEnhancer?.updateConfig(preset: newPreset, sensitivity: newSensitivity)
        }
        if isRecording {
            applyPreferredHardwareInputGain()
        }
    }

    func addStarBookmark() {
        guard isRecording else { return }
        let stamp = elapsedSeconds
        if let last = markedTimestamps.last, abs(last - stamp) < 1.5 {
            return
        }
        markedTimestamps.append(stamp)
    }

    func pauseRecording() {
        guard isRecording, !isPaused else { return }
        audioEngine?.pause()
        isPaused = true
        rawDB = -60
        enhancedDB = -60
        appliedBoostDB = 0
    }

    func resumeRecording() {
        guard isRecording, isPaused else { return }
        do {
            try configureAudioSession()
            try audioEngine?.start()
            isPaused = false
            pausedByInterruption = false
            interruptionNotice = nil
        } catch {
            errorMessage = "恢复录音失败：\(error.localizedDescription)"
        }
    }

    func finishRecording() async -> (url: URL, bookmarks: [TimeInterval], duration: TimeInterval)? {
        guard isRecording else { return nil }
        let bookmarks = markedTimestamps
        let duration = elapsedSeconds

        stopTimersAndObservers()
        let savedURL = await stopEngineAndFlushFile()
        resetPublishedState()

        guard let savedURL, FileManager.default.fileExists(atPath: savedURL.path) else {
            return nil
        }
        return (savedURL, bookmarks, duration)
    }

    func cancelRecording() async {
        guard isRecording else { return }
        stopTimersAndObservers()
        let savedURL = await stopEngineAndFlushFile()
        if let savedURL {
            try? FileManager.default.removeItem(at: savedURL)
        }
        resetPublishedState()
    }

    // MARK: - Audio Session & Engine

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        var options: AVAudioSession.CategoryOptions = [.defaultToSpeaker]
        if preferBuiltInMic {
            options.insert(.allowBluetoothA2DP)
        } else {
            #if compiler(>=6.2)
            options.insert(.allowBluetoothHFP)
            #else
            options.insert(.allowBluetooth)
            #endif
        }

        // .measurement 模式禁用系统默认高阈值噪声门限，防止领导气声/轻声被当作环境噪声直接掐掉
        try session.setCategory(.playAndRecord, mode: .measurement, options: options)
        try? session.setPreferredSampleRate(pipeline.targetSampleRate)
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: [])

        if preferBuiltInMic,
           let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }

        applyPreferredHardwareInputGain()
        refreshActiveInputName()
    }

    private func applyPreferredHardwareInputGain() {
        let session = AVAudioSession.sharedInstance()
        guard session.isInputGainSettable else { return }
        let targetGain: Float
        switch preset {
        case .handheldSoftVoice, .tabletopFarField:
            targetGain = sensitivity == .strong ? 0.94 : 0.86
        case .balancedStandard:
            targetGain = 0.76
        }
        try? session.setInputGain(targetGain)
    }

    private func refreshActiveInputName() {
        let name = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName
        activeInputName = (name?.isEmpty == false ? name : nil) ?? "内置麦克风"
    }

    private func prepareAndStartEngine(
        writingTo url: URL,
        inBackground: Bool,
        customHotwords: [String],
        wordCorrections: [VoiceWordCorrectionRule]
    ) throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw VoiceAudioEnhancerError.unreadableAudio
        }

        guard let writeFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: pipeline.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw VoiceAudioEnhancerError.converterInitFailed
        }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: pipeline.targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let enhancer = VoiceAudioEnhancer.StreamingProcessor(
            sampleRate: pipeline.targetSampleRate,
            preset: preset,
            sensitivity: sensitivity
        )

        let state = pipeline
        audioQueue.sync {
            state.reset()
            state.outputFile = file
            state.outputURL = url
            state.streamingEnhancer = enhancer
            state.tapSourceFormat = hwFormat
            state.tapToOutputConverter = AVAudioConverter(from: hwFormat, to: writeFormat)
            state.isAppInBackground = inBackground
            state.customHotwords = customHotwords
            state.wordCorrections = wordCorrections
        }

        let queue = audioQueue
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
            queue.async {
                Self.processIncomingTapBuffer(
                    buffer,
                    targetFormat: writeFormat,
                    state: state,
                    queue: queue,
                    owner: self
                )
            }
        }

        engine.prepare()
        try engine.start()
        self.audioEngine = engine
    }

    private nonisolated static func processIncomingTapBuffer(
        _ buffer: AVAudioPCMBuffer,
        targetFormat: AVAudioFormat,
        state: VoiceAudioPipelineState,
        queue: DispatchQueue,
        owner: VoiceRecorderEngine?
    ) {
        guard let outputFile = state.outputFile, buffer.frameLength > 0 else { return }

        let convertedBuffer: AVAudioPCMBuffer
        if abs(buffer.format.sampleRate - targetFormat.sampleRate) < 1.0 && buffer.format.channelCount == 1 {
            convertedBuffer = buffer
        } else {
            if state.tapSourceFormat != buffer.format || state.tapToOutputConverter == nil {
                state.tapSourceFormat = buffer.format
                state.tapToOutputConverter = AVAudioConverter(from: buffer.format, to: targetFormat)
            }
            guard let converter = state.tapToOutputConverter else { return }
            let ratio = targetFormat.sampleRate / max(1.0, buffer.format.sampleRate)
            let outCap = max(AVAudioFrameCount(512), AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCap) else { return }
            var provided = false
            var convError: NSError?
            converter.convert(to: outBuf, error: &convError) { _, outStatus in
                if provided {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                outStatus.pointee = .haveData
                return buffer
            }
            guard outBuf.frameLength > 0 else { return }
            convertedBuffer = outBuf
        }

        try? outputFile.write(from: convertedBuffer)

        let count = Int(convertedBuffer.frameLength)
        guard count > 0, let channelPtr = convertedBuffer.floatChannelData?[0] else { return }
        let samples44k = Array(UnsafeBufferPointer(start: channelPtr, count: count))
        let prevTime = Double(state.recordedSamplesCount) / state.targetSampleRate
        state.recordedSamplesCount += Int64(count)

        guard let processed = state.streamingEnhancer?.process(samples: samples44k) else { return }
        let rDB = processed.rawDB
        let eDB = processed.enhancedDB
        let bDB = processed.boostDB
        let durationNow = Double(state.recordedSamplesCount) / state.targetSampleRate

        Task { @MainActor [weak owner] in
            guard let owner, owner.isRecording, !owner.isPaused else { return }
            owner.rawDB = rDB
            owner.enhancedDB = eDB
            owner.appliedBoostDB = bDB
            owner.elapsedSeconds = durationNow
        }

        if !state.isAppInBackground {
            accumulateDraftAudio(
                enhanced44k: processed.enhanced,
                rawDB: rDB,
                boostDB: bDB,
                bufferStartTime: prevTime,
                state: state,
                queue: queue,
                owner: owner
            )
        } else if !state.draftBuffer16k.isEmpty {
            state.draftBuffer16k.removeAll(keepingCapacity: false)
        }
    }

    private nonisolated static func accumulateDraftAudio(
        enhanced44k: [Float],
        rawDB: Float,
        boostDB: Float,
        bufferStartTime: TimeInterval,
        state: VoiceAudioPipelineState,
        queue: DispatchQueue,
        owner: VoiceRecorderEngine?
    ) {
        let step = state.targetSampleRate / 16000.0
        var decimated: [Float] = []
        decimated.reserveCapacity(Int(Double(enhanced44k.count) / step) + 1)
        var pos = 0.0
        while Int(pos) < enhanced44k.count {
            decimated.append(enhanced44k[Int(pos)])
            pos += step
        }

        if state.draftBuffer16k.isEmpty {
            state.draftSegmentStartTime = bufferStartTime
            state.draftPeakBoostDB = 0
            state.draftSilenceFrames = 0
        }
        state.draftBuffer16k.append(contentsOf: decimated)
        if rawDB < -27.5 && boostDB >= 6.0 {
            state.draftPeakBoostDB = max(state.draftPeakBoostDB, boostDB)
        }

        if rawDB < -44.0 {
            state.draftSilenceFrames += 1
        } else {
            state.draftSilenceFrames = 0
        }

        let bufferedSeconds = Double(state.draftBuffer16k.count) / 16000.0
        let shouldFlush = !state.isTranscribingDraft && (
            (bufferedSeconds >= 4.5 && state.draftSilenceFrames >= 16) ||
            bufferedSeconds >= 11.5
        )
        guard shouldFlush else { return }

        let slice = state.draftBuffer16k
        let sliceStart = state.draftSegmentStartTime
        let boost = state.draftPeakBoostDB
        let hotwords = state.customHotwords
        let corrections = state.wordCorrections
        state.draftBuffer16k.removeAll(keepingCapacity: true)
        state.draftSilenceFrames = 0
        state.draftPeakBoostDB = 0
        state.isTranscribingDraft = true

        Task.detached(priority: .utility) {
            defer {
                queue.async {
                    state.isTranscribingDraft = false
                }
            }
            guard VoiceOfflineTranscriber.isOnDeviceChineseReady else { return }
            guard let result = try? await VoiceOfflineTranscriber.transcribeSamples16k(
                slice,
                contextualStrings: hotwords
            ) else { return }

            let corrected = VoiceTranscriptCorrector.correctPlainText(
                result.text,
                hotwords: hotwords,
                speakerNames: [],
                corrections: corrections,
                normalizeBreaks: true
            )
            let clean = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            let line = VoiceLiveDraftLine(
                timestamp: sliceStart,
                text: clean,
                isSoftVoice: boost >= 6.0,
                boostDB: boost
            )
            await MainActor.run { [weak owner] in
                guard let owner, owner.isRecording else { return }
                owner.liveDraftLines.append(line)
                if owner.liveDraftLines.count > 30 {
                    owner.liveDraftLines.removeFirst(owner.liveDraftLines.count - 30)
                }
            }
        }
    }

    // MARK: - Notifications & Lifecycle

    private func registerNotifications() {
        let nc = NotificationCenter.default
        let state = pipeline
        let queue = audioQueue

        observers.append(
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                Task { @MainActor [weak self] in
                    self?.handleInterruption(note)
                }
            }
        )

        observers.append(
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleRouteChange()
                }
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                queue.async {
                    state.isAppInBackground = true
                }
            }
        )

        observers.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                queue.async {
                    state.isAppInBackground = false
                }
            }
        )
    }

    private func handleInterruption(_ notification: Notification) {
        guard isRecording,
              let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        switch type {
        case .began:
            if !isPaused {
                pausedByInterruption = true
                pauseRecording()
                interruptionNotice = "通话或语音播放临时占用麦克风，录音已安全保护并暂停"
            }
        case .ended:
            let optValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optValue)
            if pausedByInterruption && options.contains(.shouldResume) {
                resumeRecording()
            } else if pausedByInterruption {
                interruptionNotice = "中断已结束，点击「继续」即可接着当前文件录制"
            }
        @unknown default:
            break
        }
    }

    private func handleRouteChange() {
        refreshActiveInputName()
        guard isRecording, !isPaused, let engine = audioEngine else { return }
        if !engine.isRunning {
            try? configureAudioSession()
            try? engine.start()
        }
    }

    private func startElapsedTimer() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.isRecording, !self.isPaused else { continue }
                self.refreshActiveInputName()
            }
        }
    }

    private func stopTimersAndObservers() {
        timerTask?.cancel()
        timerTask = nil
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func stopEngineAndFlushFile() async -> URL? {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil

        let state = pipeline
        let savedURL = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            audioQueue.async {
                let url = state.outputURL
                if #available(iOS 18.0, *) {
                    state.outputFile?.close()
                }
                state.reset()
                continuation.resume(returning: url)
            }
        }

        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        return savedURL
    }

    private func cleanupSessionAndEngine() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func resetPublishedState() {
        isRecording = false
        isPaused = false
        elapsedSeconds = 0
        rawDB = -60
        enhancedDB = -60
        appliedBoostDB = 0
        markedTimestamps = []
        liveDraftLines = []
        interruptionNotice = nil
    }
}
