import XCTest
@testable import MouseMemo

/// 手表导入规则里不依赖健康 App 的部分：重叠比例、裁尾、要不要交给用户决定
final class WalkImportRulesTests: XCTestCase {
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func interval(_ start: TimeInterval, _ duration: TimeInterval) -> DateInterval {
        DateInterval(start: epoch.addingTimeInterval(start), duration: duration)
    }

    private func session(_ source: WalkSource, start: TimeInterval, duration: TimeInterval?, petID: UUID = UUID()) -> WalkSession {
        WalkSession(
            petID: petID,
            startedAt: epoch.addingTimeInterval(start),
            dayKey: "2026-06-09",
            endedAt: duration.map { epoch.addingTimeInterval(start + $0) },
            distanceM: 1000,
            source: source
        )
    }

    /// 重叠时长按较短的一条算；不重叠、首尾相接都是 0
    func testOverlapRatio() {
        XCTAssertEqual(WalkImportRules.overlapRatio(interval(0, 600), interval(0, 600)), 1, accuracy: 1e-9)
        // 各 10 分钟，重叠 5 分钟
        XCTAssertEqual(WalkImportRules.overlapRatio(interval(0, 600), interval(300, 600)), 0.5, accuracy: 1e-9)
        // 5 分钟的补录整段落在 40 分钟的手表记录里：按短的算，是 1
        XCTAssertEqual(WalkImportRules.overlapRatio(interval(0, 2400), interval(600, 300)), 1, accuracy: 1e-9)
        XCTAssertEqual(WalkImportRules.overlapRatio(interval(0, 600), interval(600, 300)), 0, accuracy: 1e-9)
        XCTAssertEqual(WalkImportRules.overlapRatio(interval(0, 600), interval(900, 300)), 0, accuracy: 1e-9)
    }

    /// 最后一个样本比最后一次确认位移晚 20 分钟以上才裁
    func testTailTrim() {
        var summary = WalkTrackSummary.empty
        summary.lastMovementAt = epoch
        summary.lastSampleAt = epoch.addingTimeInterval(1199)
        XCTAssertFalse(WalkImportRules.needsTailTrim(summary))
        summary.lastSampleAt = epoch.addingTimeInterval(1200)
        XCTAssertTrue(WalkImportRules.needsTailTrim(summary))
        // 全程没有位移时另有判断（不存成记录），这里不算裁尾
        summary.lastMovementAt = nil
        XCTAssertFalse(WalkImportRules.needsTailTrim(summary))
    }

    /// 只有「已结束的手机或补录记录、重叠达到 60%」能自动合并
    func testNeedsDecision() {
        let petID = UUID()
        XCTAssertTrue(WalkImportRules.needsDecision([]) == false)
        // 手表记录和补录记录重叠九成：自动合并
        XCTAssertFalse(WalkImportRules.needsDecision([
            WalkImportRules.Overlap(session: session(.manual, start: 100, duration: 500, petID: petID), ratio: 0.9),
        ]))
        // 重叠不到 60%
        XCTAssertTrue(WalkImportRules.needsDecision([
            WalkImportRules.Overlap(session: session(.tracked, start: 0, duration: 600, petID: petID), ratio: 0.59),
        ]))
        // 另一条手表记录
        XCTAssertTrue(WalkImportRules.needsDecision([
            WalkImportRules.Overlap(session: session(.appleWatch, start: 0, duration: 600, petID: petID), ratio: 1),
        ]))
        // 进行中的手机记录
        XCTAssertTrue(WalkImportRules.needsDecision([
            WalkImportRules.Overlap(session: session(.tracked, start: 0, duration: nil, petID: petID), ratio: 1),
        ]))
    }

    /// 并进手表记录时取时长最长的一条
    func testLongest() {
        let petID = UUID()
        let now = epoch.addingTimeInterval(2000)
        let short = session(.manual, start: 0, duration: 300, petID: petID)
        let long = session(.tracked, start: 0, duration: 900, petID: petID)
        XCTAssertEqual(WalkImportRules.longest([short, long], now: now)?.id, long.id)
        XCTAssertNil(WalkImportRules.longest([], now: now))
    }

    /// 心率汇总：平均值缺失或越界算没有心率；最高值越界或低于平均时退回平均值
    func testHeartRateSummary() {
        let summary = WalkImportRules.heartRateSummary(average: 103, max: 122)
        XCTAssertEqual(summary?.averageBPM, 103)
        XCTAssertEqual(summary?.maxBPM, 122)

        // 没有平均值（没戴表或健康里读不到）算没有心率
        XCTAssertNil(WalkImportRules.heartRateSummary(average: nil, max: 120))
        // 平均值越界当异常值丢掉
        XCTAssertNil(WalkImportRules.heartRateSummary(average: 5, max: 10))
        XCTAssertNil(WalkImportRules.heartRateSummary(average: 400, max: 420))
        XCTAssertNil(WalkImportRules.heartRateSummary(average: .nan, max: 120))

        // 最高值缺失、越界或低于平均：退回平均值，保证「最高 ≥ 平均」
        XCTAssertEqual(WalkImportRules.heartRateSummary(average: 103, max: nil)?.maxBPM, 103)
        XCTAssertEqual(WalkImportRules.heartRateSummary(average: 103, max: 999)?.maxBPM, 103)
        XCTAssertEqual(WalkImportRules.heartRateSummary(average: 103, max: 90)?.maxBPM, 103)
    }

