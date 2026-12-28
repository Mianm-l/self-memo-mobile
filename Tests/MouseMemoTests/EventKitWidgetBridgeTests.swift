import XCTest
@testable import MouseMemo

/// 无 App Group 时借道 EventKit 同步小组件快照的纯逻辑单测（虚构数据）
final class EventKitWidgetBridgeTests: XCTestCase {

    private func date(daysAgo: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
    }

    private func makePet(name: String = "测试犬") -> PetProfile {
        PetProfile(name: name, species: .dog, weightKg: 8.5, merFactor: 1.4, dailyTargetKcal: 420)
    }

    private func makeFood(name: String = "测试干粮") -> FoodItem {
        FoodItem(
            name: name,
            suitableFor: .dog,
            category: .dry,
            mode: .ratio,
            manualKcalPer100g: 360,
            directKcalPer100g: 360,
            servingLabel: "1勺",
            servingGrams: 20
        )
    }

    private func makeLog(
        id: UUID = UUID(),
        petID: UUID,
        food: FoodItem,
        daysAgo: Int = 0,
        grams: Double = 50,
        note: String = ""
    ) -> FeedingLogEntry {
        let when = date(daysAgo: daysAgo)
        return FeedingLogEntry(
            id: id,
            petID: petID,
            dayKey: PetFeedingStore.dayKey(for: when),
            mealSlot: .breakfast,
            foodID: food.id,
            foodName: food.name,
            mode: food.mode,
            category: food.category,
            kcalPer100g: 360,
            proteinPct: 30,
            fatPct: 14,
            carbPct: 32,
            grams: grams,
            note: note,
            createdAt: when
        )
    }

    func testSnapshotEncodeDecodeRoundTrip() throws {
        let pet = makePet()
        let food = makeFood()
        let todayLog = makeLog(petID: pet.id, food: food, daysAgo: 0, grams: 65)
        let walkStart = date(daysAgo: 1)
        let walk = WalkSession(
            petID: pet.id,
            startedAt: walkStart,
            dayKey: PetFeedingStore.dayKey(for: walkStart),
            endedAt: walkStart.addingTimeInterval(1200),
            distanceM: 1450,
            source: .tracked
        )
        let rest = RestDayMark(id: UUID(), petID: pet.id, dayKey: PetFeedingStore.dayKey(for: date(daysAgo: 2)), note: "雨天")

        let payload = EventKitWidgetBridge.BridgePayload(
            updatedAt: Date(),
            pets: [pet],
            foods: [food],
            logs: [todayLog],
            selectedPetID: pet.id,
            walkSessions: [walk],
            restDayMarks: [rest]
        )

        let encoded = try XCTUnwrap(EventKitWidgetBridge.encodePayload(payload))
        XCTAssertTrue(encoded.hasPrefix(EventKitWidgetBridge.snapshotNotesPrefix))

        let decoded = try XCTUnwrap(EventKitWidgetBridge.decodePayload(from: encoded))
        XCTAssertEqual(decoded.formatVersion, 1)
        XCTAssertEqual(decoded.pets.map(\.id), [pet.id])
        XCTAssertEqual(decoded.foods.map(\.id), [food.id])
        XCTAssertEqual(decoded.logs.map(\.id), [todayLog.id])
        XCTAssertEqual(decoded.logs.first?.grams ?? 0, 65, accuracy: 0.001)
        XCTAssertEqual(decoded.selectedPetID, pet.id)
        XCTAssertEqual(decoded.walkSessions.map(\.id), [walk.id])
        XCTAssertEqual(decoded.restDayMarks.map(\.id), [rest.id])
    }

    func testDecodeRejectsInvalidOrCorruptedNotes() {
        XCTAssertNil(EventKitWidgetBridge.decodePayload(from: nil))
        XCTAssertNil(EventKitWidgetBridge.decodePayload(from: ""))
        XCTAssertNil(EventKitWidgetBridge.decodePayload(from: "普通提醒备注"))
        XCTAssertNil(EventKitWidgetBridge.decodePayload(from: "MMWB1:not-valid-base64!!!"))
        XCTAssertNil(EventKitWidgetBridge.decodePendingLogs(from: "MMWB1:AAAA"))
        XCTAssertNil(EventKitWidgetBridge.decodePendingLogs(from: "MMPL1:not-valid"))
    }

    func testTrimmedPayloadDropsRecordsOlderThanWindow() {
        let now = Date()
        let pet = makePet()
        let food = makeFood()
        let todayLog = makeLog(petID: pet.id, food: food, daysAgo: 0)
        let recentLog = makeLog(petID: pet.id, food: food, daysAgo: 10)
        let oldLog = makeLog(petID: pet.id, food: food, daysAgo: 30)

        let recentWalkDate = date(daysAgo: 6)
        let oldWalkDate = date(daysAgo: 25)
        let recentWalk = WalkSession(
            petID: pet.id,
            startedAt: recentWalkDate,
            dayKey: PetFeedingStore.dayKey(for: recentWalkDate),
            endedAt: recentWalkDate.addingTimeInterval(600),
            distanceM: 900,
            source: .tracked
        )
        let oldWalk = WalkSession(
            petID: pet.id,
            startedAt: oldWalkDate,
            dayKey: PetFeedingStore.dayKey(for: oldWalkDate),
            endedAt: oldWalkDate.addingTimeInterval(600),
            distanceM: 900,
            source: .tracked
        )

        let recentRest = RestDayMark(id: UUID(), petID: pet.id, dayKey: PetFeedingStore.dayKey(for: date(daysAgo: 3)), note: "")
        let oldRest = RestDayMark(id: UUID(), petID: pet.id, dayKey: PetFeedingStore.dayKey(for: date(daysAgo: 20)), note: "")

        let trimmed = EventKitWidgetBridge.makeTrimmedPayload(
            pets: [pet],
            foods: [food],
            logs: [todayLog, recentLog, oldLog],
            selectedPetID: pet.id,
            walkSessions: [recentWalk, oldWalk],
            restDayMarks: [recentRest, oldRest],
            now: now,
            windowDays: 14
        )

        XCTAssertEqual(Set(trimmed.logs.map(\.id)), Set([todayLog.id, recentLog.id]))
        XCTAssertEqual(trimmed.walkSessions.map(\.id), [recentWalk.id])
        XCTAssertEqual(trimmed.restDayMarks.map(\.id), [recentRest.id])
    }

