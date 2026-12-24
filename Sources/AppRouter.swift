import SwiftUI

/// 底部 5 个页签
enum AppTab: String, CaseIterable, Identifiable {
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

/// 全局导航路由：统一管理当前页签，供搜索/时间线跨页签跳转
final class AppRouter: ObservableObject {
    @Published var selectedTab: AppTab = .today
}
