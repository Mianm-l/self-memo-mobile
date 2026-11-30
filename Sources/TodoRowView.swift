import SwiftUI

/// 一条待办的行视图:待办=空心圆,已完成=置灰+圆内打勾。
/// compact 用于桌面小组件;lockScreen 用于锁屏小组件;liveActivity 用于锁屏实时活动卡片。
struct TodoRowView: View {
    let title: String
    let done: Bool
    var compact: Bool = false
    var lockScreen: Bool = false
    var liveActivity: Bool = false
    /// 传入分类颜色时,待办空心圆用分类色;否则用强调色
    var circleColor: Color? = nil

    var body: some View {
        let stroke: Color = done ? .secondary : (lockScreen ? .primary : (circleColor ?? Color.accentColor))
        let circleSize: CGFloat = lockScreen ? 11 : (compact ? 13 : (liveActivity ? 15 : 18))
        let lineWidth: CGFloat = lockScreen ? 1.1 : (compact ? 1.2 : 1.5)
        let checkFontSize: CGFloat = lockScreen ? 6.5 : (compact ? 7 : (liveActivity ? 8.5 : 10))
        let titleFont: Font = lockScreen ? .system(size: 11.5) : (compact ? .system(size: 11.5) : (liveActivity ? .system(size: 13.5) : .body))
        let spacing: CGFloat = (lockScreen || compact) ? 5 : (liveActivity ? 7 : 8)

        HStack(alignment: .top, spacing: spacing) {
            ZStack {
                Circle()
                    .strokeBorder(stroke.opacity(done ? 0.9 : 1), lineWidth: lineWidth)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: checkFontSize, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: circleSize, height: circleSize)
            .padding(.top, (lockScreen || compact) ? 1.5 : 2)
            Text(title)
                .font(titleFont)
                .lineLimit(1)
                .foregroundStyle(done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
