import Foundation

/// 语音纪要导出格式
enum VoiceExportFormat: String, CaseIterable, Identifiable {
    case markdown
    case plainText
    case timestampedTranscript
    case srt
    case perSpeakerMarkdown
    case json

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markdown: return "Markdown 纪要"
        case .plainText: return "纯文本纪要"
        case .timestampedTranscript: return "带时间戳逐字稿"
        case .srt: return "SRT 字幕"
        case .perSpeakerMarkdown: return "按说话人分段"
        case .json: return "JSON 结构化"
        }
    }

    var subtitle: String {
        switch self {
        case .markdown: return "要点、行动项、全文与对话时间轴"
        case .plainText: return "剥离标记，适合微信等 IM 直接粘贴"
        case .timestampedTranscript: return "每句一行，行首 [分:秒]"
        case .srt: return "可导入剪映 / 播放器的字幕文件"
        case .perSpeakerMarkdown: return "按发言人分节，保留每句时间"
        case .json: return "完整字段，便于二次处理或存档"
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown, .perSpeakerMarkdown: return "md"
        case .plainText, .timestampedTranscript: return "txt"
        case .srt: return "srt"
        case .json: return "json"
        }
    }

    /// 是否使用 Markdown 选项（要点 / 行动项 / 全文 / 对话）
    var usesMarkdownOptions: Bool {
        self == .markdown || self == .plainText
    }

    /// 是否按句输出（受说话人、星标、弱声标注选项影响）
    var usesUtteranceOptions: Bool {
        switch self {
        case .markdown, .plainText, .timestampedTranscript, .srt, .perSpeakerMarkdown:
            return true
        case .json:
            return false
        }
    }
}

/// 语音纪要导出选项。默认值对应原有 Markdown 纪要输出，逐字节不变
struct VoiceExportOptions: Equatable {
    var format: VoiceExportFormat = .markdown
    var includeSpeakers: Bool = true
    var includeTimestamps: Bool = true
    var includeKeyPoints: Bool = true
    var includeActionItems: Bool = true
    var includeFullTranscript: Bool = true
    var includeUtterances: Bool = true
    var includeSoftVoiceTag: Bool = true
    var includeStarredOnly: Bool = false

    static let defaultMarkdown = VoiceExportOptions()
}

/// 纯逻辑导出器：不依赖 UI，便于单测
enum VoiceMemoExporter {

    // MARK: - Entry

    static func render(memo: VoiceMemoRecord, options: VoiceExportOptions) -> String {
        switch options.format {
        case .markdown:
            return markdown(memo: memo, options: options)
        case .plainText:
            let md = markdown(memo: memo, options: options)
            return VoiceMemoRecord.exportLines(fromMarkdown: md).map(\.text).joined(separator: "\n")
        case .timestampedTranscript:
            return timestampedTranscript(memo: memo, options: options)
        case .srt:
            return srt(memo: memo, options: options)
        case .perSpeakerMarkdown:
            return perSpeakerMarkdown(memo: memo, options: options)
        case .json:
            return jsonString(memo: memo)
        }
    }

    // MARK: - Markdown

    /// 结构化 Markdown 纪要（含要点、待办、全文转文字与多人时间轴）
    static func markdown(memo: VoiceMemoRecord, options: VoiceExportOptions) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var lines: [String] = []
        lines.append("# \(memo.title)")
        lines.append("")
        let speakerNames = memo.speakers.map(\.name).joined(separator: "、")
        lines.append("- **时间**：\(formatter.string(from: memo.createdAt))")
        lines.append("- **时长**：\(memo.formattedDuration())")
        lines.append("- **模式**：\(memo.preset.title)（\(memo.sensitivity.title)）")
        if let engine = memo.transcriberEngine {
            lines.append("- **识别引擎**：\(engine.displayName)")
        }
        if options.includeSpeakers && !speakerNames.isEmpty {
            lines.append("- **说话人**：\(speakerNames)")
        }
        if !memo.keywords.isEmpty {
            lines.append("- **关键词**：\(memo.keywords.joined(separator: " / "))")
        }
        lines.append("")

        if options.includeKeyPoints && !memo.keyPoints.isEmpty {
            lines.append("## 讲话要点与结论")
            for point in memo.keyPoints {
                let star = point.isManualStar ? "★ " : ""
                let who = (options.includeSpeakers && !point.speakerName.isEmpty) ? "[\(point.speakerName)] " : ""
                let timeTag = (options.includeTimestamps ? point.timestamp.map { " (`\(VoiceMemoRecord.formatClock($0))`)" } : nil) ?? ""
                lines.append("- \(star)**\(point.category.label)** \(who)\(point.text)\(timeTag)")
            }
            lines.append("")
        }

