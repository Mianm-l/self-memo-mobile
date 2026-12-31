import XCTest
@testable import MouseMemo

/// 能量结余与个体校准（方案 §7）的验收用例。样例全部是虚构的
final class WalkEnergyBalanceTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private var calendar: Calendar { Calendar.current }
    private lazy var pet = PetProfile(
        id: UUID(), name: "样例犬", species: .dog, weightKg: 10, merFactor: 1.6, dailyTargetKcal: 630
    )

    private func key(daysAgo offset: Int) -> String {
        PetFeedingStore.dayKey(for: calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!)
    }

    private func session(daysAgo offset: Int, distanceM: Double) -> WalkSession {
        let startedAt = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!.addingTimeInterval(8 * 3600)
        return WalkSession(
            petID: pet.id, startedAt: startedAt, dayKey: PetFeedingStore.dayKey(for: startedAt),
            endedAt: startedAt.addingTimeInterval(1800), distanceM: distanceM, source: .manual
        )
    }

    private func log(daysAgo offset: Int, grams: Double, kcalPer100g: Double) -> FeedingLogEntry {
        FeedingLogEntry(
            id: UUID(), petID: pet.id, dayKey: key(daysAgo: offset), mealSlot: .breakfast,
            foodID: UUID(), foodName: "样例粮", mode: .single, category: .dry,
            kcalPer100g: kcalPer100g, proteinPct: 25, fatPct: 10, carbPct: 40,
            grams: grams, note: "", createdAt: now
        )
    }

    private func weight(daysAgo offset: Int, kg: Double) -> PetWeightEntry {
        let measuredAt = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!.addingTimeInterval(20 * 3600)
        return PetWeightEntry(petID: pet.id, measuredAt: measuredAt, weightKg: kg, condition: .fasted)
    }

    /// 近期 14 天每天 2.4 km、摄入 630 kcal。基线会话放在 15–42 天前：
    /// 避开近期 14 天，不然那几天一天两条会话（4.8 km）；D̄ 仍取窗口 8–35 的已知日中位数 = 2.4
    /// （15–35 有会话，8–14 是 unknown，不参与）。calibrationSpan 再把会话补到 43–56 天前、摄入补到 15–56，
    /// 让校准有 56 天可用
    private func analysis(
        recentDistances: [Double?]? = nil,
        recentIntakes: [Double?]? = nil,
        unknownIntakeOffsets: Set<Int> = [],
        merFactor: Double = 1.6,
        weightEntries: [PetWeightEntry] = [],
        species: PetSpecies = .dog,
        calibrationSpan: Bool = false
    ) -> WalkEnergyAnalysis {
        var updatedPet = pet
        updatedPet.merFactor = merFactor
        updatedPet.species = species
        var sessions: [WalkSession] = []
        for offset in 15...42 {
            sessions.append(session(daysAgo: offset, distanceM: 2400))
        }
        if calibrationSpan {
            for offset in 43...56 {
                sessions.append(session(daysAgo: offset, distanceM: 2400))
            }
        }
        var marks: [RestDayMark] = []
        var logs: [FeedingLogEntry] = []
        for offset in 1...14 {
            let index = 14 - offset
            // 数组没传时按默认值补满；传了的话元素为 nil 的日子就没有会话（近 7 天的补没遛标记，让它按 0 计入）
            let distance = recentDistances.flatMap { $0[index] } ?? (recentDistances == nil ? 2400 : nil)
            if let distance {
                sessions.append(session(daysAgo: offset, distanceM: distance))
            } else if offset <= 7 {
                marks.append(RestDayMark(id: UUID(), petID: pet.id, dayKey: key(daysAgo: offset), note: ""))
            }
            let grams = recentIntakes.flatMap { $0[index] } ?? (recentIntakes == nil ? 210 : nil)
            if let grams {
                logs.append(log(daysAgo: offset, grams: grams, kcalPer100g: unknownIntakeOffsets.contains(offset) ? 0.05 : 300))
            }
        }
        if calibrationSpan {
            for offset in 15...56 {
                logs.append(log(daysAgo: offset, grams: 210, kcalPer100g: 300))
            }
        }
        return WalkEnergyBalanceAnalyzer.analyze(
            sessions: sessions,
            restDayMarks: marks,
            feedingLogs: logs,
            weightEntries: weightEntries,
            weightFactors: [:],
            pet: updatedPet,
            now: now
        )
    }

    /// RER：70 × 体重^0.75。10 kg 约 393.6 kcal
    func testRERFormula() {
        let analysis = analysis()
        XCTAssertEqual(analysis.days.last!.rerKcal, 70 * pow(10, 0.75), accuracy: 0.1)
    }

    /// 按基线距离遛的狗，支出就是 MER：RER × 1.6 ≈ 629.8，结余 = 摄入 − 支出 ≈ 0.2/天
    func testBalanceAtBaseline() {
        let analysis = analysis()
        let day = analysis.days.last!
        XCTAssertTrue(day.isValid)
        XCTAssertEqual(day.spendKcal, 70 * pow(10, 0.75) * 1.6, accuracy: 0.5)
        XCTAssertEqual(day.balanceKcal!, 630 - day.spendKcal, accuracy: 0.5)
        // 未校准：c 用先验 1.1
        XCTAssertEqual(analysis.walkCoefficient, 1.1, accuracy: 1e-9)
        XCTAssertFalse(analysis.isCalibrated)
        // D̄ 是基线窗口的距离中位数
        XCTAssertEqual(analysis.baselineDistanceKm, 2.4, accuracy: 0.05)
    }

    /// 多遛 2 km：支出多 c × W × 2 ≈ 22 kcal（10 kg 的狗）
    func testExtraDistanceCosts() {
        var distances = Array(repeating: 2400.0, count: 14)
        distances[13] = 4400
        let analysis = analysis(recentDistances: distances)
        let baselineSpend = 70 * pow(10, 0.75) * 1.6
        XCTAssertEqual(analysis.days.last!.spendKcal, baselineSpend + 1.1 * 10 * 2, accuracy: 1)
        XCTAssertEqual(analysis.days.last!.balanceKcal!, 630 - analysis.days.last!.spendKcal, accuracy: 0.5)
    }

    /// 减重期的 merFactor 0.9 是喂食额度：维持系数改用物种默认值（狗 1.6，猫 1.2）
    func testWeightLossPresetUsesSpeciesDefault() {
        let dogAnalysis = analysis(merFactor: 0.9)
        XCTAssertEqual(dogAnalysis.days.last!.spendKcal, 70 * pow(10, 0.75) * 1.6, accuracy: 0.5)
        let catAnalysis = analysis(merFactor: 0.9, species: .cat)
        XCTAssertEqual(catAnalysis.days.last!.spendKcal, 70 * pow(10, 0.75) * 1.2, accuracy: 0.5)
    }

    /// 热量未知的克重超过两成：摄入未知，这天不参与（图上不画、不计入校准）
    func testUnknownIntake() {
        var intakes = Array(repeating: 210.0, count: 14)
        intakes[13] = 100   // 那天的粮热量未知（kcalPer100g 0.05）
        let analysis = analysis(recentIntakes: intakes, unknownIntakeOffsets: [1])
        let unknown = analysis.days.last!
        XCTAssertNil(unknown.balanceKcal)
        XCTAssertFalse(unknown.isValid)
        let known = analysis.days[12]
        XCTAssertTrue(known.isValid)
        // 近 7 天累计只加已知的日子
        let recent7 = analysis.days.suffix(7).compactMap(\.balanceKcal)
        XCTAssertEqual(analysis.recent7BalanceKcal!, recent7.reduce(0, +), accuracy: 0.001)
    }

    /// 没遛标记的日子距离按 0 计入支出（比基线少遛要少扣）
    func testRestDayCountsAsZero() {
        var distances = Array(repeating: 2400.0 as Double?, count: 14)
        distances[13] = nil
        let analysis = analysis(recentDistances: distances)
        let day = analysis.days.last!
        XCTAssertEqual(day.walkDistanceKm!, 0, accuracy: 0.001)
        XCTAssertTrue(day.isValid)
        XCTAssertEqual(day.spendKcal, 70 * pow(10, 0.75) * 1.6 - 1.1 * 10 * 2.4, accuracy: 1)
    }

    /// 没有读数时用档案体重；实际体重变化两侧都是档案值（没变）时不说方向
    func testProfileWeightFallback() {
        let analysis = analysis()
        XCTAssertEqual(analysis.days.last!.weightKg, 10, accuracy: 0.001)
        XCTAssertNil(analysis.directionsAgree)
        XCTAssertEqual(analysis.actualWeightChangeKg!, 0, accuracy: 0.001)
    }

    /// 结余折算的体重变化：近 7 天累计结余 ÷ 7500
    func testEstimatedWeightChange() {
        var distances = Array(repeating: 2400.0, count: 14)
        // 图表按日期升序（后 7 格 = 近 7 天），距离数组同序：下标 7 到 13 对应 7 到 1 天前
        for index in 7..<14 {
            distances[index] = 4400   // 近 7 天每天多遛 2 km，多扣 22 kcal/天
        }
        let analysis = analysis(recentDistances: distances)
        let expected = analysis.recent7BalanceKcal! / 7500
        XCTAssertEqual(analysis.estimatedWeightChangeKg!, expected, accuracy: 1e-9)
        XCTAssertEqual(analysis.recent7BalanceKcal!, 7 * (630 - analysis.days[10].spendKcal), accuracy: 1)
    }

    /// 校准：数据不足时用先验；有数据时 c 会被拉离先验
    func testCalibrationGating() {
        // 完全没有体重读数：没有可用的校准日，c 用先验
        let thin = analysis()
        XCTAssertFalse(thin.isCalibrated)
        XCTAssertEqual(thin.calibrationDayCount, 0)
        XCTAssertEqual(thin.walkCoefficient, 1.1, accuracy: 1e-9)
        XCTAssertEqual(thin.walkCoefficientStd, 0.2, accuracy: 1e-9)

        // 56 天里每天都有读数、会话和进食：校准日够多，但体重纹丝不动、距离没有波动，
        // c 的标准差压不到 0.15 以内：如实显示没校准
        var entries: [PetWeightEntry] = []
        for offset in 1...56 {
            entries.append(weight(daysAgo: offset, kg: 10))
        }
        let rich = analysis(weightEntries: entries, calibrationSpan: true)
        XCTAssertFalse(rich.isCalibrated)
        XCTAssertGreaterThan(rich.calibrationDayCount, 30)
    }

    /// 体重读数每天都有时：校准日够多。有效体重是 28 天的中位数，单日的体重信号被抹平，
    /// c 拉不开——这正是方案里「只有距离波动很大的狗才校准得出来」的原因，这里只验证流程能跑、日数对
    func testCalibrationWithManyReadings() {
        var entries: [PetWeightEntry] = []
        for offset in 1...56 {
            entries.append(weight(daysAgo: offset, kg: 10))
        }
        let analysis = analysis(weightEntries: entries, calibrationSpan: true)
        XCTAssertFalse(analysis.isCalibrated)
        XCTAssertGreaterThan(analysis.calibrationDayCount, 30)
        // 全程 2.4 km 没有距离波动，x₂ 列全 0，c 基本留在先验上（浮点序可能带来极小偏差）
        XCTAssertEqual(analysis.walkCoefficient, 1.1, accuracy: 1e-6)
        XCTAssertGreaterThan(analysis.walkCoefficientStd, 0)
        // 未校准时不叠加回归修正 k：维持系数保持基准 1.6，消耗 = 静息 + 日常活动 + 遛狗偏离
        XCTAssertEqual(analysis.maintenanceFactor, 1.6, accuracy: 1e-9)
        XCTAssertEqual(analysis.baseMaintenanceFactor, 1.6, accuracy: 1e-9)
        XCTAssertEqual(analysis.calibrationK, 0, accuracy: 1e-9)
        let lastDay = analysis.days.last!
        XCTAssertEqual(lastDay.rerKcal + lastDay.activityKcal + lastDay.walkDeltaKcal, lastDay.spendKcal, accuracy: 1e-6)
        // k 有数据可依：维持摄入估计是正数
        XCTAssertGreaterThan(analysis.maintenanceIntakeKcal!, 0)
    }

    /// 回归残差应减去 RER × maintenanceFactor，避免把基准维持系数重复叠加进 k
    func testCalibrationResidualCenteredAroundMaintenanceFactor() {
        var entries: [PetWeightEntry] = []
        for offset in 1...56 {
            entries.append(weight(daysAgo: offset, kg: 10))
        }
        let distanceByDay = Dictionary(uniqueKeysWithValues: (1...56).map { (key(daysAgo: $0), 2400.0) })
        let logsByDay = Dictionary(grouping: (1...56).map { log(daysAgo: $0, grams: 210, kcalPer100g: 300) }, by: \.dayKey)
        let calibration = WalkEnergyBalanceAnalyzer.calibrate(
            today: calendar.startOfDay(for: now),
            calendar: calendar,
            distanceByDay: distanceByDay,
            baselineDistanceKm: 2.4,
            logsByDay: logsByDay,
            weightEntries: entries,
            weightFactors: [:],
            pet: pet,
            maintenanceFactor: 1.6,
            now: now
        )
        // 每天摄入 630 ≈ RER(393.6) × 1.6(629.8) 且体重不变，残差接近 0，k 不应被抬高到 0.7+
        XCTAssertEqual(calibration.k, 0, accuracy: 0.05)
    }

    /// 剔除离群值后重算不崩溃；校准日不足两条时直接用先验
    func testCalibrationDegenerateInputs() {
        let calibration = WalkEnergyBalanceAnalyzer.calibrate(
            today: calendar.startOfDay(for: now),
            calendar: calendar,
            distanceByDay: [:],
            baselineDistanceKm: 2.4,
            logsByDay: [:],
            weightEntries: [],
            weightFactors: [:],
            pet: pet,
            maintenanceFactor: 1.6,
            now: now
        )
        XCTAssertEqual(calibration.c, 1.1, accuracy: 1e-9)
        XCTAssertEqual(calibration.dayCount, 0)
        XCTAssertFalse(calibration.isCalibrated)
    }
}
