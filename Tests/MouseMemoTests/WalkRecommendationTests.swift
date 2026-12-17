import XCTest
@testable import MouseMemo

/// 今日遛狗建议：区间估算、历史速度与降级。样例全部是虚构的
final class WalkRecommendationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private var calendar: Calendar { Calendar.current }
    private lazy var dog = PetProfile(
        id: UUID(), name: "样例犬", species: .dog, weightKg: 10, merFactor: 1.6, dailyTargetKcal: 630
    )

    func testDogGetsSensibleRangeWithoutHistory() {
        let recommendation = WalkRecommendationAnalyzer.recommend(
            pet: dog,
            effectiveWeightKg: 10,
            walkCoefficient: WalkEnergyBalance.priorWalkCoefficient,
            walkCoefficientStd: WalkEnergyBalance.priorCStd,
            sessions: [],
            now: now
        )
        guard let value = recommendation else {
            XCTFail("10 kg 的狗应该能给出建议")
            return
        }
        // 10 kg、系数 1.6：每日消耗约 630 kcal → 10%–20% = 63–126 kcal → 5.7–11.5 km → 按 0.9 m/s 约 105–210 分钟
        XCTAssertEqual(value.minMinutes, 105)
        XCTAssertEqual(value.maxMinutes, 210)
        XCTAssertFalse(value.usedHistory)
        XCTAssertEqual(value.walkedTodayMinutes, 0)
        XCTAssertNil(value.progressText)
        XCTAssertTrue(value.headline.contains("建议今天遛"))
    }

    func testCatGetsNoRecommendation() {
        let cat = PetProfile(id: UUID(), name: "样例猫", species: .cat, weightKg: 4)
        let recommendation = WalkRecommendationAnalyzer.recommend(
            pet: cat,
            effectiveWeightKg: 4,
            walkCoefficient: WalkEnergyBalance.priorWalkCoefficient,
            walkCoefficientStd: WalkEnergyBalance.priorCStd,
            sessions: [],
            now: now
        )
        XCTAssertNil(recommendation)
    }

    func testTodayWalkShowsProgress() {
        let start = calendar.startOfDay(for: now).addingTimeInterval(8 * 3600)
        let todaySession = WalkSession(
            petID: dog.id,
            startedAt: start,
            dayKey: PetFeedingStore.dayKey(for: start),
            endedAt: start.addingTimeInterval(30 * 60),
            distanceM: 1500,
            source: .manual
        )
        let recommendation = WalkRecommendationAnalyzer.recommend(
            pet: dog,
            effectiveWeightKg: 10,
            walkCoefficient: WalkEnergyBalance.priorWalkCoefficient,
            walkCoefficientStd: WalkEnergyBalance.priorCStd,
            sessions: [todaySession],
            now: now
        )
        XCTAssertEqual(recommendation?.walkedTodayMinutes, 30)
        XCTAssertEqual(recommendation?.progressText, "今天已遛 30 分钟，距建议下限还差约 75 分钟。")
    }
}