        if options.includeActionItems && !memo.actionItems.isEmpty {
            lines.append("## 行动事项")
            for item in memo.actionItems {
                let mark = item.isDone ? "x" : " "
                var meta: [String] = []
                if !item.ownerHint.isEmpty { meta.append("负责人: \(item.ownerHint)") }
                if !item.dueHint.isEmpty { meta.append("时间: \(item.dueHint)") }
                if options.includeTimestamps, let ts = item.timestamp { meta.append(VoiceMemoRecord.formatClock(ts)) }
                let suffix = meta.isEmpty ? "" : " *(\(meta.joined(separator: " · ")))*"
                lines.append("- [\(mark)] \(item.title)\(suffix)")
            }
            lines.append("")
        }

        if options.includeFullTranscript {
            let fullText = memo.resolvedFullTranscript
            if !fullText.isEmpty {
                lines.append("## 全文转文字")
                lines.append(fullText)
                lines.append("")
            }
        }

        if options.includeUtterances {
            lines.append("## 多人对话记录")
            let visible = dialogueUtterances(memo: memo, options: options)
            if visible.isEmpty {
                lines.append("_暂无转写文本_")
            } else {
                for item in visible {
                    let speaker = memo.speakerName(for: item.speakerID)
                    let star = item.isStarred ? " ★" : ""
                    let soft = (options.includeSoftVoiceTag && item.isSoftVoice) ? " [弱声+\(Int(item.appliedBoostDB.rounded()))dB]" : ""
                    var headingParts: [String] = []
                    if options.includeSpeakers { headingParts.append(speaker) }
                    if options.includeTimestamps { headingParts.append(VoiceMemoRecord.formatClock(item.startTime)) }
                    let heading = headingParts.joined(separator: " · ")
                    lines.append("### \(heading)\(star)\(soft)")
                    lines.append(item.text.isEmpty ? "（未识别出清晰文字，建议切换弱声增强音轨回听）" : item.text)
                    lines.append("")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Timestamped transcript

    static func timestampedTranscript(memo: VoiceMemoRecord, options: VoiceExportOptions) -> String {
        let visible = dialogueUtterances(memo: memo, options: options)
        guard !visible.isEmpty else { return "" }
        return visible.map { item in
            let stamp = "[\(longClock(item.startTime))]"
            let speaker = (options.includeSpeakers ? "\(memo.speakerName(for: item.speakerID))：" : "")
            let text = sanitizedText(item.text)
            let star = item.isStarred ? " ★" : ""
            let soft = (options.includeSoftVoiceTag && item.isSoftVoice) ? " [弱声]" : ""
            return "\(stamp) \(speaker)\(text)\(soft)\(star)"
        }.joined(separator: "\n")
    }

    // MARK: - SRT

    static func srt(memo: VoiceMemoRecord, options: VoiceExportOptions) -> String {
        let cues = dialogueUtterances(memo: memo, options: options).filter { !sanitizedText($0.text).isEmpty }
        guard !cues.isEmpty else { return "" }
        var blocks: [String] = []
        for (index, item) in cues.enumerated() {
            let start = max(0, item.startTime)
            var end = max(item.endTime, start + 0.3)
            if index + 1 < cues.count {
                let nextStart = max(0, cues[index + 1].startTime)
                if nextStart > start { end = min(end, nextStart) }
            }
            let speaker = options.includeSpeakers ? "\(memo.speakerName(for: item.speakerID))：" : ""
            let text = sanitizedText(item.text)
            blocks.append("\(index + 1)\n\(srtTimecode(start)) --> \(srtTimecode(end))\n\(speaker)\(text)")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// SRT 时码：HH:MM:SS,mmm
    static func srtTimecode(_ seconds: TimeInterval) -> String {
        let totalMs = max(0, Int((seconds * 1000).rounded()))
        let hours = totalMs / 3_600_000
        let minutes = (totalMs % 3_600_000) / 60_000
        let secs = (totalMs % 60_000) / 1000
        let millis = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }

    // MARK: - Per-speaker Markdown

    static func perSpeakerMarkdown(memo: VoiceMemoRecord, options: VoiceExportOptions) -> String {
        let visible = dialogueUtterances(memo: memo, options: options)
        var lines: [String] = ["# \(memo.title) · 按说话人分段", ""]
        guard !visible.isEmpty else {
            lines.append("_暂无转写文本_")
            return lines.joined(separator: "\n")
        }
        // 按首次发言顺序分组
        var order: [UUID] = []
        var buckets: [UUID: [VoiceUtterance]] = [:]
        for item in visible {
            if buckets[item.speakerID] == nil {
                order.append(item.speakerID)
                buckets[item.speakerID] = []
            }
            buckets[item.speakerID]?.append(item)
        }
        for speakerID in order {
            guard let items = buckets[speakerID] else { continue }
            lines.append("## \(memo.speakerName(for: speakerID))")
            lines.append("")
            for item in items.sorted(by: { $0.startTime < $1.startTime }) {
                let stamp = options.includeTimestamps ? "[\(longClock(item.startTime))] " : ""
                let star = item.isStarred ? " ★" : ""
                let soft = (options.includeSoftVoiceTag && item.isSoftVoice) ? " [弱声]" : ""
                let text = sanitizedText(item.text)
                lines.append("- \(stamp)\(text)\(soft)\(star)")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - JSON

    static func jsonString(memo: VoiceMemoRecord) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFraction = ISO8601DateFormatter()
        isoNoFraction.formatOptions = [.withInternetDateTime]
        func isoString(_ date: Date) -> String {
            iso.string(from: date)
        }

        var root: [String: Any] = [:]
        root["schemaVersion"] = 1
        root["exportedAt"] = isoNoFraction.string(from: Date())
        root["format"] = "mousememo.voice.memo.v1"

        var memoDict: [String: Any] = [:]
        memoDict["id"] = memo.id.uuidString
        memoDict["title"] = memo.title
        memoDict["createdAt"] = isoString(memo.createdAt)
        memoDict["duration"] = memo.duration
        memoDict["preset"] = memo.preset.rawValue
        memoDict["sensitivity"] = memo.sensitivity.rawValue
        memoDict["sourceKind"] = memo.sourceKind.rawValue
        if let engine = memo.transcriberEngine {
            memoDict["transcriberEngine"] = engine.rawValue
        }
        memoDict["keywords"] = memo.keywords
        memoDict["fullTranscript"] = memo.resolvedFullTranscript
        memoDict["bookmarks"] = memo.manualBookmarks
        memoDict["manualKeySentences"] = memo.manualKeySentences

        memoDict["speakers"] = memo.speakers.map { speaker -> [String: Any] in
            [
                "id": speaker.id.uuidString,
                "name": speaker.name,
                "colorHex": speaker.colorHex,
                "isPriority": speaker.isPriority
            ]
        }
        memoDict["utterances"] = memo.utterances.map { item -> [String: Any] in
            var dict: [String: Any] = [
                "id": item.id.uuidString,
                "speakerID": item.speakerID.uuidString,
                "speakerName": memo.speakerName(for: item.speakerID),
                "startTime": item.startTime,
                "endTime": item.endTime,
                "text": item.text,
                "isStarred": item.isStarred,
                "isSoftVoice": item.isSoftVoice
            ]
            if let confidence = item.confidence { dict["confidence"] = confidence }
            return dict
        }
        memoDict["keyPoints"] = memo.keyPoints.map { point -> [String: Any] in
            var dict: [String: Any] = [
                "id": point.id.uuidString,
                "category": point.category.rawValue,
                "text": point.text,
                "speakerName": point.speakerName,
                "isManualStar": point.isManualStar
            ]
            if let speakerID = point.speakerID { dict["speakerID"] = speakerID.uuidString }
            if let timestamp = point.timestamp { dict["timestamp"] = timestamp }
            return dict
        }
        memoDict["actionItems"] = memo.actionItems.map { item -> [String: Any] in
            var dict: [String: Any] = [
                "id": item.id.uuidString,
                "title": item.title,
                "ownerHint": item.ownerHint,
                "dueHint": item.dueHint,
                "isDone": item.isDone
            ]
            if let timestamp = item.timestamp { dict["timestamp"] = timestamp }
            return dict
        }
        root["memo"] = memoDict

        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    // MARK: - File naming & writing

    static func fileName(memo: VoiceMemoRecord, format: VoiceExportFormat, date: Date = Date()) -> String {
        let safeTitle = sanitizeFileName(memo.title)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let stamp = formatter.string(from: date)
        let base = safeTitle.isEmpty ? "语音纪要" : safeTitle
        return "\(base)-\(stamp).\(format.fileExtension)"
    }

    /// 去掉文件名非法字符并截断到 40 个字符
    static func sanitizeFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = cleaned.replacingOccurrences(of: "--", with: "-")
        return String(collapsed.prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-. "))
    }

    /// 写出到临时导出目录，返回可分享的文件 URL
    static func writeFile(memo: VoiceMemoRecord, options: VoiceExportOptions) -> URL? {
        let content = render(memo: memo, options: options)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("VoiceExports", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(fileName(memo: memo, format: options.format))
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private static func dialogueUtterances(memo: VoiceMemoRecord, options: VoiceExportOptions) -> [VoiceUtterance] {
        var items = memo.utterances
        if options.includeStarredOnly {
            items = items.filter(\.isStarred)
        }
        return items
    }

    private static func sanitizedText(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    /// 时间戳：不足 1 小时 mm:ss，超过 1 小时 h:mm:ss
    private static func longClock(_ seconds: TimeInterval) -> String {
        VoiceMemoRecord.formatClock(seconds)
    }
}
