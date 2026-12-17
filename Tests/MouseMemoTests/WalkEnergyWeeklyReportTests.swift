import XCTest
@testable import MouseMemo

/// 能量结余周报：近 7 天聚合、遛狗环比与数据不足时的降级。样例全部是虚构的
final class WalkEnergyWeeklyReportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)
    private var calendar: Calendar { Calendar.current }
    private lazy var pet = PetProfile(
        id: UUID(), name: "样例犬", species: .dog, weightKg: 10, merFactor: 1.6, dailyTargetKcal: 630
    )

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: now))!
    }

    private func session(daysAgo offset: Int, distanceM: Double) -> WalkSession {
        let startedAt = day(offset).addingTimeInterval(8 * 3600)
        return WalkSession(
            petID: pet.id,
            startedAt: startedAt,
            dayKey: PetFeedingStore.dayKey(for: startedAt),
            endedAt: startedAt.addingTimeInterval(1800),
            distanceM: distanceM,
            source: .manual
        )
    }

    private func log(daysAgo offset: Int, grams: Double = 180) -> FeedingLogEntry {
        FeedingLogEntry(
            id: UUID(), petID: pet.id, dayKey: PetFeedingStore.dayKey(for: day(offset)), mealSlot: .breakfast,
            foodID: UUID(), foodName: "样例粮", mode: .single, category: .dry,
            kcalPer100g: 350, proteinPct: 25, fatPct: 10, carbPct: 40,
            grams: grams, note: "", createdAt: now
        )
    }

    func testRecentWeekAggregatesWalksAndBalance() {
        var sessions: [WalkSession] = []
        for offset in 1...7 { sessions.append(session(daysAgo: offset, distanceM: 2000)) }
        for offset in 8...14 { sessions.append(session(daysAgo: offset, distanceM: 1000)) }
        let logs = (1...7).map { log(daysAgo: $0) }

        let report = WalkEnergyWeeklyReportAnalyzer.build(
            pet: pet,
            sessions: sessions,
            restDayMarks: [],
            feedingLogs: logs,
            weightEntries: [],
            weightFactors: [:],
            now: now
        )

        XCTAssertEqual(report.days.count, 7)
        XCTAssertEqual(report.validDayCount, 7)
        XCTAssertEqual(report.walkCount, 7)
        XCTAssertEqual(report.walkDistanceM, 14000, accuracy: 0.01)
        XCTAssertEqual(report.previousWalkCount, 7)
        XCTAssertEqual(report.previousWalkDistanceM, 7000, accuracy: 0.01)
        XCTAssertEqual(report.walkDistanceChangeRatio ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(report.totalIntakeKcal ?? 0, 7 * 630, accuracy: 0.01)
        XCTAssertNotNil(report.totalBalanceKcal)
        XCTAssertNotNil(report.totalSpendKcal)
        XCTAssertFalse(report.summarySentence.isEmpty)
    }

    func testMissingIntakeDegradesGracefully() {
        let report = WalkEnergyWeeklyReportAnalyzer.build(
            pet: pet,
            sessions: [session(daysAgo: 1, distanceM: 2000)],
            restDayMarks: [],
            feedingLogs: [],
            weightEntries: [],
            weightFactors: [:],
            now: now
        )

        XCTAssertEqual(report.days.count, 7)
        XCTAssertEqual(report.validDayCount, 0)
        XCTAssertNil(report.totalBalanceKcal)
        XCTAssertNil(report.totalIntakeKcal)
        XCTAssertEqual(report.walkCount, 1)
        XCTAssertEqual(report.walkDistanceM, 2000, accuracy: 0.01)
        XCTAssertTrue(report.summarySentence.contains("还没有可用的摄入记录"))
    }
}
