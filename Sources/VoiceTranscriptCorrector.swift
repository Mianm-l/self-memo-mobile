import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 纯本地转写错词纠正与段落排版引擎
/// - 第 1 层：ASR 多候选（N-best / alternativeSubstrings）热词命中优先替换
/// - 第 2 层：用户自定义「错词 → 正词」词典精确替换
/// - 第 3 层：基于拼音/模糊音的同音错词对齐（针对热词表与说话人称呼，带高频常用词防误杀保护）
/// - 第 4 层：中文标点断句清理、口语卡顿去重与可选端侧 FoundationModels 语义纠错
enum VoiceTranscriptCorrector {

    private final class PinyinCache: @unchecked Sendable {
        private let lock = NSLock()
        private var map: [Character: String] = [:]

        func syllable(for ch: Character) -> String {
            lock.lock()
            if let hit = map[ch] {
                lock.unlock()
                return hit
            }
            lock.unlock()

            let mutable = NSMutableString(string: String(ch)) as CFMutableString
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            let raw = (mutable as String)
                .lowercased()
                .filter { $0.isASCII && $0.isLetter }

            lock.lock()
            map[ch] = raw
            lock.unlock()
            return raw
        }
    }

    private static let pinyinCache = PinyinCache()

    private static let genericSpeakerNames: Set<String> = [
        "说话人 A", "说话人 B", "说话人 C", "说话人 D", "说话人 E", "说话人 F",
        "说话人 G", "说话人 H", "说话人", "未知说话人"
    ]

    /// 常见高频双字词白名单：2 字热词做同音替换时禁止误改这些日常词
    private static let commonTwoCharWords: Set<String> = [
        "可以", "已经", "一起", "以后", "以前", "一直", "一般", "一下", "一点", "一些",
        "事情", "问题", "时间", "工作", "觉得", "知道", "开始", "结束", "然后", "最后",
        "今天", "明天", "昨天", "现在", "之前", "之后", "自己", "大家", "我们", "你们",
        "他们", "应该", "可能", "需要", "没有", "这个", "那个", "什么", "怎么", "如果",
        "因为", "所以", "但是", "还是", "或者", "时候", "这样", "那样", "公司", "项目",
        "方案", "会议", "确认", "安排", "沟通", "处理", "完成", "继续", "主要", "重要",
        "基本", "非常", "特别", "直接", "马上", "尽量", "保证", "负责", "意思", "情况",
        "地方", "东西", "方面", "这里", "那里", "过来", "过去", "起来", "出来", "进来",
        "下来", "上来", "回去", "回来", "看到", "听到", "说到", "做到", "拿到", "给到",
        "关于", "对于", "通过", "按照", "根据", "包括", "除了", "还有", "另外", "同时",
        "其实", "确实", "当然", "肯定", "应该", "必须", "务必", "注意", "重点", "核心"
    ]

    private static let punctuationSet = CharacterSet(charactersIn: "，。！？、；：,.!?;:（）()【】[]「」\"' ")

    // MARK: - Token-Level Correction

