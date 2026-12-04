import Foundation
import NaturalLanguage
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 本地提炼结果
struct VoiceSummaryOutput {
    let suggestedTitle: String
    let keyPoints: [VoiceSummaryPoint]
    let actionItems: [VoiceActionItem]
    let keywords: [String]
}

/// 严格纯本地规则 + TF-IDF 关键词中心度 + NaturalLanguage（及可选端侧 FoundationModels）要点/结论/行动项提炼器
enum VoiceSummaryExtractor {

    // MARK: - Trigger Dictionaries & Regexes

    /// 强决策/口径/结论词组（已移除单字「以」误触发陷阱，改为精确短语）
    private static let decisionPhrases: [String] = [
        "最终决定", "最后决定", "决定下来", "确定下来", "定下来", "拍板", "就这么定",
        "最终方案", "最终结论", "结论是", "达成的共识", "原则上", "统一口径",
        "统一按", "按这个标准", "按这个方案", "以这个为准", "以此为准", "为准",
        "控制在", "不超过", "不低于", "不高于", "上限", "下限", "封顶", "保底",
        "先缓一缓", "暂缓", "先不推进", "先不做", "取消", "砍掉", "保留",
        "必须", "务必", "严禁", "绝对不能", "核心是", "关键是", "重点是",
        "最重要的是", "需要注意的是", "注意一下", "风险在于", "问题在于", "卡点是",
        "瓶颈在于", "前提是", "条件是", "目标是", "要求是", "总结一下", "总而言之"
    ]

    private static let decisionRegexes: [String] = [
        #"以.{1,10}为准"#,
        #"由.{1,6}(?:统一|全权|负责|拍板)"#,
        #"(?:同意|通过|确定|采纳).{1,10}(?:方案|预算|报价|排期|版本)"#
    ]

    private static let actionTriggers: [String] = [
        "记得", "别忘了", "务必", "麻烦", "安排", "跟进", "对接", "整理",
        "发我", "发给", "发一下", "发出来", "提交", "交付", "上线", "发布",
        "测试", "核对", "复核", "确认一下", "推进", "约一下", "拉个会",
        "改一下", "修改", "补充", "更新", "同步给", "同步一下", "梳理",
        "落实", "负责", "抓紧", "汇总", "出个", "写一下", "补齐", "排查",
        "我来", "我去", "咱们先", "先去"
    ]

    private static let deadlinePatterns: [String] = [
        #"本?周[一二三四五六日天][上下午晚]?前?"#,
        #"这周[一二三四五六日天内]?[上下午晚]?前?"#,
        #"下个?周[一二三四五六日天][上下午晚]?前?"#,
        #"今[天晚]上?[前点]?|明[天早晚][前点]?|后天[前点]?"#,
        #"[本上下]?月底前?|这几天|两三天内|本周内|下周内|节前|年前|会后"#,
        #"[本上下]?季度|Q[1-4]"#,
        #"\d{1,2}月\d{1,2}[日号]前?"#,
        #"[一二三四五六七八九十]{1,2}月[一二三四五六七八九十]{1,3}[日号]前?"#,
        #"\d{1,2}[:：点]\d{0,2}[分半]?前?"#
    ]

    /// 同时匹配阿拉伯数字和中文数字（如「15万」「十五万」「百分之三十」「两周」）
    private static let numberAnchorRegex = #"(?:\d+(?:\.\d+)?|[零一二两三四五六七八九十百千万亿半几]+)\s*(?:万|千|百|亿|元|块|%|％|折|倍|天|周|个月|年|小时|分钟|次|项|条|份|人|个|家|台|套|单|笔|点|级|期|号|批)|百分之[零一二两三四五六七八九十百千万\d]+|第[一二三四五六七八九十\d]+[步阶段点条项]"#

    private static let fillerOnlyPatterns: [String] = [
        #"^(?:嗯+|啊+|呃+|哦+|对+了?|好+的?|行+吧?|明白|没问题|知道了|可以了|就这样|是吧|对吧)[，。！？、,.!? ]*$"#,
        #"^(?:喂+|听得[到清]吗|能听到吗|卡了吗|等一下|稍等一下|不好意思)[，。！？、,.!? ]*$"#
    ]

