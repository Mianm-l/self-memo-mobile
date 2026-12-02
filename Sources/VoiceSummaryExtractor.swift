import Foundation
import NaturalLanguage

/// 本地提炼结果
struct VoiceSummaryOutput {
    let suggestedTitle: String
    let keyPoints: [VoiceSummaryPoint]
    let actionItems: [VoiceActionItem]
    let keywords: [String]
}

/// 严格纯本地规则 + NaturalLanguage 要点、结论、行动项与关键词提炼器（零网络）
enum VoiceSummaryExtractor {

    private static let decisionTriggers: [String] = [
        "决定", "确定", "定下来", "拍板", "最终", "结论", "原则上", "口径",
        "统一", "以", "为准", "控制在", "不超过", "上限", "下限", "先缓一缓",
        "先不", "不要", "必须", "务必", "重点", "核心", "关键", "注意"
    ]

    private static let actionTriggers: [String] = [
        "需要", "记得", "别忘了", "麻烦", "安排", "跟进", "对接", "整理",
        "发我", "发给", "发一下", "发出来", "确认", "核对", "复核", "提交",
        "推进", "拉个会", "约一下", "改一下", "补充", "更新", "同步", "准备",
        "看一下", "梳理", "落实", "负责", "抓紧"
    ]

    private static let deadlinePatterns: [String] = [
        #"本?周[一二三四五六日天][上下午晚]?前?"#,
        #"下个?周[一二三四五六日天][上下午晚]?前?"#,
        #"今[天晚]上?[前点]?|明[天早晚][前点]?|后天[前点]?"#,
        #"[上下]月底前?|月底前?|本周内|这几天"#,
        #"\d{1,2}月\d{1,2}[日号]前?"#,
        #"\d{1,2}[:：点]\d{0,2}[分半]?前?"#
    ]

    private static let numberAnchorRegex = #"\d+(?:\.\d+)?\s*(?:万|千|百|亿|元|块|%|％|天|周|个月|年|小时|分钟|次|项|条|份|人)"#

    private static let stopWords: Set<String> = [
        "这个", "那个", "就是", "然后", "因为", "所以", "但是", "还是", "或者",
        "如果", "其实", "可能", "应该", "觉得", "意思", "时候", "东西", "事情",
        "问题", "方面", "情况", "工作", "大家", "我们", "你们", "他们", "自己",
        "一下", "一点", "一些", "目前", "现在", "今天", "明天", "昨天", "这里",
        "那里", "怎么", "什么", "这样", "那样", "可以", "没有", "已经", "比较"
    ]

