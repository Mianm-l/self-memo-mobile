import SwiftUI

@main
struct MouseMemoApp: App {
    @StateObject private var feedingStore = PetFeedingStore()
    @StateObject private var medicalStore = PetMedicalStore()

    var body: some Scene {
        WindowGroup {
            TabView {
                TodayView()
                    .tabItem {
                        Label("今日待办", systemImage: "checklist")
                    }

                PetFeedingView(store: feedingStore)
                    .tabItem {
                        Label("宠物进食", systemImage: "pawprint.fill")
                    }

                PetMedicalView(feedingStore: feedingStore, medicalStore: medicalStore)
                    .tabItem {
                        Label("宠物病史", systemImage: "cross.case.fill")
                    }
            }
        }
    }
}
