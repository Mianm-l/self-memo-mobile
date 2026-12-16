import XCTest
@testable import MouseMemo

/// 手机定位结束去向（方案 §5.3：全程没有合格定位转手动补录；有合格定位但没有确认位移也不落 0 米空记录）
final class WalkTrackingOutcomeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func summary(
        startedAt: Date?,
        lastSampleAt: Date?,
        lastMovementAt: Date?,
        distanceM: Double = 0,
        excludedDistanceM: Double = 0
    ) -> WalkTrackSummary {
        var summary = WalkTrackSummary.empty
        summary.startedAt = startedAt
        summary.lastSampleAt = lastSampleAt
        summary.lastMovementAt = lastMovementAt
        summary.distanceM = distanceM
        summary.excludedDistanceM = excludedDistanceM
        return summary
    }

    func testNoSamplesHandsOffToManual() {
        let outcome = WalkTrackingFinishOutcome(summary: summary(startedAt: nil, lastSampleAt: nil, lastMovementAt: nil))
        XCTAssertEqual(outcome, .handoff(notice: WalkTrackingFinishOutcome.noLocationNotice))
    }

    func testSingleSampleHandsOffToManual() {
        let outcome = WalkTrackingFinishOutcome(summary: summary(startedAt: start, lastSampleAt: start, lastMovementAt: nil))
        XCTAssertEqual(outcome, .handoff(notice: WalkTrackingFinishOutcome.noLocationNotice))
    }

    /// 2 分 17 秒一直在原地（或定位没更新）：不保存 0 米记录
    func testStationarySessionHandsOffToManual() {
        let end = start.addingTimeInterval(137)
        let outcome = WalkTrackingFinishOutcome(summary: summary(startedAt: start, lastSampleAt: end, lastMovementAt: nil))
        XCTAssertEqual(outcome, .handoff(notice: WalkTrackingFinishOutcome.noMovementNotice))
    }

    func testTinyMovementBelowTailThresholdHandsOffToManual() {
        let end = start.addingTimeInterval(120)
        let outcome = WalkTrackingFinishOutcome(
            summary: summary(startedAt: start, lastSampleAt: end, lastMovementAt: end, distanceM: 1.2)
        )
        XCTAssertEqual(outcome, .handoff(notice: WalkTrackingFinishOutcome.noMovementNotice))
    }

    func testConfirmedWalkSaves() {
        let end = start.addingTimeInterval(600)
        let outcome = WalkTrackingFinishOutcome(
            summary: summary(startedAt: start, lastSampleAt: end, lastMovementAt: end, distanceM: 720)
        )
        XCTAssertEqual(outcome, .save)
    }

    /// 全程乘车：距离记 0 但有被排除的位移，照常保存带「含乘车路段」的记录
    func testVehicleOnlySessionSaves() {
        let end = start.addingTimeInterval(300)
        let outcome = WalkTrackingFinishOutcome(
            summary: summary(startedAt: start, lastSampleAt: end, lastMovementAt: end, distanceM: 0, excludedDistanceM: 1_500)
        )
        XCTAssertEqual(outcome, .save)
    }
}
