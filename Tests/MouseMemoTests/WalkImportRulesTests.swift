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
