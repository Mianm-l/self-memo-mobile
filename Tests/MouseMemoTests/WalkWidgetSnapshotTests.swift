import XCTest
@testable import MouseMemo

/// 遛狗小组件快照：今日汇总、进行中、休息标记、近 7 天日均与文本格式
final class WalkWidgetSnapshotTests: XCTestCase {

    private let petID = UUID()
    private let otherPetID = UUID()

    private func date(daysAgo: Int = 0, hour: Int = 10, minute: Int = 0) -> Date {
        let calendar = Calendar.current
        let base = calendar.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
    }

    private func session(
        petID: UUID? = nil,
        daysAgo: Int = 0,
        startMinute: Int = 0,
        durationSeconds: TimeInterval = 600,
        distanceM: Double = 800,
        ended: Bool = true,
        histogram: [Int] = []
    ) -> WalkSession {
        let start = date(daysAgo: daysAgo, hour: 10, minute: startMinute)
        return WalkSession(
            petID: petID ?? self.petID,
            startedAt: start,
            dayKey: PetFeedingStore.dayKey(for: start),
            endedAt: ended ? start.addingTimeInterval(durationSeconds) : nil,
            distanceM: distanceM,
            source: .tracked,
            speedHistogram: histogram
        )
    }

    func testNoSessions() {
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: [], restDayMarks: [])
        XCTAssertEqual(snapshot.status, .notWalked)
        XCTAssertEqual(snapshot.todayDistanceM, 0, accuracy: 0.001)
        XCTAssertEqual(snapshot.todayDurationS, 0, accuracy: 0.001)
        XCTAssertEqual(snapshot.todaySessionCount, 0)
        XCTAssertNil(snapshot.lastWalkEnd)
        XCTAssertEqual(snapshot.weekAverageDistanceM, 0, accuracy: 0.001)
        XCTAssertEqual(snapshot.progressAgainstWeekAverage, 0, accuracy: 0.001)
    }

    func testCompletedSessionsToday() {
        var histogram = [Int](repeating: 0, count: 20)
        histogram[6] = 60 // 1.5 m/s 恰好达到标准口径中高强度阈值
        histogram[8] = 30
        let sessions = [
            session(startMinute: 0, durationSeconds: 600, distanceM: 800, histogram: histogram),
            session(startMinute: 30, durationSeconds: 300, distanceM: 250, histogram: histogram)
        ]
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: sessions, restDayMarks: [])
        XCTAssertEqual(snapshot.status, .done)
        XCTAssertEqual(snapshot.todayDistanceM, 1050, accuracy: 0.001)
        XCTAssertEqual(snapshot.todayDurationS, 900, accuracy: 0.001)
        XCTAssertEqual(snapshot.todayModeratePlusS, 180, accuracy: 0.001)
        XCTAssertEqual(snapshot.todaySessionCount, 2)
        XCTAssertNotNil(snapshot.lastWalkEnd)
        XCTAssertEqual(snapshot.progressAgainstWeekAverage, 1.0, accuracy: 0.001)
    }

    func testInProgressSessionIsTrackingAndUsesNow() {
        let now = date(hour: 10, minute: 20)
        let start = date(hour: 10, minute: 0)
        let inProgress = WalkSession(
            petID: petID,
            startedAt: start,
            dayKey: PetFeedingStore.dayKey(for: start),
            endedAt: nil,
            distanceM: 420,
            source: .tracked
        )
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: now, sessions: [inProgress], restDayMarks: [])
        XCTAssertEqual(snapshot.status, .tracking)
        XCTAssertEqual(snapshot.todayDistanceM, 420, accuracy: 0.001)
        XCTAssertEqual(snapshot.todayDurationS, 1200, accuracy: 0.001)
        XCTAssertEqual(snapshot.todaySessionCount, 0)
        XCTAssertNil(snapshot.lastWalkEnd)
    }

    func testRestMarkOnlyForToday() {
        let todayRest = RestDayMark(id: UUID(), petID: petID, dayKey: PetFeedingStore.dayKey(for: date()), note: "")
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: [], restDayMarks: [todayRest])
        XCTAssertEqual(snapshot.status, .rest)

        let yesterdayKey = PetFeedingStore.dayKey(for: date(daysAgo: 1))
        let yesterdayRest = RestDayMark(id: UUID(), petID: petID, dayKey: yesterdayKey, note: "")
        let snapshot2 = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: [], restDayMarks: [yesterdayRest])
        XCTAssertEqual(snapshot2.status, .notWalked)
    }

    func testWeekAverageExcludesTodayAndOtherPets() {
        let sessions = [
            session(daysAgo: 3, distanceM: 700),
            session(daysAgo: 7, distanceM: 700),
            session(daysAgo: 8, distanceM: 9999),
            session(petID: otherPetID, daysAgo: 2, distanceM: 5000),
            session(daysAgo: 0, distanceM: 1200)
        ]
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: sessions, restDayMarks: [])
        // 近 7 天（不含今天）共 1400 米，按 7 天平均
        XCTAssertEqual(snapshot.weekAverageDistanceM, 200, accuracy: 0.001)
        XCTAssertEqual(snapshot.todayDistanceM, 1200, accuracy: 0.001)
        XCTAssertEqual(snapshot.progressAgainstWeekAverage, 1.0, accuracy: 0.001)
    }

    func testProgressAgainstWeekAverage() {
        let sessions = [
            session(daysAgo: 1, distanceM: 700),
            session(daysAgo: 0, distanceM: 500)
        ]
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: sessions, restDayMarks: [])
        // 日均 100 米，今日 500 米 → 封顶 1.0
        XCTAssertEqual(snapshot.weekAverageDistanceM, 100, accuracy: 0.001)
        XCTAssertEqual(snapshot.progressAgainstWeekAverage, 1.0, accuracy: 0.001)

        let sessions2 = [
            session(daysAgo: 1, distanceM: 1400),
            session(daysAgo: 0, distanceM: 100)
        ]
        let snapshot2 = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: sessions2, restDayMarks: [])
        // 日均 200 米，今日 100 米 → 0.5
        XCTAssertEqual(snapshot2.weekAverageDistanceM, 200, accuracy: 0.001)
        XCTAssertEqual(snapshot2.progressAgainstWeekAverage, 0.5, accuracy: 0.001)
    }

    func testManualDistanceOverrides() {
        let start = date(hour: 10, minute: 0)
        let s = WalkSession(
            petID: petID,
            startedAt: start,
            dayKey: PetFeedingStore.dayKey(for: start),
            endedAt: start.addingTimeInterval(300),
            distanceM: 800,
            manualDistanceM: 1500,
            source: .manual
        )
        let snapshot = WalkWidgetSnapshotBuilder.make(petID: petID, now: date(), sessions: [s], restDayMarks: [])
        XCTAssertEqual(snapshot.todayDistanceM, 1500, accuracy: 0.001)
    }

    func testFormatting() {
        XCTAssertEqual(WalkWidgetSnapshot.distanceText(0), "0 米")
        XCTAssertEqual(WalkWidgetSnapshot.distanceText(999.4), "999 米")
        XCTAssertEqual(WalkWidgetSnapshot.distanceText(1000), "1.0 km")
        XCTAssertEqual(WalkWidgetSnapshot.distanceText(1500), "1.5 km")
        XCTAssertEqual(WalkWidgetSnapshot.distanceText(-10), "0 米")

        XCTAssertEqual(WalkWidgetSnapshot.durationText(0), "0 分钟")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(30), "不足 1 分钟")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(59), "不足 1 分钟")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(60), "1 分钟")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(3600), "1 小时")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(3660), "1 小时 1 分")
        XCTAssertEqual(WalkWidgetSnapshot.durationText(5400), "1 小时 30 分")
    }
}
