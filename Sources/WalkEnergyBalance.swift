import Foundation

// MARK: - 常数和先验

/// 能量结余的常数和先验（方案 §7）。结余分析器和记录行上的粗估消耗都用它
enum WalkEnergyBalance {
    /// 遛狗系数的先验：每公斤体重每公里
    static let priorWalkCoefficient = 1.1
    /// 1 公斤体脂对应的热量，结余折算体重变化用
    static let kcalPerKgBodyFat = 7500.0
    /// 整体系数修正的先验：均值 0，标准差 0.15
    static let priorKMean = 0.0
    static let priorKStd = 0.15
    /// 遛狗系数的先验：均值 1.1，标准差 0.2（即原方案给的 0.7–1.4 范围）
    static let priorCMean = 1.1
    static let priorCStd = 0.2
    /// 有效日不少于这么多天，且 c 的后验标准差不超过这个数，才算「已校准」
    static let minimumCalibrationDays = 14
    static let calibratedCStdCap = 0.15
    /// 摄入里热量未知的克重不超过这个比例，这一天的摄入才算已知
    static let unknownKcalGramShare = 0.20
    /// 噪声：max(40 kcal, 12% × 平均摄入, 称重噪声)
    static let noiseFloorKcal = 40.0
    static let noiseIntakeShare = 0.12
    /// 单次称重误差（kg）：家用秤 + 进食排便时机。校准的 y 里有 7500×ΔW/7，
    /// 0.05 kg 就相当于每天 53 kcal，不写进噪声里回归会被噪声带着跑
    static let weightNoiseKg = 0.05
    /// 残差超过 2.5σ 的日子剔除后重算一次
    static let outlierSigmaMultiple = 2.5
    /// 图上画今天之前 14 天，校准用最近 56 天
    static let chartDays = 14
    static let calibrationDays = 56

    // MARK: 粗估消耗的展示（§7.1 v3.4）

    /// 展示用的遛狗系数区间（c 和它的标准差）：已校准用后验，没校准用先验 1.1 ± 0.2
    static func displayFactors(_ analysis: WalkEnergyAnalysis) -> (coefficient: Double, coefficientStd: Double) {
        analysis.isCalibrated
            ? (analysis.walkCoefficient, analysis.walkCoefficientStd)
            : (priorWalkCoefficient, priorCStd)
    }

    /// 单条记录的粗估区间：距离 × c × 体重。体重拿不到（≤0）返回 nil——宁可空着也不出一个误导性的数
    static func walkKcalRange(
        distanceM: Double,
        weightKg: Double,
        coefficient: Double,
        coefficientStd: Double
    ) -> ClosedRange<Double>? {
        guard weightKg > 0, distanceM.isFinite, distanceM > 0 else { return nil }
        let perCoefficient = distanceM / 1000 * weightKg
        let low = max(0, coefficient - coefficientStd) * perCoefficient
        let high = (coefficient + coefficientStd) * perCoefficient
        return low...max(low, high)
    }

    /// 「6–8 kcal」这样的区间文案；两端四舍五入后一样就只给一个数
    static func walkKcalText(range: ClosedRange<Double>) -> String {
        let low = Int(range.lowerBound.rounded())
        let high = Int(range.upperBound.rounded())
        return low == high ? "\(low) kcal" : "\(low)–\(high) kcal"
    }
}

// MARK: - 每天的结余

/// 一天的能量结余。invalid 的日子在图上画阴影，不参与校准
struct WalkEnergyDay: Identifiable, Equatable {
    var dayKey: String
    var date: Date
    /// 当天摄入；未知为 nil（这种日子图上不画）
    var intakeKcal: Double?
    /// 遛狗距离，没遛标记按 0；没有会话也没有标记时为 nil
    var walkDistanceKm: Double?
    /// 当天结束时的有效体重
    var weightKg: Double
    var rerKcal: Double
    /// 日常活动消耗（含室内低活动与基线遛狗）= RER × (有效维持系数 − 1)
    var activityKcal: Double = 0
    /// 遛狗较基线偏离消耗 = c × W × (D − D̄)
    var walkDeltaKcal: Double = 0
    /// 支出 = RER × (f + k) + c × W × (D − D̄)
    var spendKcal: Double
    /// 结余 = 摄入 − 支出；摄入未知时为 nil
    var balanceKcal: Double?
    /// 摄入已知（能量有效日）。遛狗不是每天都发生，没记录的日子按 0 km 计，不影响有效性
    var isValid: Bool

