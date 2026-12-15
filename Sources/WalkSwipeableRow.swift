import SwiftUI

/// 左滑露出的宽度：按钮 64 + 右边距 8
private let walkSwipeRevealWidth: CGFloat = 72

/// 列表行的左滑删除。遛狗的记录列表是 ScrollView 加 LazyVStack，原生 swipeActions 只在 List 里可用，
/// 所以自己做：横向拖动露出后面的删除按钮，过半吸附展开，竖向拖动放行给滚动。
/// 行内容要有和所在卡片一致的不透明底色（secondarySystemGroupedBackground），收起时才能盖住后面的按钮。
/// 露出宽度用文件级常量：泛型类型不能带静态存储属性，实例成员又不能用 Self. 前缀访问。
struct WalkSwipeableRow<Content: View>: View {
    let rowID: UUID
    /// 整页共享一份「当前展开的行」，保证一次只有一行展开
    @Binding var openRowID: UUID?
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offsetX: CGFloat = 0

    private var isOpen: Bool { openRowID == rowID }

    var body: some View {
        ZStack(alignment: .trailing) {
            Button {
                openRowID = nil
                onDelete()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text("删除")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(width: 64, height: 44)
                .background(Color.red, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.trailing, 8)
            .opacity(offsetX < -1 ? 1 : 0)

            content()
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .overlay {
                    // 展开时挡住内容自己的点击：点一下吸回，不进详情
                    if isOpen {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { close() }
                    }
                }
                .offset(x: offsetX)
                .clipped()
                .gesture(dragGesture)
                .onChange(of: isOpen) { _, open in
                    // 另一行展开了，把自己吸回
                    if !open { close() }
                }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { value in
                // 竖向位移更大时不跟手，让 ScrollView 接管滚动
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let base: CGFloat = isOpen ? -walkSwipeRevealWidth : 0
                offsetX = min(0, max(-walkSwipeRevealWidth - 30, base + value.translation.width))
            }
            .onEnded { value in
                let base: CGFloat = isOpen ? -walkSwipeRevealWidth : 0
                let final = base + value.translation.width
                if final < -walkSwipeRevealWidth / 2 {
                    openRowID = rowID
                    withAnimation(.easeOut(duration: 0.18)) { offsetX = -walkSwipeRevealWidth }
                } else {
                    openRowID = nil
                    withAnimation(.easeOut(duration: 0.18)) { offsetX = 0 }
                }
            }
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { offsetX = 0 }
    }
}
