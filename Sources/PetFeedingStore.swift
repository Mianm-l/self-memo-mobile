import Foundation
import SwiftUI
import WidgetKit

/// 全量导出/导入使用的标准化备份结构（支持人类可读 ISO8601 时间）
struct PetFeedingBackupPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var pets: [PetProfile]
    var foods: [FoodItem]
    var logs: [FeedingLogEntry]
    var selectedPetID: UUID?
    /// 称重记录；旧版备份没有该字段，解码为 nil
    var weightLogs: [PetWeightEntry]?
    /// 遛狗记录、没遛标记、忽略过的手表训练编号；旧版备份没有，解码为 nil
    var walkSessions: [WalkSession]?
    var restDayMarks: [RestDayMark]?
    var dismissedHealthWorkoutIDs: [UUID]?
    /// 路线平时另存小文件（小组件内存有限，不进共享的数据文件），备份时内联在这里
    var walkRoutes: [WalkRouteRecord]?
    /// 遛狗照片平时另存文件，备份时内联在这里；旧版备份没有，解码为 nil
    var walkPhotos: [WalkPhotoRecord]?

    init(
        formatVersion: Int,
        exportedAt: Date,
        pets: [PetProfile],
        foods: [FoodItem],
        logs: [FeedingLogEntry],
        selectedPetID: UUID?,
        weightLogs: [PetWeightEntry]? = nil,
        walkSessions: [WalkSession]? = nil,
        restDayMarks: [RestDayMark]? = nil,
        dismissedHealthWorkoutIDs: [UUID]? = nil,
        walkRoutes: [WalkRouteRecord]? = nil,
        walkPhotos: [WalkPhotoRecord]? = nil
    ) {
        self.formatVersion = formatVersion
        self.exportedAt = exportedAt
        self.pets = pets
        self.foods = foods
        self.logs = logs
        self.selectedPetID = selectedPetID
        self.weightLogs = weightLogs
        self.walkSessions = walkSessions
        self.restDayMarks = restDayMarks
        self.dismissedHealthWorkoutIDs = dismissedHealthWorkoutIDs
        self.walkRoutes = walkRoutes
        self.walkPhotos = walkPhotos
    }

    /// 原有字段照旧严格解码（格式不对整份判为无法识别）；遛狗相关的数组逐个元素解码，坏的那一条跳过
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        pets = try container.decode([PetProfile].self, forKey: .pets)
        foods = try container.decode([FoodItem].self, forKey: .foods)
        logs = try container.decode([FeedingLogEntry].self, forKey: .logs)
        selectedPetID = try container.decodeIfPresent(UUID.self, forKey: .selectedPetID)
        weightLogs = try container.decodeIfPresent([PetWeightEntry].self, forKey: .weightLogs)
        walkSessions = lossyWalkArray(container, .walkSessions)
        restDayMarks = lossyWalkArray(container, .restDayMarks)
        dismissedHealthWorkoutIDs = lossyWalkArray(container, .dismissedHealthWorkoutIDs)
        walkRoutes = lossyWalkArray(container, .walkRoutes)
        walkPhotos = lossyWalkArray(container, .walkPhotos)
    }
}

/// 解一个逐元素有损的数组字段；字段缺失或整个字段不是数组时为 nil
private func lossyWalkArray<Element: Decodable, Key: CodingKey>(
    _ container: KeyedDecodingContainer<Key>,
    _ key: Key
) -> [Element]? {
    (try? container.decodeIfPresent(WalkLossyArray<Element>.self, forKey: key))?.elements
}

enum BackupImportMode {
    case replaceAll
    case mergeByID
}

enum PetFeedingBackupError: LocalizedError {
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "文件格式无法识别，请选择本 App 导出的宠物进食 JSON 备份。"
        }
    }
}

/// 进食记录重算范围：宠物 / 进食项目 / 日期区间（含首尾日），nil 表示不限
struct FeedingRecalcScope: Equatable {
    var petID: UUID?
    var foodID: UUID?
    var from: Date?
    var to: Date?

    static let all = FeedingRecalcScope()

    /// 归一化后的日期区间 dayKey（起止倒置时自动交换）
    var dayKeyBounds: (lower: String?, upper: String?) {
        if let fromDate = from, let toDate = to {
            return (
                PetFeedingStore.dayKey(for: Swift.min(fromDate, toDate)),
                PetFeedingStore.dayKey(for: Swift.max(fromDate, toDate))
            )
        }
        if let fromDate = from {
            return (PetFeedingStore.dayKey(for: fromDate), nil)
        }
        if let toDate = to {
            return (nil, PetFeedingStore.dayKey(for: toDate))
        }
        return (nil, nil)
    }
}

/// 重算预览行：同一进食项目下「记录时快照相同」的记录归为一组
struct FeedingRecalcGroup: Identifiable {
    let food: FoodItem
    /// 记录时保存的旧快照
    let previous: LogNutritionSnapshot
    /// 项目库当前值
    let updated: LogNutritionSnapshot
    let entryIDs: [UUID]
    /// 组内记录重算前 / 重算后的热量合计
    let previousKcal: Double
    let updatedKcal: Double

    var id: UUID { entryIDs.first ?? food.id }
}

/// 一份可执行的重算计划：预览与执行使用同一份数据，保证所见即所改
struct FeedingRecalcPlan {
    let scope: FeedingRecalcScope
    let groups: [FeedingRecalcGroup]

    var isEmpty: Bool { groups.isEmpty }

    var entryCount: Int {
        groups.reduce(0) { $0 + $1.entryIDs.count }
    }

    var previousKcal: Double {
        groups.reduce(0) { $0 + $1.previousKcal }
    }

    var updatedKcal: Double {
        groups.reduce(0) { $0 + $1.updatedKcal }
    }
}

private struct FeedingRecalcGroupAccumulator {
    var entryIDs: [UUID] = []
    var previousKcal: Double = 0
    var updatedKcal: Double = 0
}

/// 本地持久化存储：管理多宠物档案、进食项目库（比例换算 / 单一原料）以及按天×餐次的进食记录
final class PetFeedingStore: ObservableObject {

    private struct StoragePayload: Codable {
        var pets: [PetProfile]
        var foods: [FoodItem]
        var logs: [FeedingLogEntry]
        var selectedPetID: UUID?
        /// 旧版本写出的文件没有该字段，解码为 nil
        var weightLogs: [PetWeightEntry]?
        /// 遛狗记录、没遛标记、忽略过的手表训练编号；路线另存小文件，不在这里
        var walkSessions: [WalkSession]?
        var restDayMarks: [RestDayMark]?
        var dismissedHealthWorkoutIDs: [UUID]?

        init(
            pets: [PetProfile],
            foods: [FoodItem],
            logs: [FeedingLogEntry],
            selectedPetID: UUID?,
            weightLogs: [PetWeightEntry]? = nil,
            walkSessions: [WalkSession]? = nil,
            restDayMarks: [RestDayMark]? = nil,
            dismissedHealthWorkoutIDs: [UUID]? = nil
        ) {
            self.pets = pets
            self.foods = foods
            self.logs = logs
            self.selectedPetID = selectedPetID
            self.weightLogs = weightLogs
            self.walkSessions = walkSessions
            self.restDayMarks = restDayMarks
            self.dismissedHealthWorkoutIDs = dismissedHealthWorkoutIDs
        }

