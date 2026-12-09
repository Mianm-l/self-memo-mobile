import Foundation
import SwiftUI

/// 拾音与弱声增强场景预设
enum VoiceCapturePreset: String, Codable, CaseIterable, Identifiable {
    case handheldSoftVoice
    case tabletopFarField
    case balancedStandard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .handheldSoftVoice: return "手持 · 弱声增强"
        case .tabletopFarField: return "桌面远场 · 极小声"
        case .balancedStandard: return "标准均衡"
        }
    }

    var shortTag: String {
        switch self {
        case .handheldSoftVoice: return "手持弱声"
        case .tabletopFarField: return "桌面远场"
        case .balancedStandard: return "标准均衡"
        }
    }

    var summaryDescription: String {
        switch self {
        case .handheldSoftVoice:
            return "110Hz 高通滤除握持摩擦低噪，2.4kHz 气声辅音提亮并动态拉高轻声，默认推荐。"
        case .tabletopFarField:
            return "85Hz 高通保留远距离全向声场，以更高动态增益捞起桌对面微弱发言。"
        case .balancedStandard:
            return "适度去低噪与轻度电平均衡，适合发言音量相近、距离较近的场景。"
        }
    }
}

/// 弱声捞取灵敏度档位
enum VoiceSensitivityLevel: Int, Codable, CaseIterable, Identifiable {
    case gentle = 1
    case balanced = 2
    case strong = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .gentle: return "轻柔 (+12 dB)"
        case .balanced: return "均衡 (+18 dB)"
        case .strong: return "强力 (+24 dB)"
        }
    }

    var shortLabel: String {
        switch self {
        case .gentle: return "轻柔"
        case .balanced: return "均衡"
        case .strong: return "强力"
        }
    }

    var maxBoostDB: Float {
        switch self {
        case .gentle: return 12
        case .balanced: return 18
        case .strong: return 24
        }
    }
}

/// 说话人声纹聚类灵敏度
enum VoiceDiarizationSensitivity: Int, Codable, CaseIterable, Identifiable {
    case loose = 1
    case balanced = 2
    case strict = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .loose: return "宽容合并（减少同人被拆散）"
        case .balanced: return "标准平衡"
        case .strict: return "灵敏区分（多人快速插话）"
        }
    }

    var distanceThreshold: Float {
        switch self {
        case .loose: return 3.35
        case .balanced: return 2.75
        case .strict: return 2.25
        }
    }
}

/// 回放音轨模式
enum VoicePlaybackTrack: String, CaseIterable, Identifiable {
    case enhanced
    case raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .enhanced: return "弱声增强"
        case .raw: return "原始录音"
        }
    }
}

/// 录音来源
enum VoiceMemoSourceKind: String, Codable {
    case recorded
    case imported
}

/// 备忘处理状态
enum VoiceProcessingState: String, Codable {
    case processing
    case ready
    case needsOfflineModel
    case failed
}

/// 说话人档案（支持重命名、标星重点发言人、合并）
struct VoiceSpeakerProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var colorHex: String
    var isPriority: Bool

    init(id: UUID = UUID(), name: String, colorHex: String, isPriority: Bool = false) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.isPriority = isPriority
    }

    var color: Color {
        Color(hex: colorHex)
    }

    static let paletteHexes: [String] = [
        "#7C3AED", // 紫（默认首位，适合标为领导）
        "#2563EB", // 钴蓝
        "#059669", // 翠绿
        "#D97706", // 琥珀橙
        "#DB2777", // 玫红
        "#0891B2"  // 青蓝
    ]
}

/// 分句语音转写片段
struct VoiceUtterance: Identifiable, Codable, Equatable {
    var id: UUID
    var speakerID: UUID
    var startTime: TimeInterval
    var endTime: TimeInterval
    var text: String
    var confidence: Float?
    var rawRMSDB: Float
    var enhancedRMSDB: Float
    var appliedBoostDB: Float
    var isSoftVoice: Bool
    var isStarred: Bool
    var pitchHz: Float?

