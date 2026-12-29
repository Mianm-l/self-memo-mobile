import SwiftUI
import WidgetKit

struct WalkWidgetEntry: TimelineEntry {
    let date: Date
    let pet: PetProfile?
    let snapshot: WalkWidgetSnapshot?
    let unavailableReason: WidgetBridgeUnavailableReason
    let transparentSlice: UIImage?
    let style: WidgetBackgroundStyle

    static func sample() -> WalkWidgetEntry {
        let pet = PetProfile(
            name: "嘲风",
            species: .dog,
            weightKg: 12.0,
            merFactor: 1.4,
            dailyTargetKcal: 560
        )
        let snapshot = WalkWidgetSnapshot(
            status: .done,
            todayDistanceM: 1850,
            todayDurationS: 1320,
            todayModeratePlusS: 420,
            todaySessionCount: 1,
            lastWalkEnd: Date().addingTimeInterval(-1800),
            weekAverageDistanceM: 1500
        )
        return WalkWidgetEntry(
            date: Date(),
            pet: pet,
            snapshot: snapshot,
            unavailableReason: .none,
            transparentSlice: nil,
            style: .card
        )
    }
}

struct WalkWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WalkWidgetEntry {
        .sample()
    }

    func snapshot(for configuration: PickWalkPetIntent, in context: Context) async -> WalkWidgetEntry {
        let entry = await buildEntry(configuration: configuration, family: context.family, displaySize: context.displaySize)
        if context.isPreview && entry.pet == nil {
            return .sample()
        }
        return entry
    }

    func timeline(for configuration: PickWalkPetIntent, in context: Context) async -> Timeline<WalkWidgetEntry> {
        let entry = await buildEntry(configuration: configuration, family: context.family, displaySize: context.displaySize)
        let now = Date()
        let thirtyMin = Calendar.current.date(byAdding: .minute, value: 30, to: now) ?? now.addingTimeInterval(1800)
        let tomorrowStart = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? thirtyMin
        let nextRefresh = Swift.min(thirtyMin, tomorrowStart.addingTimeInterval(5))
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }

    private func buildEntry(configuration: PickWalkPetIntent, family: WidgetFamily, displaySize: CGSize) async -> WalkWidgetEntry {
        let now = Date()
        TransparentBackgroundStore.recordDisplaySize(displaySize, family: family)
        let slice = configuration.style == .transparent
            ? TransparentBackgroundStore.load(family: family, positionKey: configuration.position.rawValue)
            : nil

        let loadedSnapshot: PetFeedingStore.WidgetSnapshot?
        if TransparentBackgroundStore.appGroupContainerURL != nil {
            loadedSnapshot = PetFeedingStore.loadWidgetSnapshot()
        } else {
            guard EventKitWidgetBridge.isRemindersAuthorized else {
                return WalkWidgetEntry(
                    date: now,
                    pet: nil,
                    snapshot: nil,
                    unavailableReason: .needsRemindersPermission,
                    transparentSlice: slice,
                    style: configuration.style
                )
            }
            guard let bridgeSnapshot = await EventKitWidgetBridge.loadSnapshot() else {
                return WalkWidgetEntry(
                    date: now,
                    pet: nil,
                    snapshot: nil,
                    unavailableReason: .awaitingInitialSync,
                    transparentSlice: slice,
                    style: configuration.style
                )
            }
            loadedSnapshot = bridgeSnapshot
        }

        guard let storeSnapshot = loadedSnapshot, !storeSnapshot.pets.isEmpty else {
            return WalkWidgetEntry(
                date: now,
                pet: nil,
                snapshot: nil,
                unavailableReason: .none,
                transparentSlice: slice,
                style: configuration.style
            )
        }

        let targetPet: PetProfile? = {
            if let pickedIDString = configuration.pet?.id,
               let pickedUUID = UUID(uuidString: pickedIDString),
               let found = storeSnapshot.pets.first(where: { $0.id == pickedUUID }) {
                return found
            }
            if let activeID = storeSnapshot.selectedPetID,
               let active = storeSnapshot.pets.first(where: { $0.id == activeID }) {
                return active
            }
            return storeSnapshot.pets.first
        }()

        guard let pet = targetPet else {
            return WalkWidgetEntry(
                date: now,
                pet: nil,
                snapshot: nil,
                unavailableReason: .none,
                transparentSlice: slice,
                style: configuration.style
            )
        }

        let walkSnapshot = WalkWidgetSnapshotBuilder.make(
            petID: pet.id,
            now: now,
            sessions: storeSnapshot.walkSessions,
            restDayMarks: storeSnapshot.restDayMarks,
            profile: WalkIntensityProfile(pet: pet, now: now)
        )

        return WalkWidgetEntry(
            date: now,
            pet: pet,
            snapshot: walkSnapshot,
            unavailableReason: .none,
            transparentSlice: slice,
            style: configuration.style
        )
    }
}

struct WalkWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "WalkWidget",
            intent: PickWalkPetIntent.self,
            provider: WalkWidgetProvider()
        ) { entry in
            WalkWidgetView(entry: entry)
        }
        .configurationDisplayName("遛狗")
        .description("查看今天遛了多远、走了多久，以及近 7 天日均对比；支持桌面与锁屏")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular, .accessoryInline])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}
