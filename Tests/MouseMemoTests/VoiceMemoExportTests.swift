import XCTest
@testable import MouseMemo

/// 语音纪要导出：默认 Markdown 回归、带时间戳逐字稿、SRT、按说话人分段、JSON、文件名清洗
final class VoiceMemoExportTests: XCTestCase {

    private let alice = VoiceSpeakerProfile(name: "张三", colorHex: "#7C3AED", isPriority: true)
    private let bob = VoiceSpeakerProfile(name: "李四", colorHex: "#2563EB")

    private func makeMemo() -> VoiceMemoRecord {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let utterances: [VoiceUtterance] = [
            VoiceUtterance(speakerID: alice.id, startTime: 0, endTime: 2.4, text: "今天过一下预算", isStarred: true),
            VoiceUtterance(speakerID: bob.id, startTime: 2.0, endTime: 4.5, text: "好的，我来改", appliedBoostDB: 18, isSoftVoice: true),
            VoiceUtterance(speakerID: alice.id, startTime: 4.6, endTime: 4.6, text: "   "),
            VoiceUtterance(speakerID: bob.id, startTime: 3661.2, endTime: 3663.0, text: "第二小时\n换行测试")
        ]
        return VoiceMemoRecord(
            title: "周会/纪要: Q4",
            createdAt: start,
            duration: 3700,
            speakers: [alice, bob],
            utterances: utterances,
            fullTranscript: "今天过一下预算\n好的，我来改",
            keyPoints: [
                VoiceSummaryPoint(category: .keyPoint, text: "预算要压缩", speakerID: alice.id, speakerName: "张三", timestamp: 1.0, isManualStar: true)
            ],
            actionItems: [
                VoiceActionItem(title: "改预算表", ownerHint: "李四", dueHint: "周五", timestamp: 3.0)
            ],
            keywords: ["预算", "周五"]
        )
    }

    // MARK: - SRT

    func testSRTTimecode() {
        XCTAssertEqual(VoiceMemoExporter.srtTimecode(0), "00:00:00,000")
        XCTAssertEqual(VoiceMemoExporter.srtTimecode(0.5), "00:00:00,500")
        XCTAssertEqual(VoiceMemoExporter.srtTimecode(59.9996), "00:01:00,000")
        XCTAssertEqual(VoiceMemoExporter.srtTimecode(3661.235), "01:01:01,235")
        XCTAssertEqual(VoiceMemoExporter.srtTimecode(-3), "00:00:00,000")
    }

    func testSRTCuesSkipEmptyAndClampOverlap() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .srt
        let srt = VoiceMemoExporter.render(memo: memo, options: options)
        let blocks = srt.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        XCTAssertEqual(blocks.count, 3, "空文本句应跳过")

