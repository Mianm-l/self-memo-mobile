import Foundation

/// 今日遛狗建议：只给参考区间，不设目标、不强制输入。
/// 时长优先：近 14 天有 3 天以上记录时，取每天总时长的中位数 ±10 分钟；否则按体重给默认区间。
/// 距离和热量再按近 14 天平均速度与遛狗系数粗估。
struct WalkRecommendation: Equatable {
    var minMinutes: Int
    var maxMinutes: Int
    var minDistanceM: Double
    var maxDistanceM: Double
    var minKcal: Double
    var maxKcal: Double
    /// 今天已经遛了多少分钟（只统计已结束的记录）
    var walkedTodayMinutes: Int
    /// 时长是否按近 14 天实际记录估算（记录不足 3 天时为 false）
    var usedHistory: Bool
    var basisText: String

    var minutesText: String {
        minMinutes == maxMinutes ? "\(minMinutes) 分钟" : "\(minMinutes)–\(maxMinutes) 分钟"
    }

    var distanceText: String {
        if maxDistanceM >= 1000 {
            let low = String(format: "%.1f", minDistanceM / 1000)
            let high = String(format: "%.1f", maxDistanceM / 1000)
            return low == high ? "\(low) km" : "\(low)–\(high) km"
        }
        let low = Self.roundTo10(minDistanceM)
        let high = Self.roundTo10(maxDistanceM)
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

    private static func roundTo10(_ meters: Double) -> Int {
        Int((meters / 10).rounded()) * 10
    }
}

enum WalkRecommendationAnalyzer {
    /// 时长区间下限与上限（分钟）
    static let minimumMinutes = 15
    static let maximumMinutes = 90
    /// 按历史记录定时长至少需要的天数（近 14 天内）
    static let minimumHistoryDays = 3
    /// 历史区间相对中位数的浮动（分钟）
    static let historyMarginMinutes = 10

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
        // 每公里消耗 = 系数 × 体重；系数过低时兜底，避免距离被放大到离谱
        let perKm = max(0.05, max(0.3, walkCoefficient) * weight)

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        var recentDistance = 0.0
        var recentDuration = 0.0
        var todaySeconds = 0.0
        var dailyMinutes: [Date: Double] = [:]
        for session in sessions {
            guard let endedAt = session.endedAt else { continue }
            let duration = max(0, endedAt.timeIntervalSince(session.startedAt))
            let startedDay = calendar.startOfDay(for: session.startedAt)
            if startedDay == today {
                todaySeconds += duration
                continue
            }
            let daysAgo = calendar.dateComponents([.day], from: startedDay, to: today).day ?? 99
            guard daysAgo >= 1 && daysAgo <= 14, duration > 60 else { continue }
            dailyMinutes[startedDay, default: 0] += duration / 60
            if session.effectiveDistanceM > 0 {
                recentDistance += session.effectiveDistanceM
                recentDuration += duration
            }
        }

        // 时长：近 14 天至少 3 天有记录时按每天总时长的中位数 ±10 分钟，否则按体重给默认区间
        let historyMedian = WalkActivityAnalyzer.median(Array(dailyMinutes.values))
        let usedHistory = dailyMinutes.count >= minimumHistoryDays && historyMedian != nil
        let rawRange: (low: Int, high: Int)
        if usedHistory, let median = historyMedian {
            let low = roundTo5(median - Double(historyMarginMinutes))
            let high = roundTo5(median + Double(historyMarginMinutes))
            rawRange = (low, max(low + 5, high))
        } else {
            rawRange = defaultMinutes(weightKg: weight)
        }
        let minMinutes = min(maximumMinutes, max(minimumMinutes, rawRange.low))
        let maxMinutes = min(maximumMinutes, max(minMinutes, rawRange.high))

        // 距离和热量只按速度与系数粗估；速度默认 0.9 m/s，有近期记录时用实际平均速度，限幅 0.5–2.0 m/s
        let hasSpeedHistory = recentDistance > 0 && recentDuration > 0
        let speed = hasSpeedHistory ? min(2.0, max(0.5, recentDistance / recentDuration)) : 0.9
        let minDistanceM = Double(minMinutes) * 60 * speed
        let maxDistanceM = Double(maxMinutes) * 60 * speed
        let minKcal = minDistanceM / 1000 * perKm
        let maxKcal = maxDistanceM / 1000 * perKm

        let basisText: String
        if usedHistory, let median = historyMedian {
            basisText = "按近 14 天每天实际遛狗时长估算（中位数 \(Int(median.rounded())) 分钟），仅供参考。"
        } else {
            basisText = "按体重 \(String(format: "%.1f", weight)) kg 给默认参考；近 14 天有 3 天以上记录后按实际时长调整。"
        }

        return WalkRecommendation(
            minMinutes: minMinutes,
            maxMinutes: maxMinutes,
            minDistanceM: minDistanceM,
            maxDistanceM: maxDistanceM,
            minKcal: minKcal,
            maxKcal: maxKcal,
            walkedTodayMinutes: Int((todaySeconds / 60).rounded()),
            usedHistory: usedHistory,
            basisText: basisText
        )
    }

    /// 没有足够历史记录时的默认区间：小型犬 20–40 分钟、中型犬 30–60 分钟、大型犬 40–90 分钟
    private static func defaultMinutes(weightKg: Double) -> (low: Int, high: Int) {
        if weightKg < 10 {
            return (20, 40)
        }
        if weightKg <= 25 {
            return (30, 60)
        }
        return (40, 90)
    }

    private static func roundTo5(_ value: Double) -> Int {
        max(0, Int((value / 5).rounded()) * 5)
    }
}
