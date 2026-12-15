import SwiftUI

/// 左滑露出的宽度：按钮 64 + 右边距 8
private let walkSwipeRevealWidth: CGFloat = 72

/// 列表行的左滑删除。遛狗的记录列表是 ScrollView 加 LazyVStack，原生 swipeActions 只在 List 里可用，
/// 所以自己做：横向拖动露出后面的删除按钮，过半吸附展开，竖向拖动放行给滚动。
/// 行内容要有和所在卡片一致的不透明底色（secondarySystemGroupedBackground），收起时才能盖住后面的按钮。
/// 行内容不要再自己包 Button：点按统一走这里的 onTap，拖动用 simultaneousGesture，
/// 否则 Button 和 ScrollView 会抢走手势，左滑露不出删除按钮。
/// 删除确认框挂在删除按钮上，iOS 26 的气泡才会对准按钮而不是按整页定位偏到顶部。
struct WalkSwipeableRow<Content: View>: View {
    let rowID: UUID
    /// 整页共享一份「当前展开的行」，保证一次只有一行展开
    @Binding var openRowID: UUID?
    /// 这条记录有同组的其他记录：确认框先问删全部还是只删这一条
    let hasGroupPeers: Bool
    let onTap: () -> Void
    let onDelete: (_ applyToGroup: Bool) -> Void
    @ViewBuilder let content: () -> Content

    @State private var offsetX: CGFloat = 0
    @State private var confirmingDelete = false

    private var isOpen: Bool { openRowID == rowID }

    var body: some View {
        ZStack(alignment: .trailing) {
            deleteButton

            content()
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .contentShape(Rectangle())
                .onTapGesture {
                    if isOpen {
                        close()
                    } else {
                        onTap()
                    }
                }
                .simultaneousGesture(dragGesture)
                .offset(x: offsetX)
                .clipped()
                .onChange(of: isOpen) { _, open in
                    // 另一行展开了，把自己吸回
                    if !open { close() }
                }
        }
    }

    private var deleteButton: some View {
        Button {
            confirmingDelete = true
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
        .confirmationDialog(
            hasGroupPeers ? "删除同一次遛狗的全部记录？" : "删除这条记录？",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            if hasGroupPeers {
                Button("全部删除", role: .destructive) { confirmDelete(applyToGroup: true) }
                Button("只删这一条", role: .destructive) { confirmDelete(applyToGroup: false) }
            } else {
                Button("删除", role: .destructive) { confirmDelete(applyToGroup: false) }
            }
            Button("取消", role: .cancel) {}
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
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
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

    private func confirmDelete(applyToGroup: Bool) {
        confirmingDelete = false
        openRowID = nil
        onDelete(applyToGroup)
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { offsetX = 0 }
    }
}