        /// 和备份结构一样：原有字段严格解码，遛狗相关的数组逐个元素解码
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pets = try container.decode([PetProfile].self, forKey: .pets)
            foods = try container.decode([FoodItem].self, forKey: .foods)
            logs = try container.decode([FeedingLogEntry].self, forKey: .logs)
            selectedPetID = try container.decodeIfPresent(UUID.self, forKey: .selectedPetID)
            weightLogs = try container.decodeIfPresent([PetWeightEntry].self, forKey: .weightLogs)
            walkSessions = lossyWalkArray(container, .walkSessions)
            restDayMarks = lossyWalkArray(container, .restDayMarks)
            dismissedHealthWorkoutIDs = lossyWalkArray(container, .dismissedHealthWorkoutIDs)
        }
    }

    @Published var pets: [PetProfile] = []
    @Published var foods: [FoodItem] = []
    @Published var logs: [FeedingLogEntry] = []
    @Published var weightLogs: [PetWeightEntry] = []
    @Published var walkSessions: [WalkSession] = []
    @Published var restDayMarks: [RestDayMark] = []
    /// 撤销、删除或忽略过的手表训练编号，不再自动导入
    @Published var dismissedHealthWorkoutIDs: [UUID] = []
    @Published var selectedPetID: UUID?
    @Published var selectedDate: Date

    private var lastLoadedFileModDate: Date?
    private var hasPushedEventKitBridgeOnce = false

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter
    }()

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "d"
        return formatter
    }()

    /// 最近一次「全量覆盖」导入前留存的路线快照目录名；合并导入或没有路线时为 nil
    private(set) var lastWalkRouteSnapshotName: String?

    init() {
        self.selectedDate = Calendar.current.startOfDay(for: Date())
        load()
        purgeExpiredWalkRouteSnapshots()
        if !TransparentBackgroundStore.isAppGroupAvailable {
            syncWidgetBridgeIfNeeded(forcePush: true)
        }
    }

    // MARK: - Active Selection

    var activePet: PetProfile? {
        if let selectedPetID, let found = pets.first(where: { $0.id == selectedPetID }) {
            return found
        }
        return pets.first
    }

    var isTodaySelected: Bool {
        Calendar.current.isDateInToday(selectedDate)
    }

    var isYesterdaySelected: Bool {
        Calendar.current.isDateInYesterday(selectedDate)
    }

    func selectPet(id: UUID) {
        guard selectedPetID != id else { return }
        selectedPetID = id
        save()
    }

    static func defaultMealSlot(for date: Date = Date()) -> MealSlot {
        let hour = Calendar.current.component(.hour, from: date)
        if hour < 10 { return .breakfast }
        if hour < 15 { return .lunch }
        if hour < 21 { return .dinner }
        return .snack
    }

    // MARK: - Date Helpers

    static func dayKey(for date: Date) -> String {
        dayKeyFormatter.string(from: Calendar.current.startOfDay(for: date))
    }

    static func date(fromDayKey key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        return calendar.date(from: comps)
    }

    static func displayDateTitle(for date: Date) -> String {
        displayDateFormatter.string(from: date)
    }

    static func dateBadgeText(for date: Date) -> String? {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let todayStart = calendar.startOfDay(for: Date())
        let targetStart = calendar.startOfDay(for: date)
        if let days = calendar.dateComponents([.day], from: targetStart, to: todayStart).day, days > 1 {
            return "\(days)天前"
        }
        return nil
    }

    static func shortDayLabel(for date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "今" }
        if Calendar.current.isDateInYesterday(date) { return "昨" }
        return shortDayFormatter.string(from: date)
    }

    func shiftSelectedDate(by days: Int) {
        let calendar = Calendar.current
        guard let next = calendar.date(byAdding: .day, value: days, to: selectedDate) else { return }
        let normalized = calendar.startOfDay(for: next)
        let today = calendar.startOfDay(for: Date())
        selectedDate = min(normalized, today)
    }

    func selectToday() {
        selectedDate = Calendar.current.startOfDay(for: Date())
    }

    // MARK: - Queries

    func entries(for petID: UUID, on date: Date) -> [FeedingLogEntry] {
        let key = Self.dayKey(for: date)
        return logs
            .filter { $0.petID == petID && $0.dayKey == key }
            .sorted { $0.createdAt < $1.createdAt }
    }

    func entries(for petID: UUID, on date: Date, mealSlot: MealSlot) -> [FeedingLogEntry] {
        entries(for: petID, on: date).filter { $0.mealSlot == mealSlot }
    }

    func entries(for petID: UUID, from startDate: Date?, to endDate: Date?) -> [FeedingLogEntry] {
        let startKey = startDate.map { Self.dayKey(for: $0) }
        let endKey = endDate.map { Self.dayKey(for: $0) }
        let lowerKey: String?
        let upperKey: String?
        if let startKey, let endKey {
            lowerKey = Swift.min(startKey, endKey)
            upperKey = Swift.max(startKey, endKey)
        } else {
            lowerKey = startKey
            upperKey = endKey
        }

        return logs.filter { entry in
            guard entry.petID == petID else { return false }
            if let lowerKey, entry.dayKey < lowerKey { return false }
            if let upperKey, entry.dayKey > upperKey { return false }
            return true
        }
    }

    func feedingDateBounds(for petID: UUID?) -> (earliest: Date, latest: Date)? {
        let validPairs = logs
            .filter { petID == nil || $0.petID == petID }
            .compactMap { entry -> (key: String, date: Date)? in
                guard let date = Self.date(fromDayKey: entry.dayKey) else { return nil }
                return (entry.dayKey, date)
            }
        guard let earliest = validPairs.min(by: { $0.key < $1.key })?.date,
              let latest = validPairs.max(by: { $0.key < $1.key })?.date else {
            return nil
        }
        return (earliest: earliest, latest: latest)
    }

    func summary(for petID: UUID, on date: Date) -> DailyFeedingSummary {
        Self.summary(in: logs, for: petID, on: date)
    }

    static func summary(in logs: [FeedingLogEntry], for petID: UUID, on date: Date) -> DailyFeedingSummary {
        let key = dayKey(for: date)
        let dayEntries = logs
            .filter { $0.petID == petID && $0.dayKey == key }
            .sorted { $0.createdAt < $1.createdAt }
        return summarize(dayEntries)
    }

    static func summarize(_ dayEntries: [FeedingLogEntry]) -> DailyFeedingSummary {
        var totalKcal = 0.0
        var totalGrams = 0.0
        var proteinG = 0.0
        var fatG = 0.0
        var carbG = 0.0
        var ratioKcal = 0.0
        var singleKcal = 0.0

        for entry in dayEntries {
            let entryKcal = entry.kcal
            totalKcal += entryKcal
            totalGrams += entry.grams
            proteinG += entry.proteinG
            fatG += entry.fatG
            carbG += entry.carbG
            if entry.mode == .single {
                singleKcal += entryKcal
            } else {
                ratioKcal += entryKcal
            }
        }

        return DailyFeedingSummary(
            entries: dayEntries,
            totalKcal: totalKcal,
            totalGrams: totalGrams,
            proteinG: proteinG,
            fatG: fatG,
            carbG: carbG,
            ratioKcal: ratioKcal,
            singleKcal: singleKcal
        )
    }

    func sevenDaySummaries(for petID: UUID, endingOn anchorDate: Date) -> [(date: Date, summary: DailyFeedingSummary)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let end = min(calendar.startOfDay(for: anchorDate), today)
        return (-6...0).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: end) else { return nil }
            return (date: day, summary: summary(for: petID, on: day))
        }
    }

    func hasPreviousDayEntries(for petID: UUID, relativeTo date: Date) -> Bool {
        guard let prevDay = Calendar.current.date(byAdding: .day, value: -1, to: date) else { return false }
        return !entries(for: petID, on: prevDay).isEmpty
    }

    func recentFoodIDs(for petID: UUID?) -> [UUID] {
        Self.recentFoodIDs(in: logs, for: petID)
    }

    static func recentFoodIDs(in logs: [FeedingLogEntry], for petID: UUID?) -> [UUID] {
        let scopedLogs = logs
            .filter { !$0.isOneTime && (petID == nil || $0.petID == petID) }
            .sorted { $0.createdAt > $1.createdAt }
        var seen = Set<UUID>()
        var ordered: [UUID] = []
        for entry in scopedLogs where seen.insert(entry.foodID).inserted {
            ordered.append(entry.foodID)
        }
        return ordered
    }

    func foodsSorted(for species: PetSpecies?, petID: UUID? = nil) -> [FoodItem] {
        let recentIDs = recentFoodIDs(for: petID)
        let recentRank = Dictionary(uniqueKeysWithValues: recentIDs.enumerated().map { ($0.element, $0.offset) })
        let baseIndex = Dictionary(uniqueKeysWithValues: foods.enumerated().map { ($0.element.id, $0.offset) })

        return foods.sorted { lhs, rhs in
            let lMatch = species.map { lhs.suitableFor.matches($0) } ?? true
            let rMatch = species.map { rhs.suitableFor.matches($0) } ?? true
            if lMatch != rMatch { return lMatch && !rMatch }

            let lRecent = recentRank[lhs.id] ?? Int.max
            let rRecent = recentRank[rhs.id] ?? Int.max
            if lRecent != rRecent { return lRecent < rRecent }

            if lhs.mode != rhs.mode {
                return lhs.mode == .ratio
            }

            return (baseIndex[lhs.id] ?? 0) < (baseIndex[rhs.id] ?? 0)
        }
    }

    // MARK: - Mutations: Pets

    func savePet(_ pet: PetProfile) {
        var cleaned = pet
        cleaned.name = pet.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.name.isEmpty else { return }

        if let idx = pets.firstIndex(where: { $0.id == cleaned.id }) {
            pets[idx] = cleaned
        } else {
            pets.append(cleaned)
        }
        selectedPetID = cleaned.id
        save()
    }

    func updateTrackedIndicators(for petID: UUID, transform: (inout [String]) -> Void) {
        guard let idx = pets.firstIndex(where: { $0.id == petID }) else { return }
        transform(&pets[idx].trackedIndicatorCodes)
        save()
    }

    func deletePet(id: UUID) {
        pets.removeAll { $0.id == id }
        logs.removeAll { $0.petID == id }
        weightLogs.removeAll { $0.petID == id }
        let walkIDs = walkSessions.filter { $0.petID == id }.map(\.id)
        walkSessions.removeAll { $0.petID == id }
        restDayMarks.removeAll { $0.petID == id }
        for walkID in walkIDs {
            Self.removeWalkRouteFile(for: walkID)
        }
        if selectedPetID == id {
            selectedPetID = pets.first?.id
        }
        save()
    }

    // MARK: - Mutations: Foods

    func saveFood(_ food: FoodItem) {
        var cleaned = food
        cleaned.name = food.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.name.isEmpty else { return }

        if let idx = foods.firstIndex(where: { $0.id == cleaned.id }) {
            foods[idx] = cleaned
        } else {
            foods.insert(cleaned, at: 0)
        }
        save()
    }

    func deleteFood(id: UUID) {
        foods.removeAll { $0.id == id }
        save()
    }

    // MARK: - Mutations: Daily Feeding Logs

    func addLogEntry(
        petID: UUID,
        date: Date,
        mealSlot: MealSlot,
        food: FoodItem,
        grams: Double,
        note: String
    ) {
        addLogEntries(
            petID: petID,
            date: date,
            mealSlot: mealSlot,
            items: [(food: food, grams: grams, note: note)]
        )
    }

    private static func makeLogEntry(
        petID: UUID,
        dayKey: String,
        mealSlot: MealSlot,
        food: FoodItem,
        grams: Double,
        note: String,
        createdAt: Date
    ) -> FeedingLogEntry {
        let validGrams = Swift.max(0.1, grams)
        let nut = food.nutrition
        return FeedingLogEntry(
            id: UUID(),
            petID: petID,
            dayKey: dayKey,
            mealSlot: mealSlot,
            foodID: food.id,
            foodName: food.name,
            mode: food.mode,
            category: food.category,
            kcalPer100g: nut.kcalPer100g,
            proteinPct: nut.proteinPct,
            fatPct: nut.fatPct,
            carbPct: nut.carbPct,
            grams: validGrams,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: createdAt
        )
    }

    /// 批量记入多条进食记录（用于智能组合喂食一次记入）
    func addLogEntries(
        petID: UUID,
        date: Date,
        mealSlot: MealSlot,
        items: [(food: FoodItem, grams: Double, note: String)]
    ) {
        guard !items.isEmpty else { return }
        let targetKey = Self.dayKey(for: date)
        let baseNow = Date()
        for (offset, item) in items.enumerated() {
            let entry = Self.makeLogEntry(
                petID: petID,
                dayKey: targetKey,
                mealSlot: mealSlot,
                food: item.food,
                grams: item.grams,
                note: item.note,
                createdAt: baseNow.addingTimeInterval(TimeInterval(offset) * 0.001)
            )
            logs.append(entry)
        }
        selectedPetID = petID
        save()
    }

    /// 记入单次识别的食物记录（仅写入每日进食记录，不加入进食项目库）
    func addOneTimeLogEntries(
        petID: UUID,
        date: Date,
        mealSlot: MealSlot,
        items: [OneTimeFeedingDraft]
    ) {
        let validItems = items.filter {
            !$0.foodName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.grams > 0
        }
        guard !validItems.isEmpty else { return }

        let targetKey = Self.dayKey(for: date)
        let baseNow = Date()
        for (offset, draft) in validItems.enumerated() {
            let entry = FeedingLogEntry(
                id: UUID(),
                petID: petID,
                dayKey: targetKey,
                mealSlot: mealSlot,
                foodID: UUID(),
                foodName: draft.foodName.trimmingCharacters(in: .whitespacesAndNewlines),
                mode: draft.mode,
                category: draft.category,
                kcalPer100g: Swift.max(0, draft.kcalPer100g),
                proteinPct: Swift.max(0, draft.proteinPct),
                fatPct: Swift.max(0, draft.fatPct),
                carbPct: Swift.max(0, draft.carbPct),
                grams: Swift.max(0.1, draft.grams),
                note: draft.note.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: baseNow.addingTimeInterval(TimeInterval(offset) * 0.001),
                isOneTime: true
            )
            logs.append(entry)
        }
        selectedPetID = petID
        save()
    }

    func updateLogEntry(
        id: UUID,
        mealSlot: MealSlot,
        grams: Double,
        note: String,
        nutrition: (kcalPer100g: Double, proteinPct: Double, fatPct: Double, carbPct: Double)? = nil
    ) {
        guard let idx = logs.firstIndex(where: { $0.id == id }) else { return }
        logs[idx].mealSlot = mealSlot
        logs[idx].grams = Swift.max(0.1, grams)
        logs[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let nutrition {
            logs[idx].kcalPer100g = Swift.max(0, nutrition.kcalPer100g)
            logs[idx].proteinPct = Swift.max(0, nutrition.proteinPct)
            logs[idx].fatPct = Swift.max(0, nutrition.fatPct)
            logs[idx].carbPct = Swift.max(0, nutrition.carbPct)
        }
        save()
    }

    func updateOneTimeLogEntry(
        id: UUID,
        mealSlot: MealSlot,
        foodName: String,
        category: FoodCategory,
        kcalPer100g: Double,
        proteinPct: Double,
        fatPct: Double,
        carbPct: Double,
        grams: Double,
        note: String
    ) {
        guard let idx = logs.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = foodName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            logs[idx].foodName = trimmedName
        }
        logs[idx].mealSlot = mealSlot
        logs[idx].category = category
        logs[idx].kcalPer100g = Swift.max(0, kcalPer100g)
        logs[idx].proteinPct = Swift.max(0, proteinPct)
        logs[idx].fatPct = Swift.max(0, fatPct)
        logs[idx].carbPct = Swift.max(0, carbPct)
        logs[idx].grams = Swift.max(0.1, grams)
        logs[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }

    func deleteLogEntry(id: UUID) {
        logs.removeAll { $0.id == id }
        save()
    }

    @discardableResult
    func copyPreviousDay(for petID: UUID, to targetDate: Date) -> Bool {
        guard let prevDay = Calendar.current.date(byAdding: .day, value: -1, to: targetDate) else {
            return false
        }
        let previousEntries = entries(for: petID, on: prevDay)
        guard !previousEntries.isEmpty else { return false }

        let targetKey = Self.dayKey(for: targetDate)
        let baseNow = Date()
        for (offset, item) in previousEntries.enumerated() {
            var copied = item
            copied.id = UUID()
            copied.dayKey = targetKey
            copied.createdAt = baseNow.addingTimeInterval(TimeInterval(offset))
            logs.append(copied)
        }
        save()
        return true
    }

    // MARK: - Weight Tracking

    /// 缺口喂食建议从当天的这个钟点开始显示
    static let deficitSuggestionStartHour = 17

    /// 缺口喂食建议只在「今天」且已过 17 点时显示；历史日期不显示
    static func shouldShowDeficitSuggestion(isTodaySelected: Bool, now: Date = Date()) -> Bool {
        guard isTodaySelected else { return false }
        return Calendar.current.component(.hour, from: now) >= deficitSuggestionStartHour
    }

    /// 某只宠物的称重记录（按时间升序）
    func weightEntries(for petID: UUID) -> [PetWeightEntry] {
        weightLogs
            .filter { $0.petID == petID }
            .sorted { $0.measuredAt < $1.measuredAt }
    }

    func weightAnalysis(for pet: PetProfile, now: Date = Date()) -> PetWeightAnalysis {
        PetWeightAnalyzer.analyze(entries: weightLogs, feedingLogs: logs, pet: pet, now: now)
    }

    /// 新增或更新一条称重记录，并把档案体重同步为最新的有效体重；
    /// syncDailyTargetKcal 不为 nil 时同时把每日目标更新为该值
    func saveWeightLog(_ entry: PetWeightEntry, syncDailyTargetKcal: Double? = nil) {
        var cleaned = entry
        cleaned.weightKg = (Swift.max(0.2, entry.weightKg) * 100).rounded() / 100
        cleaned.note = entry.note.trimmingCharacters(in: .whitespacesAndNewlines)

        if let idx = weightLogs.firstIndex(where: { $0.id == cleaned.id }) {
            weightLogs[idx] = cleaned
        } else {
            weightLogs.append(cleaned)
        }
        syncProfileWeight(forPetID: cleaned.petID)

        if let targetKcal = syncDailyTargetKcal, let idx = pets.firstIndex(where: { $0.id == cleaned.petID }) {
            pets[idx].dailyTargetKcal = Swift.max(1.0, targetKcal).rounded()
        }
        save()
    }

    func deleteWeightLog(id: UUID) {
        guard let removed = weightLogs.first(where: { $0.id == id }) else { return }
        weightLogs.removeAll { $0.id == id }
        syncProfileWeight(forPetID: removed.petID)
        save()
    }

    func updateDailyTarget(petID: UUID, kcal: Double) {
        guard let idx = pets.firstIndex(where: { $0.id == petID }) else { return }
        pets[idx].dailyTargetKcal = Swift.max(1.0, kcal).rounded()
        save()
    }

    /// 把档案体重同步为当前有效体重：热量环、缺口建议、小组件与导出都读档案体重，无需各自改
    private func syncProfileWeight(forPetID petID: UUID) {
        guard let idx = pets.firstIndex(where: { $0.id == petID }) else { return }
        let effective = weightAnalysis(for: pets[idx]).effective
        if !effective.usesProfileFallback {
            pets[idx].weightKg = (effective.value * 100).rounded() / 100
        }
    }

    // MARK: - Nutrition Recalculation

    /// 是否有关联到该进食项目的进食记录（单次识图记录不算）
    func hasLinkedLogEntries(foodID: UUID) -> Bool {
        logs.contains { !$0.isOneTime && $0.foodID == foodID }
    }

    /// 某条关联项目的记录是否仍在按旧营养数据计算（项目的成分或热量在记录后被修改过）
    func isNutritionStale(_ entry: FeedingLogEntry) -> Bool {
        guard !entry.isOneTime,
              let food = foods.first(where: { $0.id == entry.foodID }) else {
            return false
        }
        return LogNutritionSnapshot(entry: entry).differs(from: LogNutritionSnapshot(food: food))
    }

    /// 仍按旧营养数据计算的记录总数（不限宠物与日期）
    var staleNutritionEntryCount: Int {
        Self.makeRecalcPlan(in: logs, foods: foods, scope: .all).entryCount
    }

    func recalcPlan(scope: FeedingRecalcScope) -> FeedingRecalcPlan {
        Self.makeRecalcPlan(in: logs, foods: foods, scope: scope)
    }

    /// 找出范围内「关联项目仍在库中，且营养值与项目库当前值不一致」的记录，按项目 + 记录时快照归组。
    /// 单次识图记录没有关联项目，已删除项目的记录没有最新数据可依，均不参与重算
    static func makeRecalcPlan(
        in logs: [FeedingLogEntry],
        foods: [FoodItem],
        scope: FeedingRecalcScope
    ) -> FeedingRecalcPlan {
        let foodByID = Dictionary(foods.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bounds = scope.dayKeyBounds
        var buckets: [UUID: [LogNutritionSnapshot: FeedingRecalcGroupAccumulator]] = [:]

        for entry in logs {
            guard !entry.isOneTime else { continue }
            if let petID = scope.petID, entry.petID != petID { continue }
            if let foodID = scope.foodID, entry.foodID != foodID { continue }
            if let lower = bounds.lower, entry.dayKey < lower { continue }
            if let upper = bounds.upper, entry.dayKey > upper { continue }
            guard let food = foodByID[entry.foodID] else { continue }

            let previous = LogNutritionSnapshot(entry: entry)
            let updated = LogNutritionSnapshot(food: food)
            guard previous.differs(from: updated) else { continue }

            var bucket = buckets[food.id]?[previous] ?? FeedingRecalcGroupAccumulator()
            bucket.entryIDs.append(entry.id)
            bucket.previousKcal += entry.kcal
            bucket.updatedKcal += updated.kcalPer100g * entry.grams / 100.0
            buckets[food.id, default: [:]][previous] = bucket
        }

        // 按项目库顺序输出，同一项目的多组按记录时热量升序，保证预览顺序稳定
        var groups: [FeedingRecalcGroup] = []
        for food in foods {
            guard let bySnapshot = buckets[food.id] else { continue }
            let updated = LogNutritionSnapshot(food: food)
            let sortedSnapshots = bySnapshot.sorted { lhs, rhs in
                if lhs.key.kcalPer100g != rhs.key.kcalPer100g {
                    return lhs.key.kcalPer100g < rhs.key.kcalPer100g
                }
                return lhs.key.proteinPct < rhs.key.proteinPct
            }
            for (previous, bucket) in sortedSnapshots {
                groups.append(
                    FeedingRecalcGroup(
                        food: food,
                        previous: previous,
                        updated: updated,
                        entryIDs: bucket.entryIDs,
                        previousKcal: bucket.previousKcal,
                        updatedKcal: bucket.updatedKcal
                    )
                )
            }
        }

        return FeedingRecalcPlan(scope: scope, groups: groups)
    }

    /// 执行重算计划，返回被覆盖前的原始记录（供撤销）；返回空数组表示没有记录需要更新
    @discardableResult
    func applyRecalcPlan(_ plan: FeedingRecalcPlan) -> [FeedingLogEntry] {
        var targets: [UUID: (snapshot: LogNutritionSnapshot, mode: FoodCalculationMode, category: FoodCategory)] = [:]
        for group in plan.groups {
            for entryID in group.entryIDs {
                targets[entryID] = (group.updated, group.food.mode, group.food.category)
            }
        }
        guard !targets.isEmpty else { return [] }

        var originals: [FeedingLogEntry] = []
        for index in logs.indices {
            guard let target = targets[logs[index].id] else { continue }
            originals.append(logs[index])
            logs[index].applyNutrition(target.snapshot, mode: target.mode, category: target.category)
        }
        if !originals.isEmpty {
            save()
        }
        return originals
    }

    /// 撤销重算：把 applyRecalcPlan 返回的原始记录写回
    func restoreLogEntries(_ originals: [FeedingLogEntry]) {
        let originalByID = Dictionary(originals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !originalByID.isEmpty else { return }

        var restoredCount = 0
        for index in logs.indices {
            guard let original = originalByID[logs[index].id] else { continue }
            logs[index] = original
            restoredCount += 1
        }
        if restoredCount > 0 {
            save()
        }
    }

    // MARK: - Formatting Helpers

    static func formatGrams(_ grams: Double) -> String {
        let rounded = (grams * 10).rounded() / 10
        if abs(rounded.rounded() - rounded) < 0.05 {
            return String(format: "%.0f", rounded)
        }
        return String(format: "%.1f", rounded)
    }

    static func formatDecimal(_ value: Double, digits: Int = 1) -> String {
        String(format: "%.\(digits)f", value)
    }

    // MARK: - Full Export & Import

    var storageLocationDescription: String {
        if TransparentBackgroundStore.isAppGroupAvailable {
            return "App Group 共享容器 (feeding/pet-feeding-v1.json)"
        }
        if EventKitWidgetBridge.isRemindersAuthorized {
            return "App 沙盒目录 + 提醒事项小组件同步桥"
        }
        return "App 沙盒目录 (MouseMemoFeeding/pet-feeding-v1.json)"
    }

    func defaultBackupFilename() -> String {
        "随手备忘-宠物进食备份-\(Self.dayKey(for: Date()))"
    }

    func exportBackupData() throws -> Data {
        let payload = PetFeedingBackupPayload(
            formatVersion: 1,
            exportedAt: Date(),
            pets: pets,
            foods: foods,
            logs: logs,
            selectedPetID: selectedPetID,
            weightLogs: weightLogs,
            walkSessions: walkSessions,
            restDayMarks: restDayMarks,
            dismissedHealthWorkoutIDs: dismissedHealthWorkoutIDs,
            walkRoutes: allWalkRouteRecords(),
            walkPhotos: allWalkPhotoRecords()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    func makeTemporaryBackupFileURL() -> URL? {
        guard let data = try? exportBackupData() else { return nil }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(defaultBackupFilename()).json")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    func parseBackup(from data: Data) throws -> PetFeedingBackupPayload {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let decoded = try? isoDecoder.decode(PetFeedingBackupPayload.self, from: data) {
            return decoded
        }

        let defaultDecoder = JSONDecoder()
        if let decoded = try? defaultDecoder.decode(PetFeedingBackupPayload.self, from: data) {
            return decoded
        }

        if let rawISO = try? isoDecoder.decode(StoragePayload.self, from: data) {
            return PetFeedingBackupPayload(
                formatVersion: 1,
                exportedAt: Date(),
                pets: rawISO.pets,
                foods: rawISO.foods,
                logs: rawISO.logs,
                selectedPetID: rawISO.selectedPetID,
                weightLogs: rawISO.weightLogs,
                walkSessions: rawISO.walkSessions,
                restDayMarks: rawISO.restDayMarks,
                dismissedHealthWorkoutIDs: rawISO.dismissedHealthWorkoutIDs
            )
        }

        if let rawDefault = try? defaultDecoder.decode(StoragePayload.self, from: data) {
            return PetFeedingBackupPayload(
                formatVersion: 1,
                exportedAt: Date(),
                pets: rawDefault.pets,
                foods: rawDefault.foods,
                logs: rawDefault.logs,
                selectedPetID: rawDefault.selectedPetID,
                weightLogs: rawDefault.weightLogs,
                walkSessions: rawDefault.walkSessions,
                restDayMarks: rawDefault.restDayMarks,
                dismissedHealthWorkoutIDs: rawDefault.dismissedHealthWorkoutIDs
            )
        }

        throw PetFeedingBackupError.invalidFormat
    }

    func applyBackup(_ payload: PetFeedingBackupPayload, mode: BackupImportMode) {
        switch mode {
        case .replaceAll:
            pets = payload.pets
            foods = payload.foods
            logs = payload.logs
            weightLogs = payload.weightLogs ?? []
            if let targetID = payload.selectedPetID, pets.contains(where: { $0.id == targetID }) {
                selectedPetID = targetID
            } else {
                selectedPetID = pets.first?.id
            }
            walkSessions = payload.walkSessions ?? []
            restDayMarks = payload.restDayMarks ?? []
            dismissedHealthWorkoutIDs = payload.dismissedHealthWorkoutIDs ?? []
            // 现有路线先整体挪进快照再恢复：包里没带路线时原文件还在快照里
            lastWalkRouteSnapshotName = makeWalkRouteSnapshot()
            restoreWalkRoutes(payload.walkRoutes ?? [])
            restoreWalkPhotos(payload.walkPhotos ?? [])
            purgeUnreferencedWalkPhotos()
        case .mergeByID:
            var existingPetIDs = Set(pets.map(\.id))
            for pet in payload.pets where !existingPetIDs.contains(pet.id) {
                pets.append(pet)
                existingPetIDs.insert(pet.id)
            }

            var existingFoodIDs = Set(foods.map(\.id))
            for food in payload.foods where !existingFoodIDs.contains(food.id) {
                foods.append(food)
                existingFoodIDs.insert(food.id)
            }

            var existingLogIDs = Set(logs.map(\.id))
            for entry in payload.logs where !existingLogIDs.contains(entry.id) {
                logs.append(entry)
                existingLogIDs.insert(entry.id)
            }

            var existingWeightLogIDs = Set(weightLogs.map(\.id))
            for entry in payload.weightLogs ?? [] where !existingWeightLogIDs.contains(entry.id) {
                weightLogs.append(entry)
                existingWeightLogIDs.insert(entry.id)
            }

            // 遛狗记录只补本机没有的；路线也只为这些新补进来的记录写文件
            var existingWalkIDs = Set(walkSessions.map(\.id))
            var addedWalkIDs = Set<UUID>()
            for session in payload.walkSessions ?? [] where !existingWalkIDs.contains(session.id) {
                walkSessions.append(session)
                existingWalkIDs.insert(session.id)
                addedWalkIDs.insert(session.id)
            }
            var existingMarkIDs = Set(restDayMarks.map(\.id))
            for mark in payload.restDayMarks ?? [] where !existingMarkIDs.contains(mark.id) {
                restDayMarks.append(mark)
                existingMarkIDs.insert(mark.id)
            }
            dismissedHealthWorkoutIDs = Array(Set(dismissedHealthWorkoutIDs).union(payload.dismissedHealthWorkoutIDs ?? []))
            lastWalkRouteSnapshotName = nil
            restoreWalkRoutes((payload.walkRoutes ?? []).filter { addedWalkIDs.contains($0.sessionID) })
            let addedPhotoIDs = Set(walkSessions.filter { addedWalkIDs.contains($0.id) }.flatMap(\.photoIDs))
            restoreWalkPhotos((payload.walkPhotos ?? []).filter { addedPhotoIDs.contains($0.photoID) })

            if selectedPetID == nil {
                selectedPetID = payload.selectedPetID ?? pets.first?.id
            }
        }
        save()
    }

    // MARK: - Widget Snapshot & Background Sync

    struct WidgetSnapshot {
        let pets: [PetProfile]
        let foods: [FoodItem]
        let logs: [FeedingLogEntry]
        let selectedPetID: UUID?
        let walkSessions: [WalkSession]
        let restDayMarks: [RestDayMark]
    }

    static func loadWidgetSnapshot() -> WidgetSnapshot? {
        guard let url = storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            return nil
        }
        return WidgetSnapshot(
            pets: payload.pets,
            foods: payload.foods,
            logs: payload.logs,
            selectedPetID: payload.selectedPetID,
            walkSessions: payload.walkSessions ?? [],
            restDayMarks: payload.restDayMarks ?? []
        )
    }

    /// 供小组件异步加载快照：优先 App Group 共享文件，不可用时自动降级到 EventKit 同步桥
    static func loadWidgetSnapshotAsync() async -> WidgetSnapshot? {
        if TransparentBackgroundStore.appGroupContainerURL != nil {
            return loadWidgetSnapshot()
        }
        return await EventKitWidgetBridge.loadSnapshot()
    }

    @discardableResult
    static func appendWidgetLogEntriesAsync(
        petID: UUID,
        date: Date,
        mealSlot: MealSlot,
        items: [(foodID: UUID, grams: Double, note: String)]
    ) async -> Bool {
        if TransparentBackgroundStore.appGroupContainerURL != nil {
            return appendWidgetLogEntries(petID: petID, date: date, mealSlot: mealSlot, items: items)
        }
        guard !items.isEmpty,
              let snapshot = await EventKitWidgetBridge.loadSnapshot() else {
            return false
        }

        let targetKey = dayKey(for: date)
        let baseNow = Date()
        var newEntries: [FeedingLogEntry] = []

        for (offset, item) in items.enumerated() {
            guard let food = snapshot.foods.first(where: { $0.id == item.foodID }) else { continue }
            let entry = makeLogEntry(
                petID: petID,
                dayKey: targetKey,
                mealSlot: mealSlot,
                food: food,
                grams: item.grams,
                note: item.note,
                createdAt: baseNow.addingTimeInterval(TimeInterval(offset) * 0.001)
            )
            newEntries.append(entry)
        }

        guard !newEntries.isEmpty else { return false }
        return await EventKitWidgetBridge.appendPendingLogs(newEntries)
    }

    /// 无 App Group 时异步触发一次小组件同步（先消费桌面快捷记一笔的增量记录，再推送最新快照）
    func syncWidgetBridgeIfNeeded(forcePush: Bool = true) {
        guard !TransparentBackgroundStore.isAppGroupAvailable else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.performEventKitBridgeSync(forcePush: forcePush)
        }
    }

    /// 供设置页手动触发并等待结果（返回是否同步成功）
    @MainActor
    func syncWidgetBridgeNow() async -> Bool {
        guard !TransparentBackgroundStore.isAppGroupAvailable else { return true }
        return await performEventKitBridgeSync(forcePush: true)
    }

    @MainActor
    private func performEventKitBridgeSync(forcePush: Bool) async -> Bool {
        guard !TransparentBackgroundStore.isAppGroupAvailable,
              EventKitWidgetBridge.isRemindersAuthorized else {
            return false
        }

        let pending = await EventKitWidgetBridge.peekPendingLogs()
        var mergedAny = false
        if !pending.isEmpty {
            let existingIDs = Set(logs.map(\.id))
            let additions = pending.filter { !existingIDs.contains($0.id) }
            if !additions.isEmpty {
                logs.append(contentsOf: additions)
                save(reloadWidget: false)
                mergedAny = true
            }
            await EventKitWidgetBridge.removePendingLogs(consumedIDs: Set(pending.map(\.id)))
        }

        guard forcePush || mergedAny || !hasPushedEventKitBridgeOnce else {
            return true
        }

        let pushed = await EventKitWidgetBridge.pushSnapshot(
            pets: pets,
            foods: foods,
            logs: logs,
            selectedPetID: selectedPetID,
            walkSessions: walkSessions,
            restDayMarks: restDayMarks,
            reloadWidgets: true
        )
        if pushed {
            hasPushedEventKitBridgeOnce = true
        }
        return pushed
    }

    @discardableResult
    static func appendWidgetLogEntries(
        petID: UUID,
        date: Date,
        mealSlot: MealSlot,
        items: [(foodID: UUID, grams: Double, note: String)]
    ) -> Bool {
        guard !items.isEmpty,
              let url = storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              var payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            return false
        }

        let targetKey = dayKey(for: date)
        let baseNow = Date()
        var appendedAny = false

        for (offset, item) in items.enumerated() {
            guard let food = payload.foods.first(where: { $0.id == item.foodID }) else { continue }
            let entry = makeLogEntry(
                petID: petID,
                dayKey: targetKey,
                mealSlot: mealSlot,
                food: food,
                grams: item.grams,
                note: item.note,
                createdAt: baseNow.addingTimeInterval(TimeInterval(offset) * 0.001)
            )
            payload.logs.append(entry)
            appendedAny = true
        }

        guard appendedAny, let encoded = try? JSONEncoder().encode(payload) else {
            return false
        }
        try? encoded.write(to: url, options: .atomic)
        WidgetCenter.shared.reloadTimelines(ofKind: "PetFeedingWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "WalkWidget")
        return true
    }

    func reloadFromDiskIfNewer() {
        if !TransparentBackgroundStore.isAppGroupAvailable {
            syncWidgetBridgeIfNeeded(forcePush: !hasPushedEventKitBridgeOnce)
        }
        guard let url = Self.storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let modDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
            return
        }
        if let lastLoadedFileModDate, modDate <= lastLoadedFileModDate {
            return
        }
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            return
        }
        self.pets = payload.pets
        self.foods = payload.foods
        self.logs = payload.logs
        self.weightLogs = payload.weightLogs ?? []
        self.walkSessions = payload.walkSessions ?? []
        self.restDayMarks = payload.restDayMarks ?? []
        self.dismissedHealthWorkoutIDs = payload.dismissedHealthWorkoutIDs ?? []
        self.selectedPetID = payload.selectedPetID ?? payload.pets.first?.id
        self.lastLoadedFileModDate = modDate
    }

    // MARK: - 遛狗（数据层）

    /// 某只宠物的全部遛狗记录，按开始时间升序
    func walkSessions(for petID: UUID) -> [WalkSession] {
        walkSessions
            .filter { $0.petID == petID }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// 某只宠物某一天的遛狗记录，按会话自己记的 dayKey 归日
    func walkSessions(for petID: UUID, on date: Date) -> [WalkSession] {
        let key = Self.dayKey(for: date)
        return walkSessions(for: petID).filter { $0.dayKey == key }
    }

    func walkSession(id: UUID) -> WalkSession? {
        walkSessions.first { $0.id == id }
    }

    /// 新增或覆盖一条遛狗记录；带路线时同时写路线文件
    func saveWalkSession(_ session: WalkSession, route: WalkRoute? = nil, reloadWidget: Bool = true) {
        upsertWalkSession(session)
        if let route {
            writeWalkRoute(route, for: session.id)
        }
        save(reloadWidget: reloadWidget)
    }

    /// 新增或覆盖一条遛狗记录，不保存；备注去掉首尾空白
    private func upsertWalkSession(_ session: WalkSession) {
        var cleaned = session
        cleaned.note = session.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = walkSessions.firstIndex(where: { $0.id == cleaned.id }) {
            walkSessions[index] = cleaned
        } else {
            walkSessions.append(cleaned)
        }
    }

    /// 删除一条遛狗记录和它的路线文件。手表导入的记录删掉后，训练编号进忽略列表，不会再自动导入
    func deleteWalkSession(id: UUID) {
        deleteWalkSession(id: id, purgePhotos: true)
    }

    /// 删除一条遛狗记录；撤销窗口内先不清理照片文件，等撤销结束再清
    private func deleteWalkSession(id: UUID, purgePhotos: Bool) {
        guard let removed = walkSessions.first(where: { $0.id == id }) else { return }
        walkSessions.removeAll { $0.id == id }
        Self.removeWalkRouteFile(for: id)
        if purgePhotos {
            purgeUnreferencedWalkPhotos(candidates: Set(removed.photoIDs))
        }
        if let workoutUUID = removed.healthWorkoutUUID, !dismissedHealthWorkoutIDs.contains(workoutUUID) {
            dismissedHealthWorkoutIDs.append(workoutUUID)
        }
        save()
    }

    // MARK: 删除的撤销（§11.2）

    /// 最近一次删除的遛狗记录，5 秒内可撤销，超时自动清空即终局
    @Published private(set) var deletedWalksPendingUndo: WalkDeletedBatch?
    private var deletedWalksUndoToken: UUID?

    /// 删除一批记录并给出 5 秒撤销窗口：记录、路线和忽略掉的健康训练编号都先留底。
    /// 详情页和列表左滑的删除都走这里，撤销提示在遛狗页签顶部
    func deleteWalkSessionsPendingUndo(ids: [UUID]) {
        var drafts: [WalkSessionDraft] = []
        var workoutUUIDs: [UUID] = []
        for id in ids {
            guard let session = walkSessions.first(where: { $0.id == id }) else { continue }
            drafts.append(WalkSessionDraft(session: session, route: route(for: id)))
            if let workoutUUID = session.healthWorkoutUUID {
                workoutUUIDs.append(workoutUUID)
            }
        }
        guard !drafts.isEmpty else { return }
        for id in ids {
            deleteWalkSession(id: id, purgePhotos: false)
        }
        deletedWalksPendingUndo = WalkDeletedBatch(drafts: drafts, dismissedWorkoutUUIDs: workoutUUIDs)
        let token = UUID()
        deletedWalksUndoToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.deletedWalksUndoToken == token else { return }
            self.deletedWalksPendingUndo = nil
            self.purgeUnreferencedWalkPhotos()
        }
    }

    /// 撤销刚才的删除：记录和路线原样放回，忽略掉的健康训练编号也还原
    func undoWalkDelete() {
        guard let batch = deletedWalksPendingUndo else { return }
        deletedWalksUndoToken = nil
        deletedWalksPendingUndo = nil
        applyWalkImport(batch.drafts, removing: [])
        for workoutUUID in batch.dismissedWorkoutUUIDs {
            restoreHealthWorkout(workoutUUID)
        }
    }

    /// 不等 5 秒了，立即收掉撤销提示
    func dismissWalkUndo() {
        deletedWalksUndoToken = nil
        deletedWalksPendingUndo = nil
        purgeUnreferencedWalkPhotos()
    }

    /// 导入器一批写入：加入新记录（带路线），删掉被它们合并掉的记录（连同路线文件）。只保存一次。
    /// 被删的记录如果也是手表导入的，训练编号进忽略列表，免得下次又被当成候选
    func applyWalkImport(_ added: [WalkSessionDraft], removing removedIDs: [UUID]) {
        for draft in added {
            upsertWalkSession(draft.session)
            if let route = draft.route {
                writeWalkRoute(route, for: draft.session.id)
            }
        }
        let removedSet = Set(removedIDs)
        let removed = walkSessions.filter { removedSet.contains($0.id) }
        walkSessions.removeAll { removedSet.contains($0.id) }
        for session in removed {
            Self.removeWalkRouteFile(for: session.id)
            if let workoutUUID = session.healthWorkoutUUID, !dismissedHealthWorkoutIDs.contains(workoutUUID) {
                dismissedHealthWorkoutIDs.append(workoutUUID)
            }
        }
        if !removed.isEmpty {
            purgeUnreferencedWalkPhotos(candidates: Set(removed.flatMap(\.photoIDs)))
        }
        save()
    }

    /// 给已导入但缺心率的手表记录补上平均 / 最高心率（旧版本导入时没读心率）。只改还没有心率的，只保存一次
    /// 给旧手表记录回填心率和分段配速：心率只补缺的；分段配速在算法版本升级时按新结果覆盖；
    /// 有变化才保存
    func applyWalkWatchBackfill(
        heartRates: [UUID: WalkHeartRateSummary],
        paceSplits: [UUID: [WalkPaceSplit]],
        splitVersions: [UUID: Int] = [:]
    ) {
        var changed = false
        for (sessionID, summary) in heartRates {
            guard let index = walkSessions.firstIndex(where: { $0.id == sessionID }) else { continue }
            guard walkSessions[index].averageHeartRate == nil else { continue }
            walkSessions[index].averageHeartRate = summary.averageBPM
            walkSessions[index].maxHeartRate = summary.maxBPM
            changed = true
        }
        for (sessionID, version) in splitVersions {
            guard let index = walkSessions.firstIndex(where: { $0.id == sessionID }) else { continue }
            guard walkSessions[index].paceSplitsVersion < version else { continue }
            if let splits = paceSplits[sessionID], !splits.isEmpty {
                walkSessions[index].paceSplits = splits
            }
            walkSessions[index].paceSplitsVersion = version
            changed = true
        }
        if changed {
            save()
        }
    }

    /// 撤销一批导入：删掉导入的记录（训练编号进忽略列表，不会再自动导入），被合并掉的记录和路线原样放回
    func undoWalkImport(importedIDs: [UUID], restoring merged: [WalkSessionDraft]) {
        let importedSet = Set(importedIDs)
        for workoutUUID in walkSessions.filter({ importedSet.contains($0.id) }).compactMap(\.healthWorkoutUUID) {
            if !dismissedHealthWorkoutIDs.contains(workoutUUID) {
                dismissedHealthWorkoutIDs.append(workoutUUID)
            }
        }
        let importedPhotoIDs = Set(walkSessions.filter { importedSet.contains($0.id) }.flatMap(\.photoIDs))
        walkSessions.removeAll { importedSet.contains($0.id) }
        for id in importedIDs {
            Self.removeWalkRouteFile(for: id)
        }
        purgeUnreferencedWalkPhotos(candidates: importedPhotoIDs)
        for draft in merged {
            upsertWalkSession(draft.session)
            if let route = draft.route {
                writeWalkRoute(route, for: draft.session.id)
            }
        }
        save()
    }

    /// 供别的文件里的扩展调用：只保存遛狗相关的改动
    func saveWalkData(reloadWidget: Bool = true) {
        save(reloadWidget: reloadWidget)
    }

    // MARK: 没遛标记与忽略的手表训练

    func restDayMark(for petID: UUID, on date: Date) -> RestDayMark? {
        let key = Self.dayKey(for: date)
        return restDayMarks.first { $0.petID == petID && $0.dayKey == key }
    }

    /// 给没有记录的一天打「没遛」标记；这天已经有标记时只改备注
    func saveRestDayMark(petID: UUID, date: Date, note: String) {
        let key = Self.dayKey(for: date)
        let cleanedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = restDayMarks.firstIndex(where: { $0.petID == petID && $0.dayKey == key }) {
            restDayMarks[index].note = cleanedNote
        } else {
            restDayMarks.append(RestDayMark(id: UUID(), petID: petID, dayKey: key, note: cleanedNote))
        }
        save()
    }

    func deleteRestDayMark(id: UUID) {
        restDayMarks.removeAll { $0.id == id }
        save()
    }

    func isHealthWorkoutDismissed(_ workoutUUID: UUID) -> Bool {
        dismissedHealthWorkoutIDs.contains(workoutUUID)
    }

    func dismissHealthWorkout(_ workoutUUID: UUID) {
        guard !dismissedHealthWorkoutIDs.contains(workoutUUID) else { return }
        dismissedHealthWorkoutIDs.append(workoutUUID)
        save()
    }

    func restoreHealthWorkout(_ workoutUUID: UUID) {
        dismissedHealthWorkoutIDs.removeAll { $0 == workoutUUID }
        save()
    }

    // MARK: 路线文件

    func route(for sessionID: UUID) -> WalkRoute? {
        guard let fileURL = Self.walkRouteFileURL(for: sessionID),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return try? JSONDecoder().decode(WalkRoute.self, from: data)
    }

    func saveRoute(_ route: WalkRoute, for sessionID: UUID) {
        writeWalkRoute(route, for: sessionID)
    }

    func deleteRoute(for sessionID: UUID) {
        Self.removeWalkRouteFile(for: sessionID)
    }

    /// 全部路线，备份时内联进备份 JSON
    func allWalkRouteRecords() -> [WalkRouteRecord] {
        walkSessions.compactMap { session in
            route(for: session.id).map { WalkRouteRecord(sessionID: session.id, route: $0) }
        }
    }

    /// 把备份里的路线写回文件
    func restoreWalkRoutes(_ records: [WalkRouteRecord]) {
        for record in records {
            writeWalkRoute(record.route, for: record.sessionID)
        }
    }

    private func writeWalkRoute(_ route: WalkRoute, for sessionID: UUID) {
        guard let fileURL = Self.walkRouteFileURL(for: sessionID),
              let data = try? JSONEncoder().encode(route) else {
            return
        }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func walkRoutesDirectoryURL() -> URL? {
        guard let fileURL = storageFileURL() else { return nil }
        let directory = fileURL.deletingLastPathComponent().appendingPathComponent("walk-routes", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func walkRouteFileURL(for sessionID: UUID) -> URL? {
        walkRoutesDirectoryURL()?.appendingPathComponent("\(sessionID.uuidString).json")
    }

    private static func removeWalkRouteFile(for sessionID: UUID) {
        guard let fileURL = walkRouteFileURL(for: sessionID) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: 遛狗照片与如厕标记

    /// 读取一张遛狗照片的原始数据
    func walkPhotoData(for photoID: UUID) -> Data? {
        guard let fileURL = Self.walkPhotoFileURL(for: photoID) else { return nil }
        return try? Data(contentsOf: fileURL)
    }

    /// 写入一张照片文件（不保存会话 JSON）；跟踪进行中也可直接调用
    @discardableResult
    func writeWalkPhoto(_ data: Data, for photoID: UUID) -> Bool {
        guard let fileURL = Self.walkPhotoFileURL(for: photoID) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 给一条记录追加一张照片并保存；返回照片编号
    @discardableResult
    func addWalkPhoto(_ data: Data, to sessionID: UUID) -> UUID? {
        guard let index = walkSessions.firstIndex(where: { $0.id == sessionID }) else { return nil }
        let photoID = UUID()
        guard writeWalkPhoto(data, for: photoID) else { return nil }
        walkSessions[index].photoIDs.append(photoID)
        save()
        return photoID
    }

    /// 从记录里移除一张照片，并清掉不再被引用的文件及事件上的照片关联
    func removeWalkPhoto(_ photoID: UUID, from sessionID: UUID) {
        if let index = walkSessions.firstIndex(where: { $0.id == sessionID }) {
            walkSessions[index].photoIDs.removeAll { $0 == photoID }
            for eventIndex in walkSessions[index].events.indices where walkSessions[index].events[eventIndex].photoID == photoID {
                walkSessions[index].events[eventIndex].photoID = nil
            }
            save()
        }
        purgeUnreferencedWalkPhotos(candidates: Set([photoID]))
    }

    /// 覆盖一条记录的如厕标记并保存
    func saveWalkEvents(_ events: [WalkEvent], for sessionID: UUID) {
        guard let index = walkSessions.firstIndex(where: { $0.id == sessionID }) else { return }
        walkSessions[index].events = events
        save()
    }

    /// 全部遛狗照片，备份时内联进备份 JSON
    func allWalkPhotoRecords() -> [WalkPhotoRecord] {
        var seen = Set<UUID>()
        var records: [WalkPhotoRecord] = []
        for session in walkSessions {
            for photoID in session.photoIDs where seen.insert(photoID).inserted {
                if let data = walkPhotoData(for: photoID) {
                    records.append(WalkPhotoRecord(photoID: photoID, data: data))
                }
            }
        }
        return records
    }

    /// 把备份里的照片写回文件
    func restoreWalkPhotos(_ records: [WalkPhotoRecord]) {
        for record in records {
            _ = writeWalkPhoto(record.data, for: record.photoID)
        }
    }

    /// 删掉没有任何记录引用的照片文件；candidates 为空时扫描整个照片目录
    func purgeUnreferencedWalkPhotos(candidates: Set<UUID>? = nil) {
        guard let dir = Self.walkPhotosDirectoryURL() else { return }
        let referenced = Set(walkSessions.flatMap(\.photoIDs))
        let ids: Set<UUID>
        if let candidates {
            ids = candidates
        } else {
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            ids = Set(files.compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
        }
        for id in ids where !referenced.contains(id) {
            guard let fileURL = Self.walkPhotoFileURL(for: id) else { continue }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private static func walkPhotosDirectoryURL() -> URL? {
        guard let fileURL = storageFileURL() else { return nil }
        let directory = fileURL.deletingLastPathComponent().appendingPathComponent("walk-photos", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func walkPhotoFileURL(for photoID: UUID) -> URL? {
        walkPhotosDirectoryURL()?.appendingPathComponent("\(photoID.uuidString).jpg")
    }

    // MARK: 覆盖导入前的路线快照

    private static let walkRouteSnapshotPrefix = "walk-routes-snapshot-"

    /// 把现有路线目录整体改名为新的快照，并清掉更早的快照（只保留最近一份）。没有路线或改名失败时返回 nil
    private func makeWalkRouteSnapshot() -> String? {
        guard let baseDir = Self.walkRoutesDirectoryURL() else { return nil }
        let fileManager = FileManager.default
        let parent = baseDir.deletingLastPathComponent()
        DataFileRecovery.purgeSnapshots(
            in: parent,
            prefix: Self.walkRouteSnapshotPrefix,
            keepingOnlyLatest: true
        )
        guard let items = try? fileManager.contentsOfDirectory(atPath: baseDir.path),
              !items.isEmpty else {
            return nil
        }
        let snapshotName = DataFileRecovery.snapshotDirectoryName(prefix: Self.walkRouteSnapshotPrefix)
        do {
            try fileManager.moveItem(at: baseDir, to: parent.appendingPathComponent(snapshotName, isDirectory: true))
            return snapshotName
        } catch {
            return nil
        }
    }

    /// 删除超过保留期的路线快照，启动时调用
    private func purgeExpiredWalkRouteSnapshots() {
        guard let baseDir = Self.walkRoutesDirectoryURL() else { return }
        DataFileRecovery.purgeSnapshots(
            in: baseDir.deletingLastPathComponent(),
            prefix: Self.walkRouteSnapshotPrefix,
            keepingOnlyLatest: false
        )
    }

    // MARK: - Persistence

    private static func storageFileURL() -> URL? {
        let fileManager = FileManager.default
        let baseDir: URL?
        if let groupContainer = TransparentBackgroundStore.appGroupContainerURL {
            baseDir = groupContainer.appendingPathComponent("feeding", isDirectory: true)
        } else {
            baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("MouseMemoFeeding", isDirectory: true)
        }
        guard let dir = baseDir else { return nil }
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pet-feeding-v1.json")
    }

    private func load() {
        guard let url = Self.storageFileURL() else {
            seedInitialFoodsIfNeeded()
            return
        }
        if FileManager.default.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) {
                self.pets = payload.pets
                var loadedFoods = payload.foods
                var didMigratePresets = false
                for idx in loadedFoods.indices {
                    if let migrated = SingleIngredientTemplate.migratedToRawPresetIfNeeded(loadedFoods[idx]) {
                        loadedFoods[idx] = migrated
                        didMigratePresets = true
                    }
                }
                self.foods = loadedFoods
                self.logs = payload.logs
                self.weightLogs = payload.weightLogs ?? []
                self.walkSessions = payload.walkSessions ?? []
                self.restDayMarks = payload.restDayMarks ?? []
                self.dismissedHealthWorkoutIDs = payload.dismissedHealthWorkoutIDs ?? []
                self.selectedPetID = payload.selectedPetID ?? payload.pets.first?.id
                self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                if didMigratePresets {
                    save(reloadWidget: false)
                }
                return
            }
            // 文件在却读不出（损坏，或旧版本写出的结构已无法解码）：改名留档，
            // 否则下面的预置保存会把它覆盖掉，原有数据再也找不回
            DataFileRecovery.quarantineUnreadableFile(at: url, moduleName: "宠物进食")
        }
        seedInitialFoodsIfNeeded()
    }

    private func seedInitialFoodsIfNeeded() {
        // 首次使用预置生重单一原料模板，开箱即可选择使用；宠物与喂食记录保持干净等待录入
        self.foods = SingleIngredientTemplate.presets.map { $0.toFoodItem() }
        save()
    }

    /// reloadWidget 为 false 时不刷新小组件时间线：手机定位每 30 秒写一次检查点时用，
    /// 跟踪时 App 在后台，回到前台本来也不会自动重载
    private func save(reloadWidget: Bool = true) {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(
            pets: pets,
            foods: foods,
            logs: logs,
            selectedPetID: selectedPetID,
            weightLogs: weightLogs,
            walkSessions: walkSessions,
            restDayMarks: restDayMarks,
            dismissedHealthWorkoutIDs: dismissedHealthWorkoutIDs
        )
        guard let data = try? JSONEncoder().encode(payload) else {
            DataFileRecovery.setSaveFailure("宠物进食数据编码失败，本次修改未能保存", forModule: "宠物进食")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            DataFileRecovery.setSaveFailure(nil, forModule: "宠物进食")
        } catch {
            // 磁盘满等情况下不能让界面看起来像已保存，留一条记录在设置页提示
            DataFileRecovery.setSaveFailure("宠物进食数据写入磁盘失败：\(error.localizedDescription)", forModule: "宠物进食")
        }
        self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if reloadWidget {
            if TransparentBackgroundStore.isAppGroupAvailable {
                WidgetCenter.shared.reloadTimelines(ofKind: "PetFeedingWidget")
                WidgetCenter.shared.reloadTimelines(ofKind: "WalkWidget")
            } else if EventKitWidgetBridge.isRemindersAuthorized {
                let snapPets = pets
                let snapFoods = foods
                let snapLogs = logs
                let snapSelectedPetID = selectedPetID
                let snapWalkSessions = walkSessions
                let snapRestDayMarks = restDayMarks
                Task { [weak self] in
                    let pushed = await EventKitWidgetBridge.pushSnapshot(
                        pets: snapPets,
                        foods: snapFoods,
                        logs: snapLogs,
                        selectedPetID: snapSelectedPetID,
                        walkSessions: snapWalkSessions,
                        restDayMarks: snapRestDayMarks,
                        reloadWidgets: true
                    )
                    if pushed {
                        await MainActor.run {
                            self?.hasPushedEventKitBridgeOnce = true
                        }
                    }
                }
            }
        }
    }
}
