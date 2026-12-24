import XCTest
@testable import MouseMemo

/// 全局搜索与统一时间线：聚合、按天分组、跨模块搜索、宠物/类型过滤
final class GlobalSearchIndexTests: XCTestCase {

    private let petID = UUID()
    private let otherPetID = UUID()

    private func date(daysAgo: Int = 0, hour: Int = 10, minute: Int = 0) -> Date {
        let calendar = Calendar.current
        let base = calendar.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
    }

    private func feedingLog(food: String, grams: Double, note: String = "", daysAgo: Int = 0, petID: UUID? = nil) -> FeedingLogEntry {
        let when = date(daysAgo: daysAgo, hour: 8)
        return FeedingLogEntry(
            id: UUID(),
            petID: petID ?? self.petID,
            dayKey: PetFeedingStore.dayKey(for: when),
            mealSlot: .breakfast,
            foodID: UUID(),
            foodName: food,
            mode: .ratio,
            category: .dry,
            kcalPer100g: 340,
            proteinPct: 30,
            fatPct: 14,
            carbPct: 32,
            grams: grams,
            note: note,
            createdAt: when
        )
    }

    private func walk(daysAgo: Int = 0, distanceM: Double = 1200, note: String = "", ended: Bool = true, petID: UUID? = nil, events: [WalkEvent] = []) -> WalkSession {
        let start = date(daysAgo: daysAgo, hour: 9)
        return WalkSession(
            petID: petID ?? self.petID,
            startedAt: start,
            dayKey: PetFeedingStore.dayKey(for: start),
            endedAt: ended ? start.addingTimeInterval(900) : nil,
            distanceM: distanceM,
            source: .tracked,
            note: note,
            events: events
        )
    }

    private func voice(title: String, transcript: String, keyPoint: String = "", action: String = "", daysAgo: Int = 0) -> VoiceMemoRecord {
        let when = date(daysAgo: daysAgo, hour: 15)
        let speaker = VoiceSpeakerProfile(name: "张三", colorHex: "#7C3AED")
        let utterance = VoiceUtterance(speakerID: speaker.id, startTime: 0, endTime: 2, text: transcript)
        return VoiceMemoRecord(
            title: title,
            createdAt: when,
            duration: 120,
            speakers: [speaker],
            utterances: [utterance],
            fullTranscript: transcript,
            keyPoints: keyPoint.isEmpty ? [] : [VoiceSummaryPoint(category: .keyPoint, text: keyPoint, speakerName: "张三")],
            actionItems: action.isEmpty ? [] : [VoiceActionItem(title: action)]
        )
    }

    private func visit(title: String, diagnosis: String = "", hospital: String = "", daysAgo: Int = 0, petID: UUID? = nil, medications: [MedicationEntry] = []) -> MedicalVisit {
        let when = date(daysAgo: daysAgo, hour: 11)
        return MedicalVisit(
            petID: petID ?? self.petID,
            visitDate: when,
            eventType: .visit,
            title: title,
            hospitalName: hospital,
            diagnosis: diagnosis,
            medications: medications
        )
    }

    private var pets: [PetProfile] {
        [
            PetProfile(id: petID, name: "旺财", species: .dog, weightKg: 12, merFactor: 1.4, dailyTargetKcal: 560),
            PetProfile(id: otherPetID, name: "咪咪", species: .cat, weightKg: 4, merFactor: 1.2, dailyTargetKcal: 240)
        ]
    }

    // MARK: - Normalization

    func testNormalizeFoldsWidthAndCase() {
        XCTAssertEqual(GlobalTimelineBuilder.normalize("  ＡＢＣ 疫苗 "), "abc 疫苗")
        XCTAssertEqual(GlobalTimelineBuilder.normalize("Hello"), "hello")
        XCTAssertEqual(GlobalTimelineBuilder.normalize(""), "")
    }

    // MARK: - Items