        // 第一句 0→2.4 被下一句开始 2.0 截断
        XCTAssertTrue(blocks[0].hasPrefix("1\n00:00:00,000 --> 00:00:02,000\n张三：今天过一下预算"))
        // 第二句完整保留自身时长
        XCTAssertTrue(blocks[1].hasPrefix("2\n00:00:02,000 --> 00:00:04,500\n李四：好的，我来改"))
        // 第三句带小时，换行压成空格
        XCTAssertTrue(blocks[2].hasPrefix("3\n01:01:01,200 --> 01:01:03,000\n李四：第二小时 换行测试"))
        XCTAssertTrue(srt.hasSuffix("\n"))
    }

    func testSRTMinDurationForZeroLengthCue() {
        let speaker = VoiceSpeakerProfile(name: "甲", colorHex: "#7C3AED")
        let memo = VoiceMemoRecord(
            title: "短句",
            speakers: [speaker],
            utterances: [VoiceUtterance(speakerID: speaker.id, startTime: 5, endTime: 5, text: "嗯")]
        )
        var options = VoiceExportOptions()
        options.format = .srt
        let srt = VoiceMemoExporter.render(memo: memo, options: options)
        XCTAssertTrue(srt.hasPrefix("1\n00:00:05,000 --> 00:00:05,300\n甲：嗯"))
    }

    func testSRTWithoutSpeakers() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .srt
        options.includeSpeakers = false
        let srt = VoiceMemoExporter.render(memo: memo, options: options)
        XCTAssertFalse(srt.contains("张三："))
        XCTAssertTrue(srt.contains("今天过一下预算"))
    }

    // MARK: - Timestamped transcript

    func testTimestampedTranscript() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .timestampedTranscript
        let text = VoiceMemoExporter.render(memo: memo, options: options)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0], "[00:00] 张三：今天过一下预算 ★")
        XCTAssertEqual(lines[1], "[00:02] 李四：好的，我来改 [弱声]")
        XCTAssertEqual(lines[2], "[00:05] 张三：")
        XCTAssertEqual(lines[3], "[1:01:01] 李四：第二小时 换行测试")
    }

    func testStarredOnlyFilter() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .timestampedTranscript
        options.includeStarredOnly = true
        let text = VoiceMemoExporter.render(memo: memo, options: options)
        XCTAssertEqual(text, "[00:00] 张三：今天过一下预算 ★")
    }

    // MARK: - Per-speaker Markdown

    func testPerSpeakerMarkdownGroupsByFirstAppearance() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .perSpeakerMarkdown
        let md = VoiceMemoExporter.render(memo: memo, options: options)
        let zhangRange = md.range(of: "## 张三")
        let liRange = md.range(of: "## 李四")
        XCTAssertNotNil(zhangRange)
        XCTAssertNotNil(liRange)
        XCTAssertLessThan(zhangRange!.lowerBound, liRange!.lowerBound)
        XCTAssertTrue(md.contains("- [00:00] 今天过一下预算 ★"))
        XCTAssertTrue(md.contains("- [1:01:01] 第二小时 换行测试 [弱声]"))
    }

    // MARK: - JSON

    func testJSONContainsStructuredFields() throws {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .json
        let text = VoiceMemoExporter.render(memo: memo, options: options)
        let data = try XCTUnwrap(text.data(using: .utf8))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["schemaVersion"] as? Int, 1)
        let memoDict = try XCTUnwrap(root["memo"] as? [String: Any])
        XCTAssertEqual(memoDict["title"] as? String, "周会/纪要: Q4")
        XCTAssertEqual((memoDict["speakers"] as? [[String: Any]])?.count, 2)
        let utterances = try XCTUnwrap(memoDict["utterances"] as? [[String: Any]])
        XCTAssertEqual(utterances.count, 4)
        XCTAssertEqual(utterances[1]["speakerName"] as? String, "李四")
        XCTAssertEqual(utterances[1]["isSoftVoice"] as? Bool, true)
        XCTAssertEqual((memoDict["actionItems"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((memoDict["keyPoints"] as? [[String: Any]])?.count, 1)
    }

    // MARK: - Markdown regression

    func testDefaultMarkdownMatchesLegacyShape() {
        let memo = makeMemo()
        let md = memo.markdownSummary()
        XCTAssertEqual(md, VoiceMemoExporter.render(memo: memo, options: .defaultMarkdown))
        XCTAssertTrue(md.hasPrefix("# 周会/纪要: Q4\n"))
        XCTAssertTrue(md.contains("- **说话人**：张三、李四"))
        XCTAssertTrue(md.contains("- ★ **核心要点** [张三] 预算要压缩 (`00:01`)"))
        XCTAssertTrue(md.contains("- [ ] 改预算表 *(负责人: 李四 · 时间: 周五 · 00:03)*"))
        XCTAssertTrue(md.contains("### 张三 · 00:00 ★"))
        XCTAssertTrue(md.contains("### 李四 · 00:02 [弱声+18dB]"))
        XCTAssertTrue(md.contains("## 全文转文字"))
        // 纯文本剥离标记后不含 Markdown 符号
        XCTAssertFalse(memo.plainTextSummary().contains("**"))
    }

    func testMarkdownOptionsToggleSections() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.includeKeyPoints = false
        options.includeActionItems = false
        options.includeFullTranscript = false
        options.includeUtterances = false
        options.includeSpeakers = false
        let md = VoiceMemoExporter.render(memo: memo, options: options)
        XCTAssertFalse(md.contains("## 讲话要点与结论"))
        XCTAssertFalse(md.contains("## 行动事项"))
        XCTAssertFalse(md.contains("## 全文转文字"))
        XCTAssertFalse(md.contains("## 多人对话记录"))
        XCTAssertFalse(md.contains("说话人"))
    }

    func testPlainTextFormatStripsMarkdown() {
        let memo = makeMemo()
        var options = VoiceExportOptions()
        options.format = .plainText
        let text = VoiceMemoExporter.render(memo: memo, options: options)
        XCTAssertFalse(text.contains("**"))
        XCTAssertFalse(text.contains("### "))
        XCTAssertTrue(text.contains("□ 改预算表"))
    }

    // MARK: - File naming

    func testSanitizeFileName() {
        XCTAssertEqual(VoiceMemoExporter.sanitizeFileName("周会/纪要: Q4"), "周会-纪要- Q4")
        XCTAssertEqual(VoiceMemoExporter.sanitizeFileName("  a\\b*c?d|e  "), "a-b-c-d-e")
        XCTAssertEqual(VoiceMemoExporter.sanitizeFileName(""), "")
        XCTAssertEqual(VoiceMemoExporter.sanitizeFileName("///"), "")
        XCTAssertEqual(VoiceMemoExporter.sanitizeFileName(String(repeating: "长", count: 60)).count, 40)
    }

    func testFileNameUsesFormatExtensionAndFallbackTitle() {
        let memo = makeMemo()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let srtName = VoiceMemoExporter.fileName(memo: memo, format: .srt, date: date)
        XCTAssertTrue(srtName.hasSuffix(".srt"))
        XCTAssertFalse(srtName.contains("/"))
        XCTAssertFalse(srtName.contains(":"))

        var emptyTitle = memo
        emptyTitle.title = "   "
        let name = VoiceMemoExporter.fileName(memo: emptyTitle, format: .markdown, date: date)
        XCTAssertTrue(name.hasPrefix("语音纪要-"))
        XCTAssertTrue(name.hasSuffix(".md"))
    }
}
