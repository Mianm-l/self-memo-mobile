import SwiftUI

/// 全局宠物切换条（UI 4.0 清屿宠记）：
/// - 彻底移除与底部 5 页签重复的脉冲跳转条，去掉厚重白卡外壳，改为直接浮在画布上的极简单行头像胶囊；
/// - 传入 `progressRatio` 时，在宠物圆形头像外圈绘制 2pt 细腻进度环，直观呈现当日进度；
/// - 选中结果写回 `PetFeedingStore.selectedPetID`，各页签与小组件「跟随 App」同步生效。
struct GlobalPetSwitcherStrip: View {
    @ObservedObject var store: PetFeedingStore
    /// 选中态强调色（统一传入主色 `AppTheme.brand`）
    var tint: Color = AppTheme.brand
    /// 正在记录遛狗的宠物 ID；有值时该宠物头像角标显示冷绯红录点
    var recordingPetID: UUID? = nil
    /// 头像外圈进度环（0...1），nil 时不画外环（进食页传入今日热量完成比）
    var progressRatio: (PetProfile) -> Double? = { _ in nil }
    /// 宠物名右侧的小标签（如「28%」「3诊·5单」）；配合 `hidesBadgeWhenSelected` 避免与 Hero 主数字重复
    var badgeText: (PetProfile) -> String? = { _ in nil }
    /// 选中态是否隐藏右侧小标签（默认 false；进食页传 true 让「19%」唯一聚焦在 Hero 圆环）
    var hidesBadgeWhenSelected: Bool = false
    /// 宠物名右侧的状态圆点（如进食达标状态色）
    var statusDotColor: (PetProfile) -> Color? = { _ in nil }
    /// 返回非空文案时先弹确认再切换（如遛狗记录进行中）
    var confirmMessage: (PetProfile) -> String? = { _ in nil }
    /// 末尾的「添加宠物」虚线圆钮；nil 不显示
    var onAdd: (() -> Void)? = nil

    @State private var pendingPet: PetProfile?

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { pendingPet != nil },
            set: { if !$0 { pendingPet = nil } }
        )
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    if store.pets.count > 1 {
                        Button {
                            requestSwitch(to: pet)
                        } label: {
                            chip(for: pet)
                        }
                        .buttonStyle(.plain)
                    } else {
                        chip(for: pet)
                    }
                }

                if let onAdd {
                    Button(action: onAdd) {
                        Image(systemName: "plus")
                            .appFont(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .overlay(
                                Circle().strokeBorder(
                                    AppTheme.dashedLine,
                                    style: StrokeStyle(lineWidth: 1.1, dash: [4, 3])
                                )
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加宠物")
                }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 1)
        }
        .alert("切换宠物", isPresented: confirmBinding, presenting: pendingPet) { pet in
            Button("取消", role: .cancel) {
                pendingPet = nil
            }
            Button("仍然切换") {
                store.selectPet(id: pet.id)
                pendingPet = nil
            }
        } message: { pet in
            Text(confirmMessage(pet) ?? "")
        }
    }

    private func requestSwitch(to pet: PetProfile) {
        guard pet.id != store.activePet?.id else { return }
        if let message = confirmMessage(pet), !message.isEmpty {
            pendingPet = pet
            return
        }
        store.selectPet(id: pet.id)
    }

    private func chip(for pet: PetProfile) -> some View {
        let isSelected = pet.id == store.activePet?.id
        let isRecording = recordingPetID == pet.id
        let badge = (isSelected && hidesBadgeWhenSelected) ? nil : badgeText(pet)
        let dot = statusDotColor(pet)
        let ratio = progressRatio(pet)

        return HStack(spacing: 7) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    if let ratio {
                        let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
                        Circle()
                            .stroke(AppTheme.trackFill, lineWidth: 2.2)
                            .frame(width: 31, height: 31)
                        Circle()
                            .trim(from: 0, to: clamped)
                            .stroke(
                                isSelected ? tint : AppTheme.neutralData,
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .frame(width: 31, height: 31)
                    }
                    PetAvatarView(species: pet.species, size: ratio != nil ? 25 : 27)
                }
                .frame(width: ratio != nil ? 31 : 27, height: ratio != nil ? 31 : 27)

                if isRecording {
                    Circle()
                        .fill(AppTheme.danger)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(AppTheme.cardBackground, lineWidth: 1.2))
                        .offset(x: 2, y: -1)
                }
            }

            Text(pet.name)
                .appFont(.subheadline.weight(isSelected ? .bold : .semibold))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .lineLimit(1)

            if let dot, !isSelected {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
            }

            if let badge, !badge.isEmpty {
                Text(badge)
                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? tint : Color.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 5)
        .padding(.trailing, 12)
        .padding(.vertical, 4)
        .background(
            isSelected ? AppTheme.cardBackground : AppTheme.innerFill.opacity(0.75),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                isSelected ? tint.opacity(0.32) : Color.clear,
                lineWidth: 1
            )
        )
        .shadow(
            color: isSelected ? AppTheme.cardShadow : Color.clear,
            radius: isSelected ? 7 : 0,
            x: 0,
            y: isSelected ? 2 : 0
        )
        .contentShape(Capsule())
    }
}
