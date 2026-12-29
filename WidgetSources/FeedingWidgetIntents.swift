import AppIntents
import Foundation
import WidgetKit

/// 桌面小组件可选的宠物实体
struct FeedingPetEntity: AppEntity {
    static let defaultQuery = FeedingPetQuery()

    let id: String
    let name: String
    let speciesEmoji: String

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "宠物档案")
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(speciesEmoji) \(name)")
    }
}

struct FeedingPetQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [FeedingPetEntity] {
        await allPets().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [FeedingPetEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let pets = await allPets()
        guard !query.isEmpty else { return pets }
        return pets.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    func suggestedEntities() async throws -> [FeedingPetEntity] {
        await allPets()
    }

    private func allPets() async -> [FeedingPetEntity] {
        guard let snapshot = await PetFeedingStore.loadWidgetSnapshotAsync() else { return [] }
        return snapshot.pets.map {
            FeedingPetEntity(
                id: $0.id.uuidString,
                name: $0.name,
                speciesEmoji: $0.species.emoji
            )
        }
    }
}

/// 宠物进食小组件配置（选宠物 + 卡片/透明样式 + 透明定位）
struct PickPetFeedingIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "宠物进食设置"
    static let description = IntentDescription("选择要展示的宠物，不选则跟随 App 当前选中宠物")

    @Parameter(title: "宠物（留空跟随 App）")
    var pet: FeedingPetEntity?

    @Parameter(title: "背景样式", default: WidgetBackgroundStyle.card)
    var style: WidgetBackgroundStyle

    @Parameter(title: "透明定位", default: WidgetTransparentPosition.auto)
    var position: WidgetTransparentPosition
}

/// 小组件内一键记入推荐进食项（单品或两项搭配）
struct QuickLogSuggestedFeedingIntent: AppIntent {
    static let title: LocalizedStringResource = "快捷记入推荐进食"
    static var isDiscoverable: Bool { false }

    @Parameter(title: "宠物ID")
    var petID: String?

    @Parameter(title: "餐次")
    var mealSlotRaw: String?

    @Parameter(title: "食物ID1")
    var primaryFoodID: String?

    @Parameter(title: "克重1")
    var primaryGrams: Double?

    @Parameter(title: "食物ID2")
    var secondaryFoodID: String?

    @Parameter(title: "克重2")
    var secondaryGrams: Double?

    @Parameter(title: "备注")
    var note: String?

    init() {}

    func perform() async throws -> some IntentResult {
        guard let petID,
              let petUUID = UUID(uuidString: petID),
              let primaryFoodID,
              let foodUUID1 = UUID(uuidString: primaryFoodID),
              let grams1 = primaryGrams, grams1 > 0 else {
            return .result()
        }

        let mealSlot = mealSlotRaw.flatMap(MealSlot.init(rawValue:)) ?? PetFeedingStore.defaultMealSlot()
        let entryNote = note ?? ""
        var items: [(foodID: UUID, grams: Double, note: String)] = [
            (foodID: foodUUID1, grams: grams1, note: entryNote)
        ]

        if let secondaryFoodID,
           let foodUUID2 = UUID(uuidString: secondaryFoodID),
           let grams2 = secondaryGrams, grams2 > 0 {
            items.append((foodID: foodUUID2, grams: grams2, note: entryNote))
        }

        _ = await PetFeedingStore.appendWidgetLogEntriesAsync(
            petID: petUUID,
            date: Date(),
            mealSlot: mealSlot,
            items: items
        )
        return .result()
    }
}
