import XCTest
@testable import MouseMemo

/// 体重判定的纯函数用例，样例全部是虚构数据
final class PetWeightAnalyzerTests: XCTestCase {

    private var catID = UUID()
    private var cat: PetProfile {
        PetProfile(id: catID, name: "测试猫", species: .cat, weightKg: 4.0, dailyTargetKcal: 250)
    }

    // MARK: 权重与波动带

    func testWeightFactorByCondition() {
        XCTAssertEqual(PetWeightAnalyzer.weightFactor(condition: .fasted, verdict: .normal), 1.0)
        XCTAssertEqual(PetWeightAnalyzer.weightFactor(condition: .postMeal, verdict: .postMealSpike), 0.25)
        XCTAssertEqual(PetWeightAnalyzer.weightFactor(condition: .unknown, verdict: .pendingLow), 0.5)
        XCTAssertEqual(PetWeightAnalyzer.weightFactor(condition: .fasted, verdict: .fastedLow), 0.5)
    }

    func testFluctuationBandIsTwoPercentWithFloor() {
        XCTAssertEqual(PetWeightAnalyzer.fluctuationBand(forBaselineKg: 4.0), 0.08, accuracy: 1e-9)
        // 2% 不足 50g 时按 50g
        XCTAssertEqual(PetWeightAnalyzer.fluctuationBand(forBaselineKg: 1.0), 0.05, accuracy: 1e-9)
    }

    // MARK: 进食上下文