    static func extract(
        from utterances: [VoiceUtterance],
        speakers: [VoiceSpeakerProfile],
        manualBookmarks: [TimeInterval],
        createdAt: Date,
        existingTitle: String? = nil
    ) -> VoiceSummaryOutput {
        let speakerMap = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0) })

        // 1. 分句与打分提取要点
        struct ScoredSentence {
            let text: String
            let utteranceID: UUID
            let speakerID: UUID
            let speakerName: String
            let isPrioritySpeaker: Bool
            let isManualStar: Bool
            let timestamp: TimeInterval
            let score: Double
            let isDecision: Bool
            let isAction: Bool
        }

        var scoredList: [ScoredSentence] = []
        var fullCorpus: [String] = []

        for utt in utterances {
            let cleanUtt = utt.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanUtt.isEmpty else { continue }
            fullCorpus.append(cleanUtt)

            let speaker = speakerMap[utt.speakerID]
            let speakerName = speaker?.name ?? "说话人"
            let isPriority = speaker?.isPriority ?? false
            let hasStar = utt.isStarred || manualBookmarks.contains(where: {
                $0 >= utt.startTime - 2.0 && $0 <= utt.endTime + 2.0
            })

            let sentences = splitChineseSentences(cleanUtt)
            for sentence in sentences {
                let s = cleanSentenceEdges(sentence)
                guard s.count >= 6 else { continue }

                var score: Double = 0.0
                if hasStar { score += 5.5 }
                if isPriority { score += 2.2 }
                if utt.isSoftVoice { score += 0.6 } // 重点捞起的轻声发言适度加权

                let decisionHits = decisionTriggers.filter { s.contains($0) }.count
                let actionHits = actionTriggers.filter { s.contains($0) }.count
                let hasNumberAnchor = s.range(of: numberAnchorRegex, options: .regularExpression) != nil
                let hasDeadline = deadlinePatterns.contains {
                    s.range(of: $0, options: .regularExpression) != nil
                }

                score += Double(decisionHits) * 2.1
                score += Double(actionHits) * 1.6
                if hasNumberAnchor { score += 1.8 }
                if hasDeadline { score += 1.5 }
                if s.count >= 12 && s.count <= 68 { score += 0.8 }
                if s.hasSuffix("？") || s.hasSuffix("?") { score -= 0.7 }

                scoredList.append(
                    ScoredSentence(
                        text: s,
                        utteranceID: utt.id,
                        speakerID: utt.speakerID,
                        speakerName: speakerName,
                        isPrioritySpeaker: isPriority,
                        isManualStar: hasStar,
                        timestamp: utt.startTime,
                        score: score,
                        isDecision: decisionHits > 0 || (hasNumberAnchor && (isPriority || hasStar)),
                        isAction: actionHits > 0 || (hasDeadline && actionHits > 0)
                    )
                )
            }
        }

        // 2. 提取核心要点（优先人工标星 + 高分决策/信息句，去重且最多保留 8 条）
        let rankedPoints = scoredList
            .filter { $0.score >= 1.5 || $0.isManualStar }
            .sorted {
                if $0.isManualStar != $1.isManualStar { return $0.isManualStar && !$1.isManualStar }
                if abs($0.score - $1.score) > 0.4 { return $0.score > $1.score }
                return $0.timestamp < $1.timestamp
            }

        var keyPoints: [VoiceSummaryPoint] = []
        for cand in rankedPoints {
            if keyPoints.contains(where: { isNearDuplicate($0.text, cand.text) }) { continue }
            let category: VoicePointCategory = cand.isDecision ? .decision : .keyPoint
            keyPoints.append(
                VoiceSummaryPoint(
                    category: category,
                    text: cand.text,
                    speakerID: cand.speakerID,
                    speakerName: cand.speakerName,
                    timestamp: cand.timestamp,
                    isManualStar: cand.isManualStar
                )
            )
            if keyPoints.count >= 8 { break }
        }

        // 若没有触发强关键词但有文本，保底截取 2~3 条最完整陈述句
        if keyPoints.isEmpty && !scoredList.isEmpty {
            let fallback = scoredList
                .sorted { $0.score > $1.score }
                .prefix(3)
            for cand in fallback {
                keyPoints.append(
                    VoiceSummaryPoint(
                        category: .keyPoint,
                        text: cand.text,
                        speakerID: cand.speakerID,
                        speakerName: cand.speakerName,
                        timestamp: cand.timestamp,
                        isManualStar: cand.isManualStar
                    )
                )
            }
        }
        keyPoints.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }

        // 3. 提取待办行动项（留在备忘内勾选，不写入系统提醒事项）
        var actionItems: [VoiceActionItem] = []
        let actionCandidates = scoredList
            .filter { $0.isAction }
            .sorted { $0.score > $1.score }

        for cand in actionCandidates {
            let normalizedTitle = normalizeActionTitle(cand.text)
            guard normalizedTitle.count >= 4 else { continue }
            if actionItems.contains(where: { isNearDuplicate($0.title, normalizedTitle) }) { continue }

            let dueHint = extractFirstDeadline(in: cand.text)
            let ownerHint = extractOwnerHint(in: cand.text, speakerName: cand.speakerName)
            actionItems.append(
                VoiceActionItem(
                    title: normalizedTitle,
                    ownerHint: ownerHint,
                    dueHint: dueHint,
                    timestamp: cand.timestamp,
                    isDone: false
                )
            )
            if actionItems.count >= 8 { break }
        }
        actionItems.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }

        // 4. NaturalLanguage 词性/实体提取关键词
        let keywords = extractKeywords(from: fullCorpus.joined(separator: "。"), limit: 5)

        // 5. 生成建议标题（如已有用户自定义标题则沿用）
        let suggestedTitle: String
        if let existing = existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           !existing.hasPrefix("语音备忘 ·") {
            suggestedTitle = existing
        } else if !keywords.isEmpty {
            let topic = keywords.prefix(3).joined(separator: "、")
            suggestedTitle = "关于\(topic)的沟通备忘"
        } else {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "zh_Hans_CN")
            fmt.dateFormat = "M月d日 HH:mm"
            suggestedTitle = "语音备忘 · \(fmt.string(from: createdAt))"
        }

        return VoiceSummaryOutput(
            suggestedTitle: suggestedTitle,
            keyPoints: keyPoints,
            actionItems: actionItems,
            keywords: keywords
        )
    }

    // MARK: - NLP & Text Helpers

    private static func splitChineseSentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var results: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let piece = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty {
                // 若单句过长且带分号或长逗号子句，进一步拆分便于要点展示
                if piece.count > 56 {
                    let subParts = piece.components(separatedBy: CharacterSet(charactersIn: "；;"))
                    for sub in subParts where !sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        results.append(sub)
                    }
                } else {
                    results.append(piece)
                }
            }
            return true
        }
        return results.isEmpty ? [text] : results
    }

    private static func cleanSentenceEdges(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fillers = ["嗯，", "嗯…", "那个，", "就是说，", "然后，", "那个", "嗯"]
        for filler in fillers where s.hasPrefix(filler) && s.count > filler.count + 4 {
            s = String(s.dropFirst(filler.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func normalizeActionTitle(_ sentence: String) -> String {
        var s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let trims = ["你", "麻烦", "请", "记得", "别忘了", "一定", "尽快"]
        for prefix in trims where s.hasPrefix(prefix) && s.count > prefix.count + 4 {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ，,：:"))
        }
        if s.hasSuffix("。") || s.hasSuffix("，") {
            s = String(s.dropLast())
        }
        return s
    }

    private static func extractFirstDeadline(in text: String) -> String {
        for pattern in deadlinePatterns {
            if let range = text.range(of: pattern, options: .regularExpression) {
                return String(text[range])
            }
        }
        return ""
    }

    private static func extractOwnerHint(in text: String, speakerName: String) -> String {
        if text.contains("我来") || text.contains("我去") || text.contains("我这边") {
            return "我"
        }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var foundPerson = ""
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, range in
            if tag == .personalName {
                let candidate = String(text[range])
                if candidate.count >= 2 && candidate.count <= 4 {
                    foundPerson = candidate
                    return false
                }
            }
            return true
        }
        if !foundPerson.isEmpty { return foundPerson }
        return speakerName
    }

    private static func extractKeywords(from text: String, limit: Int) -> [String] {
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameTypeOrLexicalClass])
        tagger.string = text

        var freq: [String: Double] = [:]
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex,
            unit: .word,
            scheme: .nameTypeOrLexicalClass,
            options: [.omitWhitespace, .omitPunctuation, .omitOther]
        ) { tag, range in
            guard tag == .noun || tag == .organizationName || tag == .personalName || tag == .placeName else {
                return true
            }
            let word = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard word.count >= 2, word.count <= 10, !stopWords.contains(word) else {
                return true
            }
            let weight: Double = (tag == .organizationName || tag == .personalName) ? 1.8 : 1.0
            freq[word, default: 0] += weight
            return true
        }

        return freq
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key.count > $1.key.count
            }
            .prefix(limit)
            .map(\.key)
    }

    private static func isNearDuplicate(_ a: String, _ b: String) -> Bool {
        let sa = Set(a)
        let sb = Set(b)
        guard !sa.isEmpty && !sb.isEmpty else { return false }
        let inter = sa.intersection(sb).count
        let union = sa.union(sb).count
        return Double(inter) / Double(max(1, union)) >= 0.72
    }
}