    /// 切段长度按总距离自适应：1 公里以内 250 米，1–3 公里 500 米，3 公里以上 1 公里
    func testSplitLengthMeters() {
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 429), 250)
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 999), 250)
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 1000), 500)
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 2999), 500)
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 3000), 1000)
        XCTAssertEqual(WalkImportRules.splitLengthMeters(totalDistanceM: 5000), 1000)
    }

    /// 分段配速：距离样本均速切段，最后一段为余下距离；样本不够或总距离不足一段时返回空
    func testPaceSplits() throws {
        // 500 米、每 50 米 30 秒：250 米一段，两段都是 150 秒 → 10'00"/公里
        let uniform = (0..<10).map { _ in WalkDistanceSample(distanceM: 50, durationSeconds: 30) }
        let uniformSplits = WalkImportRules.paceSplits(from: uniform)
        XCTAssertEqual(uniformSplits.count, 2)
        XCTAssertEqual(uniformSplits[0].distanceM, 250, accuracy: 1e-9)
        XCTAssertEqual(uniformSplits[0].durationSeconds, 150, accuracy: 1e-9)
        XCTAssertEqual(uniformSplits[1].distanceM, 250, accuracy: 1e-9)
        XCTAssertEqual(uniformSplits[1].durationSeconds, 150, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(uniformSplits[0].paceSecondsPerKm), 600, accuracy: 1e-9)

        // 不均匀样本：跨样本边界按累计距离线性插值。100m/40s、200m/60s、200m/100s → 共 500m/200s
        // 250 米处：落在第二条里，(250-100)/200 × 60 + 40 = 85 秒；余下 250 米 115 秒
        let uneven = WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: 100, durationSeconds: 40),
            WalkDistanceSample(distanceM: 200, durationSeconds: 60),
            WalkDistanceSample(distanceM: 200, durationSeconds: 100),
        ])
        XCTAssertEqual(uneven.count, 2)
        XCTAssertEqual(uneven[0].distanceM, 250, accuracy: 1e-9)
        XCTAssertEqual(uneven[0].durationSeconds, 85, accuracy: 1e-9)
        XCTAssertEqual(uneven[1].distanceM, 250, accuracy: 1e-9)
        XCTAssertEqual(uneven[1].durationSeconds, 115, accuracy: 1e-9)

        // 429 米的短遛狗（和 12-15 那条手表记录同规模）：250 米 + 179 米两段，时间按比例插值
        let short = WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: 200, durationSeconds: 100),
            WalkDistanceSample(distanceM: 229, durationSeconds: 120),
        ])
        XCTAssertEqual(short.count, 2)
        XCTAssertEqual(short[0].distanceM, 250, accuracy: 1e-9)
        XCTAssertEqual(short[0].durationSeconds, 100 + 120 * 50 / 229, accuracy: 1e-6)
        XCTAssertEqual(short[1].distanceM, 179, accuracy: 1e-9)
        XCTAssertEqual(short[1].durationSeconds, 120 - 120 * 50 / 229, accuracy: 1e-6)
        XCTAssertEqual(short.reduce(0) { $0 + $1.distanceM }, 429, accuracy: 1e-9)

        // 余下零头不足 25 米并进上一段：510 米 → 250 米 + 260 米
        let mergedTail = WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: 250, durationSeconds: 150),
            WalkDistanceSample(distanceM: 260, durationSeconds: 160),
        ])
        XCTAssertEqual(mergedTail.count, 2)
        XCTAssertEqual(mergedTail[1].distanceM, 260, accuracy: 1e-9)
        XCTAssertEqual(mergedTail[1].durationSeconds, 160, accuracy: 1e-9)

        // 样本不足 2 条、总时长非正、总距离不足一段：不切段，界面只显示平均配速
        XCTAssertTrue(WalkImportRules.paceSplits(from: []).isEmpty)
        XCTAssertTrue(WalkImportRules.paceSplits(from: [WalkDistanceSample(distanceM: 300, durationSeconds: 120)]).isEmpty)
        XCTAssertTrue(WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: 300, durationSeconds: 0),
            WalkDistanceSample(distanceM: 300, durationSeconds: 0),
        ]).isEmpty)
        XCTAssertTrue(WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: 100, durationSeconds: 40),
            WalkDistanceSample(distanceM: 100, durationSeconds: 40),
        ]).isEmpty)
        // 距离非正的样本直接忽略
        XCTAssertTrue(WalkImportRules.paceSplits(from: [
            WalkDistanceSample(distanceM: -50, durationSeconds: 10),
            WalkDistanceSample(distanceM: 0, durationSeconds: 10),
        ]).isEmpty)
    }

    /// 训练距离取值：统计合计优先，取不到（nil 或 0）退回训练总距离
    func testPreferredDistanceMeters() {
        XCTAssertEqual(WalkImportRules.preferredDistanceMeters(statistics: 1200, total: 1100), 1200)
        // 部分手表训练 statistics(for: .distanceWalkingRunning) 为 nil，但 totalDistance 有值
        XCTAssertEqual(WalkImportRules.preferredDistanceMeters(statistics: nil, total: 430), 430)
        XCTAssertEqual(WalkImportRules.preferredDistanceMeters(statistics: 0, total: 430), 430)
        XCTAssertNil(WalkImportRules.preferredDistanceMeters(statistics: nil, total: nil))
        XCTAssertNil(WalkImportRules.preferredDistanceMeters(statistics: 0, total: 0))
    }
}