    /// 在保留时间戳的前提下，对词元序列执行 N-best 替换、多词跨界错词合并与同音纠偏
    static func correctTokens(
        _ tokens: [VoiceTimedToken],
        hotwords: [String],
        speakerNames: [String],
        corrections: [VoiceWordCorrectionRule]
    ) -> [VoiceTimedToken] {
        guard !tokens.isEmpty else { return [] }

        let vocab = buildProtectedVocab(
            hotwords: hotwords,
            speakerNames: speakerNames,
            corrections: corrections
        )
        let sortedRules = corrections
            .filter { !$0.wrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.wrong != $0.right }
            .sorted { $0.wrong.count > $1.wrong.count }

        // 1. 先利用 ASR 自带的候选词列表（alternativeSubstrings / alternatives）直接拉回热词
        var working = tokens.map { token -> VoiceTimedToken in
            guard !vocab.isEmpty, !token.alternatives.isEmpty else { return token }
            let (core, leadPunct, trailPunct) = splitEdgePunctuation(token.text)
            guard !core.isEmpty else { return token }

            if vocab.contains(core) {
                return token
            }

            // 仅当原词未命中热词而候选中精确命中热词或包含热词时切换
            for alt in token.alternatives {
                let cleanAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanAlt.isEmpty else { continue }
                if vocab.contains(cleanAlt) {
                    return VoiceTimedToken(
                        text: leadPunct + cleanAlt + trailPunct,
                        startTime: token.startTime,
                        endTime: token.endTime,
                        confidence: token.confidence,
                        alternatives: token.alternatives
                    )
                }
                if let matchedTerm = vocab.first(where: { $0.count >= 2 && cleanAlt.contains($0) && !core.contains($0) }),
                   abs(cleanAlt.count - core.count) <= 2 {
                    let updatedText = cleanAlt
                    return VoiceTimedToken(
                        text: updatedText + (trailPunct.isEmpty ? "" : trailPunct),
                        startTime: token.startTime,
                        endTime: token.endTime,
                        confidence: token.confidence,
                        alternatives: token.alternatives
                    )
                }
            }
            return token
        }

        // 2. 在相邻词元窗口（最多跨越 5 个短词元且时间间隔 <= 0.6s）上执行精确错词规则 + 同音热词合并替换
        let pinyinTerms = buildPinyinTerms(from: vocab)
        var merged: [VoiceTimedToken] = []
        merged.reserveCapacity(working.count)

        var i = 0
        while i < working.count {
            var matchedReplacement: (text: String, spanEndIndex: Int, endTime: TimeInterval)? = nil

            let maxSpan = min(working.count - 1, i + 4)
            // 先试精确纠错词典（优先长匹配）
            if !sortedRules.isEmpty {
                for endIdx in stride(from: maxSpan, through: i, by: -1) {
                    guard hasSmallGaps(working, from: i, to: endIdx) else { continue }
                    let combined = combineTokenRange(working, from: i, to: endIdx)
                    let (core, leadP, trailP) = splitEdgePunctuation(combined)
                    if let rule = sortedRules.first(where: { core == $0.wrong }) {
                        matchedReplacement = (leadP + rule.right + trailP, endIdx, working[endIdx].endTime)
                        break
                    }
                }
            }

            // 再试拼音同音热词匹配（针对跨词拆分如 "二期" + "玉算" -> "二期预算"）
            if matchedReplacement == nil && !pinyinTerms.isEmpty {
                for endIdx in stride(from: maxSpan, through: i, by: -1) {
                    guard hasSmallGaps(working, from: i, to: endIdx) else { continue }
                    let combined = combineTokenRange(working, from: i, to: endIdx)
                    let (core, leadP, trailP) = splitEdgePunctuation(combined)
                    if containsInnerPunctuation(core) { continue }
                    if let hit = matchPinyinTerm(for: core, terms: pinyinTerms) {
                        matchedReplacement = (leadP + hit + trailP, endIdx, working[endIdx].endTime)
                        break
                    }
                }
            }

            if let match = matchedReplacement {
                let first = working[i]
                let cleaned = applySingleTokenFormatting(match.text)
                merged.append(
                    VoiceTimedToken(
                        text: cleaned,
                        startTime: first.startTime,
                        endTime: match.endTime,
                        confidence: first.confidence,
                        alternatives: first.alternatives
                    )
                )
                i = match.spanEndIndex + 1
            } else {
                let single = working[i]
                let singleFixed = correctPlainText(
                    single.text,
                    hotwords: hotwords,
                    speakerNames: speakerNames,
                    corrections: corrections,
                    normalizeBreaks: false
                )
                merged.append(
                    VoiceTimedToken(
                        text: singleFixed,
                        startTime: single.startTime,
                        endTime: single.endTime,
                        confidence: single.confidence,
                        alternatives: single.alternatives
                    )
                )
                i += 1
            }
        }

        return merged
    }

    // MARK: - Plain Text Correction & Paragraph Formatting

    /// 对整段文本执行：词典替换 → 拼音同音热词对齐 → 空格/口语重复/标点断句修复
    static func correctPlainText(
        _ text: String,
        hotwords: [String],
        speakerNames: [String],
        corrections: [VoiceWordCorrectionRule],
        normalizeBreaks: Bool = true
    ) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.isEmpty else { return "" }

        // 1. 清理汉字间多余空格（保留英文/数字间的单空格）
        result = collapseSpuriousCJKSpaces(result)

