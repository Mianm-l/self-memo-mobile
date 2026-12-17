import Foundation

/// 今日遛狗建议：只给参考区间，不设目标、不强制输入。
/// 以 RER × 维持系数估算每日消耗，取其中 10%–20% 作为遛狗运动消耗，再按遛狗系数和近 14 天速度换算成时长与距离
struct WalkRecommendation: Equatable {
    var minMinutes: Int
    var maxMinutes: Int
    var minDistanceM: Double
    var maxDistanceM: Double
    var minKcal: Double
    var maxKcal: Double
    /// 今天已经遛了多少分钟（只统计已结束的记录）
    var walkedTodayMinutes: Int
    /// 每日消耗估算（kcal）
    var dailySpendKcal: Double
    /// 是否用了近 14 天遛狗记录来估速度
    var usedHistory: Bool
    var basisText: String

    var minutesText: String {
        minMinutes == maxMinutes ? "\(minMinutes) 分钟" : "\(minMinutes)–\(maxMinutes) 分钟"
    }

    var distanceText: String {
        let low = Self.distanceComponent(minDistanceM)
        let high = Self.distanceComponent(maxDistanceM)
        if minDistanceM >= 1000 || maxDistanceM >= 1000 {
            return low == high ? "\(low) km" : "\(low)–\(high) km"
        }
        return low == high ? "\(low) 米" : "\(low)–\(high) 米"
    }

    var kcalText: String {
        let low = Int(minKcal.rounded())
        let high = Int(maxKcal.rounded())
        return low == high ? "\(low) kcal" : "\(low)–\(high) kcal"
    }

    var headline: String {
        "建议今天遛 \(minutesText) · 约 \(distanceText) · ≈ \(kcalText)"
    }

    /// 今天已遛部分与建议区间的关系；还没遛时为 nil
    var progressText: String? {
        guard walkedTodayMinutes > 0 else { return nil }
        if walkedTodayMinutes >= maxMinutes {
            return "今天已遛 \(walkedTodayMinutes) 分钟，达到建议区间。"
        }
        if walkedTodayMinutes >= minMinutes {
            return "今天已遛 \(walkedTodayMinutes) 分钟，在建议区间内。"
        }
        return "今天已遛 \(walkedTodayMinutes) 分钟，距建议下限还差约 \(minMinutes - walkedTodayMinutes) 分钟。"
    }

    private static func distanceComponent(_ meters: Double) -> String {
        if meters >= 1000 {
            return String(format: "%.1f", meters / 1000)
        }
        return "\(Int((meters / 10).rounded()) * 10)"
    }
}

enum WalkRecommendationAnalyzer {
    /// 只对狗给建议；猫或其他物种返回 nil
    static func recommend(
        pet: PetProfile,
        effectiveWeightKg: Double?,
        walkCoefficient: Double,
        walkCoefficientStd: Double,
        sessions: [WalkSession],
        now: Date = Date()
    ) -> WalkRecommendation? {
        guard pet.species == .dog else { return nil }
        let weight = max(0.1, effectiveWeightKg ?? pet.weightKg)
        let rer = 70.0 * pow(weight, 0.75)
        let maintenanceFactor = pet.merFactor > 1.0 ? pet.merFactor : pet.species.defaultMERFactor
        let dailySpend = rer * maintenanceFactor
        let lowKcal = dailySpend * 0.10
        let highKcal = dailySpend * 0.20
        // 每公里消耗 = 系数 × 体重；系数过低时兜底，避免距离被放大到离谱
        let perKm = max(0.05, max(0.3, walkCoefficient) * weight)
        let lowDistanceM = lowKcal / perKm * 1000
        let highDistanceM = highKcal / perKm * 1000

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var recentDistance = 0.0
        var recentDuration = 0.0
        var todaySeconds = 0.0
        for session in sessions {
            guard let endedAt = session.endedAt else { continue }
            let duration = max(0, endedAt.timeIntervalSince(session.startedAt))
            if calendar.isDate(session.startedAt, inSameDayAs: today) {
                todaySeconds += duration
            }
            let startedDay = calendar.startOfDay(for: session.startedAt)
            let daysAgo = calendar.dateComponents([.day], from: startedDay, to: today).day ?? 99
            if daysAgo >= 1 && daysAgo <= 14 && duration > 60 && session.effectiveDistanceM > 0 {
                recentDistance += session.effectiveDistanceM
                recentDuration += duration
            }
        }
        let hasHistory = recentDistance > 0 && recentDuration > 0
        // 默认按 0.9 m/s（约 54 米/分钟）；有近期记录时用实际平均速度，限幅 0.5–2.0 m/s
        let speed = hasHistory ? min(2.0, max(0.5, recentDistance / recentDuration)) : 0.9
        let rawMinMinutes = lowDistanceM / (speed * 60)
        let rawMaxMinutes = highDistanceM / (speed * 60)
        let minMinutes = min(180, max(10, roundTo5(rawMinMinutes)))
        let maxMinutes = min(240, max(minMinutes + 5, roundTo5(rawMaxMinutes)))

        let basisText: String
        if hasHistory {
            basisText = "按体重 \(String(format: "%.1f", weight)) kg、每日消耗约 \(Int(dailySpend.rounded())) kcal 和近 14 天遛狗速度估算，仅供参考。"
        } else {
            basisText = "按体重 \(String(format: "%.1f", weight)) kg、每日消耗约 \(Int(dailySpend.rounded())) kcal 估算；多记几次遛狗后会更贴合。"
        }

        return WalkRecommendation(
            minMinutes: minMinutes,
            maxMinutes: maxMinutes,
            minDistanceM: lowDistanceM,
            maxDistanceM: highDistanceM,
            minKcal: lowKcal,
            maxKcal: highKcal,
            walkedTodayMinutes: Int((todaySeconds / 60).rounded()),
            dailySpendKcal: dailySpend,
            usedHistory: hasHistory,
            basisText: basisText
        )
    }

    private static func roundTo5(_ value: Double) -> Int {
        max(0, Int((value / 5).rounded()) * 5)
    }
}