    func testAdaptiveEncodingShrinksWindowWhenExceedingMaxLength() throws {
        let now = Date()
        let pet = makePet()
        let food = makeFood()

        // 构造今天 1 条 + 10 天前 40 条带长随机备注的记录，确保 14 天窗口压缩后超出极小上限，迫使回退到 0 天窗口
        let todayLog = makeLog(petID: pet.id, food: food, daysAgo: 0, note: "today")
        var allLogs = [todayLog]
        for idx in 0..<40 {
            let uniqueNoise = (0..<6).map { _ in UUID().uuidString }.joined()
            allLogs.append(makeLog(petID: pet.id, food: food, daysAgo: 10, note: "hist-\(idx)-\(uniqueNoise)"))
        }

        let todayOnlyEncoded = try XCTUnwrap(
            EventKitWidgetBridge.encodePayload(
                EventKitWidgetBridge.makeTrimmedPayload(
                    pets: [pet],
                    foods: [food],
                    logs: allLogs,
                    selectedPetID: pet.id,
                    walkSessions: [],
                    restDayMarks: [],
                    now: now,
                    windowDays: 0
                )
            )
        )

        let fullEncoded = try XCTUnwrap(
            EventKitWidgetBridge.encodePayload(
                EventKitWidgetBridge.makeTrimmedPayload(
                    pets: [pet],
                    foods: [food],
                    logs: allLogs,
                    selectedPetID: pet.id,
                    walkSessions: [],
                    restDayMarks: [],
                    now: now,
                    windowDays: 14
                )
            )
        )
        XCTAssertGreaterThan(fullEncoded.count, todayOnlyEncoded.count)

        let adaptive = try XCTUnwrap(
            EventKitWidgetBridge.encodeAdaptivePayload(
                pets: [pet],
                foods: [food],
                logs: allLogs,
                selectedPetID: pet.id,
                walkSessions: [],
                restDayMarks: [],
                now: now,
                maxLength: todayOnlyEncoded.count + 20
            )
        )
        let decoded = try XCTUnwrap(EventKitWidgetBridge.decodePayload(from: adaptive))
        XCTAssertEqual(decoded.logs.map(\.id), [todayLog.id])
    }

    func testPendingLogsRoundTripMergeAndSelectiveRemoval() throws {
        let pet = makePet()
        let food = makeFood()
        let baseLog = makeLog(petID: pet.id, food: food, grams: 30)
        let pendingA = makeLog(petID: pet.id, food: food, grams: 40)
        let pendingB = makeLog(petID: pet.id, food: food, grams: 50)

        let encoded = try XCTUnwrap(EventKitWidgetBridge.encodePendingLogs([pendingA, pendingB]))
        XCTAssertTrue(encoded.hasPrefix(EventKitWidgetBridge.pendingLogsNotesPrefix))

        let decoded = try XCTUnwrap(EventKitWidgetBridge.decodePendingLogs(from: encoded))
        XCTAssertEqual(decoded.map(\.id), [pendingA.id, pendingB.id])

        // 合并时按 ID 去重
        let merged = EventKitWidgetBridge.mergeLogs(base: [baseLog, pendingA], pending: [pendingA, pendingB])
        XCTAssertEqual(merged.map(\.id), [baseLog.id, pendingA.id, pendingB.id])

        // 主 App 只消费了 pendingA，并发新记入的 pendingB 应被保留
        let remaining = EventKitWidgetBridge.remainingPendingLogs(
            current: [pendingA, pendingB],
            consumedIDs: Set([pendingA.id])
        )
        XCTAssertEqual(remaining.map(\.id), [pendingB.id])
    }

    func testInternalSyncFilteringDoesNotAffectUserReminders() {
        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncCalendar(title: "随手备忘同步"))
        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncCalendar(title: "随手备忘同步(测试)"))
        XCTAssertFalse(EventKitWidgetBridge.isInternalSyncCalendar(title: "工作"))
        XCTAssertFalse(EventKitWidgetBridge.isInternalSyncCalendar(title: "宠物"))

        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncReminder(title: "MouseMemoWidgetSnapshot", notes: nil))
        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncReminder(title: "MouseMemoWidgetPendingLogs.test", notes: nil))
        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncReminder(title: "任意标题", notes: "MMWB1:abc"))
        XCTAssertTrue(EventKitWidgetBridge.isInternalSyncReminder(title: "任意标题", notes: "MMPL1:xyz"))
        XCTAssertFalse(EventKitWidgetBridge.isInternalSyncReminder(title: "买狗粮", notes: "三文鱼口味"))
        XCTAssertFalse(EventKitWidgetBridge.isInternalSyncReminder(title: nil, notes: nil))
    }
}
