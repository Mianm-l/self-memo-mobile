import Foundation
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

enum VoiceSenseVoiceError: LocalizedError {
    case sdkUnavailable
    case modelNotInstalled
    case downloadFailed(String)
    case invalidDownloadedFile(String)

    var errorDescription: String? {
        switch self {
        case .sdkUnavailable:
            return "当前构建未包含 SherpaOnnx 本地推理引擎。"
        case .modelNotInstalled:
            return "SenseVoice 本地中文语音模型尚未下载，请先在「语音备忘设置」点击下载（约 226 MB，纯离线运行）。"
        case .downloadFailed(let msg):
            return "模型下载失败：\(msg)"
        case .invalidDownloadedFile(let name):
            return "下载的模型文件 \(name) 不完整或校验失败，请重试。"
        }
    }
}

#if canImport(SherpaOnnx)
/// 已加载识别器的缓存：同一份模型与语言只加载一次。
/// 模型约 226 MB，每次调用都从磁盘加载要好几秒，详情页「重转这句」尤其明显
private final class SenseVoiceRecognizerCache: @unchecked Sendable {
    static let shared = SenseVoiceRecognizerCache()

    private let lock = NSLock()
    /// 解码的串行锁：同一个识别器并发解码是否安全未能确认，先按不安全处理
    private let decodeLock = NSLock()
    private var cachedKey: String?
    private var cachedRecognizer: SherpaOnnxOfflineRecognizer?

    func recognizer(modelPath: String, tokensPath: String, language: String) -> SherpaOnnxOfflineRecognizer {
        let key = "\(modelPath)|\(tokensPath)|\(language)"
        // 加载期间一直持锁：并发的第二个调用会等这一次加载完直接复用，不会重复加载
        lock.lock()
        defer { lock.unlock() }
        if let cached = cachedRecognizer, cachedKey == key {
            return cached
        }

        let svConfig = sherpaOnnxOfflineSenseVoiceModelConfig(
            model: modelPath,
            language: language,
            useInverseTextNormalization: true
        )
        let modelConfig = sherpaOnnxOfflineModelConfig(
            tokens: tokensPath,
            numThreads: 4,
            provider: "cpu",
            debug: 0,
            senseVoice: svConfig
        )
        let featConfig = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
        // 配置对象是包通过桥接头文件导入的 C 结构体，客户端要用包提供的工厂函数来构造
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: featConfig,
            modelConfig: modelConfig
        )
        let recognizer = SherpaOnnxOfflineRecognizer(config: &config)
        cachedKey = key
        cachedRecognizer = recognizer
        return recognizer
    }

    /// 释放缓存里的识别器。正在使用中的调用自己持有引用，不受影响
    func invalidate() {
        lock.lock()
        cachedKey = nil
        cachedRecognizer = nil
        lock.unlock()
    }

    /// 串行执行解码
    func withExclusiveDecode<T>(_ body: () -> T) -> T {
        decodeLock.lock()
        defer { decodeLock.unlock() }
        return body()
    }
}
#endif

/// 本地开源 SenseVoiceSmall (int8) 端侧语音大模型管理与推理引擎（基于 sherpa-onnx）
enum VoiceSenseVoiceEngine {

    private static let modelFolderName = "sensevoice-small-int8-2025-09-09"
    private static let tokensFileName = "tokens.txt"
    private static let modelFileName = "model.int8.onnx"
    private static let minModelBytes: Int64 = 120_000_000
    private static let minTokensBytes: Int64 = 10_000

    private static let mirrorBaseURLs: [String] = [
        "https://hf-mirror.com/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/resolve/main",
        "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/resolve/main"
    ]

    static var isSDKIntegrated: Bool {
        #if canImport(SherpaOnnx)
        return true
        #else
        return false
        #endif
    }

    static func modelDirectory() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let modelsRoot = appSupport.appendingPathComponent("MouseMemoModels", isDirectory: true)
        let dir = modelsRoot.appendingPathComponent(modelFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        excludeFromBackup(modelsRoot)
        excludeFromBackup(dir)
        return dir
    }

