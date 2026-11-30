import Foundation
import SwiftUI

/// 本地持久化存储：管理多宠物档案、进食项目库（比例换算 / 单一原料）以及按天×餐次的进食记录
final class PetFeedingStore: ObservableObject {

    private struct StoragePayload: Codable {
        var pets: [PetProfile]
        var foods: [FoodItem]
        var logs: [FeedingLogEntry]
        var selectedPetID: UUID?
    }

    @Published var pets: [PetProfile] = []
    @Published var foods: [FoodItem] = []
    @Published var logs: [FeedingLogEntry] = []
    @Published var selectedPetID: UUID?
    @Published var selectedDate: Date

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

    init() {
        self.selectedDate = Calendar.current.startOfDay(for: Date())
        load()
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

    // MARK: - Date Helpers

    static func dayKey(for date: Date) -> String {
        dayKeyFormatter.string(from: Calendar.current.startOfDay(for: date))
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

    func summary(for petID: UUID, on date: Date) -> DailyFeedingSummary {
        let dayEntries = entries(for: petID, on: date)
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

    func foodsSorted(for species: PetSpecies?) -> [FoodItem] {
        guard let species else { return foods }
        return foods.sorted { lhs, rhs in
            let lScore = suitabilityRank(lhs.suitableFor, target: species)
            let rScore = suitabilityRank(rhs.suitableFor, target: species)
            if lScore != rScore { return lScore < rScore }
            return lhs.name < rhs.name
        }
    }

    private func suitabilityRank(_ suitability: FoodSuitability, target: PetSpecies) -> Int {
        if (suitability == .cat && target == .cat) || (suitability == .dog && target == .dog) {
            return 0
        }
        if suitability == .both { return 1 }
        return 2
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

    func deletePet(id: UUID) {
        pets.removeAll { $0.id == id }
        logs.removeAll { $0.petID == id }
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
        let validGrams = Swift.max(0.1, grams)
        let nut = food.nutrition
        let entry = FeedingLogEntry(
            id: UUID(),
            petID: petID,
            dayKey: Self.dayKey(for: date),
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
            createdAt: Date()
        )
        logs.append(entry)
        selectedPetID = petID
        save()
    }

    func updateLogEntry(id: UUID, mealSlot: MealSlot, grams: Double, note: String) {
        guard let idx = logs.firstIndex(where: { $0.id == id }) else { return }
        logs[idx].mealSlot = mealSlot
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

    // MARK: - Persistence

    private static func storageFileURL() -> URL? {
        let fileManager = FileManager.default
        let baseDir: URL?
        if let groupContainer = fileManager.containerURL(forSecurityApplicationGroupIdentifier: TransparentBackgroundStore.appGroupID) {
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
        guard let url = Self.storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            seedInitialFoodsIfNeeded()
            return
        }
        self.pets = payload.pets
        self.foods = payload.foods
        self.logs = payload.logs
        self.selectedPetID = payload.selectedPetID ?? payload.pets.first?.id
    }

    private func seedInitialFoodsIfNeeded() {
        // 首次使用预置水煮/蒸制单一原料模板，开箱即可选择使用；宠物与喂食记录保持干净等待录入
        self.foods = SingleIngredientTemplate.presets.map { $0.toFoodItem() }
        save()
    }

    private func save() {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(
            pets: pets,
            foods: foods,
            logs: logs,
            selectedPetID: selectedPetID
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