    func testAllItemsAggregatesModules() {
        let med = MedicationEntry(name: "速诺")
        let input = GlobalTimelineInput(
            feedingLogs: [feedingLog(food: "三文鱼冻干", grams: 30, note: "加了一点鱼油")],
            walkSessions: [
                walk(distanceM: 1200, note: "河边公园", events: [WalkEvent(kind: .poop, timestamp: date())]),
                walk(distanceM: 300, ended: false)
            ],
            visits: [visit(title: "年度体检", diagnosis: "轻微牙结石", hospital: "安心宠物医院", daysAgo: 1, medications: [med])],
            voiceMemos: [voice(title: "周会纪要", transcript: "下周交预算表", keyPoint: "预算要压缩", action: "李四改预算表", daysAgo: 2)],
            reminders: [ReminderItem(itemID: "r1", title: "交水电费", dueDate: date(), listName: "生活")],
            pets: pets
        )

        let items = GlobalTimelineBuilder.allItems(input: input)
        XCTAssertEqual(items.filter { $0.kind == .feeding }.count, 1)
        XCTAssertEqual(items.filter { $0.kind == .walk }.count, 1, "进行中的遛狗不进时间线")
        XCTAssertEqual(items.filter { $0.kind == .medical }.count, 1)
        XCTAssertEqual(items.filter { $0.kind == .voice }.count, 1)
        XCTAssertEqual(items.filter { $0.kind == .reminder }.count, 1)

        let walkItem = items.first { $0.kind == .walk }
        XCTAssertEqual(walkItem?.title, "遛狗 1.2 km · 15 分钟")
        XCTAssertTrue(walkItem?.subtitle.contains("便 1 次") ?? false)
        XCTAssertEqual(walkItem?.badge, "旺财")

        let feedingItem = items.first { $0.kind == .feeding }
        XCTAssertEqual(feedingItem?.title, "三文鱼冻干 30 g")
        XCTAssertTrue(feedingItem?.subtitle.contains("早餐") ?? false)

        let voiceItem = items.first { $0.kind == .voice }
        XCTAssertNil(voiceItem?.petID)
        XCTAssertTrue(voiceItem?.searchText.contains("预算要压缩") ?? false)
        XCTAssertTrue(voiceItem?.searchText.contains("李四改预算表") ?? false)
    }

    // MARK: - Search

    func testSearchRequiresAllTerms() {
        let input = GlobalTimelineInput(
            feedingLogs: [feedingLog(food: "三文鱼冻干", grams: 30, note: "加了一点鱼油")],
            visits: [visit(title: "年度体检", diagnosis: "轻微牙结石", hospital: "安心宠物医院")],
            voiceMemos: [voice(title: "周会纪要", transcript: "下周交预算表", keyPoint: "预算要压缩", action: "李四改预算表")]
        )
        let items = GlobalTimelineBuilder.allItems(input: input)

        XCTAssertTrue(GlobalTimelineBuilder.search("", in: items).isEmpty)
        XCTAssertTrue(GlobalTimelineBuilder.search("   ", in: items).isEmpty)

        // 单词命中
        let budgetHits = GlobalTimelineBuilder.search("预算", in: items)
        XCTAssertEqual(budgetHits.count, 1)
        XCTAssertEqual(budgetHits.first?.item.kind, .voice)

        // 多词 AND
        XCTAssertEqual(GlobalTimelineBuilder.search("预算 李四", in: items).count, 1)
        XCTAssertTrue(GlobalTimelineBuilder.search("预算 王五", in: items).isEmpty)

        // 标题命中权重高于正文
        let titleHits = GlobalTimelineBuilder.search("体检", in: items)
        XCTAssertEqual(titleHits.first?.item.kind, .medical)
        XCTAssertGreaterThanOrEqual(titleHits.first?.score ?? 0, 10)

        // 类型过滤
        XCTAssertTrue(GlobalTimelineBuilder.search("预算", in: items, kinds: [.feeding]).isEmpty)
        XCTAssertEqual(GlobalTimelineBuilder.search("预算", in: items, kinds: [.voice]).count, 1)
    }