    var id: String { dayKey }
}

/// 结余趋势和个体校准的结果（方案 §7.3、§7.4）
struct WalkEnergyAnalysis: Equatable {
    /// 今天之前 chartDays 天，按日期升序。今天没过完，不在里面
    var days: [WalkEnergyDay]
    /// 基线日均距离（km），支出公式里的 D̄
    var baselineDistanceKm: Double
    /// 近 7 天（不含今天）的累计结余；有摄入未知的日子时仍是能加的部分
    var recent7BalanceKcal: Double?
    /// 按结余折算的体重变化（kg）
    var estimatedWeightChangeKg: Double?
    /// 实际有效体重变化（kg）：今天 vs 14 天前
    var actualWeightChangeKg: Double?
    /// 两个变化方向是否一致；有任一侧算不出来时为 nil，不一致时也是 false（明确写出来，不调和）
    var directionsAgree: Bool?
    /// 维持摄入估计：RER_当前 × 有效维持系数（未校准时不叠加 k）
    var maintenanceIntakeKcal: Double?
    /// 有效维持系数（已校准为 f + k；未校准时为基准系数 f）
    var maintenanceFactor: Double
    /// 基准维持系数 f（宠物档案或物种默认，不含校准修正）
    var baseMaintenanceFactor: Double = 1.0
    /// 实际应用的校准修正 k（未校准时为 0）
    var calibrationK: Double = 0
    /// 遛狗系数 c（校准后；数据不足时是先验 1.1）
    var walkCoefficient: Double
    /// c 的后验标准差
    var walkCoefficientStd: Double
    var isCalibrated: Bool
    /// 参与校准的能量有效日天数
    var calibrationDayCount: Int
}

// MARK: - 分析器

/// 以 MER 为锚的能量结余与个体校准（方案 §7）。每次显示时重算，不存状态
enum WalkEnergyBalanceAnalyzer {

