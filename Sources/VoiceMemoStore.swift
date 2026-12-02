import Foundation
import SwiftUI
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

    private var activeTasks: [UUID: Task<Void, Never>] = [:]

    private static let supportedAudioExtensions: Set<String> = [
        "m4a", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac", "mp4"
    ]

    init() {
        load()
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

            let result = try await VoiceOfflineTranscriber.transcribeSamples16k(
                boostedSlice,
                contextualStrings: hotwords
            )

            guard let freshMIdx = memos.firstIndex(where: { $0.id == memoID }),
                  let freshUIdx = memos[freshMIdx].utterances.firstIndex(where: { $0.id == utteranceID }) else {
                return nil
            }

            let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                memos[freshMIdx].utterances[freshUIdx].text = trimmed
                memos[freshMIdx].utterances[freshUIdx].confidence = result.confidence
                memos[freshMIdx].utterances[freshUIdx].isSoftVoice = true
                memos[freshMIdx].utterances[freshUIdx].appliedBoostDB = max(
                    memos[freshMIdx].utterances[freshUIdx].appliedBoostDB,
                    memo.sensitivity.maxBoostDB + 4.0
                )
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
        let hotwords = settings.customHotwords

        let existingBookmarks = memos.first(where: { $0.id == memoID })?.manualBookmarks ?? []
        let existingTitle = memos.first(where: { $0.id == memoID })?.title
        let createdAt = memos.first(where: { $0.id == memoID })?.createdAt ?? Date()

        processingProgress[memoID] = (0.08, "正在双遍提亮弱声并过滤握持低噪...")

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
                self.processingProgress[memoID] = (0.32, "正在提取声纹特征区分多人发言...")

                let diarization = await Task.detached(priority: .userInitiated) {
                    VoiceSpeakerClusterer.clusterSpeakers(
                        raw16k: report.raw16k,
                        segments: report.segments,
                        sensitivity: diarizationSensitivity
                    )
                }.value

                guard !Task.isCancelled else { return }

                // 若本地听写模型未就绪，仍完整保存原声/增强音轨与说话人分段并明确引导设置
                guard VoiceOfflineTranscriber.isOnDeviceChineseReady else {
                    self.applyAudioAndDiarizationOnly(
                        memoID: memoID,
                        report: report,
                        diarization: diarization,
                        bookmarks: existingBookmarks,
                        state: .needsOfflineModel,
                        note: VoiceOfflineTranscriberError.onDeviceModelUnavailable.localizedDescription
                    )
                    return
                }

                let totalSegments = report.segments.count
                var utterances: [VoiceUtterance] = []
                utterances.reserveCapacity(totalSegments)

                let rate = 16000.0
                for (i, seg) in report.segments.enumerated() {
                    if Task.isCancelled { return }
                    let pct = 0.35 + 0.58 * (Double(i) / Double(max(1, totalSegments)))
                    self.processingProgress[memoID] = (pct, "纯端侧离线转写中 (\(i + 1)/\(max(1, totalSegments)))...")

                    let paddedStart = max(0.0, seg.startTime - 0.25)
                    let paddedEnd = min(Double(report.enhanced16k.count) / rate, seg.endTime + 0.32)
                    let startIdx = max(0, min(report.enhanced16k.count - 1, Int(paddedStart * rate)))
                    let endIdx = max(startIdx + 1, min(report.enhanced16k.count, Int(paddedEnd * rate)))
                    let slice = Array(report.enhanced16k[startIdx..<endIdx])

                    let chunk = try await VoiceOfflineTranscriber.transcribeSamples16k(
                        slice,
                        contextualStrings: hotwords
                    )

                    let speakerID = i < diarization.segmentSpeakerIDs.count
                        ? diarization.segmentSpeakerIDs[i]
                        : (diarization.speakers.first?.id ?? UUID())
                    let pitchHz = i < diarization.segmentPitchHz.count ? diarization.segmentPitchHz[i] : nil
                    let isStarred = existingBookmarks.contains {
                        $0 >= seg.startTime - 2.0 && $0 <= seg.endTime + 2.0
                    }

                    utterances.append(
                        VoiceUtterance(
                            speakerID: speakerID,
                            startTime: seg.startTime,
                            endTime: seg.endTime,
                            text: chunk.text,
                            confidence: chunk.confidence,
                            rawRMSDB: seg.rawRMSDB,
                            enhancedRMSDB: seg.enhancedRMSDB,
                            appliedBoostDB: seg.appliedBoostDB,
                            isSoftVoice: seg.isSoftVoice,
                            isStarred: isStarred,
                            pitchHz: pitchHz
                        )
                    )
                }

                self.processingProgress[memoID] = (0.95, "正在提炼核心要点与行动事项...")
                let summary = VoiceSummaryExtractor.extract(
                    from: utterances,
                    speakers: diarization.speakers,
                    manualBookmarks: existingBookmarks,
                    createdAt: createdAt,
                    existingTitle: existingTitle
                )

                if let idx = self.memos.firstIndex(where: { $0.id == memoID }) {
                    self.memos[idx].duration = report.duration
                    self.memos[idx].noiseFloorDB = report.noiseFloorDB
                    self.memos[idx].speakers = diarization.speakers
                    self.memos[idx].utterances = utterances
                    self.memos[idx].keyPoints = summary.keyPoints
                    self.memos[idx].actionItems = summary.actionItems
                    self.memos[idx].keywords = summary.keywords
                    self.memos[idx].title = summary.suggestedTitle
                    self.memos[idx].processingState = .ready
                    self.memos[idx].statusNote = utterances.isEmpty
                        ? "未检测到清晰人声，可切换「弱声增强」音轨试听或调高灵敏度重转"
                        : ""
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
        memos[mIdx].utterances[uIdx].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        refreshSummary(forIndex: mIdx)
        save()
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

    private func refreshSummary(forIndex idx: Int) {
        let memo = memos[idx]
        let existingDoneByTitle = Dictionary(
            memo.actionItems.map { ($0.title, $0.isDone) },
            uniquingKeysWith: { first, second in first || second }
        )
        let summary = VoiceSummaryExtractor.extract(
            from: memo.utterances,
            speakers: memo.speakers,
            manualBookmarks: memo.manualBookmarks,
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

    // MARK: - Incoming Audio & Markdown Share

    func makeTemporaryMarkdownURL(for memo: VoiceMemoRecord) -> URL? {
        let safeTitle = memo.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .prefix(40)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeTitle.isEmpty ? "语音纪要" : String(safeTitle)).md")
        guard let data = memo.markdownSummary().data(using: .utf8) else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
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

    // MARK: - Persistence

    private func load() {
        guard let url = Self.indexFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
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
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