    func testFeedingContextCountsMealsInsideWindowOnly() {
        let weighedAt = day(10, hour: 14)
        let otherPetID = UUID()
        let logs = [
            makeLog(petID: catID, grams: 40, at: day(10, hour: 8)),    // 6 小时前，超出猫的 5 小时餐后窗口
            makeLog(petID: catID, grams: 50, at: day(10, hour: 12)),
            makeLog(petID: catID, grams: 30, at: day(10, hour: 13)),
            makeLog(petID: catID, grams: 20, at: day(10, hour: 15)),   // 称重之后，不算
            makeLog(petID: otherPetID, grams: 100, at: day(10, hour: 13)),  // 别的宠物
        ]

        let context = PetWeightAnalyzer.feedingContext(
            for: makeEntry(4.1, at: weighedAt),
            feedingLogs: logs,
            pet: cat
        )

        XCTAssertEqual(context.condition, .postMeal)
        XCTAssertFalse(context.isManual)
        XCTAssertEqual(context.hoursSinceLastMeal ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(context.eatenGramsInWindow, 80)
    }

    func testFeedingContextWindowDependsOnSpecies() {
        let weighedAt = day(10, hour: 14)
        let breakfast = day(10, hour: 8)  // 6 小时前

        let catContext = PetWeightAnalyzer.feedingContext(
            for: makeEntry(4.0, at: weighedAt),
            feedingLogs: [makeLog(petID: catID, grams: 60, at: breakfast)],
            pet: cat
        )
        XCTAssertEqual(catContext.condition, .fasted)  // 猫的餐后窗口 5 小时
        XCTAssertEqual(catContext.eatenGramsInWindow, 0)
        XCTAssertEqual(catContext.hoursSinceLastMeal ?? -1, 6.0, accuracy: 0.001)

        let dogID = UUID()
        let dog = PetProfile(id: dogID, name: "测试狗", species: .dog, weightKg: 10, dailyTargetKcal: 400)
        let dogContext = PetWeightAnalyzer.feedingContext(
            for: makeEntry(10.0, at: weighedAt, petID: dogID),
            feedingLogs: [makeLog(petID: dogID, grams: 60, at: breakfast)],
            pet: dog
        )
        XCTAssertEqual(dogContext.condition, .postMeal)  // 狗的餐后窗口 6 小时，刚好压线
        XCTAssertEqual(dogContext.eatenGramsInWindow, 60)
    }

    func testFeedingContextManualConditionWins() {
        let manual = PetWeightEntry(
            petID: catID,
            measuredAt: day(10, hour: 14),
            weightKg: 4.0,
            condition: .fasted,
            isManualCondition: true
        )
        let logs = [makeLog(petID: catID, grams: 50, at: day(10, hour: 13))]

        let context = PetWeightAnalyzer.feedingContext(for: manual, feedingLogs: logs, pet: cat)

        XCTAssertEqual(context.condition, .fasted)
        XCTAssertTrue(context.isManual)
        XCTAssertEqual(context.eatenGramsInWindow, 50)
    }

    func testFeedingContextWithoutAnyMeal() {
        let context = PetWeightAnalyzer.feedingContext(
            for: makeEntry(4.0, at: day(10, hour: 14)),
            feedingLogs: [],
            pet: cat
        )

        XCTAssertEqual(context.condition, .fasted)
        XCTAssertNil(context.hoursSinceLastMeal)
        XCTAssertEqual(context.eatenGramsInWindow, 0)
        XCTAssertEqual(context.dayIntakeKcal, 0)
    }

    // MARK: 单次判定

    func testVerdictWithoutBaselineIsStartPoint() {
        let morning = day(10, hour: 9)
        XCTAssertEqual(verdict(4.2, at: morning, context: makeContext(.fasted), baselineKg: nil), .baseline)
        XCTAssertEqual(verdict(4.2, at: morning, context: makeContext(.fasted), baselineKg: 0), .baseline)
    }

    func testVerdictWithinFluctuationBandIsNormal() {
        let morning = day(10, hour: 9)
        // 基线 4.0 kg 的波动带是 ±0.08 kg；样例离边界留出余量，不测临界值
        XCTAssertEqual(verdict(3.93, at: morning, context: makeContext(.fasted), baselineKg: 4.0), .normal)
        XCTAssertEqual(verdict(4.07, at: morning, context: makeContext(.postMeal), baselineKg: 4.0), .normal)
        XCTAssertEqual(verdict(4.10, at: morning, context: makeContext(.fasted), baselineKg: 4.0), .pendingHigh)
        XCTAssertEqual(verdict(3.90, at: morning, context: makeContext(.fasted), baselineKg: 4.0), .pendingLow)
    }

    func testVerdictPostMealSpikeNeedsFoodToExplain() {
        let afternoon = day(10, hour: 14)
        // 吃了 150 g：偏高量的上限是 0.15 × 1.3 + 波动带 0.08 = 0.275 kg
        XCTAssertEqual(
            verdict(4.25, at: afternoon, context: makeContext(.postMeal, eatenGrams: 150), baselineKg: 4.0),
            .postMealSpike
        )
        XCTAssertEqual(
            verdict(4.28, at: afternoon, context: makeContext(.postMeal, eatenGrams: 150), baselineKg: 4.0),
            .pendingHigh
        )
        // 只吃了 20 g 解释不了 0.15 kg 的偏高
        XCTAssertEqual(
            verdict(4.15, at: afternoon, context: makeContext(.postMeal, eatenGrams: 20), baselineKg: 4.0),
            .pendingHigh
        )
        // 偏高但条件不是餐后
        XCTAssertEqual(
            verdict(4.15, at: afternoon, context: makeContext(.fasted, eatenGrams: 150), baselineKg: 4.0),
            .pendingHigh
        )
    }

    func testVerdictLowFastedOnlyLateInDayAndAfterLittleIntake() {
        // 目标 250 kcal，吃得少指当日摄入低于 175 kcal
        let night = day(10, hour: 21)
        let morning = day(10, hour: 9)
        XCTAssertEqual(
            verdict(3.85, at: night, context: makeContext(.fasted, dayIntakeKcal: 100), baselineKg: 4.0),
            .fastedLow
        )
        // 白天还没喂完，偏低不算吃得少
        XCTAssertEqual(
            verdict(3.85, at: morning, context: makeContext(.fasted, dayIntakeKcal: 100), baselineKg: 4.0),
            .pendingLow
        )
        // 晚间但当天吃得够
        XCTAssertEqual(
            verdict(3.85, at: night, context: makeContext(.fasted, dayIntakeKcal: 200), baselineKg: 4.0),
            .pendingLow
        )
        // 晚间吃得少但条件不是空腹
        XCTAssertEqual(
            verdict(3.85, at: night, context: makeContext(.postMeal, dayIntakeKcal: 100), baselineKg: 4.0),
            .pendingLow
        )
    }

    // MARK: 有效体重

    func testEffectiveWeightIsWeightedMedian() throws {
        let entries = [
            makeEntry(4.0, at: day(10, hour: 8)),
            makeEntry(4.1, at: day(10, hour: 12)),
            makeEntry(4.4, at: day(10, hour: 18)),
            makeEntry(4.2, at: day(10, hour: 19)),
        ]

        let equal = try XCTUnwrap(
            PetWeightAnalyzer.effectiveWeight(entries: entries, factors: [:], asOf: day(10, hour: 20))
        )
        XCTAssertEqual(equal.value, 4.15, accuracy: 1e-9)  // 4.0 / 4.1 / 4.2 / 4.4 的中位数
        XCTAssertEqual(equal.sampleCount, 4)
        XCTAssertFalse(equal.usesProfileFallback)

        // 餐后读数 4.4 只算 25%，中位数落到 4.1
        let downweighted = try XCTUnwrap(
            PetWeightAnalyzer.effectiveWeight(
                entries: entries,
                factors: [entries[2].id: 0.25],
                asOf: day(10, hour: 20)
            )
        )
        XCTAssertEqual(downweighted.value, 4.1, accuracy: 1e-9)
    }

    func testEffectiveWeightWithoutReadingsIsNil() {
        XCTAssertNil(PetWeightAnalyzer.effectiveWeight(entries: [], factors: [:], asOf: day(10, hour: 20)))
    }

    func testEffectiveWeightPrefersLastSevenDays() throws {
        let asOf = day(30, hour: 20)
        let stale = [
            makeEntry(6.0, at: day(3, hour: 8)),
            makeEntry(6.1, at: day(4, hour: 8)),
        ]
        let recent = [
            makeEntry(4.0, at: day(28, hour: 8)),
            makeEntry(4.1, at: day(29, hour: 8)),
            makeEntry(4.2, at: day(30, hour: 8)),
        ]

        let fresh = try XCTUnwrap(
            PetWeightAnalyzer.effectiveWeight(entries: stale + recent, factors: [:], asOf: asOf)
        )
        XCTAssertEqual(fresh.value, 4.1, accuracy: 1e-9)
        XCTAssertEqual(fresh.sampleCount, 3)

        // 近 7 天不足 3 次时放宽到 14 天，仍只有 2 次就用这 2 次
        let sparse = [makeEntry(4.0, at: day(29, hour: 8)), makeEntry(4.1, at: day(30, hour: 8))]
        let widened = try XCTUnwrap(
            PetWeightAnalyzer.effectiveWeight(entries: stale + sparse, factors: [:], asOf: asOf)
        )
        XCTAssertEqual(widened.value, 4.05, accuracy: 1e-9)
        XCTAssertEqual(widened.sampleCount, 2)

        // 14 天内一次都没有：取最近 3 次
        let onlyStale = try XCTUnwrap(
            PetWeightAnalyzer.effectiveWeight(entries: stale, factors: [:], asOf: asOf)
        )
        XCTAssertEqual(onlyStale.value, 6.05, accuracy: 1e-9)
        XCTAssertEqual(onlyStale.sampleCount, 2)
    }

    // MARK: 周趋势

    func testTrendComparesThisWeekWithLastWeek() throws {
        let asOf = day(30, hour: 20)

        let losing = PetWeightAnalyzer.trend(
            entries: weeklyEntries(previousKg: 4.1, currentKg: 4.0),
            factors: [:],
            asOf: asOf
        )
        XCTAssertEqual(losing.direction, .losing)
        XCTAssertEqual(losing.currentKg ?? 0, 4.0, accuracy: 1e-9)
        XCTAssertEqual(losing.previousKg ?? 0, 4.1, accuracy: 1e-9)
        XCTAssertEqual(losing.changePct ?? 0, -2.44, accuracy: 0.01)

        // 一周变化不到 1.5% 算稳定
        let stable = PetWeightAnalyzer.trend(
            entries: weeklyEntries(previousKg: 3.95, currentKg: 4.0),
            factors: [:],
            asOf: asOf
        )
        XCTAssertEqual(stable.direction, .stable)
        let gaining = PetWeightAnalyzer.trend(
            entries: weeklyEntries(previousKg: 3.9, currentKg: 4.0),
            factors: [:],
            asOf: asOf
        )
        XCTAssertEqual(gaining.direction, .gaining)
    }

    func testTrendNeedsThreeReadingsInBothWeeks() {
        let twoThisWeek = [17, 19, 21].map { makeEntry(4.1, at: day($0, hour: 8)) }
            + [24, 26].map { makeEntry(4.0, at: day($0, hour: 8)) }

        let trend = PetWeightAnalyzer.trend(entries: twoThisWeek, factors: [:], asOf: day(30, hour: 20))

        XCTAssertEqual(trend.direction, .insufficientData)
        XCTAssertNil(trend.changePct)
    }

    // MARK: 汇总

    func testAnalyzeJudgesEachReadingAgainstEarlierOnes() {
        let otherPetID = UUID()
        let entries = [
            makeEntry(4.0, at: day(8, hour: 8)),
            makeEntry(3.8, at: day(9, hour: 21)),
            makeEntry(4.2, at: day(10, hour: 13)),
            makeEntry(9.0, at: day(10, hour: 14), petID: otherPetID),  // 别的宠物
            makeEntry(3.0, at: day(10, hour: 23)),                     // 晚于 now
        ]
        let logs = [
            makeLog(petID: catID, grams: 30, at: day(9, hour: 8)),
            makeLog(petID: catID, grams: 100, at: day(10, hour: 12)),
        ]

        let analysis = PetWeightAnalyzer.analyze(entries: entries, feedingLogs: logs, pet: cat, now: day(10, hour: 22))

        XCTAssertEqual(analysis.readings.map(\.verdict), [.baseline, .fastedLow, .postMealSpike])
        XCTAssertEqual(analysis.readings.map(\.factor), [1.0, 0.5, 0.25])
        XCTAssertNil(analysis.readings[0].baselineKg)
        XCTAssertEqual(analysis.readings.map { $0.baselineKg ?? 0 }, [0, 4.0, 4.0])
        XCTAssertEqual(analysis.effective.value, 4.0, accuracy: 1e-9)
        XCTAssertEqual(analysis.effective.sampleCount, 3)
        XCTAssertFalse(analysis.effective.usesProfileFallback)
        XCTAssertEqual(analysis.trend.direction, .insufficientData)
        XCTAssertEqual(analysis.averageDailyKcal7d ?? 0, 65, accuracy: 1e-9)  // 两天共 130 kcal
    }

    func testAnalyzeFallsBackToProfileWeightWithoutReadings() {
        let analysis = PetWeightAnalyzer.analyze(entries: [], feedingLogs: [], pet: cat, now: day(10, hour: 22))

        XCTAssertFalse(analysis.hasReadings)
        XCTAssertEqual(analysis.effective.value, 4.0, accuracy: 1e-9)
        XCTAssertTrue(analysis.effective.usesProfileFallback)
        XCTAssertEqual(analysis.effective.sampleCount, 0)
        XCTAssertNil(analysis.averageDailyKcal7d)
    }

    // MARK: 夹具

    /// 本机时区下 2026 年 6 月某天的指定时刻；判定里用到「20 点后」，不能让时区把它漂移掉
    private func day(_ day: Int, hour: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: 0))!
    }

    private func makeEntry(_ kg: Double, at date: Date, petID: UUID? = nil) -> PetWeightEntry {
        PetWeightEntry(petID: petID ?? catID, measuredAt: date, weightKg: kg, condition: .unknown)
    }

    /// 一条虚构的进食记录；每 100g 按 100 kcal 算，克数即大卡数
    private func makeLog(petID: UUID, grams: Double, at date: Date) -> FeedingLogEntry {
        FeedingLogEntry(
            id: UUID(),
            petID: petID,
            dayKey: PetFeedingStore.dayKey(for: date),
            mealSlot: .breakfast,
            foodID: UUID(),
            foodName: "测试食物",
            mode: .single,
            category: .single,
            kcalPer100g: 100,
            proteinPct: 0,
            fatPct: 0,
            carbPct: 0,
            grams: grams,
            note: "",
            createdAt: date
        )
    }

    private func makeContext(
        _ condition: WeightCondition,
        eatenGrams: Double = 0,
        dayIntakeKcal: Double = 0
    ) -> WeightFeedingContext {
        WeightFeedingContext(
            condition: condition,
            isManual: false,
            hoursSinceLastMeal: nil,
            eatenGramsInWindow: eatenGrams,
            dayIntakeKcal: dayIntakeKcal
        )
    }

    private func verdict(
        _ kg: Double,
        at date: Date,
        context: WeightFeedingContext,
        baselineKg: Double?
    ) -> WeightReadingVerdict {
        PetWeightAnalyzer.verdict(
            weightKg: kg,
            measuredAt: date,
            context: context,
            baselineKg: baselineKg,
            dailyTargetKcal: 250
        )
    }

    /// 上周三次 previousKg、本周三次 currentKg，now 取 6 月 30 日
    private func weeklyEntries(previousKg: Double, currentKg: Double) -> [PetWeightEntry] {
        [17, 19, 21].map { makeEntry(previousKg, at: day($0, hour: 8)) }
            + [24, 26, 28].map { makeEntry(currentKg, at: day($0, hour: 8)) }
    }
}