    init(
        id: UUID = UUID(),
        speakerID: UUID,
        startTime: TimeInterval,
        endTime: TimeInterval,
        text: String,
        confidence: Float? = nil,
        rawRMSDB: Float = -30,
        enhancedRMSDB: Float = -16,
        appliedBoostDB: Float = 0,
        isSoftVoice: Bool = false,
        isStarred: Bool = false,
        pitchHz: Float? = nil
    ) {
        self.id = id
        self.speakerID = speakerID
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.confidence = confidence
        self.rawRMSDB = rawRMSDB
        self.enhancedRMSDB = enhancedRMSDB
        self.appliedBoostDB = appliedBoostDB
        self.isSoftVoice = isSoftVoice
        self.isStarred = isStarred
        self.pitchHz = pitchHz
    }
}

/// 提取的讲话要点类型
enum VoicePointCategory: String, Codable {
    case keyPoint
    case decision

    var label: String {
        switch self {
        case .keyPoint: return "核心要点"
        case .decision: return "决策口径"
        }
    }
}

/// 结构化讲话要点
struct VoiceSummaryPoint: Identifiable, Codable, Equatable {
    var id: UUID
    var category: VoicePointCategory
    var text: String
    var speakerID: UUID?
    var speakerName: String
    var timestamp: TimeInterval?
    var isManualStar: Bool

    init(
        id: UUID = UUID(),
        category: VoicePointCategory,
        text: String,
        speakerID: UUID? = nil,
        speakerName: String = "",
        timestamp: TimeInterval? = nil,
        isManualStar: Bool = false
    ) {
        self.id = id
        self.category = category
        self.text = text
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.timestamp = timestamp
        self.isManualStar = isManualStar
    }
}

/// 纪要内自带的行动项清单（不写入系统提醒事项）
struct VoiceActionItem: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var ownerHint: String
    var dueHint: String
    var timestamp: TimeInterval?
    var isDone: Bool

    init(
        id: UUID = UUID(),
        title: String,
        ownerHint: String = "",
        dueHint: String = "",
        timestamp: TimeInterval? = nil,
        isDone: Bool = false
    ) {
        self.id = id
        self.title = title
        self.ownerHint = ownerHint
        self.dueHint = dueHint
        self.timestamp = timestamp
        self.isDone = isDone
    }
}

/// 自定义错词替换规则（如「玉算 → 预算」）
struct VoiceWordCorrectionRule: Identifiable, Codable, Equatable {
    var id: UUID
    var wrong: String
    var right: String

    init(id: UUID = UUID(), wrong: String, right: String) {
        self.id = id
        self.wrong = wrong
        self.right = right
    }
}