    private static let stopWords: Set<String> = [
        "这个", "那个", "就是", "然后", "因为", "所以", "但是", "还是", "或者",
        "如果", "其实", "可能", "应该", "觉得", "意思", "时候", "东西", "事情",
        "问题", "方面", "情况", "工作", "大家", "我们", "你们", "他们", "自己",
        "一下", "一点", "一些", "目前", "现在", "今天", "明天", "昨天", "这里",
        "那里", "怎么", "什么", "这样", "那样", "可以", "没有", "已经", "比较",
        "需要", "确认", "安排", "沟通", "处理", "感觉", "应该", "非常", "基本",
        "主要", "开始", "之后", "之前", "说话人", "不过", "还有", "另外", "同时"
    ]

    // MARK: - Synchronous Heuristic + TF-IDF Extraction

    static func extract(
        fullTranscript: String = "",
        from utterances: [VoiceUtterance],
        speakers: [VoiceSpeakerProfile],
        manualBookmarks: [TimeInterval],
        manualKeySentences: [String] = [],
        customHotwords: [String] = [],
        createdAt: Date,
        existingTitle: String? = nil
    ) -> VoiceSummaryOutput {
        let speakerMap = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0) })
        let manualKeySet = Set(manualKeySentences.map { normalizeForComparison($0) }.filter { !$0.isEmpty })

        // 1. 优先以连续全文作为句法与语料基础，并映射回带时间戳与说话人的发言片段
        let trimmedFull = fullTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let corpusText: String
        if !trimmedFull.isEmpty {
            corpusText = trimmedFull
        } else {
            corpusText = utterances
                .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "。")
        }

        // 2. 先提取整篇高价值关键词（结合 NaturalLanguage 词性/实体 + 用户热词）用于后续句子的中心度加分
        let keywords = extractKeywords(
            from: corpusText,
            customHotwords: customHotwords,
            limit: 6
        )
        let topicKeywords = Set(keywords + customHotwords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 })

        struct SentenceSource {
            let text: String
            let utteranceID: UUID?
            let speakerID: UUID?
            let speakerName: String
            let isPrioritySpeaker: Bool
            let isManualStar: Bool
            let isSoftVoice: Bool
            let timestamp: TimeInterval?
            let rawIndex: Int
        }

        var sentenceSources: [SentenceSource] = []

        if !trimmedFull.isEmpty {
            let rawSentences = splitChineseSentences(trimmedFull)
            for (idx, sent) in rawSentences.enumerated() {
                let matchedUtt = bestMatchingUtterance(for: sent, in: utterances)
                let speaker = matchedUtt.flatMap { speakerMap[$0.speakerID] }
                let hasStar = (matchedUtt?.isStarred ?? false) ||
                    manualKeySet.contains(normalizeForComparison(sent)) ||
                    (matchedUtt.map { utt in
                        manualBookmarks.contains { $0 >= utt.startTime - 2.0 && $0 <= utt.endTime + 2.0 }
                    } ?? false)

                sentenceSources.append(
                    SentenceSource(
                        text: sent,
                        utteranceID: matchedUtt?.id,
                        speakerID: matchedUtt?.speakerID,
                        speakerName: speaker?.name ?? "",
                        isPrioritySpeaker: speaker?.isPriority ?? false,
                        isManualStar: hasStar,
                        isSoftVoice: matchedUtt?.isSoftVoice ?? false,
                        timestamp: matchedUtt?.startTime,
                        rawIndex: idx
                    )
                )
            }
        } else {
            var runningIdx = 0
            for utt in utterances {
                let cleanUtt = utt.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanUtt.isEmpty else { continue }
                let speaker = speakerMap[utt.speakerID]
                let hasStar = utt.isStarred || manualBookmarks.contains {
                    $0 >= utt.startTime - 2.0 && $0 <= utt.endTime + 2.0
                }
                for sent in splitChineseSentences(cleanUtt) {
                    let norm = normalizeForComparison(sent)
                    let manualHit = hasStar || manualKeySet.contains(norm)
                    sentenceSources.append(
                        SentenceSource(
                            text: sent,
                            utteranceID: utt.id,
                            speakerID: utt.speakerID,
                            speakerName: speaker?.name ?? "说话人",
                            isPrioritySpeaker: speaker?.isPriority ?? false,
                            isManualStar: manualHit,
                            isSoftVoice: utt.isSoftVoice,
                            timestamp: utt.startTime,
                            rawIndex: runningIdx
                        )
                    )
                    runningIdx += 1
                }
            }
        }

        // 3. 多维度语义与结构评分
        struct ScoredSentence {
            let text: String
            let speakerID: UUID?
            let speakerName: String
            let isManualStar: Bool
            let timestamp: TimeInterval?
            let rawIndex: Int
            let score: Double
            let isDecision: Bool
            let isAction: Bool
        }

        var scoredList: [ScoredSentence] = []
        var prevWasQuestion = false

        for src in sentenceSources {
            let s = cleanSentenceEdges(src.text)
            let wasQ = s.hasSuffix("？") || s.hasSuffix("?") || isInterrogativeSentence(s)
            defer { prevWasQuestion = wasQ }

            if isLowValueFiller(s) && !src.isManualStar {
                continue
            }

            let hasNumberAnchor = s.range(of: numberAnchorRegex, options: .regularExpression) != nil
            let hasDeadline = deadlinePatterns.contains {
                s.range(of: $0, options: .regularExpression) != nil
            }
            let decisionPhraseHits = decisionPhrases.filter { s.contains($0) }.count
            let decisionRegexHits = decisionRegexes.filter { s.range(of: $0, options: .regularExpression) != nil }.count
            let decisionHits = decisionPhraseHits + decisionRegexHits
            let actionHits = actionTriggers.filter { s.contains($0) }.count
            let topicHits = topicKeywords.filter { s.contains($0) }.count

            // 太短（< 8 字）除非有强数字/决策/人工星标，否则信息密度不足
            let minLen = (src.isManualStar || decisionHits > 0 || (hasNumberAnchor && actionHits > 0)) ? 5 : 8
            guard s.count >= minLen else { continue }

            var score: Double = 0.0
            if src.isManualStar { score += 9.0 }
            if src.isPrioritySpeaker { score += 2.0 }
            if src.isSoftVoice { score += 0.5 }
            if prevWasQuestion && !wasQ { score += 0.9 } // 紧随提问后的回答句往往含明确结论

            score += Double(decisionHits) * 2.5
            score += Double(actionHits) * 1.45
            if hasNumberAnchor { score += 2.0 }
            if hasDeadline { score += 1.6 }
            score += min(3.2, Double(topicHits) * 0.95)

            // 适中长度陈述句更适合直接作为重点摘要
            if s.count >= 12 && s.count <= 68 {
                score += 1.0
            } else if s.count > 105 {
                score -= 0.8
            }

            // 纯疑问句降权（除非自带硬数字/决策/明确任务）
            if wasQ && decisionHits == 0 && !hasNumberAnchor && actionHits == 0 {
                score -= 1.8
            }

            let isDecision = decisionHits > 0 || (hasNumberAnchor && (src.isPrioritySpeaker || src.isManualStar || topicHits >= 1))
            let isAction = (actionHits > 0 && !wasQ) || (hasDeadline && actionHits > 0)

            scoredList.append(
                ScoredSentence(
                    text: s,
                    speakerID: src.speakerID,
                    speakerName: src.speakerName,
                    isManualStar: src.isManualStar,
                    timestamp: src.timestamp,
                    rawIndex: src.rawIndex,
                    score: score,
                    isDecision: isDecision,
                    isAction: isAction
                )
            )
        }

        // 4. 提取核心要点与结论（优先人工标星 + 高分决策/高信息密度陈述句，去重且最多 8 条）
        let rankedPoints = scoredList
            .filter { $0.score >= 2.0 || $0.isManualStar }
            .sorted {
                if $0.isManualStar != $1.isManualStar { return $0.isManualStar && !$1.isManualStar }
                if abs($0.score - $1.score) > 0.35 { return $0.score > $1.score }
                return $0.rawIndex < $1.rawIndex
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

        // 兜底：若无触发强规则但有正文，挑出信息密度（中心关键词 + 长度）最高的前 3 句
        if keyPoints.isEmpty && !scoredList.isEmpty {
            let fallback = scoredList
                .sorted {
                    if abs($0.score - $1.score) > 0.25 { return $0.score > $1.score }
                    return $0.rawIndex < $1.rawIndex
                }
                .prefix(3)
            for cand in fallback {
                keyPoints.append(
                    VoiceSummaryPoint(
                        category: cand.isDecision ? .decision : .keyPoint,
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

        // 5. 提取待办行动项（留在备忘内勾选）
        var actionItems: [VoiceActionItem] = []
        let actionCandidates = scoredList
            .filter { $0.isAction && $0.score >= 1.5 }
            .sorted { $0.score > $1.score }

        for cand in actionCandidates {
            let normalizedTitle = normalizeActionTitle(cand.text)
            guard normalizedTitle.count >= 5 else { continue }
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

        // 6. 生成建议标题（如已有用户自定义标题则沿用）
        let suggestedTitle = buildSuggestedTitle(
            existingTitle: existingTitle,
            keywords: keywords,
            keyPoints: keyPoints,
            createdAt: createdAt
        )

        return VoiceSummaryOutput(
            suggestedTitle: suggestedTitle,
            keyPoints: keyPoints,
            actionItems: actionItems,
            keywords: keywords
        )
    }

    // MARK: - Optional On-Device FoundationModels Enhancement (iOS 26+)

    /// 在支持 Apple Intelligence 的设备上额外执行本地大模型语义提炼，并将结果映射回真实时间轴与说话人
    static func extractEnhancedAsync(
        fullTranscript: String,
        from utterances: [VoiceUtterance],
        speakers: [VoiceSpeakerProfile],
        manualBookmarks: [TimeInterval],
        manualKeySentences: [String],
        customHotwords: [String],
        createdAt: Date,
        existingTitle: String?,
        enableLLM: Bool
    ) async -> VoiceSummaryOutput {
        let baseline = extract(
            fullTranscript: fullTranscript,
            from: utterances,
            speakers: speakers,
            manualBookmarks: manualBookmarks,
            manualKeySentences: manualKeySentences,
            customHotwords: customHotwords,
            createdAt: createdAt,
            existingTitle: existingTitle
        )

        let cleanText = fullTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enableLLM, cleanText.count >= 40 else { return baseline }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.availability == .available else { return baseline }

            let truncated = cleanText.count > 3200 ? String(cleanText.prefix(3200)) : cleanText
            let speakerMap = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0) })

            let instructions = """
            你是中文会议与沟通纪要提炼助手。请根据用户的纯文本录音转写，提炼核心要点、决策结论、行动待办和关键词。
            只输出严格合法的 JSON（不要 markdown 代码块，不要额外说明），结构如下：
            {"title":"12字以内精准主题","keywords":["词1","词2"],"keyPoints":[{"category":"decision或keyPoint","text":"完整简练要点句"}],"actionItems":[{"title":"行动内容","owner":"负责人或空字符串","due":"时间节点或空字符串"}]}
            要求：
            1. keyPoints 最多 6 条，严禁挑选空话套话，必须包含实质结论、数据口径、风险或核心观点。
            2. 不要编造原文中没有的数字、人名或日期。
            """

            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(to: truncated)
                if let parsed = parseLLMJSON(response.content) {
                    var mergedPoints: [VoiceSummaryPoint] = baseline.keyPoints.filter(\.isManualStar)

                    for item in (parsed.keyPoints ?? []).prefix(7) {
                        let cleanPoint = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard cleanPoint.count >= 6 else { continue }
                        if mergedPoints.contains(where: { isNearDuplicate($0.text, cleanPoint) }) { continue }
                        let matchedUtt = bestMatchingUtterance(for: cleanPoint, in: utterances)
                        let spName = matchedUtt.flatMap { speakerMap[$0.speakerID]?.name } ?? ""
                        mergedPoints.append(
                            VoiceSummaryPoint(
                                category: item.category == "decision" ? .decision : .keyPoint,
                                text: cleanPoint,
                                speakerID: matchedUtt?.speakerID,
                                speakerName: spName,
                                timestamp: matchedUtt?.startTime,
                                isManualStar: false
                            )
                        )
                    }

                    if mergedPoints.isEmpty {
                        mergedPoints = baseline.keyPoints
                    } else {
                        mergedPoints.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }
                    }

                    var mergedActions: [VoiceActionItem] = []
                    for act in (parsed.actionItems ?? []).prefix(8) {
                        let t = act.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard t.count >= 4 else { continue }
                        if mergedActions.contains(where: { isNearDuplicate($0.title, t) }) { continue }
                        let matchedUtt = bestMatchingUtterance(for: t, in: utterances)
                        mergedActions.append(
                            VoiceActionItem(
                                title: t,
                                ownerHint: (act.owner ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                dueHint: (act.due ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                timestamp: matchedUtt?.startTime,
                                isDone: false
                            )
                        )
                    }
                    if mergedActions.isEmpty {
                        mergedActions = baseline.actionItems
                    }

                    let parsedKeywords = (parsed.keywords ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    let finalKeywords = parsedKeywords.isEmpty
                        ? baseline.keywords
                        : Array(parsedKeywords.prefix(6))

                    let parsedTitle = (parsed.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalTitle: String
                    if let existing = existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !existing.isEmpty,
                       !existing.hasPrefix("语音备忘 ·"),
                       !existing.hasPrefix("关于") {
                        finalTitle = existing
                    } else if !parsedTitle.isEmpty {
                        finalTitle = parsedTitle
                    } else {
                        finalTitle = baseline.suggestedTitle
                    }

                    return VoiceSummaryOutput(
                        suggestedTitle: finalTitle,
                        keyPoints: mergedPoints,
                        actionItems: mergedActions,
                        keywords: finalKeywords
                    )
                }
            } catch {
                return baseline
            }
        }
        #endif

        return baseline
    }

    private struct LLMSummaryPayload: Decodable {
        struct PointItem: Decodable {
            let category: String?
            let text: String
        }
        struct ActionPayload: Decodable {
            let title: String
            let owner: String?
            let due: String?
        }
        let title: String?
        let keywords: [String]?
        let keyPoints: [PointItem]?
        let actionItems: [ActionPayload]?
    }

    private static func parseLLMJSON(_ raw: String) -> LLMSummaryPayload? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}") ,
           start <= end {
            cleaned = String(cleaned[start...end])
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(LLMSummaryPayload.self, from: data)
    }

    // MARK: - Sentence Splitting & Utterance Matching

    static func splitChineseSentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var results: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let piece = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { return true }

            if piece.count > 48 {
                let subParts = splitLongClause(piece)
                results.append(contentsOf: subParts)
            } else {
                results.append(piece)
            }
            return true
        }
        return results.isEmpty ? [text] : results
    }

    private static func splitLongClause(_ sentence: String) -> [String] {
        // 先按分号/换行切，再对超长逗号从句在转折连词前拆开
        let majorParts = sentence.components(separatedBy: CharacterSet(charactersIn: "；;\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let breakPrefixes = ["但是", "不过", "所以", "因此", "另外", "同时", "重点是", "核心是", "需要注意", "结论是"]
        var out: [String] = []
        for part in majorParts {
            if part.count <= 52 {
                out.append(part)
                continue
            }
            let commaParts = part.components(separatedBy: "，")
            var current = ""
            for cp in commaParts {
                let c = cp.trimmingCharacters(in: .whitespaces)
                guard !c.isEmpty else { continue }
                let shouldBreak = !current.isEmpty && current.count >= 16 &&
                    (breakPrefixes.contains(where: { c.hasPrefix($0) }) || current.count + c.count > 56)
                if shouldBreak {
                    out.append(current)
                    current = c
                } else {
                    current = current.isEmpty ? c : (current + "，" + c)
                }
            }
            if !current.isEmpty {
                out.append(current)
            }
        }
        return out
    }

    private static func bestMatchingUtterance(for sentence: String, in utterances: [VoiceUtterance]) -> VoiceUtterance? {
        let targetBigrams = charBigrams(normalizeForComparison(sentence))
        guard !targetBigrams.isEmpty, !utterances.isEmpty else { return utterances.first }

        var bestUtt: VoiceUtterance? = nil
        var bestScore: Double = 0.0
        let cleanSentence = normalizeForComparison(sentence)

        for utt in utterances {
            let cleanUtt = normalizeForComparison(utt.text)
            guard !cleanUtt.isEmpty else { continue }
            if cleanUtt.contains(cleanSentence) || cleanSentence.contains(cleanUtt) {
                return utt
            }
            let uttBigrams = charBigrams(cleanUtt)
            let inter = targetBigrams.intersection(uttBigrams).count
            if inter == 0 { continue }
            let overlap = Double(inter) / Double(min(targetBigrams.count, uttBigrams.count))
            if overlap > bestScore {
                bestScore = overlap
                bestUtt = utt
            }
        }
        return bestScore >= 0.25 ? bestUtt : nil
    }

    // MARK: - NLP, Keyword & Text Helpers

    private static func buildSuggestedTitle(
        existingTitle: String?,
        keywords: [String],
        keyPoints: [VoiceSummaryPoint],
        createdAt: Date
    ) -> String {
        if let existing = existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           !existing.hasPrefix("语音备忘 ·") {
            return existing
        }
        if !keywords.isEmpty {
            let topic = keywords.prefix(3).joined(separator: "、")
            return "关于\(topic)的沟通备忘"
        }
        if let firstPoint = keyPoints.first?.text {
            let snippet = String(firstPoint.prefix(16)).trimmingCharacters(in: .punctuationCharacters)
            if snippet.count >= 4 {
                return snippet
            }
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_Hans_CN")
        fmt.dateFormat = "M月d日 HH:mm"
        return "语音备忘 · \(fmt.string(from: createdAt))"
    }

    private static func cleanSentenceEdges(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let fillers = [
            "嗯，", "嗯…", "那个，", "就是说，", "然后，", "其实呢，", "那这样，",
            "对对对，", "好的好的，", "那个", "就是", "然后", "嗯"
        ]
        var changed = true
        while changed {
            changed = false
            for filler in fillers where s.hasPrefix(filler) && s.count > filler.count + 5 {
                s = String(s.dropFirst(filler.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ，,：:"))
                changed = true
            }
        }
        return s
    }

    private static func isLowValueFiller(_ sentence: String) -> Bool {
        let s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return true }
        return fillerOnlyPatterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isInterrogativeSentence(_ sentence: String) -> Bool {
        let questionEndings = ["吗", "呢", "对不对", "是不是", "有没有", "行不行", "好不好", "可不可以", "怎么说", "为什么"]
        let trimmed = sentence.trimmingCharacters(in: CharacterSet(charactersIn: " 。！？!?"))
        return questionEndings.contains { trimmed.hasSuffix($0) }
    }

    private static func normalizeActionTitle(_ sentence: String) -> String {
        var s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        let trims = ["你", "麻烦", "请", "记得", "别忘了", "一定", "尽快", "咱们", "大家"]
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

    private static func extractKeywords(from text: String, customHotwords: [String], limit: Int) -> [String] {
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
            guard tag == .noun || tag == .organizationName || tag == .personalName || tag == .placeName || tag == .verb else {
                return true
            }
            let word = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard word.count >= 2, word.count <= 10, !stopWords.contains(word) else {
                return true
            }
            let weight: Double
            switch tag {
            case .organizationName, .personalName: weight = 2.0
            case .noun, .placeName: weight = 1.2
            default: weight = 0.55 // 实义动词低权重辅助，避免名词分词不全
            }
            freq[word, default: 0] += weight
            return true
        }

        // 若正文中高频出现用户自定义热词，予以额外加权确保提炼出来
        for hotword in customHotwords {
            let clean = hotword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2 else { continue }
            let count = text.components(separatedBy: clean).count - 1
            if count > 0 {
                freq[clean, default: 0] += Double(count) * 2.2
            }
        }

        return freq
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key.count > $1.key.count
            }
            .prefix(limit)
            .map(\.key)
    }

    static func normalizeForComparison(_ text: String) -> String {
        let punct = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
        return String(text.unicodeScalars.filter { !punct.contains($0) })
    }

    private static func charBigrams(_ s: String) -> Set<String> {
        let chars = Array(s)
        guard chars.count >= 2 else {
            return chars.isEmpty ? [] : [s]
        }
        var set = Set<String>()
        set.reserveCapacity(chars.count - 1)
        for i in 0..<(chars.count - 1) {
            set.insert(String(chars[i]) + String(chars[i + 1]))
        }
        return set
    }

    private static func isNearDuplicate(_ a: String, _ b: String) -> Bool {
        let na = normalizeForComparison(a)
        let nb = normalizeForComparison(b)
        if na == nb { return true }
        if na.count >= 6 && nb.contains(na) { return true }
        if nb.count >= 6 && na.contains(nb) { return true }
        let ba = charBigrams(na)
        let bb = charBigrams(nb)
        guard !ba.isEmpty && !bb.isEmpty else { return false }
        let inter = ba.intersection(bb).count
        let union = ba.union(bb).count
        return Double(inter) / Double(max(1, union)) >= 0.58
    }
}
