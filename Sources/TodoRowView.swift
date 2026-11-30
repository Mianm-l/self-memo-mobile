import SwiftUI

/// 一条待办的行视图:待办=分类色空心圆,已完成=薄荷绿底打勾+删除线;支持时间/逾期标与分类前缀。
/// 字号统一为 12 / 14 两档。
struct TodoRowView: View {
    let title: String
    let done: Bool
    var compact: Bool = false
    var lockScreen: Bool = false
    var liveActivity: Bool = false
    var circleColor: Color? = nil
    var timeTag: String? = nil
    var isOverdue: Bool = false
    var listPrefix: String? = nil

    private static let mintGreen = Color(hex: "#10B981")

    var body: some View {
        let strokeColor: Color = done
            ? (lockScreen ? Color.white.opacity(0.45) : Self.mintGreen)
            : (lockScreen ? .primary : (circleColor ?? Color.accentColor))
        let circleSize: CGFloat = lockScreen ? 12 : (compact ? 14 : (liveActivity ? 16 : 18))
        let lineWidth: CGFloat = lockScreen ? 1.2 : (compact ? 1.4 : 1.7)
        let checkFontSize: CGFloat = lockScreen ? 7 : (compact ? 8 : (liveActivity ? 9 : 10))
        let titleFont: Font = (lockScreen || compact) ? .system(size: 12) : .system(size: 14)
        let spacing: CGFloat = (lockScreen || compact) ? 6 : 8
        let displayTitle = (listPrefix.map { $0.isEmpty ? title : "[\($0)] \(title)" }) ?? title

        HStack(alignment: .center, spacing: spacing) {
            ZStack {
                if done && !lockScreen {
                    Circle()
                        .fill(Self.mintGreen.opacity(0.14))
                }
                Circle()
                    .strokeBorder(strokeColor, lineWidth: lineWidth)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: checkFontSize, weight: .bold))
                        .foregroundStyle(lockScreen ? AnyShapeStyle(.secondary) : AnyShapeStyle(Self.mintGreen))
                }
            }
            .frame(width: circleSize, height: circleSize)

            Text(displayTitle)
                .font(titleFont)
                .strikethrough(done, color: .secondary)
                .lineLimit(1)
                .foregroundStyle(done ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))

            if !done, !lockScreen, let timeTag {
                Spacer(minLength: 4)
                timeBadge(timeTag)
            }
        }
        .padding(.vertical, lockScreen ? 1.5 : (compact ? 2 : (liveActivity ? 1.5 : 3)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func timeBadge(_ text: String) -> some View {
        if isOverdue {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                .lineLimit(1)
        } else {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
