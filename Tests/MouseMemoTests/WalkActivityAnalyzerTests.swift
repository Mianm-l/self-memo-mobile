import XCTest
@testable import MouseMemo

/// 遛狗分析：日状态、两个窗口的中位数、无记录间隔、摄入比较、提示的优先级。样例全部是虚构的
final class WalkActivityAnalyzerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private var calendar: Calendar { Calendar.current }
    private var petID: UUID { UUID() }

    private func key(daysAgo offset: Int) -> String {
        PetFeedingStore.dayKey(for: calendar.date(byAdding: .day, value: -offset, to: now)!)
    }

    /// 一条记录：距离、来源、中高强度秒数；开始时间放在 daysAgo 那天的 8 点
    private func session(daysAgo offset: Int, distanceM: Double, source: WalkSource = .appleWatch, intensitySeconds: Double = 0, petID: UUID) -> WalkSession {
        let day = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!
        let startedAt = day.addingTimeInterval(8 * 3600)
        let histogram = intensitySeconds > 0 ? [0, 1200, 0, 0, 0, 0, Int(intensitySeconds)] : [0, 1200]
        return WalkSession(
            petID: petID,
            startedAt: startedAt,
            dayKey: PetFeedingStore.dayKey(for: startedAt),
            endedAt: startedAt.addingTimeInterval(1800),
            distanceM: distanceM,
            speedHistogram: histogram,
            // 无路线导入起口径改为「有逐分钟速度数据才算手表/手机记录」：夹具补 30 分钟低速逐分钟值，
            // 不然这类会话被判成非 tracked，trackedSessionCount/中高强度/强度下降全都断不上了
            speedByMinute: Array(repeating: 1.2, count: 30),
            source: source
        )
    }

    private func mark(daysAgo offset: Int, petID: UUID) -> RestDayMark {
        RestDayMark(id: UUID(), petID: petID, dayKey: key(daysAgo: offset), note: "")
    }

    /// 基线窗口（8 到 35 天前）里 knownDays 天各走了 baselineM，近期窗口（1 到 7 天前）里 recentDays 天各走了 recentM，其余不记录
    private func analysis(
        baselineDays: Int = 20, baselineM: Double = 2400,
        recentDays: Int = 6, recentM: Double = 1500,
        baselineIntensity: Double = 0, recentIntensity: Double = 0,
        restRecentDays: Int = 0, petID: UUID
    ) -> WalkAnalysis {
        var sessions: [WalkSession] = []
        for offset in 8..<(8 + baselineDays) {
            sessions.append(session(daysAgo: offset, distanceM: baselineM, intensitySeconds: baselineIntensity, petID: petID))
        }
        for offset in 1..<(1 + recentDays) {
            sessions.append(session(daysAgo: offset, distanceM: recentM, intensitySeconds: recentIntensity, petID: petID))
        }
        let marks = (1 + recentDays..<(1 + recentDays + restRecentDays)).map { mark(daysAgo: $0, petID: petID) }
        return WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: marks, now: now)
    }

    // MARK: 日聚合

    /// 补录记录的距离照常累加，中高强度只算手表和手机的；没遛标记按 0，什么都没有的日子不参与
    func testDailyStat() {
        let day = key(daysAgo: 3)
        let tracked = session(daysAgo: 3, distanceM: 1000, intensitySeconds: 300, petID: petID)
        let manual = WalkSession(petID: petID, startedAt: now.addingTimeInterval(-4 * 86400), dayKey: day, endedAt: now, distanceM: 500, source: .manual)
        let stat = WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [tracked, manual], hasMark: true, now: now)
        XCTAssertEqual(stat.status, .recorded)
        XCTAssertEqual(stat.sessionCount, 2)
        XCTAssertEqual(stat.trackedSessionCount, 1)
        XCTAssertEqual(stat.distanceM, 1500, accuracy: 0.001)
        XCTAssertEqual(stat.moderatePlusSeconds!, 300, accuracy: 0.001)
        XCTAssertEqual(stat.stopShare!, 0, accuracy: 1e-9)
        XCTAssertEqual(stat.peakSpeedMps!, 1.625, accuracy: 1e-9)

        // 手动改过距离的用改过的值
        var edited = manual
        edited.manualDistanceM = 800
        XCTAssertEqual(WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [edited], hasMark: false, now: now).distanceM, 800, accuracy: 0.001)

        let rest = WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [], hasMark: true, now: now)
        XCTAssertEqual(rest.status, .restDay)
        XCTAssertTrue(rest.isKnown)
        XCTAssertEqual(rest.distanceM, 0)
        XCTAssertNil(rest.moderatePlusSeconds)
        XCTAssertEqual(WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [], hasMark: false, now: now).status, .unknown)
    }

    // MARK: 趋势

    /// 基线 20 天 2.4 km、近 7 天 6 天 1.5 km：比值 0.625，提示活动下降
    func testDistanceDecline() {
        let trend = analysis(petID: petID).trend
        XCTAssertEqual(trend.status, .distanceDecline)
        XCTAssertEqual(trend.baselineKnownDays, 20)
        XCTAssertEqual(trend.recentKnownDays, 6)
        XCTAssertEqual(trend.baselineMedianDistanceM!, 2400, accuracy: 0.001)
        XCTAssertEqual(trend.recentMedianDistanceM!, 1500, accuracy: 0.001)
        XCTAssertEqual(trend.distanceRatio!, 0.625, accuracy: 0.001)
        XCTAssertEqual(trend.distanceDeclinePercent!, 37.5, accuracy: 0.001)
    }

    /// 已知日不够就不下结论
    func testInsufficientData() {
        XCTAssertEqual(analysis(baselineDays: 4, petID: petID).trend.status, .insufficientData)
        XCTAssertEqual(analysis(recentDays: 3, petID: petID).trend.status, .insufficientData)
        // 基线本身就走得很少（不足 500 米）的不提示
        XCTAssertEqual(analysis(baselineM: 300, recentM: 100, petID: petID).trend.status, .stable)
        XCTAssertEqual(analysis(baselineM: 2400, recentM: 2000, petID: petID).trend.status, .stable)
    }

    /// 路没少走但快走小跑少了：强度下降；基线中高强度不足 60 秒的不判
    func testIntensityDecline() {
        let trend = analysis(baselineM: 2400, recentM: 2400, baselineIntensity: 300, recentIntensity: 120, petID: petID).trend
        XCTAssertEqual(trend.status, .intensityDecline)
        XCTAssertEqual(trend.intensityRatio!, 0.4, accuracy: 0.001)
        XCTAssertEqual(analysis(baselineM: 2400, recentM: 2400, baselineIntensity: 50, recentIntensity: 10, petID: petID).trend.status, .stable)
    }

    /// 只有补录的日子中高强度是未知的，不算 0
    func testManualOnlyDaysAreUnknownForIntensity() {
        var sessions: [WalkSession] = []
        for offset in 8..<28 {
            sessions.append(session(daysAgo: offset, distanceM: 2400, source: .manual, petID: petID))
        }
        for offset in 1..<7 {
            sessions.append(session(daysAgo: offset, distanceM: 2400, source: .manual, petID: petID))
        }
        let trend = WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: [], now: now).trend
        XCTAssertEqual(trend.status, .stable)
        XCTAssertNil(trend.intensityRatio)
    }

    /// 没遛标记的日子距离按 0 计入中位数
    func testRestDaysCountAsZero() {
        let trend = analysis(baselineDays: 10, baselineM: 2000, recentDays: 3, recentM: 2000, restRecentDays: 4, petID: petID).trend
        XCTAssertEqual(trend.recentKnownDays, 7)
        XCTAssertEqual(trend.recentMedianDistanceM!, 0, accuracy: 0.001)
        XCTAssertEqual(trend.status, .distanceDecline)
    }

    // MARK: 无记录间隔

    func testNoRecordGap() {
        // 平时天天记：昨天往前连续 5 天没记录
        var sessions = (6..<40).map { session(daysAgo: $0, distanceM: 2000, petID: petID) }
        XCTAssertEqual(WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: [], now: now).noRecordGapDays, 5)
        // 平时只记得零零散散（前 28 天里只有 10 天）：不提示
        sessions = (6..<40).filter { $0 % 3 == 0 }.map { session(daysAgo: $0, distanceM: 2000, petID: petID) }
        XCTAssertNil(WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: [], now: now).noRecordGapDays)
        // 间隔只有 2 天：不提示
        sessions = (3..<40).map { session(daysAgo: $0, distanceM: 2000, petID: petID) }
        XCTAssertNil(WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: [], now: now).noRecordGapDays)
        // 有「没遛」标记的日子不打断间隔，但间隔要从它之后开始数：这里只剩 3 天
        sessions = (6..<40).map { session(daysAgo: $0, distanceM: 2000, petID: petID) }
        let marks = [mark(daysAgo: 5, petID: petID), mark(daysAgo: 4, petID: petID)]
        XCTAssertEqual(WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: marks, now: now).noRecordGapDays, 3)
    }

    // MARK: 摄入

    private func log(daysAgo offset: Int, kcal: Double, petID: UUID) -> FeedingLogEntry {
        FeedingLogEntry(
            id: UUID(), petID: petID, dayKey: key(daysAgo: offset), mealSlot: .breakfast, foodID: UUID(), foodName: "样例粮",
            mode: .single, category: .dry, kcalPer100g: 300, proteinPct: 25, fatPct: 10, carbPct: 40,
            grams: kcal / 3, note: "", createdAt: now
        )
    }

    func testIntakeComparison() {
        var logs: [FeedingLogEntry] = []
        for offset in 1...5 { logs.append(log(daysAgo: offset, kcal: 500, petID: petID)) }
        for offset in 8...20 { logs.append(log(daysAgo: offset, kcal: 600, petID: petID)) }
        let comparison = WalkActivityAnalyzer.intakeComparison(feedingLogs: logs, now: now)
        XCTAssertEqual(comparison?.recentAverageKcal ?? 0, 500, accuracy: 0.001)
        XCTAssertEqual(comparison?.baselineAverageKcal ?? 0, 600, accuracy: 0.001)
        XCTAssertEqual(comparison?.ratio ?? 0, 0.8333, accuracy: 0.001)
        // 近期只有 3 天有进食记录：不下结论
        XCTAssertNil(WalkActivityAnalyzer.intakeComparison(feedingLogs: Array(logs.dropFirst(2)), now: now))
    }

    // MARK: 提示

    func testInsightPriority() {
        let decline = analysis(petID: petID)
        var logs: [FeedingLogEntry] = []
        for offset in 1...5 { logs.append(log(daysAgo: offset, kcal: 420, petID: petID)) }     // 基线的七成
        for offset in 8...20 { logs.append(log(daysAgo: offset, kcal: 600, petID: petID)) }
        let lowIntake = WalkActivityAnalyzer.intakeComparison(feedingLogs: logs, now: now)
        let kinds = WalkActivityAnalyzer.insights(walk: decline, intake: lowIntake, weightTrend: nil, medications: [], now: now).map(\.kind)
        // 同时减少排在活动下降前面
        XCTAssertEqual(kinds, [.bothDecline, .activityDecline])

        let steady = WalkIntakeComparison(recentAverageKcal: 600, baselineAverageKcal: 600, ratio: 1)
        let steadyKinds = WalkActivityAnalyzer.insights(walk: decline, intake: steady, weightTrend: nil, medications: [], now: now).map(\.kind)
        XCTAssertEqual(steadyKinds, [.intakeSteady, .activityDecline])

        let losing = WeightTrend(direction: .losing, currentKg: 9.5, previousKg: 10, changePct: -5)
        let stableWalk = analysis(recentM: 2400, petID: petID)
        let stableKinds = WalkActivityAnalyzer.insights(walk: stableWalk, intake: nil, weightTrend: losing, medications: [], now: now).map(\.kind)
        XCTAssertEqual(stableKinds, [.weightLoss])
        // 活动数据不足时不说「活动量没变」
        XCTAssertTrue(WalkActivityAnalyzer.insights(walk: analysis(baselineDays: 2, petID: petID), intake: nil, weightTrend: losing, medications: [], now: now).isEmpty)
    }

    /// 活动下降的提示后面带一句同期新增的药；没有的不带
    func testMedicationSuffix() {
        let decline = analysis(petID: petID)
        let medications = [
            WalkMedicationPeriod(name: "样例药甲", startedAt: now.addingTimeInterval(-3 * 86400), endedAt: nil),
            WalkMedicationPeriod(name: "样例药乙", startedAt: now.addingTimeInterval(-40 * 86400), endedAt: nil),
        ]
        let insights = WalkActivityAnalyzer.insights(walk: decline, intake: nil, weightTrend: nil, medications: medications, now: now)
        let activity = insights.first { $0.kind == .activityDecline }
        XCTAssertTrue(activity?.body.hasSuffix("同期新增用药：样例药甲。") == true, activity?.body ?? "")
        let plain = WalkActivityAnalyzer.insights(walk: decline, intake: nil, weightTrend: nil, medications: [], now: now)
        XCTAssertTrue(plain.first { $0.kind == .activityDecline }?.body.hasSuffix("讨论。") == true)

        let context = WalkActivityAnalyzer.medicationContext(medications, now: now)
        XCTAssertEqual(context.started.map(\.name), ["样例药甲"])
        XCTAssertEqual(context.ongoing, ["样例药甲", "样例药乙"])
        XCTAssertTrue(context.stopped.isEmpty)
    }

    /// 没有记录的日子够多、平时记得又规律，才有「已经 N 天没有记录」
    func testNoRecordGapInsight() {
        var sessions: [WalkSession] = []
        for offset in 6..<40 {
            sessions.append(session(daysAgo: offset, distanceM: 2000, petID: petID))
        }
        let walk = WalkActivityAnalyzer.analyze(sessions: sessions, restDayMarks: [], now: now)
        let insights = WalkActivityAnalyzer.insights(walk: walk, intake: nil, weightTrend: nil, medications: [], now: now)
        XCTAssertEqual(insights.last?.kind, .noRecordGap)
        XCTAssertEqual(insights.last?.title, "已经 5 天没有遛狗记录")
    }

    func testTextHelpers() {
        XCTAssertEqual(WalkActivityAnalyzer.distanceText(2400), "2.4 km")
        XCTAssertEqual(WalkActivityAnalyzer.distanceText(850), "850 米")
        XCTAssertEqual(WalkActivityAnalyzer.percentText(37.5), "38%")
        XCTAssertEqual(WalkActivityAnalyzer.percentText(nil), "—")
        XCTAssertEqual(WalkActivityAnalyzer.median([3, 1, 2]), 2)
        XCTAssertEqual(WalkActivityAnalyzer.median([4, 1, 3, 2]), 2.5)
        XCTAssertNil(WalkActivityAnalyzer.median([]))
    }

    /// 排便日统计：按硬 / 软 / 稀 / 未标 汇总当天所有记录
    func testDailyStatPoopBreakdown() {
        let day = key(daysAgo: 1)
        let morning = WalkSession(
            petID: petID,
            startedAt: now.addingTimeInterval(-86400),
            dayKey: day,
            endedAt: now.addingTimeInterval(-86400 + 1800),
            distanceM: 1200,
            source: .manual,
            events: [
                WalkEvent(kind: .pee, timestamp: now.addingTimeInterval(-86400 + 60)),
                WalkEvent(kind: .poop, timestamp: now.addingTimeInterval(-86400 + 120), consistency: .hard),
                WalkEvent(kind: .poop, timestamp: now.addingTimeInterval(-86400 + 300), consistency: .soft),
            ]
        )
        let evening = WalkSession(
            petID: petID,
            startedAt: now.addingTimeInterval(-86400 + 36000),
            dayKey: day,
            endedAt: now.addingTimeInterval(-86400 + 37200),
            distanceM: 800,
            source: .tracked,
            events: [
                WalkEvent(kind: .poop, timestamp: now.addingTimeInterval(-86400 + 36100), consistency: .watery),
                WalkEvent(kind: .poop, timestamp: now.addingTimeInterval(-86400 + 36300), consistency: .soft),
                WalkEvent(kind: .poop, timestamp: now.addingTimeInterval(-86400 + 36500)),
            ]
        )

        let stat = WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [morning, evening], hasMark: false, now: now)
        XCTAssertEqual(stat.poopCount, 5)
        XCTAssertEqual(stat.poopHardCount, 1)
        XCTAssertEqual(stat.poopSoftCount, 2)
        XCTAssertEqual(stat.poopWateryCount, 1)
        XCTAssertEqual(stat.poopUnmarkedCount, 1)

        // 空记录日所有排便计数均为 0
        let empty = WalkActivityAnalyzer.dailyStat(dayKey: day, sessions: [], hasMark: false, now: now)
        XCTAssertEqual(empty.poopCount, 0)
        XCTAssertEqual(empty.poopHardCount, 0)
        XCTAssertEqual(empty.poopSoftCount, 0)
        XCTAssertEqual(empty.poopWateryCount, 0)
        XCTAssertEqual(empty.poopUnmarkedCount, 0)
    }
}
