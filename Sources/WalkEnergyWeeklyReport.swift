import Foundation

/// 近 7 天能量结余周报（不含今天）：结余、体重变化、遛狗概览与环比。
/// 纯计算，不存状态；每次展示时由 `WalkEnergyWeeklyReportAnalyzer.build` 现算
struct WalkEnergyWeeklyReport: Equatable {
    struct Day: Identifiable, Equatable {
        var dayKey: String
        var date: Date
        var intakeKcal: Double?
        var rerKcal: Double = 0
        var activityKcal: Double = 0
        var walkDeltaKcal: Double = 0
        var spendKcal: Double
        var balanceKcal: Double?
        var walkDistanceKm: Double?
        var isValid: Bool

        var id: String { dayKey }
    }

    var petName: String
    var generatedAt: Date
    var periodStart: Date
    var periodEnd: Date
    /// 近 7 天（不含今天），按日期升序
    var days: [Day]
    /// 摄入已知的天数（没遛狗的日子也算）
    var validDayCount: Int
    /// 有结余的天数对应的摄入合计
    var totalIntakeKcal: Double?
    /// 有结余的天数对应的消耗合计
    var totalSpendKcal: Double?
    /// 有结余的天数对应的静息 RER 合计
    var totalRERKcal: Double? = nil
    /// 有结余的天数对应的日常活动消耗合计（含室内低活动与基线遛狗）
    var totalActivityKcal: Double? = nil
    /// 有结余的天数对应的遛狗偏离基线消耗合计
    var totalWalkDeltaKcal: Double? = nil
    /// 近 7 天累计结余
    var totalBalanceKcal: Double?
    /// 按结余折算的体重变化（kg）
    var estimatedWeightChangeKg: Double?
    /// 实际有效体重变化（kg）
    var actualWeightChangeKg: Double?
    /// 两个变化方向是否一致；任一侧算不出来时为 nil
    var directionsAgree: Bool?
    var maintenanceIntakeKcal: Double?
    /// 有效维持系数（已校准为 f + k；未校准为基准系数 f）
    var maintenanceFactor: Double
    /// 基准维持系数 f
    var baseMaintenanceFactor: Double = 1.0
    /// 校准修正 k（未校准时为 0）
    var calibrationK: Double = 0

    // 近 7 天遛狗概览
    var walkCount: Int
    var walkDistanceM: Double
    var walkDurationSeconds: TimeInterval
    // 前 7 天遛狗概览（环比用）
    var previousWalkCount: Int
    var previousWalkDistanceM: Double
    var previousWalkDurationSeconds: TimeInterval
    /// 遛狗距离环比变化比例；上期为 0 时 nil
    var walkDistanceChangeRatio: Double?
    /// 近 7 天遛狗粗估消耗区间
    var walkKcalLow: Double?
    var walkKcalHigh: Double?

    var isCalibrated: Bool
    var walkCoefficient: Double
    var walkCoefficientStd: Double

    /// 一句话结论
    var summarySentence: String {
        guard let total = totalBalanceKcal else {
            return "近 7 天还没有可用的摄入记录，先记几天进食再来看看。"
        }
        var sentence: String
        if total > 20 {
            sentence = "近 7 天累计结余 \(Self.signedKcal(total))"
            if let estimated = estimatedWeightChangeKg {
                sentence += "，按 \(Int(WalkEnergyBalance.kcalPerKgBodyFat)) kcal/kg 折算约增重 \(String(format: "%.2f", abs(estimated))) kg"
            }
            sentence += "。"
        } else if total < -20 {
            sentence = "近 7 天累计缺口 \(Int(abs(total).rounded())) kcal"
            if let estimated = estimatedWeightChangeKg {
                sentence += "，按 \(Int(WalkEnergyBalance.kcalPerKgBodyFat)) kcal/kg 折算约减重 \(String(format: "%.2f", abs(estimated))) kg"
            }
            sentence += "。"
        } else {
            sentence = "近 7 天摄入与消耗基本持平（\(Self.signedKcal(total))）。"
        }
        if validDayCount < 4 {
            sentence += "只有 \(validDayCount) 天数据完整，结论仅供参考。"
        }
        if let agree = directionsAgree {
            sentence += agree ? "与实测体重方向一致。" : "与实测体重方向不一致，注意核对记录。"
        }
        return sentence
    }

    static func signedKcal(_ value: Double) -> String {
        String(format: "%+.0f kcal", value)
    }
}

