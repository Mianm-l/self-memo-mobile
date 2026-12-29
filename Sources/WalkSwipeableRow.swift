import SwiftUI

/// 左滑露出的宽度：按钮 64 + 右边距 8
private let walkSwipeRevealWidth: CGFloat = 72

/// 列表行的左滑删除。遛狗的记录列表是 ScrollView 加 LazyVStack，原生 swipeActions 只在 List 里可用，
/// 所以自己做：横向拖动把行内容的可用宽度收窄、右侧露出删除按钮，过半吸附展开，竖向拖动放行给滚动。
/// 用「收窄内容宽度」而不是「把内容整体左移再裁剪」：左移会把行首的时间/缩略图裁掉，还会让删除按钮压住右侧的 kcal。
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

    /// 当前露出的宽度：0 = 收起，walkSwipeRevealWidth = 完全展开
    @State private var revealedWidth: CGFloat = 0
    @State private var confirmingDelete = false

    private var isOpen: Bool { openRowID == rowID }

    var body: some View {
        HStack(spacing: 0) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isOpen {
                        close()
                    } else {
                        onTap()
                    }
                }
                .simultaneousGesture(dragGesture)

            deleteButton
                .frame(width: revealedWidth, alignment: .trailing)
                .clipped()
                .opacity(revealedWidth > 0.5 ? 1 : 0)
                .allowsHitTesting(revealedWidth > 1)
                .accessibilityHidden(revealedWidth <= 1)
        }
        .frame(minHeight: 44)
        .onChange(of: isOpen) { _, open in
            // 另一行展开了，把自己收回
            if !open { close() }
        }
    }

    private var deleteButton: some View {
        Button {
            confirmingDelete = true
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "trash.fill")
                    .appFont(.system(size: 15, weight: .semibold))
                Text("删除")
                    .appFont(.caption2.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(width: 64, height: 44)
            .background(AppTheme.danger, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.trailing, 8)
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
                let base: CGFloat = isOpen ? walkSwipeRevealWidth : 0
                revealedWidth = min(walkSwipeRevealWidth, max(0, base - value.translation.width))
            }
            .onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                let base: CGFloat = isOpen ? walkSwipeRevealWidth : 0
                let final = base - value.translation.width
                if final > walkSwipeRevealWidth / 2 {
                    openRowID = rowID
                    withAnimation(.easeOut(duration: 0.18)) { revealedWidth = walkSwipeRevealWidth }
                } else {
                    openRowID = nil
                    withAnimation(.easeOut(duration: 0.18)) { revealedWidth = 0 }
                }
            }
    }

    private func confirmDelete(applyToGroup: Bool) {
        confirmingDelete = false
        openRowID = nil
        revealedWidth = 0
        onDelete(applyToGroup)
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.18)) { revealedWidth = 0 }
    }
}

/// 「已删除 · 撤销」轻提示（§11.2）：仿自动导入提示条的样式。5 秒由 store 自动收掉，
/// 点撤销立刻放回，点 × 提前结束；主页和统计页共用
struct WalkUndoDeleteBanner: View {
    let count: Int
    let onUndo: () -> Void
    let onDismiss: () -> Void

    private var label: String {
        count == 1 ? "已删除 1 条记录 · 5 秒内可撤销" : "已删除 \(count) 条记录 · 5 秒内可撤销"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "trash.circle.fill")
                .appFont(.subheadline)
                .foregroundStyle(AppTheme.danger)
            Text(label)
                .appFont(.footnote.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("撤销") {
                onUndo()
            }
            .appFont(.caption2.weight(.semibold))
            .foregroundStyle(AppTheme.danger)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(AppTheme.soft(AppTheme.danger, opacity: 0.16), in: Capsule())
            .buttonStyle(.plain)
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .appFont(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            AppTheme.soft(AppTheme.danger, opacity: 0.10),
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }
}
