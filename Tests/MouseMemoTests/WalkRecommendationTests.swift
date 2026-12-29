import XCTest
@testable import MouseMemo

/// 今日遛狗建议：时长区间（默认体重档 / 近 14 天中位数）、上限下限、速度与距离估算。样例全部是虚构的
final class WalkRecommendationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private var calendar: Calendar { Calendar.current }
    private lazy var dog = PetProfile(
        id: UUID(), name: "样例犬", species: .dog, weightKg: 10, merFactor: 1.6, dailyTargetKcal: 630
    )

    private func makeDog(weightKg: Double) -> PetProfile {
        PetProfile(id: UUID(), name: "样例犬", species: .dog, weightKg: weightKg)
    }

    private func session(daysAgo: Int, minutes: Double, distanceM: Double, pet: PetProfile? = nil) -> WalkSession {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
            .addingTimeInterval(8 * 3600)
        return WalkSession(
            petID: (pet ?? dog).id,
            startedAt: day,
            dayKey: PetFeedingStore.dayKey(for: day),
            endedAt: day.addingTimeInterval(minutes * 60),
            distanceM: distanceM,
            source: .manual
        )
    }

    private func recommend(
        pet: PetProfile? = nil,
        weightKg: Double? = nil,
        sessions: [WalkSession] = []
    ) -> WalkRecommendation? {
        let target = pet ?? dog
        return WalkRecommendationAnalyzer.recommend(
            pet: target,
            effectiveWeightKg: weightKg ?? target.weightKg,
            walkCoefficient: WalkEnergyBalance.priorWalkCoefficient,
            walkCoefficientStd: WalkEnergyBalance.priorCStd,
            sessions: sessions,
            now: now
        )
    }

    // MARK: 默认区间（记录不足 3 天）

    func testDogGetsDefaultRangeWithoutHistory() {
        guard let value = recommend() else {
            XCTFail("10 kg 的狗应该能给出建议")
            return
        }
        // 10 kg 落在 10–25 kg 档：默认 30–60 分钟；速度默认 0.9 m/s，每公里 1.1 × 10 = 11 kcal
        XCTAssertEqual(value.minMinutes, 30)
        XCTAssertEqual(value.maxMinutes, 60)
        XCTAssertFalse(value.usedHistory)
        XCTAssertEqual(value.minDistanceM, 1620, accuracy: 0.1)
        XCTAssertEqual(value.maxDistanceM, 3240, accuracy: 0.1)
        XCTAssertEqual(value.minKcal, 17.82, accuracy: 0.01)
        XCTAssertEqual(value.maxKcal, 35.64, accuracy: 0.01)
        XCTAssertEqual(value.walkedTodayMinutes, 0)
        XCTAssertNil(value.progressText)
        XCTAssertEqual(value.headline, "建议今天遛 30–60 分钟 · 约 1.6–3.2 km · ≈ 18–36 kcal")
        XCTAssertTrue(value.basisText.contains("默认参考"))
    }

    func testDefaultRangeTiersByWeight() {
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 5))?.minMinutes, 20)
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 5))?.maxMinutes, 40)
        // 边界：10 kg 归中档，25 kg 仍归中档
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 10))?.minMinutes, 30)
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 25))?.maxMinutes, 60)
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 30))?.minMinutes, 40)
        XCTAssertEqual(recommend(pet: makeDog(weightKg: 30))?.maxMinutes, 90)
    }

    func testCatGetsNoRecommendation() {
        let cat = PetProfile(id: UUID(), name: "样例猫", species: .cat, weightKg: 4)
        XCTAssertNil(recommend(pet: cat))
    }

    // MARK: 今天已遛进度

    func testTodayWalkShowsProgress() {
        let inRange = recommend(sessions: [session(daysAgo: 0, minutes: 30, distanceM: 1600)])
        XCTAssertEqual(inRange?.walkedTodayMinutes, 30)
        XCTAssertEqual(inRange?.progressText, "今天已遛 30 分钟，在建议区间内。")

        let below = recommend(sessions: [session(daysAgo: 0, minutes: 20, distanceM: 1000)])
        XCTAssertEqual(below?.progressText, "今天已遛 20 分钟，距建议下限还差约 10 分钟。")

        let above = recommend(sessions: [session(daysAgo: 0, minutes: 70, distanceM: 3800)])
        XCTAssertEqual(above?.progressText, "今天已遛 70 分钟，达到建议区间。")
    }

    // MARK: 近 14 天中位数

    func testHistoryMedianSetsRange() {
        // 近 5 天每天 30 / 35 / 25 / 40 / 30 分钟，中位数 30 → 20–40 分钟
        let sessions = [
            session(daysAgo: 1, minutes: 30, distanceM: 1800),
            session(daysAgo: 2, minutes: 35, distanceM: 2100),
            session(daysAgo: 3, minutes: 25, distanceM: 1500),
            session(daysAgo: 4, minutes: 40, distanceM: 2400),
            session(daysAgo: 5, minutes: 30, distanceM: 1800)
        ]
        guard let value = recommend(sessions: sessions) else {
            XCTFail("应该能给出建议")
            return
        }
        XCTAssertTrue(value.usedHistory)
        XCTAssertEqual(value.minMinutes, 20)
        XCTAssertEqual(value.maxMinutes, 40)
        // 平均速度 1.0 m/s：距离 = 时长 × 60；每公里 11 kcal
        XCTAssertEqual(value.minDistanceM, 1200, accuracy: 0.1)
        XCTAssertEqual(value.maxDistanceM, 2400, accuracy: 0.1)
        XCTAssertEqual(value.minKcal, 13.2, accuracy: 0.01)
        XCTAssertEqual(value.maxKcal, 26.4, accuracy: 0.01)
        XCTAssertTrue(value.basisText.contains("中位数 30 分钟"))
    }

    func testSameDaySessionsAreSummedIntoOneDay() {
        // 同一天两条 15 分钟合并为 30 分钟；三天各 30 → 中位数 30 → 20–40
        let sessions = [
            session(daysAgo: 1, minutes: 15, distanceM: 900),
            session(daysAgo: 1, minutes: 15, distanceM: 900),
            session(daysAgo: 2, minutes: 30, distanceM: 1800),
            session(daysAgo: 3, minutes: 30, distanceM: 1800)
        ]
        let value = recommend(sessions: sessions)
        XCTAssertTrue(value?.usedHistory ?? false)
        XCTAssertEqual(value?.minMinutes, 20)
        XCTAssertEqual(value?.maxMinutes, 40)
    }

    func testHistoryRequiresThreeDays() {
        // 只有 2 天记录（今天的记录不算历史）→ 仍用默认 30–60
        let sessions = [
            session(daysAgo: 0, minutes: 30, distanceM: 1800),
            session(daysAgo: 1, minutes: 30, distanceM: 1800),
            session(daysAgo: 2, minutes: 30, distanceM: 1800)
        ]
        let value = recommend(sessions: sessions)
        XCTAssertFalse(value?.usedHistory ?? true)
        XCTAssertEqual(value?.minMinutes, 30)
        XCTAssertEqual(value?.maxMinutes, 60)
    }

    func testHistoryOutsideFourteenDaysIsIgnored() {
        // 15 天前的记录不参与；只有 2 天在窗口内 → 默认区间
        let sessions = [
            session(daysAgo: 1, minutes: 60, distanceM: 3600),
            session(daysAgo: 2, minutes: 60, distanceM: 3600),
            session(daysAgo: 15, minutes: 60, distanceM: 3600)
        ]
        let value = recommend(sessions: sessions)
        XCTAssertFalse(value?.usedHistory ?? true)
        XCTAssertEqual(value?.minMinutes, 30)
        XCTAssertEqual(value?.maxMinutes, 60)
    }

    func testHistoryRangeClampedAtBounds() {
        let longSessions = (1...3).map { session(daysAgo: $0, minutes: 120, distanceM: 7200) }
        let high = recommend(sessions: longSessions)
        XCTAssertEqual(high?.minMinutes, 90)
        XCTAssertEqual(high?.maxMinutes, 90)
        XCTAssertEqual(high?.minutesText, "90 分钟")

        let shortSessions = (1...3).map { session(daysAgo: $0, minutes: 12, distanceM: 720) }
        let low = recommend(sessions: shortSessions)
        XCTAssertEqual(low?.minMinutes, 15)
        XCTAssertEqual(low?.maxMinutes, 20)
    }

    func testDistanceUsesRecentSpeedWithFloor() {
        // 3 天每天 30 分钟、900 米 → 实际平均 0.5 m/s；区间 20–40 分钟 → 0.6–1.2 km
        let sessions = (1...3).map { session(daysAgo: $0, minutes: 30, distanceM: 900) }
        guard let value = recommend(sessions: sessions) else {
            XCTFail("应该能给出建议")
            return
        }
        XCTAssertEqual(value.minMinutes, 20)
        XCTAssertEqual(value.maxMinutes, 40)
        XCTAssertEqual(value.minDistanceM, 600, accuracy: 0.1)
        XCTAssertEqual(value.maxDistanceM, 1200, accuracy: 0.1)
        XCTAssertEqual(value.distanceText, "0.6–1.2 km")
    }
}
