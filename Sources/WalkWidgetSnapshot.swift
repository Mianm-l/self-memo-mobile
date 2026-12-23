import Foundation

/// 遛狗小组件状态
enum WalkWidgetStatus: String, Equatable {
    /// 今天有记录且已结束
    case done
    /// 正在记录中（endedAt == nil）
    case tracking
    /// 今天标记了「没遛」
    case rest
    /// 今天既没有记录也没有标记
    case notWalked
}

/// 遛狗小组件展示快照：只依赖数组输入，便于单测，主 App 与小组件共用
struct WalkWidgetSnapshot: Equatable {
    let status: WalkWidgetStatus
    /// 今日总距离（含进行中记录）
    let todayDistanceM: Double
    /// 今日总时长（含进行中记录，按 now 计算）
    let todayDurationS: TimeInterval
    /// 今日中高强度时长（按宠物档案口径）
    let todayModeratePlusS: TimeInterval
    /// 今日已结束的记录条数
    let todaySessionCount: Int
    /// 今日最后一次结束的时间
    let lastWalkEnd: Date?
    /// 近 7 天（不含今天）日均距离，按 7 天平均（没记录的天算 0）
    let weekAverageDistanceM: Double

    /// 相对近 7 天日均的完成度，用于进度环（无历史且今天没遛时为 0）
    var progressAgainstWeekAverage: Double {
        if weekAverageDistanceM > 1 {
            return min(1.0, max(0.0, todayDistanceM / weekAverageDistanceM))
        }
        return status == .done || status == .tracking ? 1.0 : 0.0
    }

    /// 距离文本：不足 1 公里按米，否则保留一位小数公里
    static func distanceText(_ meters: Double) -> String {
        guard meters.isFinite, meters > 0 else { return "0 米" }
        if meters >= 1000 {
            return String(format: "%.1f km", meters / 1000)
        }
        return "\(Int(meters.rounded())) 米"
    }

    /// 时长文本：不足 1 小时按分钟，否则「x 小时 y 分」
    static func durationText(_ seconds: TimeInterval) -> String {
        let totalMinutes = Int(max(0, seconds) / 60)
        if totalMinutes >= 60 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分" : "\(hours) 小时"
        }
        if totalMinutes <= 0 {
            return seconds > 0 ? "不足 1 分钟" : "0 分钟"
        }
        return "\(totalMinutes) 分钟"
    }

    /// 状态主文案
    func headlineText(petName: String) -> String {
        switch status {
        case .tracking: return "正在遛狗"
        case .done: return "今天已遛"
        case .rest: return "今天休息"
        case .notWalked: return "今天还没遛"
        }
    }
}

enum WalkWidgetSnapshotBuilder {
    /// 汇总某只宠物的小组件快照
    static func make(
        petID: UUID,
        now: Date = Date(),
        sessions: [WalkSession],
        restDayMarks: [RestDayMark],
        profile: WalkIntensityProfile = .standard
    ) -> WalkWidgetSnapshot {
        let calendar = Calendar.current
        let todayKey = PetFeedingStore.dayKey(for: now)
        let petSessions = sessions.filter { $0.petID == petID }

        let todaySessions = petSessions.filter { $0.dayKey == todayKey }
        let completed = todaySessions.filter { $0.endedAt != nil }
        let tracking = todaySessions.filter { $0.endedAt == nil }

        let todayDistance = todaySessions.reduce(0.0) { $0 + max(0, $1.effectiveDistanceM) }
        let todayDuration = todaySessions.reduce(0.0) { $0 + $1.durationSeconds(now: now) }
        let todayModerate = todaySessions.reduce(0.0) { $0 + $1.moderatePlusSeconds(profile: profile) }
        let lastEnd = completed.compactMap(\.endedAt).max()

        let isRest = restDayMarks.contains { $0.petID == petID && $0.dayKey == todayKey }
        let status: WalkWidgetStatus
        if !tracking.isEmpty {
            status = .tracking
        } else if !completed.isEmpty {
            status = .done
        } else if isRest {
            status = .rest
        } else {
            status = .notWalked
        }

        // 近 7 天（不含今天）日均：按 7 天平均，没记录的天算 0
        var previousKeys: Set<String> = []
        for offset in 1...7 {
            if let date = calendar.date(byAdding: .day, value: -offset, to: now) {
                previousKeys.insert(PetFeedingStore.dayKey(for: date))
            }
        }
        let previousTotal = petSessions
            .filter { $0.endedAt != nil && previousKeys.contains($0.dayKey) }
            .reduce(0.0) { $0 + max(0, $1.effectiveDistanceM) }
        let weekAverage = previousTotal / 7.0

        return WalkWidgetSnapshot(
            status: status,
            todayDistanceM: todayDistance,
            todayDurationS: todayDuration,
            todayModeratePlusS: todayModerate,
            todaySessionCount: completed.count,
            lastWalkEnd: lastEnd,
            weekAverageDistanceM: weekAverage
        )
    }
}