/// 语音备忘录持久化主实体
struct VoiceMemoRecord: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
    var preset: VoiceCapturePreset
    var sensitivity: VoiceSensitivityLevel
    var diarizationSensitivity: VoiceDiarizationSensitivity
    var sourceKind: VoiceMemoSourceKind
    var rawAudioFileName: String
    var enhancedAudioFileName: String
    var speakers: [VoiceSpeakerProfile]
    var utterances: [VoiceUtterance]
    var fullTranscript: String
    var keyPoints: [VoiceSummaryPoint]
    var actionItems: [VoiceActionItem]
    var keywords: [String]
    var manualBookmarks: [TimeInterval]
    var manualKeySentences: [String]
    var processingState: VoiceProcessingState
    var statusNote: String
    var noiseFloorDB: Float?
    var transcriberEngine: VoiceTranscriberEngineKind?

    init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        duration: TimeInterval = 0,
        preset: VoiceCapturePreset = .handheldSoftVoice,
        sensitivity: VoiceSensitivityLevel = .strong,
        diarizationSensitivity: VoiceDiarizationSensitivity = .balanced,
        sourceKind: VoiceMemoSourceKind = .recorded,
        rawAudioFileName: String = "raw.m4a",
        enhancedAudioFileName: String = "enhanced.m4a",
        speakers: [VoiceSpeakerProfile] = [],
        utterances: [VoiceUtterance] = [],
        fullTranscript: String = "",
        keyPoints: [VoiceSummaryPoint] = [],
        actionItems: [VoiceActionItem] = [],
        keywords: [String] = [],
        manualBookmarks: [TimeInterval] = [],
        manualKeySentences: [String] = [],
        processingState: VoiceProcessingState = .ready,
        statusNote: String = "",
        noiseFloorDB: Float? = nil,
        transcriberEngine: VoiceTranscriberEngineKind? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.preset = preset
        self.sensitivity = sensitivity
        self.diarizationSensitivity = diarizationSensitivity
        self.sourceKind = sourceKind
        self.rawAudioFileName = rawAudioFileName
        self.enhancedAudioFileName = enhancedAudioFileName
        self.speakers = speakers
        self.utterances = utterances
        self.fullTranscript = fullTranscript
        self.keyPoints = keyPoints
        self.actionItems = actionItems
        self.keywords = keywords
        self.manualBookmarks = manualBookmarks
        self.manualKeySentences = manualKeySentences
        self.processingState = processingState
        self.statusNote = statusNote
        self.noiseFloorDB = noiseFloorDB
        self.transcriberEngine = transcriberEngine
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, duration, preset, sensitivity, diarizationSensitivity
        case sourceKind, rawAudioFileName, enhancedAudioFileName, speakers, utterances
        case fullTranscript, keyPoints, actionItems, keywords, manualBookmarks
        case manualKeySentences, processingState, statusNote, noiseFloorDB, transcriberEngine
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        preset = try c.decodeIfPresent(VoiceCapturePreset.self, forKey: .preset) ?? .handheldSoftVoice
        sensitivity = try c.decodeIfPresent(VoiceSensitivityLevel.self, forKey: .sensitivity) ?? .strong
        diarizationSensitivity = try c.decodeIfPresent(VoiceDiarizationSensitivity.self, forKey: .diarizationSensitivity) ?? .balanced
        sourceKind = try c.decodeIfPresent(VoiceMemoSourceKind.self, forKey: .sourceKind) ?? .recorded
        rawAudioFileName = try c.decodeIfPresent(String.self, forKey: .rawAudioFileName) ?? "raw.m4a"
        enhancedAudioFileName = try c.decodeIfPresent(String.self, forKey: .enhancedAudioFileName) ?? "enhanced.m4a"
        speakers = try c.decodeIfPresent([VoiceSpeakerProfile].self, forKey: .speakers) ?? []
        utterances = try c.decodeIfPresent([VoiceUtterance].self, forKey: .utterances) ?? []
        fullTranscript = try c.decodeIfPresent(String.self, forKey: .fullTranscript) ?? ""
        keyPoints = try c.decodeIfPresent([VoiceSummaryPoint].self, forKey: .keyPoints) ?? []
        actionItems = try c.decodeIfPresent([VoiceActionItem].self, forKey: .actionItems) ?? []
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        manualBookmarks = try c.decodeIfPresent([TimeInterval].self, forKey: .manualBookmarks) ?? []
        manualKeySentences = try c.decodeIfPresent([String].self, forKey: .manualKeySentences) ?? []
        processingState = try c.decodeIfPresent(VoiceProcessingState.self, forKey: .processingState) ?? .ready
        statusNote = try c.decodeIfPresent(String.self, forKey: .statusNote) ?? ""
        noiseFloorDB = try c.decodeIfPresent(Float.self, forKey: .noiseFloorDB)
        transcriberEngine = try c.decodeIfPresent(VoiceTranscriberEngineKind.self, forKey: .transcriberEngine)
    }

    var resolvedFullTranscript: String {
        let trimmed = fullTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let joined = utterances
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return joined
    }

    var softVoiceCount: Int {
        utterances.filter(\.isSoftVoice).count
    }

    var pendingActionCount: Int {
        actionItems.filter { !$0.isDone }.count
    }

    func speaker(for id: UUID) -> VoiceSpeakerProfile? {
        speakers.first { $0.id == id }
    }

    func speakerName(for id: UUID) -> String {
        speaker(for: id)?.name ?? "未知说话人"
    }

    func formattedDuration() -> String {
        Self.formatClock(duration)
    }

    static func formatClock(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded()))
        let hours = clamped / 3600
        let mins = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    /// 导出结构化 Markdown 纪要文本（含要点、待办、全文转文字与多人时间轴）
    func markdownSummary() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = []
        lines.append("# \(title)")
        lines.append("")
        let speakerNames = speakers.map(\.name).joined(separator: "、")
        lines.append("- **时间**：\(formatter.string(from: createdAt))")
        lines.append("- **时长**：\(formattedDuration())")
        lines.append("- **模式**：\(preset.title)（\(sensitivity.title)）")
        if let engine = transcriberEngine {
            lines.append("- **识别引擎**：\(engine.displayName)")
        }
        if !speakerNames.isEmpty {
            lines.append("- **说话人**：\(speakerNames)")
        }
        if !keywords.isEmpty {
            lines.append("- **关键词**：\(keywords.joined(separator: " / "))")
        }
        lines.append("")

        if !keyPoints.isEmpty {
            lines.append("## 讲话要点与结论")
            for point in keyPoints {
                let star = point.isManualStar ? "★ " : ""
                let who = point.speakerName.isEmpty ? "" : "[\(point.speakerName)] "
                let timeTag = point.timestamp.map { " (`\(Self.formatClock($0))`)" } ?? ""
                lines.append("- \(star)**\(point.category.label)** \(who)\(point.text)\(timeTag)")
            }
            lines.append("")
        }

        if !actionItems.isEmpty {
            lines.append("## 行动事项")
            for item in actionItems {
                let mark = item.isDone ? "x" : " "
                var meta: [String] = []
                if !item.ownerHint.isEmpty { meta.append("负责人: \(item.ownerHint)") }
                if !item.dueHint.isEmpty { meta.append("时间: \(item.dueHint)") }
                if let ts = item.timestamp { meta.append(Self.formatClock(ts)) }
                let suffix = meta.isEmpty ? "" : " *(\(meta.joined(separator: " · ")))*"
                lines.append("- [\(mark)] \(item.title)\(suffix)")
            }
            lines.append("")
        }

        let fullText = resolvedFullTranscript
        if !fullText.isEmpty {
            lines.append("## 全文转文字")
            lines.append(fullText)
            lines.append("")
        }

        lines.append("## 多人对话记录")
        if utterances.isEmpty {
            lines.append("_暂无转写文本_")
        } else {
            for item in utterances {
                let speaker = speakerName(for: item.speakerID)
                let star = item.isStarred ? " ★" : ""
                let soft = item.isSoftVoice ? " [弱声+\(Int(item.appliedBoostDB.rounded()))dB]" : ""
                lines.append("### \(speaker) · \(Self.formatClock(item.startTime))\(star)\(soft)")
                lines.append(item.text.isEmpty ? "（未识别出清晰文字，建议切换弱声增强音轨回听）" : item.text)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 纯文本纪要（剥离 Markdown 标记，便于微信等 IM 直接分享）
    func plainTextSummary() -> String {
        Self.exportLines(fromMarkdown: markdownSummary()).map(\.text).joined(separator: "\n")
    }

    /// 逐行剥离 Markdown 标记：标题井号转层级、粗斜体与行内代码标记删除、任务/列表符号转普通符号
    static func exportLines(fromMarkdown markdown: String) -> [VoiceSummaryExportLine] {
        markdown.components(separatedBy: "\n").map { raw in
            var line = raw
            var level = 0
            while line.hasPrefix("#") {
                line.removeFirst()
                level += 1
            }
            if line.hasPrefix(" ") { line.removeFirst() }
            if line.hasPrefix("- [x] ") {
                line = "✓ " + line.dropFirst(6)
            } else if line.hasPrefix("- [ ] ") {
                line = "□ " + line.dropFirst(6)
            } else if line.hasPrefix("- ") {
                line = "• " + line.dropFirst(2)
            } else if line == "---" {
                line = ""
            }
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "*", with: "")
            return VoiceSummaryExportLine(text: line, headingLevel: level)
        }
    }
}