    /// 入口。sessions/marks 只传这只狗的；logs/weightEntries 也是
    static func analyze(
        sessions: [WalkSession],
        restDayMarks: [RestDayMark],
        feedingLogs: [FeedingLogEntry],
        weightEntries: [PetWeightEntry],
        weightFactors: [UUID: Double],
        pet: PetProfile,
        now: Date = Date()
    ) -> WalkEnergyAnalysis {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        // 维持系数：减重期的预设（狗 1.0）是喂食额度不是维持消耗，不超过 1.0 时用物种默认值
        let maintenanceFactor = pet.merFactor > 1.0 ? pet.merFactor : pet.species.defaultMERFactor

        // 遛狗按天分：距离用 WalkActivityAnalyzer 的日聚合（recorded / restDay / unknown 同一套口径）
        let walkDaily = WalkActivityAnalyzer.analyze(
            sessions: sessions,
            restDayMarks: restDayMarks,
            profile: WalkIntensityProfile(pet: pet, now: now),
            now: now
        )
        let distanceByDay = Dictionary(uniqueKeysWithValues: walkDaily.daily.map { ($0.dayKey, $0.distanceM) })
        // 基线 D̄：基线窗口（8–35 天前）已知日的距离中位数
        let baselineDaily = walkDaily.daily.suffix(WalkActivityAnalyzer.recentWindowDays + WalkActivityAnalyzer.baselineWindowDays)
            .prefix(WalkActivityAnalyzer.baselineWindowDays)
        let baselineDistanceKm = (WalkActivityAnalyzer.median(baselineDaily.filter(\.isKnown).map(\.distanceM)) ?? 0) / 1000

        // 摄入按天分；热量未知的克重超过两成的那天摄入算未知
        let logsByDay = Dictionary(grouping: feedingLogs) { $0.dayKey }
        func dayIntake(_ dayKey: String) -> Double? {
            guard let logs = logsByDay[dayKey], !logs.isEmpty else { return nil }
            let unknownGrams = logs.filter { $0.kcalPer100g <= 0.1 }.reduce(0) { $0 + $1.grams }
            let totalGrams = logs.reduce(0) { $0 + $1.grams }
            guard totalGrams <= 0 || unknownGrams / totalGrams <= WalkEnergyBalance.unknownKcalGramShare else { return nil }
            return logs.reduce(0) { $0 + $1.kcal }
        }

        // 有效体重：当天 24 点（或现在，对今天来说）之前读数的加权中位数，没有读数用档案体重
        func dayWeight(_ date: Date) -> Double {
            let asOf = min(date.addingTimeInterval(24 * 3600), now)
            let effective = PetWeightAnalyzer.effectiveWeight(entries: weightEntries, factors: weightFactors, asOf: asOf)
            return effective?.value ?? Swift.max(0.1, pet.weightKg)
        }

        // 校准：先解一遍，剔掉残差超过 2.5σ 的日子再解一遍
        let calibration = calibrate(
            today: today,
            calendar: calendar,
            distanceByDay: distanceByDay,
            baselineDistanceKm: baselineDistanceKm,
            logsByDay: logsByDay,
            weightEntries: weightEntries,
            weightFactors: weightFactors,
            pet: pet,
            maintenanceFactor: maintenanceFactor,
            now: now
        )
        // 未校准时不把高噪声的 k / c 叠加到展示和支出里，严格使用基准系数与先验
        let effectiveK = calibration.isCalibrated ? calibration.k : 0.0
        let effectiveC = calibration.isCalibrated ? calibration.c : WalkEnergyBalance.priorCMean
        let effectiveFactor = maintenanceFactor + effectiveK

        var days: [WalkEnergyDay] = []
        var currentRER: Double = 0
        for offset in stride(from: WalkEnergyBalance.chartDays, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = PetFeedingStore.dayKey(for: day)
            let intake = dayIntake(key)
            let walkKm: Double?
            if let meters = distanceByDay[key], walkDaily.daily.contains(where: { $0.dayKey == key && $0.isKnown }) {
                walkKm = meters / 1000
            } else {
                walkKm = nil
            }
            let weight = dayWeight(day)
            let rer = 70.0 * pow(weight, 0.75)
            currentRER = rer
            // 遛狗不是每天都发生：没有记录的日子按 0 km 计入，不整日作废。
            // 整日作废会让校准样本少掉一大半（一周只遛 5 天 → 校准永远凑不够 14 天）
            let walkKmForEnergy = (distanceByDay[key] ?? 0) / 1000
            let activity = rer * (effectiveFactor - 1.0)
            let walkDelta = effectiveC * weight * (walkKmForEnergy - baselineDistanceKm)
            let spend = rer + activity + walkDelta
            let isValid = intake != nil
            days.append(WalkEnergyDay(
                dayKey: key,
                date: day,
                intakeKcal: intake,
                walkDistanceKm: walkKm,
                weightKg: weight,
                rerKcal: rer,
                activityKcal: activity,
                walkDeltaKcal: walkDelta,
                spendKcal: spend,
                balanceKcal: intake.map { $0 - spend },
                isValid: isValid
            ))
        }

        let recent7 = days.suffix(7)
        let recent7Balance = recent7.compactMap(\.balanceKcal)
        let recent7Total = recent7Balance.isEmpty ? nil : recent7Balance.reduce(0, +)
        let estimatedChange = recent7Total.map { $0 / WalkEnergyBalance.kcalPerKgBodyFat }

        // 实际体重变化：今天 vs 14 天前的有效体重；两侧至少有一侧来自读数才有意义
        let weightNow = dayWeight(today)
        let weightBefore: Double?
        if let before = calendar.date(byAdding: .day, value: -WalkEnergyBalance.chartDays, to: today) {
            let asOf = min(before.addingTimeInterval(24 * 3600), now)
            weightBefore = PetWeightAnalyzer.effectiveWeight(entries: weightEntries, factors: weightFactors, asOf: asOf)?.value
                ?? Swift.max(0.1, pet.weightKg)
        } else {
            weightBefore = nil
        }
        let actualChange: Double? = weightBefore.map { weightNow - $0 }
        var agree: Bool?
        if let estimatedChange, let actualChange {
            // 方向按符号；一侧基本没变（4% 以内）就不说一致不一致
            let estimatedFlat = abs(estimatedChange) < 0.01
            let actualFlat = abs(actualChange) < 0.01
            if estimatedFlat || actualFlat {
                agree = nil
            } else {
                agree = estimatedChange.sign == actualChange.sign
            }
        }

        return WalkEnergyAnalysis(
            days: days,
            baselineDistanceKm: baselineDistanceKm,
            recent7BalanceKcal: recent7Total,
            estimatedWeightChangeKg: estimatedChange,
            actualWeightChangeKg: actualChange,
            directionsAgree: agree,
            maintenanceIntakeKcal: currentRER > 0 ? currentRER * effectiveFactor : nil,
            maintenanceFactor: effectiveFactor,
            baseMaintenanceFactor: maintenanceFactor,
            calibrationK: effectiveK,
            walkCoefficient: effectiveC,
            walkCoefficientStd: calibration.isCalibrated ? calibration.cStd : WalkEnergyBalance.priorCStd,
            isCalibrated: calibration.isCalibrated,
            calibrationDayCount: calibration.dayCount
        )
    }

