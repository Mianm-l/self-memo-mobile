import SwiftUI
import UIKit

/// 底部标签栏在内容上占掉的高度：胶囊 58 + 上下内边距 8 + 留白 18。
/// 标签栏以 overlay 悬浮在内容之上，不再向页面下发安全区：所有可滚动页面（六个页签根页 + 压栈二级页）
/// 都要自己给滚动内容补这份下边距（`.appTabBarBottomInset()` / Settings 的 List 用 contentMargins），
/// 否则页面底部内容会被标签栏盖住。
let appTabBarBottomClearance: CGFloat = AppTheme.tabBarClearance

private enum AppTab: String, CaseIterable, Identifiable {
    case today
    case feeding
    case walk
    case medical
    case voiceMemo
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日待办"
        case .feeding: return "宠物进食"
        case .walk: return "遛狗"
        case .medical: return "宠物病史"
        case .voiceMemo: return "语音备忘"
        case .settings: return "设置"
        }
    }

    var icon: String {
        switch self {
        case .today: return "checklist"
        case .feeding: return "pawprint.fill"
        case .walk: return "figure.walk"
        case .medical: return "cross.case.fill"
        case .voiceMemo: return "mic.fill"
        case .settings: return "gearshape"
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
    @State private var selectedTab: AppTab = .today
    /// 首次切到某个页签才创建它的视图，之后一直留在 ZStack 里保留状态（同系统 TabView 的懒加载）
    @State private var visitedTabs: Set<AppTab> = [.today]
    @State private var isKeyboardVisible = false

    init() {
        // 定位诊断样本只在临时目录：启动时清掉上一次的（方案 §6.6）
        WalkLocationDiagnostics.prepareForLaunch()
        // 手表导入器和定位跟踪器都挂在进食 store 上（遛狗记录存在同一份数据里），在这里一起建
        let store = PetFeedingStore()
        _feedingStore = StateObject(wrappedValue: store)
        _walkImporter = StateObject(wrappedValue: HealthWorkoutImporter(store: store))
        _walkTracking = StateObject(wrappedValue: WalkTrackingManager(store: store))
    }

    var body: some Scene {
        WindowGroup {
            // 系统 TabView 在 iPhone 上最多显示 5 个页签，第 6 个会被自动塞进系统「更多」页且无法定制；
            // 这里改成自绘的 6 项底部标签栏，6 个模块都留在一级导航
            ZStack {
                tabContent
            }
            .background(AppTheme.pageBackground.ignoresSafeArea())
            // 标签栏用 overlay 悬浮在内容之上，各页自己用 appTabBarBottomInset() 给滚动内容留 84pt：
            // 外层 safeAreaInset 的底部安全区在部分系统版本上不会传给页内的 NavigationStack（根页和压栈页都拿不到），
            // 会出现所有页签底部内容被标签栏盖住的问题
            .overlay(alignment: .bottom) {
                if !isKeyboardVisible {
                    AppTabBar(selection: Binding(
                        get: { selectedTab },
                        set: { selectTab($0) }
                    ))
                    .padding(.top, 4)
                }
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
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isKeyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isKeyboardVisible = false
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        ZStack {
            if visitedTabs.contains(.today) {
                tabPage(TodayView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore
                ), tab: .today)
            }

            if visitedTabs.contains(.feeding) {
                tabPage(PetFeedingView(store: feedingStore), tab: .feeding)
            }

            if visitedTabs.contains(.walk) {
                tabPage(WalkHomeView(
                    store: feedingStore,
                    medicalStore: medicalStore,
                    tracking: walkTracking,
                    importer: walkImporter
                ), tab: .walk)
            }

            if visitedTabs.contains(.medical) {
                tabPage(PetMedicalView(feedingStore: feedingStore, medicalStore: medicalStore), tab: .medical)
            }

            if visitedTabs.contains(.voiceMemo) {
                tabPage(VoiceMemoView(store: voiceMemoStore), tab: .voiceMemo)
            }

            if visitedTabs.contains(.settings) {
                tabPage(SettingsView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    voiceMemoStore: voiceMemoStore,
                    walkImporter: walkImporter,
                    walkTracking: walkTracking
                ), tab: .settings)
            }
        }
    }

    private func tabPage<Content: View>(_ content: Content, tab: AppTab) -> some View {
        let isActive = selectedTab == tab
        // 各页签自己带 NavigationStack（WalkHomeView 在 body 里包了一层）：
        // 这里再包一层会嵌套两个 NavigationStack，内层拿不到外层 safeAreaInset 的底部安全区（内容被标签栏盖住），
        // 语音备忘的 .searchable 也会多出一个贴底的搜索气泡
        return content
            .opacity(isActive ? 1 : 0)
            .allowsHitTesting(isActive)
            .accessibilityHidden(!isActive)
            .zIndex(isActive ? 1 : 0)
    }

    private func selectTab(_ tab: AppTab) {
        guard selectedTab != tab else { return }
        visitedTabs.insert(tab)
        selectedTab = tab
    }

    private func handleIncomingURL(_ url: URL) {
        if url.isFileURL {
            if medicalStore.stageIncomingPDF(from: url) {
                selectTab(.medical)
            } else if voiceMemoStore.stageIncomingAudio(from: url) {
                selectTab(.voiceMemo)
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
            selectTab(.feeding)
        } else if url.host == "voicememo" {
            selectTab(.voiceMemo)
        }
    }
}

/// 自绘 6 项底部标签栏：玻璃胶囊 + 选中蓝色药丸，样式对齐 iOS 27 系统标签栏
private struct AppTabBar: View {
    @Binding var selection: AppTab
    @Namespace private var pillNamespace

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 5)
        // 高度必须写死：栏在底部悬浮容器里没有任何高度约束时会被提案撑到整屏高，
        // 材质胶囊跟着变成盖住全屏的大椭圆（139 测试包真机翻车现场）；写死后提案再大也不受影响
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: Color.black.opacity(0.12), radius: 16, x: 0, y: 6)
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private func tabButton(_ tab: AppTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard selection != tab else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            withAnimation(.snappy(duration: 0.22)) {
                selection = tab
            }
        } label: {
            ZStack {
                if isSelected {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.14))
                        .matchedGeometryEffect(id: "selectedTabPill", in: pillNamespace)
                }

                VStack(spacing: 3) {
                    Image(systemName: tab.icon)
                        .font(.system(size: 18, weight: .semibold))
                        .frame(height: 22)
                    Text(tab.title)
                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                .padding(.vertical, 8)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
