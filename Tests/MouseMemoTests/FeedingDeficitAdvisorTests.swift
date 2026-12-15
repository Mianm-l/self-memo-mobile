import XCTest
@testable import MouseMemo

/// 缺口喂食建议的纯函数用例，样例全部是虚构数据
final class FeedingDeficitAdvisorTests: XCTestCase {

    private let cat = PetProfile(name: "测试猫", species: .cat, weightKg: 4.0, dailyTargetKcal: 250)

    // MARK: 显示时机

    func testSuggestionOnlyShowsAfterFivePMOnToday() throws {
        let today = try XCTUnwrap(Calendar.current.startOfDay(for: Date()))
        func clock(_ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: today))
        }

        XCTAssertFalse(PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: true, now: try clock(16, 59)))
        XCTAssertTrue(PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: true, now: try clock(17, 0)))
        XCTAssertTrue(PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: true, now: try clock(21, 30)))
        // 历史日期不提示，不管几点
        XCTAssertFalse(PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: false, now: try clock(21, 30)))
    }

    // MARK: 缺口计算

    func testAdviseSplitsDeficitByOption() {
        let full = advise(summary: daySummary(consumedKcal: 100), foods: [], splitOption: .full)
        XCTAssertEqual(full.dailyTargetKcal, 250)
        XCTAssertEqual(full.consumedKcal, 100)
        XCTAssertEqual(full.dailyDeficitKcal, 150, accuracy: 1e-9)
        XCTAssertEqual(full.effectiveTargetKcal, 150, accuracy: 1e-9)
        XCTAssertEqual(full.progressRatio, 0.4, accuracy: 1e-9)
        XCTAssertTrue(full.hasDeficit)
        XCTAssertTrue(full.isBelowTargetRange)

        // 分餐只改变这一顿要补多少，当日缺口不变
        let thirds = advise(summary: daySummary(consumedKcal: 100), foods: [], splitOption: .threeMeals)
        XCTAssertEqual(thirds.dailyDeficitKcal, 150, accuracy: 1e-9)
        XCTAssertEqual(thirds.effectiveTargetKcal, 50, accuracy: 1e-9)
    }

    func testAdviseWithoutDeficitGivesNoSuggestions() {
        let advice = advise(summary: daySummary(consumedKcal: 260), foods: [makeFood("测试罐头")])

        XCTAssertFalse(advice.hasDeficit)
        XCTAssertEqual(advice.dailyDeficitKcal, 0)
        XCTAssertEqual(advice.effectiveTargetKcal, 0)
        XCTAssertEqual(advice.progressRatio, 1.04, accuracy: 1e-9)
        XCTAssertTrue(advice.singleSuggestions.isEmpty)
        XCTAssertTrue(advice.comboSuggestions.isEmpty)
    }

    // MARK: 单品建议

    func testAdviseSnapsToServingSizeWhenClose() throws {
        // 一罐 80g、每 100g 120 kcal，即一罐 96 kcal
        let can = makeFood("测试罐头", kcalPer100g: 120, servingLabel: "1罐", servingGrams: 80)

        // 补 150 kcal 折合 125g；一罐半 120g 是 144 kcal，只差 6 kcal，在容差内，按整罐给
        let full = advise(summary: daySummary(consumedKcal: 100), foods: [can]).singleSuggestions
        XCTAssertEqual(full.count, 1)
        let oneAndHalfCan = try XCTUnwrap(full.first)
        XCTAssertEqual(oneAndHalfCan.grams, 120)
        XCTAssertEqual(oneAndHalfCan.kcal, 144, accuracy: 1e-9)
        XCTAssertTrue(oneAndHalfCan.snappedToServing)
        XCTAssertEqual(oneAndHalfCan.servingHint, "1.5罐")
        XCTAssertTrue(oneAndHalfCan.reasonTags.contains("刚好 1.5罐"))

        // 分 2 顿只要补 75 kcal：最近的一罐也差 21 kcal，超出容差，按实际克重给
        let half = advise(summary: daySummary(consumedKcal: 100), foods: [can], splitOption: .twoMeals).singleSuggestions
        XCTAssertEqual(half.first?.grams, 63)
        XCTAssertEqual(half.first?.snappedToServing, false)
        XCTAssertEqual(half.first?.servingHint, "约 0.8罐")
    }

    func testAdviseSkipsFoodsThePetCannotEat() {
        let allergicCat = PetProfile(
            name: "测试猫", species: .cat, weightKg: 4.0, dailyTargetKcal: 250, allergies: ["鸡肉"]
        )
        let foods = [
            makeFood("测试罐头"),
            makeFood("狗专用粮", suitableFor: .dog),
            makeFood("测试饮用品", kcalPer100g: 0),
            makeFood("鸡肉冻干", category: .freeze),
        ]

        let advice = FeedingDeficitAdvisor.advise(
            pet: allergicCat,
            summary: daySummary(consumedKcal: 100),
            foods: foods,
            recentFoodIDs: [],
            mealSlot: .dinner
        )

        XCTAssertEqual(advice.singleSuggestions.map { $0.food.name }, ["测试罐头"])
        XCTAssertEqual(advice.incompatibleSpeciesCount, 1)
        XCTAssertEqual(advice.zeroCalorieCount, 1)
        XCTAssertEqual(advice.skippedAllergyItems.map { $0.food.name }, ["鸡肉冻干"])
        XCTAssertEqual(advice.skippedAllergyItems.first?.hits, ["鸡肉"])
        // 不含忌口词的只剩一种食物，凑不出两项组合
        XCTAssertTrue(advice.comboSuggestions.isEmpty)
    }

    func testAdviseHonoursCategoryFilter() {
        let can = makeFood("测试罐头", servingLabel: "1罐", servingGrams: 80)
        let kibble = makeFood("测试干粮", category: .dry, kcalPer100g: 400)

        let advice = advise(
            summary: daySummary(consumedKcal: 100),
            foods: [can, kibble],
            categoryFilter: .dry
        )

        XCTAssertEqual(advice.singleSuggestions.map { $0.food.name }, ["测试干粮"])
        XCTAssertTrue(advice.comboSuggestions.isEmpty)
    }

    // MARK: 组合建议

    func testAdviseCombosStayCloseToTarget() throws {
        let can = makeFood("测试罐头", servingLabel: "1罐", servingGrams: 80)
        let kibble = makeFood("测试干粮", category: .dry, kcalPer100g: 400, servingLabel: "1勺", servingGrams: 10)

        let advice = FeedingDeficitAdvisor.advise(
            pet: cat,
            summary: daySummary(consumedKcal: 100),
            foods: [can, kibble],
            recentFoodIDs: [can.id, kibble.id],
            mealSlot: .dinner
        )

        // 同一对食物只保留最优的一个组合
        XCTAssertEqual(advice.comboSuggestions.count, 1)
        let combo = try XCTUnwrap(advice.comboSuggestions.first)
        XCTAssertEqual(combo.totalKcal, combo.primary.kcal + combo.secondary.kcal, accuracy: 1e-9)
        XCTAssertEqual(combo.totalGrams, combo.primary.grams + combo.secondary.grams, accuracy: 1e-9)
        // 组合热量与本次目标 150 kcal 的偏差不超过容差 max(12, 150 × 12%)
        XCTAssertLessThanOrEqual(abs(combo.totalKcal - 150), 18 + 1e-9)
        XCTAssertEqual(combo.subtitleTag, "干湿搭配")
    }

    // MARK: 过敏词

    func testAllergyMatchingUsesExpandedKeywords() {
        let allergicCat = PetProfile(name: "测试猫", species: .cat, weightKg: 4.0, allergies: [" 鸡肉 ", "鱼"])

        // 「鸡肉」按扩展词命中「鸡胸」
        XCTAssertEqual(FeedingDeficitAdvisor.matchedAllergies(for: makeFood("水煮鸡胸肉"), pet: allergicCat), ["鸡肉"])
        XCTAssertEqual(FeedingDeficitAdvisor.matchedAllergies(for: makeFood("三文鱼罐头"), pet: allergicCat), ["鱼"])
        XCTAssertEqual(FeedingDeficitAdvisor.matchedAllergies(for: makeFood("水煮鸭胸肉"), pet: allergicCat), [])
        // 备注里的过敏词也算
        XCTAssertEqual(FeedingDeficitAdvisor.matchedAllergies(for: makeFood("测试零食", note: "含鱼油"), pet: allergicCat), ["鱼"])
        // 没填忌口的宠物什么都不排除
        XCTAssertEqual(FeedingDeficitAdvisor.matchedAllergies(for: makeFood("水煮鸡胸肉"), pet: cat), [])
    }

    // MARK: 克重与份量

    func testPracticalGramsRoundsForKitchenScale() {
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 123.4), 123)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 37.5), 38)
        // 不足 5g 按 0.5g 一档
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 4.6), 4.5)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 2.4), 2.5)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 0.2), 0.5)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: 0), 0)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: -3), 0)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: .infinity), 0)
        XCTAssertEqual(FeedingDeficitAdvisor.practicalGrams(forExact: .nan), 0)
    }

    func testServingHintFollowsLabelUnit() {
        let can = makeFood("测试罐头", servingLabel: "1罐", servingGrams: 80)
        XCTAssertEqual(FeedingDeficitAdvisor.formatServingHint(grams: 80, food: can, isExactSnap: true), "1罐")
        XCTAssertEqual(FeedingDeficitAdvisor.formatServingHint(grams: 96, food: can), "约 1.2罐")
        // 没填份量单位时叫「份」
        XCTAssertEqual(FeedingDeficitAdvisor.formatServingHint(grams: 100, food: makeFood("测试肉块", servingGrams: 50)), "约 2份")
        // 没填常用份量，或不足 0.2 份，不给提示
        XCTAssertNil(FeedingDeficitAdvisor.formatServingHint(grams: 100, food: makeFood("散装")))
        XCTAssertNil(FeedingDeficitAdvisor.formatServingHint(grams: 5, food: can))
    }

    // MARK: 夹具

    private func daySummary(consumedKcal: Double) -> DailyFeedingSummary {
        DailyFeedingSummary(
            entries: [],
            totalKcal: consumedKcal,
            totalGrams: consumedKcal,
            proteinG: 0,
            fatG: 0,
            carbG: 0,
            ratioKcal: 0,
            singleKcal: consumedKcal
        )
    }

    /// 一件虚构的单一原料食物：每 100g 按 kcalPer100g 计
    private func makeFood(
        _ name: String,
        category: FoodCategory = .wet,
        kcalPer100g: Double = 100,
        suitableFor: FoodSuitability = .both,
        servingLabel: String = "",
        servingGrams: Double = 0,
        note: String = ""
    ) -> FoodItem {
        FoodItem(
            name: name,
            suitableFor: suitableFor,
            category: category,
            mode: .single,
            directKcalPer100g: kcalPer100g,
            servingLabel: servingLabel,
            servingGrams: servingGrams,
            note: note
        )
    }

    private func advise(
        summary: DailyFeedingSummary,
        foods: [FoodItem],
        splitOption: DeficitSplitOption = .full,
        categoryFilter: FoodCategory? = nil
    ) -> FeedingDeficitAdvice {
        FeedingDeficitAdvisor.advise(
            pet: cat,
            summary: summary,
            foods: foods,
            recentFoodIDs: [],
            mealSlot: .dinner,
            splitOption: splitOption,
            categoryFilter: categoryFilter
        )
    }
}
