import SwiftUI
import WidgetKit

struct PetFeedingMealSlotSummary: Identifiable {
    let slot: MealSlot
    let grams: Double
    let kcal: Double
    let count: Int

    var id: MealSlot { slot }
}

struct PetFeedingEntry: TimelineEntry {
    let date: Date
    let pet: PetProfile?
    let summary: DailyFeedingSummary?
    let advice: FeedingDeficitAdvice?
    let defaultSlot: MealSlot
    let mealSummaries: [PetFeedingMealSlotSummary]
    let recentEntries: [FeedingLogEntry]
    let unavailableReason: WidgetBridgeUnavailableReason
    let transparentSlice: UIImage?
    let style: WidgetBackgroundStyle

    static func sample(family: WidgetFamily) -> PetFeedingEntry {
        let pet = PetProfile(
            name: "嘲风",
            species: .dog,
            weightKg: 3.1,
            merFactor: 1.4,
            dailyTargetKcal: 229
        )
        let dryFood = FoodItem(
            name: "三文鱼冻干犬粮",
            suitableFor: .dog,
            category: .dry,
            mode: .ratio,
            manualKcalPer100g: 340,
            directKcalPer100g: 340,
            servingLabel: "1小勺",
            servingGrams: 15
        )
        let wetFood = FoodItem(
            name: "全价犬主食餐包",
            suitableFor: .dog,
            category: .wet,
            mode: .ratio,
            formulaType: .manualME,
            manualKcalPer100g: 105,
            servingLabel: "1袋",
            servingGrams: 40
        )

        let now = Date()
        let todayKey = PetFeedingStore.dayKey(for: now)
        let sampleLogs = [
            FeedingLogEntry(
                id: UUID(),
                petID: pet.id,
                dayKey: todayKey,
                mealSlot: .breakfast,
                foodID: dryFood.id,
                foodName: dryFood.name,
                mode: .ratio,
                category: .dry,
                kcalPer100g: 340,
                proteinPct: 30,
                fatPct: 14,
                carbPct: 32,
                grams: 28,
                note: "",
                createdAt: now.addingTimeInterval(-14400)
            ),
            FeedingLogEntry(
                id: UUID(),
                petID: pet.id,
                dayKey: todayKey,
                mealSlot: .dinner,
                foodID: wetFood.id,
                foodName: wetFood.name,
                mode: .ratio,
                category: .wet,
                kcalPer100g: 105,
                proteinPct: 12,
                fatPct: 5,
                carbPct: 3,
                grams: 80,
                note: "",
                createdAt: now.addingTimeInterval(-3600)
            ),
        ]

        let summary = PetFeedingStore.summary(in: sampleLogs, for: pet.id, on: now)
        let defaultSlot: MealSlot = .snack
        let advice = FeedingDeficitAdvisor.advise(
            pet: pet,
            summary: summary,
            foods: [dryFood, wetFood],
            recentFoodIDs: [wetFood.id, dryFood.id],
            mealSlot: defaultSlot
        )
        let slotSummaries = MealSlot.allCases.map { slot in
            let slotEntries = summary.entries.filter { $0.mealSlot == slot }
            return PetFeedingMealSlotSummary(
                slot: slot,
                grams: slotEntries.reduce(0.0) { $0 + $1.grams },
                kcal: slotEntries.reduce(0.0) { $0 + $1.kcal },
                count: slotEntries.count
            )
        }

        return PetFeedingEntry(
            date: now,
            pet: pet,
            summary: summary,
            advice: advice,
            defaultSlot: defaultSlot,
            mealSummaries: slotSummaries,
            recentEntries: Array(summary.entries.reversed()),
            unavailableReason: .none,
            transparentSlice: nil,
            style: .card
        )
    }
}

