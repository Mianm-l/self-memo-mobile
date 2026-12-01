import SwiftUI

private enum AppTab: Hashable {
    case today
    case feeding
    case medical
}

@main
struct MouseMemoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var feedingStore = PetFeedingStore()
    @StateObject private var medicalStore = PetMedicalStore()
    @State private var selectedTab: AppTab = .today

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                TodayView()
                    .tabItem {
                        Label("今日待办", systemImage: "checklist")
                    }
                    .tag(AppTab.today)

                PetFeedingView(store: feedingStore)
                    .tabItem {
                        Label("宠物进食", systemImage: "pawprint.fill")
                    }
                    .tag(AppTab.feeding)

                PetMedicalView(feedingStore: feedingStore, medicalStore: medicalStore)
                    .tabItem {
                        Label("宠物病史", systemImage: "cross.case.fill")
                    }
                    .tag(AppTab.medical)
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    feedingStore.reloadFromDiskIfNewer()
                }
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            if medicalStore.stageIncomingPDF(from: url) {
                selectedTab = .medical
            }
            return
        }

        guard url.scheme == "mousememo" else { return }
        if url.host == "feeding" {
            feedingStore.reloadFromDiskIfNewer()
            feedingStore.selectToday()
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let petIDText = components.queryItems?.first(where: { $0.name == "pet" })?.value,
               let petUUID = UUID(uuidString: petIDText),
               feedingStore.pets.contains(where: { $0.id == petUUID }) {
                feedingStore.selectPet(id: petUUID)
            }
            selectedTab = .feeding
        }
    }
}