    // MARK: 个体校准

    struct Calibration {
        var k: Double
        var c: Double
        var kStd: Double
        var cStd: Double
        var dayCount: Int
        var isCalibrated: Bool
    }

    /// 带先验的最小二乘（岭回归向先验收缩）：
    /// y_d = 摄入 − RER_d × f − 7500 × ΔW_d；X_d = [RER_d, W_d × (D_d − D̄)]；噪声 σ = max(40, 12% × 平均摄入)。
    /// ΔW_d 用「这天结束时的有效体重 − 7 天前的有效体重」除以 7；两侧都要有读数才算
    static func calibrate(
        today: Date,
        calendar: Calendar,
        distanceByDay: [String: Double],
        baselineDistanceKm: Double,
        logsByDay: [String: [FeedingLogEntry]],
        weightEntries: [PetWeightEntry],
        weightFactors: [UUID: Double],
        pet: PetProfile,
        maintenanceFactor: Double,
        now: Date
    ) -> Calibration {
        var rows: [(x: (Double, Double), y: Double)] = []
        var intakeSum: Double = 0
        for offset in stride(from: WalkEnergyBalance.calibrationDays, through: 1, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let key = PetFeedingStore.dayKey(for: day)
            guard let logs = logsByDay[key], !logs.isEmpty else { continue }
            let unknownGrams = logs.filter { $0.kcalPer100g <= 0.1 }.reduce(0) { $0 + $1.grams }
            let totalGrams = logs.reduce(0) { $0 + $1.grams }
            guard totalGrams <= 0 || unknownGrams / totalGrams <= WalkEnergyBalance.unknownKcalGramShare else { continue }
            let intake = logs.reduce(0) { $0 + $1.kcal }
            // 没遛狗的日子按 0 km 计入，不跳过
            let meters = distanceByDay[key] ?? 0

            // 有效体重：当天之前至少有一次称重就算这天可用；
            // 7 天前没有读数时按「体重没变」处理（dW = 0），不把整天丢掉
            let endOfToday = min(day.addingTimeInterval(24 * 3600), now)
            guard let weightAtDay = PetWeightAnalyzer.effectiveWeight(entries: weightEntries, factors: weightFactors, asOf: endOfToday),
                  weightAtDay.usesProfileFallback == false else { continue }
            let weekBefore = calendar.date(byAdding: .day, value: -7, to: endOfToday)
            let weightWeekBefore = weekBefore.flatMap {
                PetWeightAnalyzer.effectiveWeight(entries: weightEntries, factors: weightFactors, asOf: $0)
            }
            let deltaPerDay: Double
            if let before = weightWeekBefore, before.usesProfileFallback == false {
                deltaPerDay = (weightAtDay.value - before.value) / 7
            } else {
                deltaPerDay = 0
            }

            let weight = weightAtDay.value
            let rer = 70.0 * pow(weight, 0.75)
            let distanceKm = meters / 1000
            // 残差相对于基准 MER = RER × maintenanceFactor，避免把基准系数重复算进 k
            let y = intake - maintenanceFactor * rer - WalkEnergyBalance.kcalPerKgBodyFat * deltaPerDay
            rows.append((x: (rer, weight * (distanceKm - baselineDistanceKm)), y: y))
            intakeSum += intake
        }
        guard rows.count >= 2 else {
            return Calibration(k: WalkEnergyBalance.priorKMean, c: WalkEnergyBalance.priorCMean, kStd: WalkEnergyBalance.priorKStd, cStd: WalkEnergyBalance.priorCStd, dayCount: rows.count, isCalibrated: false)
        }

        let meanIntake = intakeSum / Double(rows.count)
        let weightNoiseKcalPerDay = WalkEnergyBalance.kcalPerKgBodyFat * WalkEnergyBalance.weightNoiseKg / 7
        let sigma = max(
            WalkEnergyBalance.noiseFloorKcal,
            meanIntake * WalkEnergyBalance.noiseIntakeShare,
            weightNoiseKcalPerDay
        )
        var result = solve(rows: rows, sigma: sigma, pet: pet)
        // 剔掉残差超过 2.5σ 的日子重算一次
        let outliers = rows.filter { row in
            let predicted = result.k * row.x.0 + result.c * row.x.1
            return abs(row.y - predicted) > WalkEnergyBalance.outlierSigmaMultiple * sigma
        }
        if !outliers.isEmpty, rows.count - outliers.count >= 2 {
            let kept = rows.filter { row in
                let predicted = result.k * row.x.0 + result.c * row.x.1
                return abs(row.y - predicted) <= WalkEnergyBalance.outlierSigmaMultiple * sigma
            }
            result = solve(rows: kept, sigma: sigma, pet: pet)
            result.dayCount = kept.count
        } else {
            result.dayCount = rows.count
        }
        result.isCalibrated = result.dayCount >= WalkEnergyBalance.minimumCalibrationDays && result.cStd <= WalkEnergyBalance.calibratedCStdCap
        return result
    }