struct PetFeedingProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PetFeedingEntry {
        .sample(family: context.family)
    }

    func snapshot(for configuration: PickPetFeedingIntent, in context: Context) async -> PetFeedingEntry {
        let entry = await buildEntry(configuration: configuration, family: context.family, displaySize: context.displaySize)
        if context.isPreview && entry.pet == nil {
            return .sample(family: context.family)
        }
        return entry
    }

    func timeline(for configuration: PickPetFeedingIntent, in context: Context) async -> Timeline<PetFeedingEntry> {
        let entry = await buildEntry(configuration: configuration, family: context.family, displaySize: context.displaySize)
        let now = Date()
        let thirtyMin = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now.addingTimeInterval(1800)
        let tomorrowStart = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? thirtyMin
        let nextRefresh = Swift.min(thirtyMin, tomorrowStart.addingTimeInterval(5))
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }

    private func buildEntry(configuration: PickPetFeedingIntent, family: WidgetFamily, displaySize: CGSize) async -> PetFeedingEntry {
        let now = Date()
        TransparentBackgroundStore.recordDisplaySize(displaySize, family: family)
        let slice = configuration.style == .transparent
            ? TransparentBackgroundStore.load(family: family, positionKey: configuration.position.rawValue)
            : nil
        let defaultSlot = PetFeedingStore.defaultMealSlot(for: now)

        let loadedSnapshot: PetFeedingStore.WidgetSnapshot?
        if TransparentBackgroundStore.appGroupContainerURL != nil {
            loadedSnapshot = PetFeedingStore.loadWidgetSnapshot()
        } else {
            guard EventKitWidgetBridge.isRemindersAuthorized else {
                return PetFeedingEntry(
                    date: now,
                    pet: nil,
                    summary: nil,
                    advice: nil,
                    defaultSlot: defaultSlot,
                    mealSummaries: [],
                    recentEntries: [],
                    unavailableReason: .needsRemindersPermission,
                    transparentSlice: slice,
                    style: configuration.style
                )
            }
            guard let bridgeSnapshot = await EventKitWidgetBridge.loadSnapshot() else {
                return PetFeedingEntry(
                    date: now,
                    pet: nil,
                    summary: nil,
                    advice: nil,
                    defaultSlot: defaultSlot,
                    mealSummaries: [],
                    recentEntries: [],
                    unavailableReason: .awaitingInitialSync,
                    transparentSlice: slice,
                    style: configuration.style
                )
            }
            loadedSnapshot = bridgeSnapshot
        }

        guard let snapshot = loadedSnapshot, !snapshot.pets.isEmpty else {
            return PetFeedingEntry(
                date: now,
                pet: nil,
                summary: nil,
                advice: nil,
                defaultSlot: defaultSlot,
                mealSummaries: [],
                recentEntries: [],
                unavailableReason: .none,
                transparentSlice: slice,
                style: configuration.style
            )
        }

        let targetPet: PetProfile? = {
            if let pickedIDString = configuration.pet?.id,
               let pickedUUID = UUID(uuidString: pickedIDString),
               let found = snapshot.pets.first(where: { $0.id == pickedUUID }) {
                return found
            }
            if let activeID = snapshot.selectedPetID,
               let active = snapshot.pets.first(where: { $0.id == activeID }) {
                return active
            }
            return snapshot.pets.first
        }()

        guard let pet = targetPet else {
            return PetFeedingEntry(
                date: now,
                pet: nil,
                summary: nil,
                advice: nil,
                defaultSlot: defaultSlot,
                mealSummaries: [],
                recentEntries: [],
                unavailableReason: .none,
                transparentSlice: slice,
                style: configuration.style
            )
        }

        let summary = PetFeedingStore.summary(in: snapshot.logs, for: pet.id, on: now)
        let recentIDs = PetFeedingStore.recentFoodIDs(in: snapshot.logs, for: pet.id)
        let advice = FeedingDeficitAdvisor.advise(
            pet: pet,
            summary: summary,
            foods: snapshot.foods,
            recentFoodIDs: recentIDs,
            mealSlot: defaultSlot
        )
        let slotSummaries = MealSlot.allCases.map { slot in
            let slotEntries = summary.entries.filter { $0.mealSlot == slot }
            return PetFeedingMealSlotSummary(
                slot: slot,
                grams: slotEntries.reduce(0.0) { $0 + $1.grams },
                kcal: slotEntries.reduce(0.0) { $0 + $1.kcal },
                count: slotEntries.count
            )
        }

        return PetFeedingEntry(
            date: now,
            pet: pet,
            summary: summary,
            advice: advice,
            defaultSlot: defaultSlot,
            mealSummaries: slotSummaries,
            recentEntries: Array(summary.entries.reversed()),
            unavailableReason: .none,
            transparentSlice: slice,
            style: configuration.style
        )
    }
}

struct PetFeedingWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "PetFeedingWidget",
            intent: PickPetFeedingIntent.self,
            provider: PetFeedingProvider()
        ) { entry in
            PetFeedingWidgetView(entry: entry)
        }
        .configurationDisplayName("宠物进食")
        .description("查看今日喂食热量进度、分餐汇总与缺口喂食建议，支持快捷记一笔")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}
