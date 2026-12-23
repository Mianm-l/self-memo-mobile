import SwiftUI

/// 全局宠物切换条：进食 / 遛狗 / 病史三个页签共用同一套交互与选中态。
/// 选中结果写回 `PetFeedingStore.selectedPetID`，各页签与小组件「跟随 App」同步生效。
struct GlobalPetSwitcherStrip: View {
    @ObservedObject var store: PetFeedingStore
    /// 选中态强调色（各页签传入自己的主题色）
    var tint: Color = AppTheme.brand
    /// 正在记录遛狗的宠物 ID；有值时该宠物显示红点
    var recordingPetID: UUID? = nil
    /// 宠物名右侧的小标签（如「75%」「3诊·5单」）
    var badgeText: (PetProfile) -> String? = { _ in nil }
    /// 宠物名右侧的状态圆点（如进食进度色）
    var statusDotColor: (PetProfile) -> Color? = { _ in nil }
    /// 返回非空文案时先弹确认再切换（如遛狗记录进行中）
    var confirmMessage: (PetProfile) -> String? = { _ in nil }
    /// 末尾的「添加宠物」虚线胶囊；nil 不显示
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
                        Label("添加", systemImage: "plus")
                            .appFont(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(AppTheme.cardBackground, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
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
        let badge = badgeText(pet)
        let dot = statusDotColor(pet)

        return HStack(spacing: 5) {
            Text("\(pet.species.emoji) \(pet.name)")
                .appFont(.caption.weight(.semibold))
            if isRecording {
                Circle()
                    .fill(AppTheme.danger)
                    .frame(width: 6, height: 6)
            }
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
            }
            if let badge, !badge.isEmpty {
                Text(badge)
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(
            isSelected ? AppTheme.soft(tint, opacity: 0.16) : AppTheme.cardBackground,
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(isSelected ? tint : Color.clear, lineWidth: 1.2)
        )
        .contentShape(Capsule())
    }
}
