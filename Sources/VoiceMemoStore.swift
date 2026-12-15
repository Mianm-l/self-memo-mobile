import CoreText
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 语音备忘录本地存储与端侧离线处理总控（所有录音、增强音频与转写文本均仅落盘本机）
@MainActor
final class VoiceMemoStore: ObservableObject {

    private struct StoragePayload: Codable {
        var memos: [VoiceMemoRecord]
        var settings: VoiceMemoSettings
    }

    @Published var memos: [VoiceMemoRecord] = []
    @Published var settings = VoiceMemoSettings()
    @Published var processingProgress: [UUID: (fraction: Double, stage: String)] = [:]
    @Published var pendingIncomingAudio: IncomingVoiceAudio? = nil
    @Published var incomingAudioError: String? = nil
    @Published var senseVoiceDownloadProgress: (fraction: Double, status: String)? = nil
    @Published var engineCapability = VoiceEngineCapability(
        senseVoiceSDKReady: VoiceSenseVoiceEngine.isSDKIntegrated,
        senseVoiceModelInstalled: VoiceSenseVoiceEngine.isModelInstalled,
        modernModelSupported: false,
        modernModelInstalled: false,
        legacyOfflineReady: VoiceOfflineTranscriber.isOnDeviceChineseReady,
        speechAuthorized: VoiceOfflineTranscriber.authorizationStatus == .authorized
    )

    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    private static let supportedAudioExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac", "mp4"
    ]

    init() {
        load()
        purgeExpiredImportSnapshots()
        Task {
            await refreshEngineCapability()
        }
    }

    func refreshEngineCapability() async {
        engineCapability = await VoiceOfflineTranscriber.checkCapability()
    }

    func downloadSenseVoiceModel() async throws {
        guard senseVoiceDownloadProgress == nil else { return }
        senseVoiceDownloadProgress = (0.01, "准备下载 SenseVoice 模型...")
        defer { senseVoiceDownloadProgress = nil }
        try await VoiceSenseVoiceEngine.downloadModel { [weak self] fraction, status in
            Task { @MainActor [weak self] in
                self?.senseVoiceDownloadProgress = (fraction, status)
            }
        }
        await refreshEngineCapability()
    }

    // MARK: - URL & Directory Helpers

    private static func rootDirectory() -> URL? {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("MouseMemoVoiceMemos", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func indexFileURL() -> URL? {
        rootDirectory()?.appendingPathComponent("voice-memos-v1.json")
    }

    func memoDirectory(for memoID: UUID) -> URL? {
        guard let root = Self.rootDirectory() else { return nil }
        let dir = root.appendingPathComponent(memoID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func audioURL(for memo: VoiceMemoRecord, track: VoicePlaybackTrack) -> URL? {
        guard let dir = memoDirectory(for: memo.id) else { return nil }
        let fileName = track == .enhanced ? memo.enhancedAudioFileName : memo.rawAudioFileName
        let candidate = dir.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        let fallback = dir.appendingPathComponent(memo.rawAudioFileName)
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    func hasAudioFile(for memo: VoiceMemoRecord, track: VoicePlaybackTrack) -> Bool {
        guard let dir = memoDirectory(for: memo.id) else { return false }
        let fileName = track == .enhanced ? memo.enhancedAudioFileName : memo.rawAudioFileName
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent(fileName).path)
    }

    /// 只检查、不创建目录，供导入前统计使用
    func hasStoredAudioFiles(for memo: VoiceMemoRecord) -> Bool {
        guard let root = Self.rootDirectory() else { return false }
        let dir = root.appendingPathComponent(memo.id.uuidString, isDirectory: true)
        return [memo.rawAudioFileName, memo.enhancedAudioFileName]
            .filter { !$0.isEmpty }
            .contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    // MARK: - 覆盖导入前的音频快照

    private static let importSnapshotPrefix = "import-snapshot-"

    /// 最近一次「全量覆盖」导入前留存的音频快照目录名；没有需要挪走的音频时为 nil
    private(set) var lastImportSnapshotName: String? = nil

    /// 删除超过保留期的导入快照，启动时调用
    func purgeExpiredImportSnapshots() {
        guard let root = Self.rootDirectory() else { return }
        DataFileRecovery.purgeSnapshots(
            in: root,
            prefix: Self.importSnapshotPrefix,
            keepingOnlyLatest: false
        )
    }

    func storageSizeDescription() -> String {
        guard let root = Self.rootDirectory() else { return "0 MB" }
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "0 MB"
        }
        var totalBytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalBytes += Int64(size)
            }
        }
        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    // MARK: - Settings

    func updateSettings(_ newSettings: VoiceMemoSettings) {
        settings = newSettings
        save()
    }

    // MARK: - Recording & External Audio Processing

    /// 完成一次现场录音并启动纯本地双遍弱声增强、声纹聚簇与分句转写
    @discardableResult
    func createAndProcessFromRecording(
        tempCAFURL: URL,
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        bookmarks: [TimeInterval],
        duration: TimeInterval
    ) -> UUID {
        let memoID = UUID()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日 HH:mm"

        let draftMemo = VoiceMemoRecord(
            id: memoID,
            title: "语音备忘 · \(formatter.string(from: Date()))",
            createdAt: Date(),
            duration: duration,
            preset: preset,
            sensitivity: sensitivity,
            diarizationSensitivity: settings.diarizationSensitivity,
            sourceKind: .recorded,
            manualBookmarks: bookmarks,
            processingState: .processing,
            statusNote: "正在做弱声增强与说话人分析..."
        )
        memos.insert(draftMemo, at: 0)
        save()

        launchPipeline(
            memoID: memoID,
            sourceURL: tempCAFURL,
            deleteSourceAfterCopy: true,
            shouldWriteRawM4A: true,
            preset: preset,
            sensitivity: sensitivity,
            diarizationSensitivity: settings.diarizationSensitivity
        )
        return memoID
    }

    /// 导入外部音频文件（文件 App 或微信转发）
    @discardableResult
    func importExternalAudio(from sourceURL: URL, customTitle: String? = nil) -> UUID {
        let memoID = UUID()
        let rawName = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseTitle = (rawName?.isEmpty == false ? rawName : nil)
            ?? sourceURL.deletingPathExtension().lastPathComponent
        let title = baseTitle.isEmpty ? "导入语音备忘" : baseTitle

        let draftMemo = VoiceMemoRecord(
            id: memoID,
            title: title,
            createdAt: Date(),
            duration: 0,
            preset: settings.defaultPreset,
            sensitivity: settings.defaultSensitivity,
            diarizationSensitivity: settings.diarizationSensitivity,
            sourceKind: .imported,
            processingState: .processing,
            statusNote: "正在解析音频并提亮弱声..."
        )
        memos.insert(draftMemo, at: 0)
        save()

        // 先拷贝入沙盒临时文件再释放安全作用域访问
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        let stagedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-import-\(memoID.uuidString).\(sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension)")
        do {
            if FileManager.default.fileExists(atPath: stagedTemp.path) {
                try? FileManager.default.removeItem(at: stagedTemp)
            }
            try FileManager.default.copyItem(at: sourceURL, to: stagedTemp)
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }

            launchPipeline(
                memoID: memoID,
                sourceURL: stagedTemp,
                deleteSourceAfterCopy: true,
                shouldWriteRawM4A: true,
                preset: settings.defaultPreset,
                sensitivity: settings.defaultSensitivity,
                diarizationSensitivity: settings.diarizationSensitivity
            )
        } catch {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
            if let idx = memos.firstIndex(where: { $0.id == memoID }) {
                memos[idx].processingState = .failed
                memos[idx].statusNote = "读取外部音频失败：\(error.localizedDescription)"
                save()
            }
        }
        return memoID
    }

    /// 调整参数后对已有记录重新执行纯本地增强、声纹聚簇与转写
    func reprocessMemo(
        memoID: UUID,
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        diarizationSensitivity: VoiceDiarizationSensitivity
    ) {
        guard let idx = memos.firstIndex(where: { $0.id == memoID }),
              let rawURL = audioURL(for: memos[idx], track: .raw) else { return }

        memos[idx].preset = preset
        memos[idx].sensitivity = sensitivity
        memos[idx].diarizationSensitivity = diarizationSensitivity
        memos[idx].processingState = .processing
        memos[idx].statusNote = "正在按新灵敏度重新提亮弱声并转写..."
        save()

        launchPipeline(
            memoID: memoID,
            sourceURL: rawURL,
            deleteSourceAfterCopy: false,
            shouldWriteRawM4A: false,
            preset: preset,
            sensitivity: sensitivity,
            diarizationSensitivity: diarizationSensitivity
        )
    }

    /// 针对某一句轻声漏字/模糊语句，用更高增益重新切出局部音轨端侧重转
    func retranscribeUtterance(memoID: UUID, utteranceID: UUID) async -> String? {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let uIdx = memos[mIdx].utterances.firstIndex(where: { $0.id == utteranceID }),
              let rawURL = audioURL(for: memos[mIdx], track: .raw) else {
            return "未找到原始录音文件"
        }

        let memo = memos[mIdx]
        let utt = memo.utterances[uIdx]
        let hotwords = settings.customHotwords + memo.speakers.map(\.name)

        do {
            let boostedSlice = try await Task.detached(priority: .userInitiated) {
                try VoiceAudioEnhancer.extractExtraBoostedSlice16k(
                    from: rawURL,
                    startTime: utt.startTime,
                    endTime: utt.endTime,
                    preset: memo.preset,
                    sensitivity: memo.sensitivity
                )
            }.value

            var recognizedText = ""
            var recognizedConf: Float? = nil

            if settings.preferredEngineMode != .localAppleOnly && VoiceSenseVoiceEngine.isModelInstalled {
                let svText = try await VoiceSenseVoiceEngine.transcribeSingleSlice16k(
                    boostedSlice,
                    language: settings.senseVoiceLanguage
                )
                recognizedText = svText
                recognizedConf = 0.92
            } else {
                let result = try await VoiceOfflineTranscriber.transcribeSamples16k(
                    boostedSlice,
                    contextualStrings: hotwords
                )
                recognizedText = result.text
                recognizedConf = result.confidence
            }

            guard let freshMIdx = memos.firstIndex(where: { $0.id == memoID }),
                  let freshUIdx = memos[freshMIdx].utterances.firstIndex(where: { $0.id == utteranceID }) else {
                return nil
            }

            let trimmed = recognizedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let speakerNames = memos[freshMIdx].speakers.map(\.name)
                let corrected = VoiceTranscriptCorrector.correctPlainText(
                    trimmed,
                    hotwords: settings.customHotwords,
                    speakerNames: speakerNames,
                    corrections: settings.wordCorrections
                )
                memos[freshMIdx].utterances[freshUIdx].text = corrected
                memos[freshMIdx].utterances[freshUIdx].confidence = recognizedConf
                memos[freshMIdx].utterances[freshUIdx].isSoftVoice = true
                memos[freshMIdx].utterances[freshUIdx].appliedBoostDB = max(
                    memos[freshMIdx].utterances[freshUIdx].appliedBoostDB,
                    memo.sensitivity.maxBoostDB + 4.0
                )
                syncFullTranscriptFromUtterancesIfNeeded(forIndex: freshMIdx)
                refreshSummary(forIndex: freshMIdx)
                save()
                return nil
            } else {
                return "高敏重转未检出更多清晰字词，可切换「弱声增强」音轨回听并手动补充。"
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func launchPipeline(
        memoID: UUID,
        sourceURL: URL,
        deleteSourceAfterCopy: Bool,
        shouldWriteRawM4A: Bool,
        preset: VoiceCapturePreset,
        sensitivity: VoiceSensitivityLevel,
        diarizationSensitivity: VoiceDiarizationSensitivity
    ) {
        activeTasks[memoID]?.cancel()
        guard let dir = memoDirectory(for: memoID) else { return }

        let rawOutURL = shouldWriteRawM4A ? dir.appendingPathComponent("raw.m4a") : nil
        let enhOutURL = dir.appendingPathComponent("enhanced.m4a")
        let settingsSnapshot = self.settings
        let resolvedCloud = VoiceCloudTranscriber.resolveEndpoint()
        let hotwords = settingsSnapshot.customHotwords
        let wordCorrections = settingsSnapshot.wordCorrections
        let enableOnDeviceLLM = settingsSnapshot.enableOnDeviceLLMPostProcess

        let wantCloudASR = (settingsSnapshot.preferredEngineMode == .cloudAPI) ||
            (settingsSnapshot.preferredEngineMode == .auto && settingsSnapshot.cloudEnabled && settingsSnapshot.cloudUseForASR)
        let canTryCloudASR = wantCloudASR && resolvedCloud.hasValidKeyAndURL && resolvedCloud.asrTransport != .none

        let wantCloudLLM = (settingsSnapshot.cloudEnabled || settingsSnapshot.preferredEngineMode == .cloudAPI) &&
            settingsSnapshot.cloudUseForSummary &&
            resolvedCloud.hasValidKeyAndURL &&
            !resolvedCloud.llmModel.isEmpty

        let existingMemo = memos.first(where: { $0.id == memoID })
        let existingBookmarks = existingMemo?.manualBookmarks ?? []
        let existingManualKeySentences = existingMemo?.manualKeySentences ?? []
        let existingSpeakers = existingMemo?.speakers ?? []
        let existingTitle = existingMemo?.title
        let createdAt = existingMemo?.createdAt ?? Date()

        processingProgress[memoID] = (0.08, "正在双遍提亮弱声并准备低失真识别音轨...")

        activeTasks[memoID] = Task { [weak self] in
            guard let self else { return }

            do {
                let report = try await Task.detached(priority: .userInitiated) {
                    try VoiceAudioEnhancer.processAndEnhanceFile(
                        sourceURL: sourceURL,
                        rawM4AOutputURL: rawOutURL,
                        enhancedM4AOutputURL: enhOutURL,
                        preset: preset,
                        sensitivity: sensitivity
                    )
                }.value

                if deleteSourceAfterCopy {
                    try? FileManager.default.removeItem(at: sourceURL)
                }

                guard !Task.isCancelled else { return }
                if let idx = self.memos.firstIndex(where: { $0.id == memoID }) {
                    self.memos[idx].duration = report.duration
                    self.memos[idx].noiseFloorDB = report.noiseFloorDB
                    self.save()
                }
                self.processingProgress[memoID] = (0.30, "正在提取声纹特征区分多人发言...")

                let diarization = await Task.detached(priority: .userInitiated) {
                    VoiceSpeakerClusterer.clusterSpeakers(
                        raw16k: report.raw16k,
                        segments: report.segments,
                        sensitivity: diarizationSensitivity
                    )
                }.value

                guard !Task.isCancelled else { return }

                // 若本地已有重命名的说话人档案且数量接近，尽力沿用自定义名称（重转时不丢失称呼）
                let resolvedSpeakers = Self.preserveCustomSpeakerNames(
                    newSpeakers: diarization.speakers,
                    existingSpeakers: existingSpeakers
                )

                let capability = await VoiceOfflineTranscriber.checkCapability()
                self.engineCapability = capability

                if !canTryCloudASR && !capability.anyLocalEngineReady {
                    self.applyAudioAndDiarizationOnly(
                        memoID: memoID,
                        report: report,
                        diarization: VoiceDiarizationResult(
                            speakers: resolvedSpeakers,
                            segmentSpeakerIDs: diarization.segmentSpeakerIDs,
                            segmentPitchHz: diarization.segmentPitchHz
                        ),
                        bookmarks: existingBookmarks,
                        state: .needsOfflineModel,
                        note: VoiceOfflineTranscriberError.onDeviceModelUnavailable.localizedDescription
                    )
                    return
                }

                let speakerNames = resolvedSpeakers.map(\.name)
                let asrHotwords = Array(Set(hotwords + speakerNames.filter { !$0.hasPrefix("说话人") }))

                var cloudFallbackNotice = ""
                var fullResult: VoiceFullTranscriptionResult? = nil

                if canTryCloudASR {
                    do {
                        let cloudTokens = try await VoiceCloudTranscriber.transcribeAudio(
                            asr16k: report.asr16k,
                            segments: report.segments,
                            hotwords: asrHotwords,
                            endpoint: resolvedCloud
                        ) { [weak self] fraction, stage in
                            Task { @MainActor [weak self] in
                                guard let self, self.activeTasks[memoID] != nil else { return }
                                self.processingProgress[memoID] = (fraction, stage)
                            }
                        }
                        if !cloudTokens.isEmpty {
                            fullResult = VoiceFullTranscriptionResult(
                                fullText: VoiceOfflineTranscriber.joinTokensCleanly(cloudTokens),
                                tokens: cloudTokens,
                                engine: .cloudAPI,
                                averageConfidence: 0.96,
                                rescuedSegmentCount: 0
                            )
                        }
                    } catch {
                        if capability.anyLocalEngineReady {
                            cloudFallbackNotice = "云端语音暂不可用（\(error.localizedDescription)），已自动改用本地引擎完成转写"
                        } else {
                            throw error
                        }
                    }
                }

                if fullResult == nil {
                    fullResult = try await VoiceOfflineTranscriber.transcribeFullAudio(
                        raw16k: report.raw16k,
                        asr16k: report.asr16k,
                        enhanced16k: report.enhanced16k,
                        noiseFloorDB: report.noiseFloorDB,
                        segments: report.segments,
                        preferredMode: settingsSnapshot.preferredEngineMode,
                        senseVoiceLanguage: settingsSnapshot.senseVoiceLanguage,
                        contextualStrings: asrHotwords
                    ) { [weak self] fraction, stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.activeTasks[memoID] != nil else { return }
                            self.processingProgress[memoID] = (fraction, stage)
                        }
                    }
                }

                guard let finalASRResult = fullResult, !Task.isCancelled else { return }
                self.processingProgress[memoID] = (0.86, "正在校准同音错词并排版全文...")

                // 第 1 步：词元级 N-best 替换 + 跨词错词/同音热词对齐
                let correctedTokens = VoiceTranscriptCorrector.correctTokens(
                    finalASRResult.tokens,
                    hotwords: hotwords,
                    speakerNames: speakerNames,
                    corrections: wordCorrections
                )

                // 第 2 步：基于精确时间戳将连续全文词元映射回说话人时间轴（再合并同人短停顿）
                let utterances = Self.buildAlignedUtterances(
                    tokens: correctedTokens,
                    segments: report.segments,
                    diarization: VoiceDiarizationResult(
                        speakers: resolvedSpeakers,
                        segmentSpeakerIDs: diarization.segmentSpeakerIDs,
                        segmentPitchHz: diarization.segmentPitchHz
                    ),
                    bookmarks: existingBookmarks,
                    hotwords: hotwords,
                    speakerNames: speakerNames,
                    corrections: wordCorrections
                )

                // 第 3 步：拼接全文、规则断句与排版，必要时调用云端或端侧大模型做错词语义微调
                let rawJoined = VoiceOfflineTranscriber.joinTokensCleanly(correctedTokens)
                let ruleCorrectedFull = VoiceTranscriptCorrector.correctPlainText(
                    rawJoined.isEmpty ? finalASRResult.fullText : rawJoined,
                    hotwords: hotwords,
                    speakerNames: speakerNames,
                    corrections: wordCorrections,
                    normalizeBreaks: true
                )
                let formattedFull = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(ruleCorrectedFull)

                let finalFullTranscript: String
                if wantCloudLLM {
                    self.processingProgress[memoID] = (0.90, "正在用云端大模型深度校对错别字...")
                    finalFullTranscript = await VoiceCloudTranscriber.proofreadTranscript(
                        formattedFull,
                        hotwords: hotwords,
                        speakerNames: speakerNames,
                        endpoint: resolvedCloud
                    )
                } else {
                    finalFullTranscript = await VoiceTranscriptCorrector.refineTranscriptWithOnDeviceLLMIfAvailable(
                        formattedFull,
                        hotwords: hotwords,
                        speakerNames: speakerNames,
                        enabled: enableOnDeviceLLM
                    )
                }

                guard !Task.isCancelled else { return }
                self.processingProgress[memoID] = (0.94, "正在识别重点语句与待办事项...")

                var summary: VoiceSummaryOutput? = nil
                if wantCloudLLM {
                    summary = await VoiceCloudTranscriber.extractSummary(
                        fullTranscript: finalFullTranscript,
                        utterances: utterances,
                        speakers: resolvedSpeakers,
                        manualBookmarks: existingBookmarks,
                        manualKeySentences: existingManualKeySentences,
                        customHotwords: hotwords,
                        createdAt: createdAt,
                        existingTitle: existingTitle,
                        endpoint: resolvedCloud
                    )
                }
                if summary == nil {
                    summary = await VoiceSummaryExtractor.extractEnhancedAsync(
                        fullTranscript: finalFullTranscript,
                        from: utterances,
                        speakers: resolvedSpeakers,
                        manualBookmarks: existingBookmarks,
                        manualKeySentences: existingManualKeySentences,
                        customHotwords: hotwords,
                        createdAt: createdAt,
                        existingTitle: existingTitle,
                        enableLLM: enableOnDeviceLLM
                    )
                }
                let finalSummary = summary!

                if let idx = self.memos.firstIndex(where: { $0.id == memoID }) {
                    self.memos[idx].duration = report.duration
                    self.memos[idx].noiseFloorDB = report.noiseFloorDB
                    self.memos[idx].speakers = resolvedSpeakers
                    self.memos[idx].utterances = utterances
                    self.memos[idx].fullTranscript = finalFullTranscript
                    self.memos[idx].transcriberEngine = finalASRResult.engine
                    self.memos[idx].keyPoints = finalSummary.keyPoints
                    self.memos[idx].actionItems = finalSummary.actionItems
                    self.memos[idx].keywords = finalSummary.keywords
                    self.memos[idx].title = finalSummary.suggestedTitle
                    self.memos[idx].processingState = .ready
                    if utterances.isEmpty && finalFullTranscript.isEmpty {
                        self.memos[idx].statusNote = "未检测到清晰人声，可切换「弱声增强」音轨试听或调高灵敏度重转"
                    } else {
                        self.memos[idx].statusNote = cloudFallbackNotice
                    }
                    self.save()
                }
                self.processingProgress.removeValue(forKey: memoID)
                self.activeTasks.removeValue(forKey: memoID)
            } catch let err as VoiceOfflineTranscriberError where err == .onDeviceModelUnavailable || err == .permissionDenied {
                if let idx = self.memos.firstIndex(where: { $0.id == memoID }) {
                    self.memos[idx].processingState = .needsOfflineModel
                    self.memos[idx].statusNote = err.localizedDescription
                    self.save()
                }
                self.processingProgress.removeValue(forKey: memoID)
                self.activeTasks.removeValue(forKey: memoID)
            } catch {
                if deleteSourceAfterCopy,
                   let idx = self.memos.firstIndex(where: { $0.id == memoID }),
                   let rawOutURL,
                   !FileManager.default.fileExists(atPath: rawOutURL.path),
                   FileManager.default.fileExists(atPath: sourceURL.path) {
                    let fallbackName = sourceURL.pathExtension.isEmpty ? "raw.caf" : "raw.\(sourceURL.pathExtension)"
                    let fallbackURL = dir.appendingPathComponent(fallbackName)
                    if (try? FileManager.default.moveItem(at: sourceURL, to: fallbackURL)) != nil {
                        self.memos[idx].rawAudioFileName = fallbackName
                    }
                } else if deleteSourceAfterCopy {
                    try? FileManager.default.removeItem(at: sourceURL)
                }

                if let idx = self.memos.firstIndex(where: { $0.id == memoID }) {
                    self.memos[idx].processingState = .failed
                    self.memos[idx].statusNote = error.localizedDescription
                    self.save()
                }
                self.processingProgress.removeValue(forKey: memoID)
                self.activeTasks.removeValue(forKey: memoID)
            }
        }
    }

    private static func preserveCustomSpeakerNames(
        newSpeakers: [VoiceSpeakerProfile],
        existingSpeakers: [VoiceSpeakerProfile]
    ) -> [VoiceSpeakerProfile] {
        guard !existingSpeakers.isEmpty else { return newSpeakers }
        return newSpeakers.enumerated().map { idx, sp in
            guard idx < existingSpeakers.count else { return sp }
            let old = existingSpeakers[idx]
            var copy = sp
            if !old.name.hasPrefix("说话人") {
                copy.name = old.name
                copy.isPriority = old.isPriority
            }
            return copy
        }
    }

    /// 将连续全文词元按时间戳对齐到说话人段落，并合并同说话人的短停顿片段避免时间轴碎裂
    private static func buildAlignedUtterances(
        tokens: [VoiceTimedToken],
        segments: [VoiceSpeechSegment],
        diarization: VoiceDiarizationResult,
        bookmarks: [TimeInterval],
        hotwords: [String],
        speakerNames: [String],
        corrections: [VoiceWordCorrectionRule]
    ) -> [VoiceUtterance] {
        guard !segments.isEmpty else {
            guard !tokens.isEmpty else { return [] }
            let speakerID = diarization.speakers.first?.id ?? UUID()
            let text = VoiceTranscriptCorrector.correctPlainText(
                VoiceOfflineTranscriber.joinTokensCleanly(tokens),
                hotwords: hotwords,
                speakerNames: speakerNames,
                corrections: corrections
            )
            return [
                VoiceUtterance(
                    speakerID: speakerID,
                    startTime: tokens.first?.startTime ?? 0,
                    endTime: tokens.last?.endTime ?? 1,
                    text: text,
                    confidence: nil
                )
            ]
        }

        // 为每个词元找到重叠度最大或最近的声学段落索引
        var bucketTokens = [[VoiceTimedToken]](repeating: [], count: segments.count)
        for token in tokens {
            let mid = (token.startTime + token.endTime) * 0.5
            var bestIdx: Int? = nil
            var bestOverlap: TimeInterval = -1.0

            for (sIdx, seg) in segments.enumerated() {
                let overlap = min(token.endTime, seg.endTime + 0.15) - max(token.startTime, seg.startTime - 0.15)
                if overlap > 0 && overlap > bestOverlap {
                    bestOverlap = overlap
                    bestIdx = sIdx
                }
            }

            if bestIdx == nil {
                var minDist: TimeInterval = .greatestFiniteMagnitude
                for (sIdx, seg) in segments.enumerated() {
                    let dist: TimeInterval
                    if mid < seg.startTime {
                        dist = seg.startTime - mid
                    } else if mid > seg.endTime {
                        dist = mid - seg.endTime
                    } else {
                        dist = 0
                    }
                    if dist < minDist {
                        minDist = dist
                        bestIdx = sIdx
                    }
                }
            }

            if let hitIdx = bestIdx {
                bucketTokens[hitIdx].append(token)
            }
        }

        var rawUtterances: [VoiceUtterance] = []
        rawUtterances.reserveCapacity(segments.count)

        for (i, seg) in segments.enumerated() {
            let segTokens = bucketTokens[i]
            let joined = VoiceOfflineTranscriber.joinTokensCleanly(segTokens)
            let cleanedText = VoiceTranscriptCorrector.correctPlainText(
                joined,
                hotwords: hotwords,
                speakerNames: speakerNames,
                corrections: corrections,
                normalizeBreaks: true
            )
            let confs = segTokens.compactMap(\.confidence).filter { $0 > 0 }
            let avgConf: Float? = confs.isEmpty ? nil : confs.reduce(0, +) / Float(confs.count)

            let speakerID = i < diarization.segmentSpeakerIDs.count
                ? diarization.segmentSpeakerIDs[i]
                : (diarization.speakers.first?.id ?? UUID())
            let pitchHz = i < diarization.segmentPitchHz.count ? diarization.segmentPitchHz[i] : nil
            let isStarred = bookmarks.contains {
                $0 >= seg.startTime - 2.0 && $0 <= seg.endTime + 2.0
            }

            rawUtterances.append(
                VoiceUtterance(
                    speakerID: speakerID,
                    startTime: seg.startTime,
                    endTime: seg.endTime,
                    text: cleanedText,
                    confidence: avgConf,
                    rawRMSDB: seg.rawRMSDB,
                    enhancedRMSDB: seg.enhancedRMSDB,
                    appliedBoostDB: seg.appliedBoostDB,
                    isSoftVoice: seg.isSoftVoice,
                    isStarred: isStarred,
                    pitchHz: pitchHz
                )
            )
        }

        // 合并同一说话人停顿 <= 1.35s 且合并后时长 <= 28s 的连续气泡，避免时间轴过于碎裂
        var merged: [VoiceUtterance] = []
        for utt in rawUtterances {
            if let last = merged.last,
               last.speakerID == utt.speakerID,
               (utt.startTime - last.endTime) <= 1.35,
               (utt.endTime - last.startTime) <= 28.0 {
                let mergedText: String
                if last.text.isEmpty {
                    mergedText = utt.text
                } else if utt.text.isEmpty {
                    mergedText = last.text
                } else {
                    let sep = (last.text.last.map { "，。！？；;,.!?".contains($0) } ?? false) ? "" : "，"
                    mergedText = last.text + sep + utt.text
                }

                let mergedConf: Float?
                switch (last.confidence, utt.confidence) {
                case let (.some(a), .some(b)): mergedConf = (a + b) * 0.5
                case let (.some(a), .none): mergedConf = a
                case let (.none, .some(b)): mergedConf = b
                case (.none, .none): mergedConf = nil
                }

                merged[merged.count - 1] = VoiceUtterance(
                    id: last.id,
                    speakerID: last.speakerID,
                    startTime: last.startTime,
                    endTime: utt.endTime,
                    text: mergedText,
                    confidence: mergedConf,
                    rawRMSDB: min(last.rawRMSDB, utt.rawRMSDB),
                    enhancedRMSDB: max(last.enhancedRMSDB, utt.enhancedRMSDB),
                    appliedBoostDB: max(last.appliedBoostDB, utt.appliedBoostDB),
                    isSoftVoice: last.isSoftVoice || utt.isSoftVoice,
                    isStarred: last.isStarred || utt.isStarred,
                    pitchHz: last.pitchHz ?? utt.pitchHz
                )
            } else {
                merged.append(utt)
            }
        }

        return merged
    }

    private func applyAudioAndDiarizationOnly(
        memoID: UUID,
        report: VoiceEnhancementReport,
        diarization: VoiceDiarizationResult,
        bookmarks: [TimeInterval],
        state: VoiceProcessingState,
        note: String
    ) {
        let utterances = report.segments.enumerated().map { idx, seg in
            let speakerID = idx < diarization.segmentSpeakerIDs.count
                ? diarization.segmentSpeakerIDs[idx]
                : (diarization.speakers.first?.id ?? UUID())
            let pitchHz = idx < diarization.segmentPitchHz.count ? diarization.segmentPitchHz[idx] : nil
            let isStarred = bookmarks.contains { $0 >= seg.startTime - 2.0 && $0 <= seg.endTime + 2.0 }
            return VoiceUtterance(
                speakerID: speakerID,
                startTime: seg.startTime,
                endTime: seg.endTime,
                text: "",
                confidence: nil,
                rawRMSDB: seg.rawRMSDB,
                enhancedRMSDB: seg.enhancedRMSDB,
                appliedBoostDB: seg.appliedBoostDB,
                isSoftVoice: seg.isSoftVoice,
                isStarred: isStarred,
                pitchHz: pitchHz
            )
        }
        if let idx = memos.firstIndex(where: { $0.id == memoID }) {
            memos[idx].duration = report.duration
            memos[idx].noiseFloorDB = report.noiseFloorDB
            memos[idx].speakers = diarization.speakers
            memos[idx].utterances = utterances
            memos[idx].processingState = state
            memos[idx].statusNote = note
            save()
        }
        processingProgress.removeValue(forKey: memoID)
        activeTasks.removeValue(forKey: memoID)
    }

    // MARK: - Memo Editing & Speaker Management

    func updateTitle(memoID: UUID, title: String) {
        guard let idx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memos[idx].title = clean
        save()
    }

    func deleteMemo(memoID: UUID) {
        activeTasks[memoID]?.cancel()
        activeTasks.removeValue(forKey: memoID)
        processingProgress.removeValue(forKey: memoID)
        memos.removeAll { $0.id == memoID }
        if let dir = memoDirectory(for: memoID) {
            try? FileManager.default.removeItem(at: dir)
        }
        save()
    }

    func renameSpeaker(memoID: UUID, speakerID: UUID, newName: String) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let sIdx = memos[mIdx].speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memos[mIdx].speakers[sIdx].name = clean
        refreshSummary(forIndex: mIdx)
        save()
    }

    func togglePrioritySpeaker(memoID: UUID, speakerID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let sIdx = memos[mIdx].speakers.firstIndex(where: { $0.id == speakerID }) else { return }
        memos[mIdx].speakers[sIdx].isPriority.toggle()
        refreshSummary(forIndex: mIdx)
        save()
    }

    func mergeSpeaker(memoID: UUID, sourceID: UUID, into targetID: UUID) {
        guard sourceID != targetID,
              let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        for uIdx in memos[mIdx].utterances.indices where memos[mIdx].utterances[uIdx].speakerID == sourceID {
            memos[mIdx].utterances[uIdx].speakerID = targetID
        }
        memos[mIdx].speakers.removeAll { $0.id == sourceID }
        refreshSummary(forIndex: mIdx)
        save()
    }

    func updateUtteranceText(memoID: UUID, utteranceID: UUID, text: String) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let uIdx = memos[mIdx].utterances.firstIndex(where: { $0.id == utteranceID }) else { return }
        let oldText = memos[mIdx].utterances[uIdx].text
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        memos[mIdx].utterances[uIdx].text = clean
        if !oldText.isEmpty && !clean.isEmpty && memos[mIdx].fullTranscript.contains(oldText) {
            memos[mIdx].fullTranscript = memos[mIdx].fullTranscript.replacingOccurrences(of: oldText, with: clean)
        } else {
            syncFullTranscriptFromUtterancesIfNeeded(forIndex: mIdx)
        }
        refreshSummary(forIndex: mIdx)
        save()
    }

    func updateFullTranscript(memoID: UUID, text: String) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let formatted = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(text)
        memos[mIdx].fullTranscript = formatted
        refreshSummary(forIndex: mIdx)
        save()
    }

    /// 批量将「错词 → 正词」应用到整条备忘（全文 + 时间轴气泡 + 重点句），可选同步写入全局纠错词典
    func applyWordCorrection(
        memoID: UUID,
        wrong: String,
        right: String,
        saveToSettings: Bool
    ) {
        let cleanWrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRight = right.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWrong.isEmpty, cleanWrong != cleanRight else { return }

        if saveToSettings {
            if let existingIdx = settings.wordCorrections.firstIndex(where: { $0.wrong == cleanWrong }) {
                settings.wordCorrections[existingIdx].right = cleanRight
            } else {
                settings.wordCorrections.append(VoiceWordCorrectionRule(wrong: cleanWrong, right: cleanRight))
            }
        }

        if let mIdx = memos.firstIndex(where: { $0.id == memoID }) {
            if !memos[mIdx].fullTranscript.isEmpty {
                memos[mIdx].fullTranscript = memos[mIdx].fullTranscript.replacingOccurrences(of: cleanWrong, with: cleanRight)
            }
            for uIdx in memos[mIdx].utterances.indices {
                memos[mIdx].utterances[uIdx].text = memos[mIdx].utterances[uIdx].text
                    .replacingOccurrences(of: cleanWrong, with: cleanRight)
            }
            for kIdx in memos[mIdx].manualKeySentences.indices {
                memos[mIdx].manualKeySentences[kIdx] = memos[mIdx].manualKeySentences[kIdx]
                    .replacingOccurrences(of: cleanWrong, with: cleanRight)
            }
            refreshSummary(forIndex: mIdx)
        }
        save()
    }

    /// 用最新热词表、说话人姓名与纠错规则重新校准当前备忘的文字（无需重新识别音频）
    func reapplyVocabularyAndRules(memoID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let speakerNames = memos[mIdx].speakers.map(\.name)
        let hotwords = settings.customHotwords
        let rules = settings.wordCorrections

        if !memos[mIdx].fullTranscript.isEmpty {
            let fixed = VoiceTranscriptCorrector.correctPlainText(
                memos[mIdx].fullTranscript,
                hotwords: hotwords,
                speakerNames: speakerNames,
                corrections: rules,
                normalizeBreaks: true
            )
            memos[mIdx].fullTranscript = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(fixed)
        }
        for uIdx in memos[mIdx].utterances.indices where !memos[mIdx].utterances[uIdx].text.isEmpty {
            memos[mIdx].utterances[uIdx].text = VoiceTranscriptCorrector.correctPlainText(
                memos[mIdx].utterances[uIdx].text,
                hotwords: hotwords,
                speakerNames: speakerNames,
                corrections: rules,
                normalizeBreaks: true
            )
        }
        refreshSummary(forIndex: mIdx)
        save()
    }

    /// 在「全文转文字」里手动标星/取消标星重点句，即时同步到「讲话要点与结论」
    func toggleManualKeySentence(memoID: UUID, sentence: String) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let clean = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNorm = VoiceSummaryExtractor.normalizeForComparison(clean)
        guard !targetNorm.isEmpty else { return }

        if let hitIdx = memos[mIdx].manualKeySentences.firstIndex(where: {
            VoiceSummaryExtractor.normalizeForComparison($0) == targetNorm
        }) {
            memos[mIdx].manualKeySentences.remove(at: hitIdx)
        } else {
            memos[mIdx].manualKeySentences.append(clean)
        }
        refreshSummary(forIndex: mIdx)
        save()
    }

    private func syncFullTranscriptFromUtterancesIfNeeded(forIndex idx: Int) {
        guard memos[idx].fullTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let joined = memos[idx].utterances
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "。")
        memos[idx].fullTranscript = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(joined)
    }

    func reassignUtteranceSpeaker(memoID: UUID, utteranceID: UUID, speakerID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let uIdx = memos[mIdx].utterances.firstIndex(where: { $0.id == utteranceID }) else { return }
        memos[mIdx].utterances[uIdx].speakerID = speakerID
        refreshSummary(forIndex: mIdx)
        save()
    }

    func toggleUtteranceStar(memoID: UUID, utteranceID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let uIdx = memos[mIdx].utterances.firstIndex(where: { $0.id == utteranceID }) else { return }
        memos[mIdx].utterances[uIdx].isStarred.toggle()
        refreshSummary(forIndex: mIdx)
        save()
    }

    func toggleActionItem(memoID: UUID, itemID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }),
              let aIdx = memos[mIdx].actionItems.firstIndex(where: { $0.id == itemID }) else { return }
        memos[mIdx].actionItems[aIdx].isDone.toggle()
        save()
    }

    func addManualActionItem(memoID: UUID, title: String, ownerHint: String, dueHint: String) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        memos[mIdx].actionItems.append(
            VoiceActionItem(
                title: clean,
                ownerHint: ownerHint.trimmingCharacters(in: .whitespacesAndNewlines),
                dueHint: dueHint.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        )
        save()
    }

    func deleteActionItem(memoID: UUID, itemID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        memos[mIdx].actionItems.removeAll { $0.id == itemID }
        save()
    }

    func reExtractSummary(memoID: UUID) {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        refreshSummary(forIndex: mIdx)
        save()
    }

    func reExtractSummaryEnhanced(memoID: UUID) async {
        guard let mIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        let memo = memos[mIdx]
        let existingDoneByTitle = Dictionary(
            memo.actionItems.map { ($0.title, $0.isDone) },
            uniquingKeysWith: { first, second in first || second }
        )
        let resolvedCloud = VoiceCloudTranscriber.resolveEndpoint()
        let wantCloud = (settings.cloudEnabled || settings.preferredEngineMode == .cloudAPI) &&
            settings.cloudUseForSummary &&
            resolvedCloud.hasValidKeyAndURL &&
            !resolvedCloud.llmModel.isEmpty

        var summary: VoiceSummaryOutput? = nil
        if wantCloud {
            summary = await VoiceCloudTranscriber.extractSummary(
                fullTranscript: memo.resolvedFullTranscript,
                utterances: memo.utterances,
                speakers: memo.speakers,
                manualBookmarks: memo.manualBookmarks,
                manualKeySentences: memo.manualKeySentences,
                customHotwords: settings.customHotwords,
                createdAt: memo.createdAt,
                existingTitle: memo.title,
                endpoint: resolvedCloud
            )
        }
        if summary == nil {
            summary = await VoiceSummaryExtractor.extractEnhancedAsync(
                fullTranscript: memo.resolvedFullTranscript,
                from: memo.utterances,
                speakers: memo.speakers,
                manualBookmarks: memo.manualBookmarks,
                manualKeySentences: memo.manualKeySentences,
                customHotwords: settings.customHotwords,
                createdAt: memo.createdAt,
                existingTitle: memo.title,
                enableLLM: settings.enableOnDeviceLLMPostProcess
            )
        }
        let finalSummary = summary!
        guard let freshIdx = memos.firstIndex(where: { $0.id == memoID }) else { return }
        memos[freshIdx].keyPoints = finalSummary.keyPoints
        memos[freshIdx].keywords = finalSummary.keywords
        memos[freshIdx].actionItems = finalSummary.actionItems.map { item in
            var copy = item
            if let done = existingDoneByTitle[item.title] {
                copy.isDone = done
            }
            return copy
        }
        save()
    }

    private func refreshSummary(forIndex idx: Int) {
        let memo = memos[idx]
        let existingDoneByTitle = Dictionary(
            memo.actionItems.map { ($0.title, $0.isDone) },
            uniquingKeysWith: { first, second in first || second }
        )
        let summary = VoiceSummaryExtractor.extract(
            fullTranscript: memo.resolvedFullTranscript,
            from: memo.utterances,
            speakers: memo.speakers,
            manualBookmarks: memo.manualBookmarks,
            manualKeySentences: memo.manualKeySentences,
            customHotwords: settings.customHotwords,
            createdAt: memo.createdAt,
            existingTitle: memo.title
        )
        memos[idx].keyPoints = summary.keyPoints
        memos[idx].keywords = summary.keywords
        memos[idx].actionItems = summary.actionItems.map { item in
            var copy = item
            if let done = existingDoneByTitle[item.title] {
                copy.isDone = done
            }
            return copy
        }
    }

    // MARK: - Incoming Audio & Summary Share

    /// 生成纪要 PDF（A4 多页排版，微信等平台可直接预览转发）
    func makeTemporaryPDFURL(for memo: VoiceMemoRecord) -> URL? {
        let safeTitle = memo.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .prefix(40)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle.isEmpty ? "语音纪要" : String(safeTitle)).pdf")

        let lines = VoiceMemoRecord.exportLines(fromMarkdown: memo.markdownSummary())
        let content = Self.attributedPDFContent(from: lines)
        guard content.length > 0 else { return nil }

        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842) // A4 @72dpi
        let margin: CGFloat = 48
        let textRect = CGRect(
            x: margin,
            y: margin,
            width: pageRect.width - margin * 2,
            height: pageRect.height - margin * 2
        )
        let path = CGPath(rect: textRect, transform: nil)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        let data = renderer.pdfData { ctx in
            let framesetter = CTFramesetterCreateWithAttributedString(content)
            var cursor = 0
            while cursor < content.length {
                ctx.beginPage()
                let frame = CTFramesetterCreateFrame(
                    framesetter,
                    CFRange(location: cursor, length: content.length - cursor),
                    path,
                    nil
                )
                CTFrameDraw(frame, ctx.cgContext)
                let visible = CTFrameGetVisibleStringRange(frame)
                if visible.length == 0 { break } // 防御排版异常导致死循环
                cursor = visible.location + visible.length
            }
        }

        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// 标题层级转字体大小的 PDF 排版富文本
    private static func attributedPDFContent(from lines: [VoiceSummaryExportLine]) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        let result = NSMutableAttributedString()
        for line in lines where !line.text.isEmpty {
            let font: UIFont
            switch line.headingLevel {
            case 1: font = .boldSystemFont(ofSize: 22)
            case 2: font = .boldSystemFont(ofSize: 17)
            case 3: font = .boldSystemFont(ofSize: 14)
            default: font = .systemFont(ofSize: 12)
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .paragraphStyle: paragraph,
                .foregroundColor: UIColor.black
            ]
            result.append(NSAttributedString(string: line.text + "\n", attributes: attributes))
        }
        return result
    }

    @discardableResult
    func stageIncomingAudio(from sourceURL: URL) -> Bool {
        guard sourceURL.isFileURL else { return false }

        let ext = sourceURL.pathExtension.lowercased()
        let extIsAudio = Self.supportedAudioExtensions.contains(ext)
        let typeIsAudio = (try? sourceURL.resourceValues(forKeys: [.contentTypeKey]))?
            .contentType?.conforms(to: .audio) ?? false
        guard extIsAudio || typeIsAudio else { return false }

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        guard let data = try? Data(contentsOf: sourceURL), !data.isEmpty else {
            incomingAudioError = "无法读取传入的音频文件，请先确认文件已在微信或文件中下载完成。"
            return true
        }

        let rawBase = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = rawBase.isEmpty ? "外部录音" : rawBase
        let safeExt = ext.isEmpty ? "m4a" : ext
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IncomingAudio", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let destURL = stagingDir.appendingPathComponent("\(safeBase).\(safeExt)")
            try data.write(to: destURL, options: .atomic)

            if let docsInbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Inbox", isDirectory: true)
                .standardizedFileURL,
               sourceURL.standardizedFileURL.path.hasPrefix(docsInbox.path) {
                try? FileManager.default.removeItem(at: sourceURL)
            }

            incomingAudioError = nil
            pendingIncomingAudio = IncomingVoiceAudio(url: destURL, originalFileName: safeBase)
            return true
        } catch {
            incomingAudioError = "转存外部音频失败：\(error.localizedDescription)"
            return true
        }
    }

    // MARK: - Full Export Restore

    /// 从全量导出包恢复语音备忘索引与音频。音频目录为 zip 内的「03-语音备忘/音频」暂存副本。
    func applyBackup(_ payload: VoiceExportPayload, mode: BackupImportMode, audioDirectory: URL?) {
        let fm = FileManager.default

        lastImportSnapshotName = nil
        if mode == .replaceAll, let root = Self.rootDirectory(),
           let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let keepIDs = Set(payload.memos.map(\.id.uuidString))
            // 备份里没有的备忘，音频先挪进快照而不是直接删，7 天内可找回；只保留最近一份快照
            DataFileRecovery.purgeSnapshots(
                in: root,
                prefix: Self.importSnapshotPrefix,
                keepingOnlyLatest: true
            )
            let snapshotDir = root.appendingPathComponent(
                DataFileRecovery.snapshotDirectoryName(prefix: Self.importSnapshotPrefix),
                isDirectory: true
            )
            var hasSnapshot = false
            for item in items where item.hasDirectoryPath && !keepIDs.contains(item.lastPathComponent) {
                // 只动备忘目录（名字是 UUID），不碰其他内容
                guard UUID(uuidString: item.lastPathComponent) != nil else { continue }
                if !hasSnapshot {
                    do {
                        try fm.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
                    } catch {
                        break
                    }
                    hasSnapshot = true
                }
                try? fm.moveItem(
                    at: item,
                    to: snapshotDir.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                )
            }
            lastImportSnapshotName = hasSnapshot ? snapshotDir.lastPathComponent : nil
        }

        for memo in payload.memos {
            guard let targetDir = memoDirectory(for: memo.id) else { continue }
            guard let audioDirectory else { continue }
            let sourceDir = audioDirectory.appendingPathComponent(memo.id.uuidString, isDirectory: true)
            for name in Set([memo.rawAudioFileName, memo.enhancedAudioFileName]).filter({ !$0.isEmpty }) {
                let source = sourceDir.appendingPathComponent(name)
                let dest = targetDir.appendingPathComponent(name)
                guard fm.fileExists(atPath: source.path) else { continue }
                if mode == .mergeByID && fm.fileExists(atPath: dest.path) { continue }
                if fm.fileExists(atPath: dest.path) { try? fm.removeItem(at: dest) }
                try? fm.copyItem(at: source, to: dest)
            }
        }

        switch mode {
        case .replaceAll:
            memos = payload.memos.sorted { $0.createdAt > $1.createdAt }
        case .mergeByID:
            var known = Set(memos.map(\.id))
            var added: [VoiceMemoRecord] = []
            for memo in payload.memos where !known.contains(memo.id) {
                known.insert(memo.id)
                added.append(memo)
            }
            memos.append(contentsOf: added)
            memos.sort { $0.createdAt > $1.createdAt }
        }
        save()
    }

    // MARK: - Persistence

    private func load() {
        guard let url = Self.indexFileURL(),
              FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            // 文件在却读不出（损坏，或旧版本写出的结构已无法解码）：改名留档，
            // 否则下一次保存会把它覆盖掉；音频原文件仍在各自目录里
            DataFileRecovery.quarantineUnreadableFile(at: url, moduleName: "语音备忘")
            return
        }
        var loaded = payload.memos.sorted { $0.createdAt > $1.createdAt }
        for idx in loaded.indices where loaded[idx].processingState == .processing {
            loaded[idx].processingState = .failed
            loaded[idx].statusNote = "上次处理中途退出，点击「重新转写」即可继续完成"
        }
        self.memos = loaded
        self.settings = payload.settings
    }

    private func save() {
        guard let url = Self.indexFileURL() else { return }
        let payload = StoragePayload(memos: memos, settings: settings)
        guard let data = try? JSONEncoder().encode(payload) else {
            DataFileRecovery.setSaveFailure("语音备忘数据编码失败，本次修改未能保存", forModule: "语音备忘")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            DataFileRecovery.setSaveFailure(nil, forModule: "语音备忘")
        } catch {
            // 磁盘满等情况下不能让界面看起来像已保存，留一条记录在设置页提示
            DataFileRecovery.setSaveFailure("语音备忘数据写入磁盘失败：\(error.localizedDescription)", forModule: "语音备忘")
        }
    }
}
