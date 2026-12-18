import SwiftUI
import UIKit

/// 保留向后兼容常量（原 84pt 自绘浮栏避让，现由原生 TabView 自动提供系统安全区，仅留轻度呼吸间距）。
let appTabBarBottomClearance: CGFloat = AppTheme.tabBarClearance

private enum AppTab: String, CaseIterable, Identifiable {
    case today
    case feeding
    case walk
    case medical
    case voiceMemo

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "待办"
        case .feeding: return "进食"
        case .walk: return "遛狗"
        case .medical: return "病史"
        case .voiceMemo: return "语音"
        }
    }

    var icon: String {
        switch self {
        case .today: return "checklist"
        case .feeding: return "pawprint.fill"
        case .walk: return "figure.walk"
        case .medical: return "cross.case.fill"
        case .voiceMemo: return "mic.fill"
        }
    }
}

@main
struct MouseMemoApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var feedingStore: PetFeedingStore
    @StateObject private var walkImporter: HealthWorkoutImporter
    @StateObject private var walkTracking: WalkTrackingManager
    @StateObject private var medicalStore = PetMedicalStore()
    @StateObject private var voiceMemoStore = VoiceMemoStore()
    @StateObject private var fontStore = FontSizeStore.shared
    @State private var selectedTab: AppTab = .today
    @State private var showingSettings = false

    init() {
        // 定位诊断样本只在临时目录：启动时清掉上一次的（方案 §6.6）
        WalkLocationDiagnostics.prepareForLaunch()
        // 上次进程被杀后遗留的遛狗实时活动卡片，启动时收掉（此时跟踪器必然空闲）
        WalkLiveActivityManager.endOrphans()
        // 手表导入器和定位跟踪器都挂在进食 store 上（遛狗记录存在同一份数据里），在这里一起建
        let store = PetFeedingStore()
        _feedingStore = StateObject(wrappedValue: store)
        _walkImporter = StateObject(wrappedValue: HealthWorkoutImporter(store: store))
        _walkTracking = StateObject(wrappedValue: WalkTrackingManager(store: store))
    }

    var body: some Scene {
        WindowGroup {
            let hasSettingsNotice = !DataFileRecovery.saveFailures().isEmpty
                || !DataFileRecovery.unreadableNotices().isEmpty

            // 方案 A：5 个高频核心页签使用系统原生 TabView（iOS 26+ 自动呈高透 Liquid Glass 悬浮胶囊），
            // 「设置」收敛至各页签顶栏右上角 ⚙️ 按钮唤起
            TabView(selection: $selectedTab) {
                TodayView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore
                )
                .tabItem {
                    Label(AppTab.today.title, systemImage: AppTab.today.icon)
                }
                .tag(AppTab.today)

                PetFeedingView(store: feedingStore)
                    .tabItem {
                        Label(AppTab.feeding.title, systemImage: AppTab.feeding.icon)
                    }
                    .tag(AppTab.feeding)

                WalkHomeView(
                    store: feedingStore,
                    medicalStore: medicalStore,
                    tracking: walkTracking,
                    importer: walkImporter
                )
                .tabItem {
                    Label(AppTab.walk.title, systemImage: AppTab.walk.icon)
                }
                .tag(AppTab.walk)

                PetMedicalView(feedingStore: feedingStore, medicalStore: medicalStore)
                    .tabItem {
                        Label(AppTab.medical.title, systemImage: AppTab.medical.icon)
                    }
                    .tag(AppTab.medical)

                VoiceMemoView(store: voiceMemoStore)
                    .tabItem {
                        Label(AppTab.voiceMemo.title, systemImage: AppTab.voiceMemo.icon)
                    }
                    .tag(AppTab.voiceMemo)
            }
            .tint(AppTheme.brand)
            .environment(\.appFontScale, fontStore.scale)
            .environment(\.openAppSettings, { showingSettings = true })
            .environment(\.hasSettingsAlert, hasSettingsNotice)
            .sheet(isPresented: $showingSettings) {
                SettingsView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore,
                    walkImporter: walkImporter,
                    walkTracking: walkTracking,
                    showsDoneButton: true
                )
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    feedingStore.reloadFromDiskIfNewer()
                    // 回到前台查一次手表训练。后台推送在免费账号侧载下用不了，只能这样现查
                    walkImporter.refresh()
                }
            }
            // 释放常驻内存的本地语音识别模型（约 226 MB），下次转写时再加载
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                VoiceSenseVoiceEngine.releaseCachedRecognizer()
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        showingSettings = false
        if url.isFileURL {
            if medicalStore.stageIncomingPDF(from: url) {
                selectedTab = .medical
            } else if voiceMemoStore.stageIncomingAudio(from: url) {
                selectedTab = .voiceMemo
            }
            return
        }

        guard url.scheme == TransparentBackgroundStore.urlScheme else { return }
        if url.host == "walk" {
            selectedTab = .walk
        } else if url.host == "feeding" {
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
