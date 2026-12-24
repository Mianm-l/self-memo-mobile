import XCTest
@testable import MouseMemo

/// 语音模块里不依赖录音/网络/大模型的纯文本与信号处理：
/// 转写纠错与排版、要点/待办提炼、说话人聚簇
final class VoiceTextProcessingTests: XCTestCase {

    private let epoch = Date(timeIntervalSince1970: 1_781_078_400)

    // MARK: - 纠错：纯文本

    func testCorrectPlainTextCollapsesCJKSpacesButKeepsLatinSpacing() {
        let cleaned = VoiceTranscriptCorrector.correctPlainText(
            "我们 今天 讨论 预算",
            hotwords: [],
            speakerNames: [],
            corrections: []
        )
        XCTAssertEqual(cleaned, "我们今天讨论预算")

        let mixed = VoiceTranscriptCorrector.correctPlainText(
            "hello world 今天 开会",
            hotwords: [],
            speakerNames: [],
            corrections: []
        )
        XCTAssertEqual(mixed, "hello world 今天开会")
    }

    func testCorrectPlainTextAppliesCorrectionRulesLongestFirst() {
        let rules = [
            VoiceWordCorrectionRule(wrong: "玉算", right: "错误"),
            VoiceWordCorrectionRule(wrong: "玉算超", right: "预算超"),
        ]
        let result = VoiceTranscriptCorrector.correctPlainText(
            "这次玉算超了",
            hotwords: [],
            speakerNames: [],
            corrections: rules
        )
        // 长规则先替换：命中「玉算超 → 预算超」后，短规则「玉算 → 错误」已无词可替换
        XCTAssertEqual(result, "这次预算超了")

        let single = VoiceTranscriptCorrector.correctPlainText(
            "这次玉算超了",
            hotwords: [],
            speakerNames: [],
            corrections: [VoiceWordCorrectionRule(wrong: "玉算", right: "预算")]
        )
        XCTAssertEqual(single, "这次预算超了")
    }

    func testCorrectPlainTextAlignsHomophoneHotwords() {
        // 同音错字（玉算 → 预算）按拼音对齐回热词
        let aligned = VoiceTranscriptCorrector.correctPlainText(
            "这次玉算超了",
            hotwords: ["预算"],
            speakerNames: [],
            corrections: []
        )
        XCTAssertEqual(aligned, "这次预算超了")

        // 高频日常词白名单防误杀：热词「一期」不改写「一起」
        let protected = VoiceTranscriptCorrector.correctPlainText(
            "我们一起推进",
            hotwords: ["一期"],
            speakerNames: [],
            corrections: []
        )
        XCTAssertEqual(protected, "我们一起推进")
    }

    func testCorrectPlainTextCleansStuttersAndPunctuation() {
        let cleaned = VoiceTranscriptCorrector.correctPlainText(
            "这个这个方案，，好的， 没问题",
            hotwords: [],
            speakerNames: [],
            corrections: []
        )
        XCTAssertEqual(cleaned, "这个方案，好的，没问题")
    }

    func testCorrectPlainTextRestoresSentencePeriods() {
        let raw = String(repeating: "我", count: 36) + "，然后我们继续推进"
        let withBreaks = VoiceTranscriptCorrector.correctPlainText(
            raw, hotwords: [], speakerNames: [], corrections: [], normalizeBreaks: true
        )
        XCTAssertEqual(withBreaks, String(repeating: "我", count: 36) + "。然后我们继续推进")

        let withoutBreaks = VoiceTranscriptCorrector.correctPlainText(
            raw, hotwords: [], speakerNames: [], corrections: [], normalizeBreaks: false
        )
        XCTAssertEqual(withoutBreaks, raw)
    }

    // MARK: - 纠错：词元序列

    private func token(_ text: String, start: TimeInterval, end: TimeInterval, alternatives: [String] = []) -> VoiceTimedToken {
        VoiceTimedToken(text: text, startTime: start, endTime: end, confidence: nil, alternatives: alternatives)
    }

    func testCorrectTokensUsesASRAlternatives() {
        let tokens = [token("二期预散", start: 0, end: 0.6, alternatives: ["二期预算"])]
        let fixed = VoiceTranscriptCorrector.correctTokens(
            tokens, hotwords: ["二期预算"], speakerNames: [], corrections: []
        )
        XCTAssertEqual(fixed.count, 1)
        XCTAssertEqual(fixed[0].text, "二期预算")
        XCTAssertEqual(fixed[0].startTime, 0)
        XCTAssertEqual(fixed[0].endTime, 0.6)
        XCTAssertEqual(fixed[0].alternatives, ["二期预算"])
    }

