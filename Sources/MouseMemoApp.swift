import SwiftUI
import UIKit

private enum AppTab: Hashable {
    case today
    case feeding
    case medical
    case voiceMemo
    case settings
}

@main
struct MouseMemoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var feedingStore = PetFeedingStore()
    @StateObject private var medicalStore = PetMedicalStore()
    @StateObject private var voiceMemoStore = VoiceMemoStore()
    @State private var selectedTab: AppTab = .today

    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                TodayView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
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

                VoiceMemoView(store: voiceMemoStore)
                    .tabItem {
                        Label("语音备忘", systemImage: "mic.fill")
                    }
                    .tag(AppTab.voiceMemo)

                SettingsView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore
                )
                    .tabItem {
                        Label("设置", systemImage: "gearshape")
                    }
                    .tag(AppTab.settings)
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    feedingStore.reloadFromDiskIfNewer()
                }
            }
            // 释放常驻内存的本地语音识别模型（约 226 MB），下次转写时再加载
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                VoiceSenseVoiceEngine.releaseCachedRecognizer()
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

        guard url.scheme == TransparentBackgroundStore.urlScheme else { return }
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
        }
    }
}