/// 纪要导出用：剥离 Markdown 标记后的一行（保留标题层级供 PDF 排版）
struct VoiceSummaryExportLine {
    let text: String
    let headingLevel: Int
}

/// 拾音、离线引擎与可选云端接口参数配置（云端接口统一复用「视觉识图模型设置」的配置，不再单独维护）
struct VoiceMemoSettings: Codable, Equatable {
    var defaultPreset: VoiceCapturePreset = .handheldSoftVoice
    var defaultSensitivity: VoiceSensitivityLevel = .strong
    var diarizationSensitivity: VoiceDiarizationSensitivity = .balanced
    var preferBuiltInMicOverBluetooth: Bool = true
    var customHotwords: [String] = []
    var wordCorrections: [VoiceWordCorrectionRule] = []
    var enableOnDeviceLLMPostProcess: Bool = true

    var preferredEngineMode: VoicePreferredEngineMode = .auto
    var senseVoiceLanguage: String = "auto"

    /// 云端增强策略（默认关闭，接口地址、模型与 API Key 只在「视觉识图模型设置」一处维护）
    var cloudEnabled: Bool = false
    var cloudUseForASR: Bool = true
    var cloudUseForSummary: Bool = true

    init(
        defaultPreset: VoiceCapturePreset = .handheldSoftVoice,
        defaultSensitivity: VoiceSensitivityLevel = .strong,
        diarizationSensitivity: VoiceDiarizationSensitivity = .balanced,
        preferBuiltInMicOverBluetooth: Bool = true,
        customHotwords: [String] = [],
        wordCorrections: [VoiceWordCorrectionRule] = [],
        enableOnDeviceLLMPostProcess: Bool = true,
        preferredEngineMode: VoicePreferredEngineMode = .auto,
        senseVoiceLanguage: String = "auto",
        cloudEnabled: Bool = false,
        cloudUseForASR: Bool = true,
        cloudUseForSummary: Bool = true
    ) {
        self.defaultPreset = defaultPreset
        self.defaultSensitivity = defaultSensitivity
        self.diarizationSensitivity = diarizationSensitivity
        self.preferBuiltInMicOverBluetooth = preferBuiltInMicOverBluetooth
        self.customHotwords = customHotwords
        self.wordCorrections = wordCorrections
        self.enableOnDeviceLLMPostProcess = enableOnDeviceLLMPostProcess
        self.preferredEngineMode = preferredEngineMode
        self.senseVoiceLanguage = senseVoiceLanguage
        self.cloudEnabled = cloudEnabled
        self.cloudUseForASR = cloudUseForASR
        self.cloudUseForSummary = cloudUseForSummary
    }

