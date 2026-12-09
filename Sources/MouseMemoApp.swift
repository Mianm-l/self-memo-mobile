import SwiftUI

private enum AppTab: Hashable {
    case today
    case feeding
    case medical
    case health
    case voiceMemo
}

@main
struct MouseMemoApp: App {
    @UIApplicationDelegateAdaptor(PetHealthAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var feedingStore = PetFeedingStore()
    @StateObject private var medicalStore = PetMedicalStore()
    @StateObject private var voiceMemoStore = VoiceMemoStore()
    @StateObject private var healthStore = PetHealthStore()
    @ObservedObject private var pushBridge = PetHealthPushBridge.shared
    @State private var selectedTab: AppTab = .today

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                TodayView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    healthStore: healthStore,
                    voiceMemoStore: voiceMemoStore
                )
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

                PetHealthView(feedingStore: feedingStore, healthStore: healthStore)
                    .tabItem {
                        Label("健康监测", systemImage: "waveform.path.ecg")
                    }
                    .tag(AppTab.health)

                VoiceMemoView(store: voiceMemoStore)
                    .tabItem {
                        Label("语音备忘", systemImage: "mic.fill")
                    }
                    .tag(AppTab.voiceMemo)
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    feedingStore.reloadFromDiskIfNewer()
                    healthStore.reloadFromDiskIfNewer()
                }
            }
            .onChange(of: pushBridge.tapTick) { _, _ in
                // 点开异常推送时直接落到健康监测页，具体宠物由 PetHealthView 按 pendingLink 选中
                selectedTab = .health
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            if medicalStore.stageIncomingPDF(from: url) {
                selectedTab = .medical
            } else if voiceMemoStore.stageIncomingAudio(from: url) {
                selectedTab = .voiceMemo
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
        } else if url.host == "voicememo" {
            selectedTab = .voiceMemo
        } else if url.host == "pethealth" {
            healthStore.reloadFromDiskIfNewer()
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let petIDText = components.queryItems?.first(where: { $0.name == "pet" })?.value,
               let petUUID = UUID(uuidString: petIDText),
               feedingStore.pets.contains(where: { $0.id == petUUID }) {
                pushBridge.requestHealthTab(petID: petUUID)
            }
            selectedTab = .health
        }
    }
}