enum WalkEnergyWeeklyReportAnalyzer {
    /// 入口。sessions / restDayMarks / feedingLogs / weightEntries 只传这只宠物的
    static func build(
        pet: PetProfile,
        sessions: [WalkSession],
        restDayMarks: [RestDayMark],
        feedingLogs: [FeedingLogEntry],
        weightEntries: [PetWeightEntry],
        weightFactors: [UUID: Double],
        now: Date = Date()
    ) -> WalkEnergyWeeklyReport {
        let analysis = WalkEnergyBalanceAnalyzer.analyze(
            sessions: sessions,
            restDayMarks: restDayMarks,
            feedingLogs: feedingLogs,
            weightEntries: weightEntries,
            weightFactors: weightFactors,
            pet: pet,
            now: now
        )
        let allDays = analysis.days
        let recent = Array(allDays.suffix(7))
        let previous = allDays.count > 7 ? Array(allDays.prefix(allDays.count - 7)) : []

        let days = recent.map { day in
            WalkEnergyWeeklyReport.Day(
                dayKey: day.dayKey,
                date: day.date,
                intakeKcal: day.intakeKcal,
                rerKcal: day.rerKcal,
                activityKcal: day.activityKcal,
                walkDeltaKcal: day.walkDeltaKcal,
                spendKcal: day.spendKcal,
                balanceKcal: day.balanceKcal,
                walkDistanceKm: day.walkDistanceKm,
                isValid: day.isValid
            )
        }

        let withBalance = recent.filter { $0.balanceKcal != nil }
        let totalIntake: Double? = withBalance.isEmpty ? nil : withBalance.reduce(0) { $0 + ($1.intakeKcal ?? 0) }
        let totalRER: Double? = withBalance.isEmpty ? nil : withBalance.reduce(0) { $0 + $1.rerKcal }
        let totalActivity: Double? = withBalance.isEmpty ? nil : withBalance.reduce(0) { $0 + $1.activityKcal }
        let totalWalkDelta: Double? = withBalance.isEmpty ? nil : withBalance.reduce(0) { $0 + $1.walkDeltaKcal }
        let totalSpend: Double? = withBalance.isEmpty ? nil : withBalance.reduce(0) { $0 + $1.spendKcal }

        let recentKeys = Set(recent.map(\.dayKey))
        let previousKeys = Set(previous.map(\.dayKey))
        let currentWalk = walkSummary(sessions: sessions, dayKeys: recentKeys, now: now)
        let previousWalk = walkSummary(sessions: sessions, dayKeys: previousKeys, now: now)

        let weightKg = recent.last?.weightKg ?? max(0.1, pet.weightKg)
        let factors = WalkEnergyBalance.displayFactors(analysis)
        let kcalRange = WalkEnergyBalance.walkKcalRange(
            distanceM: currentWalk.distanceM,
            weightKg: weightKg,
            coefficient: factors.coefficient,
            coefficientStd: factors.coefficientStd
        )
        let changeRatio: Double? = previousWalk.distanceM > 0
            ? (currentWalk.distanceM - previousWalk.distanceM) / previousWalk.distanceM
            : nil

        return WalkEnergyWeeklyReport(
            petName: pet.name,
            generatedAt: now,
            periodStart: recent.first?.date ?? now,
            periodEnd: recent.last?.date ?? now,
            days: days,
            validDayCount: recent.filter(\.isValid).count,
            totalIntakeKcal: totalIntake,
            totalSpendKcal: totalSpend,
            totalRERKcal: totalRER,
            totalActivityKcal: totalActivity,
            totalWalkDeltaKcal: totalWalkDelta,
            totalBalanceKcal: analysis.recent7BalanceKcal,
            estimatedWeightChangeKg: analysis.estimatedWeightChangeKg,
            actualWeightChangeKg: analysis.actualWeightChangeKg,
            directionsAgree: analysis.directionsAgree,
            maintenanceIntakeKcal: analysis.maintenanceIntakeKcal,
            maintenanceFactor: analysis.maintenanceFactor,
            baseMaintenanceFactor: analysis.baseMaintenanceFactor,
            calibrationK: analysis.calibrationK,
            walkCount: currentWalk.count,
            walkDistanceM: currentWalk.distanceM,
            walkDurationSeconds: currentWalk.duration,
            previousWalkCount: previousWalk.count,
            previousWalkDistanceM: previousWalk.distanceM,
            previousWalkDurationSeconds: previousWalk.duration,
            walkDistanceChangeRatio: changeRatio,
            walkKcalLow: kcalRange?.lowerBound,
            walkKcalHigh: kcalRange?.upperBound,
            isCalibrated: analysis.isCalibrated,
            walkCoefficient: analysis.walkCoefficient,
            walkCoefficientStd: analysis.walkCoefficientStd
        )
    }

    private static func walkSummary(
        sessions: [WalkSession],
        dayKeys: Set<String>,
        now: Date
    ) -> (count: Int, distanceM: Double, duration: TimeInterval) {
        var count = 0
        var distance = 0.0
        var duration = 0.0
        for session in sessions where dayKeys.contains(session.dayKey) && session.endedAt != nil {
            count += 1
            distance += session.effectiveDistanceM
            duration += session.durationSeconds(now: now)
        }
        return (count, distance, duration)
    }
}