    func testCorrectTokensMergesHomophoneSpanAcrossTokens() {
        let tokens = [
            token("二期", start: 1.0, end: 1.4),
            token("玉算", start: 1.45, end: 1.9),
            token("超了", start: 1.95, end: 2.3),
        ]
        let fixed = VoiceTranscriptCorrector.correctTokens(
            tokens, hotwords: ["二期预算"], speakerNames: [], corrections: []
        )
        XCTAssertEqual(fixed.map(\.text), ["二期预算", "超了"])
        XCTAssertEqual(fixed[0].startTime, 1.0)
        XCTAssertEqual(fixed[0].endTime, 1.9)
        XCTAssertEqual(fixed[1].startTime, 1.95)
        XCTAssertEqual(fixed[1].endTime, 2.3)
    }

    func testCorrectTokensAppliesExactRuleAndKeepsTimestamps() {
        let tokens = [
            token("玉算", start: 0, end: 0.5),
            token("已经", start: 0.5, end: 0.9),
            token("确认", start: 0.9, end: 1.3),
        ]
        let fixed = VoiceTranscriptCorrector.correctTokens(
            tokens, hotwords: [], speakerNames: [],
            corrections: [VoiceWordCorrectionRule(wrong: "玉算", right: "预算")]
        )
        XCTAssertEqual(fixed.map(\.text), ["预算", "已经", "确认"])
        XCTAssertEqual(fixed.map(\.startTime), [0, 0.5, 0.9])
        XCTAssertEqual(fixed.map(\.endTime), [0.5, 0.9, 1.3])
        XCTAssertTrue(VoiceTranscriptCorrector.correctTokens([], hotwords: [], speakerNames: [], corrections: []).isEmpty)
    }

    // MARK: - 排版与错词对提取

    func testFormatFullTranscriptParagraphs() {
        XCTAssertEqual(VoiceTranscriptCorrector.formatFullTranscriptParagraphs("  \n "), "")
        // 已有换行：逐段清理后保留段落结构
        XCTAssertEqual(
            VoiceTranscriptCorrector.formatFullTranscriptParagraphs("第一段。\n\n第二段。"),
            "第一段。\n\n第二段。"
        )
        // 单行多句：每 4 句分段
        let oneLine = "第一句话说完了。第二句话说完了。第三句话说完了。第四句话说完了。第五句话说完了。"
        let formatted = VoiceTranscriptCorrector.formatFullTranscriptParagraphs(oneLine)
        XCTAssertEqual(
            formatted,
            "第一句话说完了。第二句话说完了。第三句话说完了。第四句话说完了。\n\n第五句话说完了。"
        )
        // 只有一句时原样返回
        XCTAssertEqual(VoiceTranscriptCorrector.formatFullTranscriptParagraphs("只有一句话。"), "只有一句话。")
    }

    func testDetectSuggestedCorrectionRule() {
        let rule = VoiceTranscriptCorrector.detectSuggestedCorrectionRule(
            oldText: "这次玉算超了", newText: "这次预算超了"
        )
        XCTAssertEqual(rule?.wrong, "玉算")
        XCTAssertEqual(rule?.right, "预算")

        // 单字差异且处于汉字词内部时向外扩 1 字成词
        let single = VoiceTranscriptCorrector.detectSuggestedCorrectionRule(
            oldText: "玉算超了", newText: "预算超了"
        )
        XCTAssertEqual(single?.wrong, "玉算")
        XCTAssertEqual(single?.right, "预算")

        XCTAssertNil(VoiceTranscriptCorrector.detectSuggestedCorrectionRule(oldText: "一样", newText: "一样"))
        XCTAssertNil(VoiceTranscriptCorrector.detectSuggestedCorrectionRule(oldText: "", newText: "新内容"))
        // 差异超过 8 字不提建议
        XCTAssertNil(VoiceTranscriptCorrector.detectSuggestedCorrectionRule(
            oldText: "开头一二三四五六七八九结尾", newText: "开头甲乙丙丁戊己庚辛壬结尾"
        ))
        // 差异里带标点不提建议
        XCTAssertNil(VoiceTranscriptCorrector.detectSuggestedCorrectionRule(oldText: "甲，乙", newText: "甲丙"))
    }

    // MARK: - 要点提炼

