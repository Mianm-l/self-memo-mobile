import AppIntents
import Foundation
import WidgetKit

/// 遛狗小组件配置（选宠物 + 卡片/透明样式 + 透明定位），宠物留空跟随 App 当前选中宠物
struct PickWalkPetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "遛狗小组件设置"
    static let description = IntentDescription("选择要展示的宠物，不选则跟随 App 当前选中宠物")

    @Parameter(title: "宠物（留空跟随 App）")
    var pet: FeedingPetEntity?

    @Parameter(title: "背景样式", default: WidgetBackgroundStyle.card)
    var style: WidgetBackgroundStyle

    @Parameter(title: "透明定位", default: WidgetTransparentPosition.auto)
    var position: WidgetTransparentPosition
}