    /// 可重新下载的大型离线模型排除在 iCloud 备份之外
    private static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    static var isModelInstalled: Bool {
        guard isSDKIntegrated, let dir = modelDirectory() else { return false }
        let modelURL = dir.appendingPathComponent(modelFileName)
        let tokensURL = dir.appendingPathComponent(tokensFileName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: modelURL.path),
              fm.fileExists(atPath: tokensURL.path),
              let mSize = (try? modelURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
              let tSize = (try? tokensURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            return false
        }
        return Int64(mSize) >= minModelBytes && Int64(tSize) >= minTokensBytes
    }

    static func modelSizeDescription() -> String {
        guard let dir = modelDirectory() else { return "未下载" }
        let modelURL = dir.appendingPathComponent(modelFileName)
        let tokensURL = dir.appendingPathComponent(tokensFileName)
        let mSize = (try? modelURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let tSize = (try? tokensURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let total = Int64(mSize + tSize)
        guard total >= minModelBytes else { return "未下载（约 226 MB）" }
        let mb = Double(total) / (1024.0 * 1024.0)
        return String(format: "已安装 %.0f MB", mb)
    }

    static func deleteModel() {
        releaseCachedRecognizer()
        guard let dir = modelDirectory() else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// 释放已加载的识别器（约 226 MB 的模型常驻内存）：收到内存警告或删除模型时调用
    static func releaseCachedRecognizer() {
        #if canImport(SherpaOnnx)
        SenseVoiceRecognizerCache.shared.invalidate()
        #endif
    }

    // MARK: - Model Download (China Mirror First + Fallback)

    static func downloadModel(
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        guard let dir = modelDirectory() else {
            throw VoiceSenseVoiceError.downloadFailed("无法创建本地模型存储目录")
        }

        let tokensDest = dir.appendingPathComponent(tokensFileName)
        let modelDest = dir.appendingPathComponent(modelFileName)

        onProgress(0.01, "正在下载词表文件 (tokens.txt)...")
        if !hasValidFile(at: tokensDest, minBytes: minTokensBytes) {
            try await downloadFileWithMirrors(
                fileName: tokensFileName,
                destination: tokensDest,
                minBytes: minTokensBytes
            ) { _ in }
        }

        onProgress(0.03, "正在连接高速镜像下载 SenseVoice 模型（约 226 MB）...")
        if !hasValidFile(at: modelDest, minBytes: minModelBytes) {
            try await downloadFileWithMirrors(
                fileName: modelFileName,
                destination: modelDest,
                minBytes: minModelBytes
            ) { fraction in
                let mb = fraction * 226.1
                onProgress(0.03 + fraction * 0.96, String(format: "正在下载模型 %.1f / 226 MB...", mb))
            }
        }
        excludeFromBackup(tokensDest)
        excludeFromBackup(modelDest)
        onProgress(1.0, "SenseVoice 本地语音大模型已就绪")
    }

    private static func hasValidFile(at url: URL, minBytes: Int64) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else {
            return false
        }
        return Int64(size) >= minBytes
    }

    private static func downloadFileWithMirrors(
        fileName: String,
        destination: URL,
        minBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var lastError: Error? = nil
        for base in mirrorBaseURLs {
            guard let url = URL(string: "\(base)/\(fileName)") else { continue }
            do {
                try await DownloadHelper.download(
                    from: url,
                    to: destination,
                    minBytes: minBytes,
                    fileName: fileName,
                    onProgress: onProgress
                )
                return
            } catch {
                lastError = error
            }
        }
        throw lastError ?? VoiceSenseVoiceError.downloadFailed("所有镜像地址均连接失败，请检查网络")
    }

    // MARK: - On-Device Inference

    /// 用本地 SenseVoiceSmall 对切分并各自归一化后的语音段落进行逐段高精度推理
    static func transcribeSegments(
        raw16k: [Float],
        segments: [VoiceSpeechSegment],
        noiseFloorDB: Float,
        language: String = "auto",
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> [VoiceTimedToken] {
        #if canImport(SherpaOnnx)
        guard isModelInstalled, let dir = modelDirectory() else {
            throw VoiceSenseVoiceError.modelNotInstalled
        }
        let modelPath = dir.appendingPathComponent(modelFileName).path
        let tokensPath = dir.appendingPathComponent(tokensFileName).path

        // 若无有效 VAD 分段，兜底按 16 秒窗口切分整段音频
        let effectiveSegments: [VoiceSpeechSegment]
        if segments.isEmpty && !raw16k.isEmpty {
            let dur = Double(raw16k.count) / 16000.0
            var fallback: [VoiceSpeechSegment] = []
            var cursor = 0.0
            while cursor < dur {
                let end = min(dur, cursor + 16.0)
                if end - cursor >= 0.4 {
                    fallback.append(
                        VoiceSpeechSegment(
                            startTime: cursor,
                            endTime: end,
                            rawRMSDB: -28,
                            enhancedRMSDB: -16,
                            appliedBoostDB: 12,
                            isSoftVoice: false
                        )
                    )
                }
                cursor = end
            }
            effectiveSegments = fallback
        } else {
            effectiveSegments = segments
        }

        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                // 同一份模型只加载一次，后续调用直接复用
                let recognizer = SenseVoiceRecognizerCache.shared.recognizer(
                    modelPath: modelPath,
                    tokensPath: tokensPath,
                    language: language
                )

                var collectedTokens: [VoiceTimedToken] = []
                let total = max(1, effectiveSegments.count)

                for (idx, seg) in effectiveSegments.enumerated() {
                    if Task.isCancelled { break }
                    onProgress(
                        Double(idx) / Double(total),
                        "SenseVoice 本地大模型转写中 (\(idx + 1)/\(total))..."
                    )

                    let slice = VoiceAudioEnhancer.extractNormalizedSlice16k(
                        from: raw16k,
                        startTime: seg.startTime,
                        endTime: seg.endTime,
                        noiseFloorDB: noiseFloorDB
                    )
                    guard slice.count >= 4000 else { continue } // < 0.25s 跳过

                    let result = SenseVoiceRecognizerCache.shared.withExclusiveDecode {
                        recognizer.decode(samples: slice, sampleRate: 16000)
                    }
                    let cleaned = cleanSenseVoiceText(result.text)
                    guard !cleaned.isEmpty else { continue }

                    // 短片段（< 1.2s）若被误识为非中/英/粤语单字感叹词则滤除
                    let lang = result.lang.lowercased()
                    if (seg.endTime - seg.startTime) < 1.2 &&
                        !lang.isEmpty &&
                        !["zh", "en", "yue", "auto"].contains(lang) &&
                        cleaned.count <= 2 {
                        continue
                    }

                    collectedTokens.append(
                        VoiceTimedToken(
                            text: cleaned,
                            startTime: seg.startTime,
                            endTime: seg.endTime,
                            confidence: 0.92,
                            alternatives: []
                        )
                    )
                }

                return collectedTokens
            }
        }.value
        #else
        throw VoiceSenseVoiceError.sdkUnavailable
        #endif
    }

    /// 对单个片段执行 SenseVoice 重转（用于单句点击重转）
    static func transcribeSingleSlice16k(
        _ slice16k: [Float],
        language: String = "auto"
    ) async throws -> String {
        #if canImport(SherpaOnnx)
        guard isModelInstalled, let dir = modelDirectory() else {
            throw VoiceSenseVoiceError.modelNotInstalled
        }
        let modelPath = dir.appendingPathComponent(modelFileName).path
        let tokensPath = dir.appendingPathComponent(tokensFileName).path

        return try await Task.detached(priority: .userInitiated) {
            autoreleasepool {
                // 同一份模型只加载一次：详情页每点一次「重转这句」都会走到这里
                let recognizer = SenseVoiceRecognizerCache.shared.recognizer(
                    modelPath: modelPath,
                    tokensPath: tokensPath,
                    language: language
                )
                let result = SenseVoiceRecognizerCache.shared.withExclusiveDecode {
                    recognizer.decode(samples: slice16k, sampleRate: 16000)
                }
                return cleanSenseVoiceText(result.text)
            }
        }.value
        #else
        throw VoiceSenseVoiceError.sdkUnavailable
        #endif
    }

    static func cleanSenseVoiceText(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"<\|[^|>]+\|>"#, with: "", options: .regularExpression)
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }
}

// MARK: - Streaming Progress Downloader

private final class DownloadHelper: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?

    private init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    static func download(
        from remoteURL: URL,
        to destinationURL: URL,
        minBytes: Int64,
        fileName: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let tempURL = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            let helper = DownloadHelper(onProgress: onProgress)
            helper.continuation = cont
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 600
            let session = URLSession(configuration: cfg, delegate: helper, delegateQueue: nil)
            helper.session = session
            let task = session.downloadTask(with: remoteURL)
            task.resume()
        }

        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize >= minBytes else {
            throw VoiceSenseVoiceError.invalidDownloadedFile(fileName)
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: destinationURL)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let frac = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(frac)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            finish(with: .failure(VoiceSenseVoiceError.downloadFailed("HTTP \(http.statusCode)")))
            return
        }

        let stagedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sv-dl-\(UUID().uuidString)")
        do {
            if FileManager.default.fileExists(atPath: stagedTemp.path) {
                try FileManager.default.removeItem(at: stagedTemp)
            }
            try FileManager.default.moveItem(at: location, to: stagedTemp)
            finish(with: .success(stagedTemp))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        let sess = session
        continuation = nil
        session = nil
        lock.unlock()

        guard let cont else { return }
        sess?.finishTasksAndInvalidate()
        switch result {
        case .success(let url): cont.resume(returning: url)
        case .failure(let err): cont.resume(throwing: err)
        }
    }
}