    func testSplitChineseSentencesAndLongClauses() {
        let sentences = VoiceSummaryExtractor.splitChineseSentences("今天开会讨论预算。明天开始推进。")
        XCTAssertEqual(sentences.count, 2)
        XCTAssertTrue(sentences[0].contains("今天开会讨论预算"))
        XCTAssertTrue(sentences[1].contains("明天开始推进"))

        // 超过 48 字的长句按分号/转折拆开
        let long = String(repeating: "甲", count: 30) + "；" + String(repeating: "乙", count: 30) + "。"
        let parts = VoiceSummaryExtractor.splitChineseSentences(long)
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 48 })
    }

    func testNormalizeForComparisonStripsPunctuationAndWhitespace() {
        XCTAssertEqual(VoiceSummaryExtractor.normalizeForComparison("预算 15万，先 这样。"), "预算15万先这样")
        XCTAssertEqual(VoiceSummaryExtractor.normalizeForComparison("  "), "")
    }

    func testExtractKeyPointsAndActionItems() {
        let speaker = VoiceSpeakerProfile(name: "说话人 A", colorHex: "#7C3AED")
        let utterances = [
            VoiceUtterance(speakerID: speaker.id, startTime: 0, endTime: 4, text: "最终决定预算按十五万控制"),
            VoiceUtterance(speakerID: speaker.id, startTime: 5, endTime: 9, text: "记得周三前发排期表"),
        ]
        let output = VoiceSummaryExtractor.extract(
            fullTranscript: "",
            from: utterances,
            speakers: [speaker],
            manualBookmarks: [],
            createdAt: epoch,
            existingTitle: "自定义标题"
        )

        // 已有自定义标题时沿用
        XCTAssertEqual(output.suggestedTitle, "自定义标题")
        // 「最终决定」归为决策要点
        let decision = output.keyPoints.first { $0.text.contains("最终决定预算按十五万控制") }
        XCTAssertNotNil(decision)
        XCTAssertEqual(decision?.category, .decision)
        XCTAssertEqual(decision?.speakerName, "说话人 A")
        // 「记得…周三前」抽成行动项并识别截止时间
        let action = output.actionItems.first { $0.title.contains("周三前发排期表") }
        XCTAssertNotNil(action)
        XCTAssertEqual(action?.dueHint, "周三前")
        XCTAssertEqual(action?.isDone, false)
    }

    func testExtractFallsBackToTimeTitleWithoutContent() {
        let output = VoiceSummaryExtractor.extract(
            fullTranscript: "",
            from: [],
            speakers: [],
            manualBookmarks: [],
            createdAt: epoch
        )
        XCTAssertTrue(output.suggestedTitle.hasPrefix("语音备忘 · "))
        XCTAssertTrue(output.keyPoints.isEmpty)
        XCTAssertTrue(output.actionItems.isEmpty)
    }

    // MARK: - 说话人聚簇

    private func segment(start: TimeInterval, end: TimeInterval, rms: Float = -30) -> VoiceSpeechSegment {
        VoiceSpeechSegment(
            startTime: start, endTime: end, rawRMSDB: rms,
            enhancedRMSDB: rms, appliedBoostDB: 0, isSoftVoice: false
        )
    }

    func testClusterSpeakersEmptyInput() {
        let result = VoiceSpeakerClusterer.clusterSpeakers(
            raw16k: [], segments: [], sensitivity: .balanced
        )
        XCTAssertTrue(result.speakers.isEmpty)
        XCTAssertTrue(result.segmentSpeakerIDs.isEmpty)
        XCTAssertTrue(result.segmentPitchHz.isEmpty)
    }

    func testClusterSpeakersSingleSegment() {
        let samples = [Float](repeating: 0, count: 16_000)
        let result = VoiceSpeakerClusterer.clusterSpeakers(
            raw16k: samples,
            segments: [segment(start: 0, end: 1.0)],
            sensitivity: .balanced
        )
        XCTAssertEqual(result.speakers.count, 1)
        XCTAssertEqual(result.speakers[0].name, "说话人 A")
        XCTAssertEqual(result.speakers[0].colorHex, VoiceSpeakerProfile.paletteHexes[0])
        XCTAssertEqual(result.segmentSpeakerIDs, [result.speakers[0].id])
        XCTAssertEqual(result.segmentPitchHz.count, 1)
        // 纯静音无基频
        XCTAssertNil(result.segmentPitchHz[0])
    }

    func testClusterSpeakersMergesIdenticalShortSegments() {
        // 两段都短于一帧（512 采样）：特征完全相同，应合并为同一说话人
        let samples = [Float](repeating: 0, count: 16_000)
        let result = VoiceSpeakerClusterer.clusterSpeakers(
            raw16k: samples,
            segments: [
                segment(start: 0, end: 0.02),
                segment(start: 0.5, end: 0.52),
            ],
            sensitivity: .balanced
        )
        XCTAssertEqual(result.speakers.count, 1)
        XCTAssertEqual(result.segmentSpeakerIDs.count, 2)
        XCTAssertEqual(result.segmentSpeakerIDs[0], result.speakers[0].id)
        XCTAssertEqual(result.segmentSpeakerIDs[1], result.speakers[0].id)
        XCTAssertEqual(result.segmentPitchHz.count, 2)
        XCTAssertNil(result.segmentPitchHz[0])
        XCTAssertNil(result.segmentPitchHz[1])
    }
}
