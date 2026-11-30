import SwiftUI

/// 一条待办的行视图:待办=空心圆,已完成=置灰+圆内打勾。
/// compact 用于小组件的紧凑排版。
struct TodoRowView: View {
    let title: String
    let done: Bool
    var compact: Bool = false
    /// 传入分类颜色时,待办空心圆用分类色;否则用强调色
    var circleColor: Color? = nil

    var body: some View {
        let stroke = done ? Color.secondary : (circleColor ?? Color.accentColor)
        HStack(alignment: .top, spacing: compact ? 5 : 8) {
            ZStack {
                Circle()
                    .strokeBorder(stroke.opacity(done ? 0.9 : 1), lineWidth: compact ? 1.2 : 1.5)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: compact ? 7 : 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: compact ? 13 : 18, height: compact ? 13 : 18)
            .padding(.top, compact ? 1.5 : 2)
            Text(title)
                .font(compact ? .system(size: 11.5) : .body)
                .lineLimit(1)
                .foregroundStyle(done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
    }
}