        // 2. 用户自定义「错词 → 正词」精确替换（长词优先）
        let sortedRules = corrections
            .filter { !$0.wrong.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.wrong != $0.right }
            .sorted { $0.wrong.count > $1.wrong.count }
        for rule in sortedRules {
            result = result.replacingOccurrences(of: rule.wrong, with: rule.right)
        }

        // 3. 拼音同音热词对齐（热词 + 自定义说话人姓名）
        let vocab = buildProtectedVocab(hotwords: hotwords, speakerNames: speakerNames, corrections: corrections)
        let pinyinTerms = buildPinyinTerms(from: vocab)
        if !pinyinTerms.isEmpty {
            result = replaceHomophoneTerms(in: result, terms: pinyinTerms)
        }

        // 4. 口语结巴重复与标点规范化
        result = cleanStuttersAndPunctuation(result, normalizeBreaks: normalizeBreaks)
        return result
    }

    /// 将长段连续转写按自然语义与句读排版成舒适的「全文转文字」分段
    static func formatFullTranscriptParagraphs(_ rawText: String) -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 若用户或上游已含人工段落换行，逐段清洗后保留段落结构
        let existingParas = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if existingParas.count > 1 {
            return existingParas.joined(separator: "\n\n")
        }

        let sentences = splitIntoCleanSentences(trimmed)
        guard sentences.count > 1 else { return trimmed }

        var paragraphs: [String] = []
        var buffer = ""
        var sentenceCountInPara = 0

        for sentence in sentences {
            buffer += sentence
            sentenceCountInPara += 1

            let startsTransition = sentence.hasPrefix("另外") || sentence.hasPrefix("其次") ||
                sentence.hasPrefix("接下来") || sentence.hasPrefix("总结") ||
                sentence.hasPrefix("最后") || sentence.hasPrefix("第一") ||
                sentence.hasPrefix("第二") || sentence.hasPrefix("第三")

            if (buffer.count >= 130 && sentenceCountInPara >= 2) ||
                sentenceCountInPara >= 4 ||
                (startsTransition && buffer.count >= 70) {
                paragraphs.append(buffer)
                buffer = ""
                sentenceCountInPara = 0
            }
        }
        if !buffer.isEmpty {
            paragraphs.append(buffer)
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// 从用户前后文本编辑中自动提取疑似单个「错词 → 正词」修正对，便于一键加入全局纠错库
    static func detectSuggestedCorrectionRule(oldText: String, newText: String) -> (wrong: String, right: String)? {
        let oldChars = Array(oldText.trimmingCharacters(in: .whitespacesAndNewlines))
        let newChars = Array(newText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard oldChars != newChars, !oldChars.isEmpty, !newChars.isEmpty else { return nil }

        var prefixLen = 0
        let minLen = min(oldChars.count, newChars.count)
        while prefixLen < minLen && oldChars[prefixLen] == newChars[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        while suffixLen < (minLen - prefixLen) &&
                oldChars[oldChars.count - 1 - suffixLen] == newChars[newChars.count - 1 - suffixLen] {
            suffixLen += 1
        }

        let wrongSlice = Array(oldChars[prefixLen..<(oldChars.count - suffixLen)])
        let rightSlice = Array(newChars[prefixLen..<(newChars.count - suffixLen)])
        let wrong = String(wrongSlice).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(rightSlice).trimmingCharacters(in: .whitespacesAndNewlines)

        guard (1...8).contains(wrong.count),
              (1...8).contains(right.count),
              wrong != right,
              !wrong.contains("\n"),
              !right.contains("\n"),
              !containsInnerPunctuation(wrong),
              !containsInnerPunctuation(right) else {
            return nil
        }

        // 若单字差异恰好处于多字汉字词内部，尝试向外扩 1 字提供完整词组建议（如「玉」→「预」扩成「玉算」→「预算」）
        // 优先向右扩（后面的字常与错字组成词），右侧没有汉字时再向左扩
        if wrong.count == 1 && right.count == 1 {
            if oldChars.count - suffixLen < oldChars.count {
                let nextChar = oldChars[oldChars.count - suffixLen]
                if isCJK(nextChar) {
                    return (wrong + String(nextChar), right + String(nextChar))
                }
            }
            if prefixLen > 0 {
                let prevChar = oldChars[prefixLen - 1]
                if isCJK(prevChar) {
                    return (String(prevChar) + wrong, String(prevChar) + right)
                }
            }
            return nil
        }

        return (wrong, right)
    }

    // MARK: - Optional On-Device FoundationModels Proofreading (iOS 26+)

    /// 若设备支持且开启端侧 Apple Intelligence，仅做同音错别字校对与断句修复（绝不删改原意与数字）
    static func refineTranscriptWithOnDeviceLLMIfAvailable(
        _ transcript: String,
        hotwords: [String],
        speakerNames: [String],
        enabled: Bool
    ) async -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !clean.isEmpty else { return clean }

        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard model.availability == .available else { return clean }

            let vocab = buildProtectedVocab(hotwords: hotwords, speakerNames: speakerNames, corrections: [])
            let vocabHint = vocab.isEmpty ? "无" : vocab.prefix(30).joined(separator: "、")
            let chunks = splitIntoLLMChunks(clean, maxChars: 750)
            var refinedChunks: [String] = []
            refinedChunks.reserveCapacity(chunks.count)

            for chunk in chunks {
                if Task.isCancelled { return clean }
                let instructions = """
                你是中文语音识别校对助手。任务：仅修正文本中明显的语音识别同音错别字、错词和明显缺失的标点断句。
                严格要求：
                1. 绝对不要总结、删减、扩写、改写语气或改动任何数字、日期、人名、金额和事实。
                2. 参考专有名词和常见人名：\(vocabHint)。
                3. 只输出校对后的正文文本，不要加任何解释、前缀、引号或 Markdown 标记。
                """
                do {
                    let session = LanguageModelSession(instructions: instructions)
                    let response = try await session.respond(to: chunk)
                    let candidate = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isSafeProofreadResult(original: chunk, candidate: candidate) {
                        refinedChunks.append(candidate)
                    } else {
                        refinedChunks.append(chunk)
                    }
                } catch {
                    refinedChunks.append(chunk)
                }
            }
            return refinedChunks.joined(separator: "\n\n")
        }
        #endif

        return clean
    }

    private static func isSafeProofreadResult(original: String, candidate: String) -> Bool {
        guard !candidate.isEmpty else { return false }
        let ratio = Double(candidate.count) / Double(max(1, original.count))
        guard ratio >= 0.78 && ratio <= 1.22 else { return false }
        let forbiddenPrefixes = ["校对后", "以下是", "修改后", "```"]
        if forbiddenPrefixes.contains(where: { candidate.hasPrefix($0) }) { return false }
        return true
    }

    private static func splitIntoLLMChunks(_ text: String, maxChars: Int) -> [String] {
        let paragraphs = text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        var chunks: [String] = []
        var current = ""
        for para in paragraphs {
            if current.isEmpty {
                current = para
            } else if current.count + para.count + 2 <= maxChars {
                current += "\n\n" + para
            } else {
                chunks.append(current)
                current = para
            }
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks.isEmpty ? [text] : chunks
    }

    // MARK: - Pinyin Homophone Matching Internals

    private struct PinyinTerm {
        let term: String
        let chars: [Character]
        let exactSyllables: [String]
        let fuzzySyllables: [String]
    }

    private static func buildProtectedVocab(
        hotwords: [String],
        speakerNames: [String],
        corrections: [VoiceWordCorrectionRule]
    ) -> [String] {
        var set = Set<String>()
        for word in hotwords {
            let clean = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 { set.insert(clean) }
        }
        for sp in speakerNames {
            let clean = sp.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 && !genericSpeakerNames.contains(clean) {
                set.insert(clean)
            }
        }
        for rule in corrections {
            let clean = rule.right.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count >= 2 { set.insert(clean) }
        }
        return set.sorted { $0.count > $1.count }
    }

    private static func buildPinyinTerms(from vocab: [String]) -> [PinyinTerm] {
        var terms: [PinyinTerm] = []
        for word in vocab {
            let chars = Array(word)
            guard chars.count >= 2 && chars.count <= 10 else { continue }
            guard chars.allSatisfy(isCJK) else { continue }
            let exact = chars.map { pinyinCache.syllable(for: $0) }
            guard exact.allSatisfy({ !$0.isEmpty }) else { continue }
            let fuzzy = exact.map(toFuzzySyllable)
            terms.append(PinyinTerm(term: word, chars: chars, exactSyllables: exact, fuzzySyllables: fuzzy))
        }
        return terms
    }

    private static func replaceHomophoneTerms(in text: String, terms: [PinyinTerm]) -> String {
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            guard isCJK(chars[i]) else {
                i += 1
                continue
            }

            var replaced = false
            for term in terms {
                let len = term.chars.count
                guard i + len <= chars.count else { continue }
                let slice = Array(chars[i..<(i + len)])
                guard slice.allSatisfy(isCJK) else { continue }
                let sliceStr = String(slice)
                if sliceStr == term.term {
                    i += len
                    replaced = true
                    break
                }
                if matchPinyinTerm(forChars: slice, sliceString: sliceStr, term: term) {
                    chars.replaceSubrange(i..<(i + len), with: term.chars)
                    i += len
                    replaced = true
                    break
                }
            }
            if !replaced {
                i += 1
            }
        }
        return String(chars)
    }

    private static func matchPinyinTerm(for text: String, terms: [PinyinTerm]) -> String? {
        let chars = Array(text)
        guard chars.count >= 2, chars.allSatisfy(isCJK) else { return nil }
        for term in terms where term.chars.count == chars.count {
            if text == term.term { return term.term }
            if matchPinyinTerm(forChars: chars, sliceString: text, term: term) {
                return term.term
            }
        }
        return nil
    }

    private static func matchPinyinTerm(
        forChars slice: [Character],
        sliceString: String,
        term: PinyinTerm
    ) -> Bool {
        let len = term.chars.count
        guard slice.count == len else { return false }

        // 2 字热词禁止覆盖高频日常常用词，以免「一起」被误改「一期」
        if len == 2 && commonTwoCharWords.contains(sliceString) {
            return false
        }

        let candExact = slice.map { pinyinCache.syllable(for: $0) }
        guard candExact.allSatisfy({ !$0.isEmpty }) else { return false }

        if candExact == term.exactSyllables {
            return true
        }

        // 3 字及以上专业热词支持平翘舌/前后鼻音模糊音容错（需至少命中 1 个同字或全模糊匹配）
        if len >= 3 {
            let candFuzzy = candExact.map(toFuzzySyllable)
            if candFuzzy == term.fuzzySyllables {
                let sharedCharCount = zip(slice, term.chars).filter { $0 == $1 }.count
                let exactCount = zip(candExact, term.exactSyllables).filter { $0 == $1 }.count
                return sharedCharCount >= 1 || exactCount >= len - 1
            }
        }

        return false
    }

    private static func toFuzzySyllable(_ s: String) -> String {
        var out = s
        if out.hasPrefix("zh") {
            out = "z" + out.dropFirst(2)
        } else if out.hasPrefix("ch") {
            out = "c" + out.dropFirst(2)
        } else if out.hasPrefix("sh") {
            out = "s" + out.dropFirst(2)
        }
        if out.hasSuffix("ang") {
            out = String(out.dropLast(1))
        } else if out.hasSuffix("eng") {
            out = String(out.dropLast(1))
        } else if out.hasSuffix("ing") {
            out = String(out.dropLast(1))
        }
        return out
    }

    // MARK: - Formatting & Cleanup Helpers

    private static func collapseSpuriousCJKSpaces(_ text: String) -> String {
        let chars = Array(text)
        guard chars.count >= 3 else { return text }
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        for idx in chars.indices {
            let ch = chars[idx]
            if ch == " " || ch == "\t" {
                let prev = out.last
                let next = idx + 1 < chars.count ? chars[idx + 1] : nil
                if let p = prev, let n = next, (isCJK(p) || isCJKPunct(p)) && (isCJK(n) || isCJKPunct(n)) {
                    continue
                }
                if let p = prev, let n = next, (isCJK(p) && n.isASCII && n.isNumber) || (p.isASCII && p.isNumber && isCJK(n)) {
                    continue
                }
                if out.last == " " {
                    continue
                }
                out.append(" ")
            } else {
                out.append(ch)
            }
        }
        return String(out)
    }

    private static func cleanStuttersAndPunctuation(_ text: String, normalizeBreaks: Bool) -> String {
        var s = text
        // 口语常见同词结巴重复去重
        let stutterPairs = [
            ("这个这个", "这个"), ("那个那个", "那个"), ("就是就是", "就是"),
            ("然后然后", "然后"), ("嗯嗯嗯", "嗯"), ("啊啊啊", "啊"),
            ("对对对对", "对"), ("好的好的", "好的"), ("所以所以", "所以")
        ]
        for (dup, single) in stutterPairs {
            s = s.replacingOccurrences(of: dup, with: single)
        }

        // 规范全角英文标点混用及多余重复标点
        let punctNormalize: [(String, String)] = [
            ("，，", "，"), ("。。", "。"), ("！！", "！"), ("？？", "？"),
            ("，。", "。"), ("。，", "。"), ("，！", "！"), ("，？", "？"),
            (", ", "，"), (",", "，")
        ]
        for (bad, good) in punctNormalize {
            // 仅把非数字千分位逗号转换为中文逗号
            if bad == "," {
                s = s.replacingOccurrences(of: #"(?<!\d),(?!\d)"#, with: "，", options: .regularExpression)
            } else {
                s = s.replacingOccurrences(of: bad, with: good)
            }
        }

        if normalizeBreaks {
            s = restoreMissingSentencePeriods(s)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 当语音识别长时间只输出逗号（超 34 字无句号）且遇到明确话语转折/列举词时，自动把逗号升级为句号以便断句阅读与提炼
    private static func restoreMissingSentencePeriods(_ text: String) -> String {
        let transitionMarkers = [
            "然后", "另外", "其次", "还有", "但是", "不过", "所以", "因此",
            "接下来", "最后", "总之", "总结一下", "第一", "第二", "第三",
            "需要注意的是", "重点是", "核心是", "关于", "至于"
        ]
        let segments = text.components(separatedBy: "，")
        guard segments.count > 1 else { return text }

        var rebuilt = ""
        var charsSincePeriod = 0

        for (idx, part) in segments.enumerated() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if idx == 0 {
                rebuilt = trimmed
                charsSincePeriod = trimmed.count
                continue
            }

            let endsWithSentencePunct = rebuilt.last.map { "。！？!?；;".contains($0) } ?? false
            let hitsTransition = transitionMarkers.contains { trimmed.hasPrefix($0) }
            if !endsWithSentencePunct && ((charsSincePeriod >= 34 && hitsTransition) || charsSincePeriod >= 58) {
                rebuilt += "。" + trimmed
                charsSincePeriod = trimmed.count
            } else {
                rebuilt += "，" + trimmed
                if let last = trimmed.last, "。！？!?".contains(last) {
                    charsSincePeriod = 0
                } else {
                    charsSincePeriod += trimmed.count
                }
            }
        }
        return rebuilt
    }

    private static func splitIntoCleanSentences(_ text: String) -> [String] {
        var results: [String] = []
        var buf = ""
        for ch in text {
            buf.append(ch)
            if "。！？!?；;\n".contains(ch) {
                let clean = buf.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { results.append(clean) }
                buf = ""
            }
        }
        let tail = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            results.append(tail)
        }
        return results
    }

    private static func applySingleTokenFormatting(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasSmallGaps(_ tokens: [VoiceTimedToken], from start: Int, to end: Int) -> Bool {
        guard start < end else { return true }
        for k in start..<end {
            if tokens[k + 1].startTime - tokens[k].endTime > 0.65 {
                return false
            }
        }
        return true
    }

    private static func combineTokenRange(_ tokens: [VoiceTimedToken], from start: Int, to end: Int) -> String {
        tokens[start...end].map { $0.text.trimmingCharacters(in: .whitespaces) }.joined()
    }

    private static func splitEdgePunctuation(_ text: String) -> (core: String, lead: String, trail: String) {
        let chars = Array(text)
        var s = 0
        var e = chars.count
        while s < e && isEdgePunct(chars[s]) { s += 1 }
        while e > s && isEdgePunct(chars[e - 1]) { e -= 1 }
        return (String(chars[s..<e]), String(chars[0..<s]), String(chars[e..<chars.count]))
    }

    private static func isEdgePunct(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy { punctuationSet.contains($0) }
    }

    private static func containsInnerPunctuation(_ text: String) -> Bool {
        text.unicodeScalars.contains { punctuationSet.contains($0) }
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    private static func isCJKPunct(_ ch: Character) -> Bool {
        "、，。！？；：「」『』（）【】".contains(ch)
    }
}