    func testSearchFindsNotesDiagnosisAndMedication() {
        let med = MedicationEntry(name: "速诺")
        let input = GlobalTimelineInput(
            feedingLogs: [feedingLog(food: "冻干", grams: 20, note: "加了鱼油")],
            walkSessions: [walk(note: "河边公园")],
            visits: [visit(title: "复诊", diagnosis: "轻微牙结石", hospital: "安心宠物医院", medications: [med])]
        )
        let items = GlobalTimelineBuilder.allItems(input: input)
        XCTAssertEqual(GlobalTimelineBuilder.search("鱼油", in: items).first?.item.kind, .feeding)
        XCTAssertEqual(GlobalTimelineBuilder.search("河边", in: items).first?.item.kind, .walk)
        XCTAssertEqual(GlobalTimelineBuilder.search("牙结石", in: items).first?.item.kind, .medical)
        XCTAssertEqual(GlobalTimelineBuilder.search("速诺", in: items).first?.item.kind, .medical)
        XCTAssertEqual(GlobalTimelineBuilder.search("安心", in: items).first?.item.kind, .medical)
    }

    // MARK: - Pet filter

    func testPetFilterKeepsUnscopedItems() {
        let input = GlobalTimelineInput(
            feedingLogs: [
                feedingLog(food: "狗粮", grams: 30, petID: petID),
                feedingLog(food: "猫粮", grams: 20, petID: otherPetID)
            ],
            voiceMemos: [voice(title: "通用语音", transcript: "内容")],
            reminders: [ReminderItem(itemID: "r1", title: "待办", dueDate: date())],
            pets: pets
        )
        let items = GlobalTimelineBuilder.allItems(input: input)
        let filtered = GlobalTimelineBuilder.filterByPet(items, petID: petID)
        XCTAssertEqual(filtered.filter { $0.kind == .feeding }.map(\.title), ["狗粮 30 g"])
        XCTAssertEqual(filtered.filter { $0.kind == .voice }.count, 1)
        XCTAssertEqual(filtered.filter { $0.kind == .reminder }.count, 1)
        XCTAssertEqual(GlobalTimelineBuilder.filterByPet(items, petID: nil).count, items.count)
    }

    // MARK: - Sections

    func testSectionsGroupByDayDescendingAndRespectRange() {
        let input = GlobalTimelineInput(
            feedingLogs: [
                feedingLog(food: "今天早饭", grams: 30, daysAgo: 0),
                feedingLog(food: "今天午饭", grams: 25, daysAgo: 0)
            ],
            walkSessions: [walk(daysAgo: 2)],
            voiceMemos: [voice(title: "很久以前", transcript: "旧记录", daysAgo: 40)]
        )
        let items = GlobalTimelineBuilder.allItems(input: input)
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -29, to: Calendar.current.startOfDay(for: now)) ?? now
        let sections = GlobalTimelineBuilder.sections(from: items, from: start, to: now)

        XCTAssertEqual(sections.count, 2, "40 天前的记录不应落在 30 天窗口")
        XCTAssertEqual(sections.first?.dayKey, PetFeedingStore.dayKey(for: now))
        XCTAssertEqual(sections.first?.items.count, 2)
        // 同一天内按时间倒序：午饭 10:00 的测试时间相同，按 id 兜底，只断言都在同一天
        XCTAssertTrue(sections.first?.items.allSatisfy { $0.kind == .feeding } ?? false)
        XCTAssertEqual(sections.last?.items.first?.kind, .walk)

        // 过滤类型
        let onlyWalk = GlobalTimelineBuilder.filterByKinds(items, kinds: [.walk])
        XCTAssertEqual(onlyWalk.count, 1)
    }
}