    private enum CodingKeys: String, CodingKey {
        case defaultPreset, defaultSensitivity, diarizationSensitivity
        case preferBuiltInMicOverBluetooth, customHotwords
        case wordCorrections, enableOnDeviceLLMPostProcess
        case preferredEngineMode, senseVoiceLanguage
        case cloudEnabled, cloudUseForASR, cloudUseForSummary
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaultPreset = try c.decodeIfPresent(VoiceCapturePreset.self, forKey: .defaultPreset) ?? .handheldSoftVoice
        defaultSensitivity = try c.decodeIfPresent(VoiceSensitivityLevel.self, forKey: .defaultSensitivity) ?? .strong
        diarizationSensitivity = try c.decodeIfPresent(VoiceDiarizationSensitivity.self, forKey: .diarizationSensitivity) ?? .balanced
        preferBuiltInMicOverBluetooth = try c.decodeIfPresent(Bool.self, forKey: .preferBuiltInMicOverBluetooth) ?? true
        customHotwords = try c.decodeIfPresent([String].self, forKey: .customHotwords) ?? []
        wordCorrections = try c.decodeIfPresent([VoiceWordCorrectionRule].self, forKey: .wordCorrections) ?? []
        enableOnDeviceLLMPostProcess = try c.decodeIfPresent(Bool.self, forKey: .enableOnDeviceLLMPostProcess) ?? true
        preferredEngineMode = try c.decodeIfPresent(VoicePreferredEngineMode.self, forKey: .preferredEngineMode) ?? .auto
        senseVoiceLanguage = try c.decodeIfPresent(String.self, forKey: .senseVoiceLanguage) ?? "auto"
        cloudEnabled = try c.decodeIfPresent(Bool.self, forKey: .cloudEnabled) ?? false
        cloudUseForASR = try c.decodeIfPresent(Bool.self, forKey: .cloudUseForASR) ?? true
        cloudUseForSummary = try c.decodeIfPresent(Bool.self, forKey: .cloudUseForSummary) ?? true
    }
}

/// 从微信/文件转发导入的待处理音频
struct IncomingVoiceAudio: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let originalFileName: String

    init(id: UUID = UUID(), url: URL, originalFileName: String) {
        self.id = id
        self.url = url
        self.originalFileName = originalFileName
    }
}