    /// 2×2 的岭回归：最小化 Σ((y − X·θ)²)/σ² + (k/σk)² + ((c−μc)/σc)²，闭式解
    private static func solve(rows: [(x: (Double, Double), y: Double)], sigma: Double, pet: PetProfile) -> Calibration {
        let precision = 1.0 / (sigma * sigma)
        // 先验的精度（1/方差）
        let kPriorPrecision = 1.0 / (WalkEnergyBalance.priorKStd * WalkEnergyBalance.priorKStd)
        let cPriorPrecision = 1.0 / (WalkEnergyBalance.priorCStd * WalkEnergyBalance.priorCStd)

        var a11 = kPriorPrecision
        var a12 = 0.0
        var a22 = cPriorPrecision
        var b1 = kPriorPrecision * WalkEnergyBalance.priorKMean
        var b2 = cPriorPrecision * WalkEnergyBalance.priorCMean
        for row in rows {
            let (x1, x2) = row.x
            a11 += precision * x1 * x1
            a12 += precision * x1 * x2
            a22 += precision * x2 * x2
            b1 += precision * x1 * row.y
            b2 += precision * x2 * row.y
        }
        let determinant = a11 * a22 - a12 * a12
        guard abs(determinant) > 1e-12 else {
            return Calibration(k: WalkEnergyBalance.priorKMean, c: WalkEnergyBalance.priorCMean, kStd: WalkEnergyBalance.priorKStd, cStd: WalkEnergyBalance.priorCStd, dayCount: rows.count, isCalibrated: false)
        }
        let k = (b1 * a22 - b2 * a12) / determinant
        let c = (b2 * a11 - b1 * a12) / determinant
        // 后验协方差是 A⁻¹，标准差取对角线开方
        let kStd = sqrt(a22 / determinant)
        let cStd = sqrt(a11 / determinant)
        return Calibration(k: k, c: c, kStd: kStd, cStd: cStd, dayCount: rows.count, isCalibrated: false)
    }
}
