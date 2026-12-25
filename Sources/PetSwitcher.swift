import SwiftUI

/// 全局宠物切换条：进食 / 遛狗 / 病史三个页签共用同一套交互、选中态与跨页脉冲联动。
/// 选中结果写回 `PetFeedingStore.selectedPetID`，各页签与小组件「跟随 App」同步生效；
/// 传入 `currentTab` 时，底部自动展示「今日进食 · 今日遛狗 · 病史关注」脉冲胶囊，一键直达对应页签。
struct GlobalPetSwitcherStrip: View {
    @Environment(\.switchAppTab) private var switchAppTab

    @ObservedObject var store: PetFeedingStore
    /// 选中态强调色（各页签传入自己的主题色）
    var tint: Color = AppTheme.brand
    /// 当前所在页签（传入 `.feeding / .walk / .medical` 时启用跨页签状态脉冲条）
    var currentTab: AppTab? = nil
    /// 可选病史数据源，用于展示当前宠物的用药/异常状态脉冲
    var medicalStore: PetMedicalStore? = nil
    /// 正在记录遛狗的宠物 ID；有值时该宠物显示朱砂红点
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
        Group {
            if let currentTab, let activePet = store.activePet {
                VStack(alignment: .leading, spacing: 7) {
                    petRow
                    AppDashedDivider()
                    pulseStrip(for: activePet, currentTab: currentTab)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(
                    AppTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(AppTheme.cardBorder, lineWidth: 0.6)
                )
                .shadow(color: AppTheme.cardShadow, radius: 7, x: 0, y: 2)
            } else {
                petRow
            }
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

    private var petRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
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
                            .padding(.vertical, 5.5)
                            .background(Color.clear, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    AppTheme.dashedLine,
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func pulseStrip(for pet: PetProfile, currentTab: AppTab) -> some View {
        HStack(spacing: 6) {
            feedingPulsePill(for: pet, isCurrent: currentTab == .feeding)
            walkPulsePill(for: pet, isCurrent: currentTab == .walk)
            if let medicalStore {
                MedicalPulsePill(
                    medicalStore: medicalStore,
                    pet: pet,
                    isCurrent: currentTab == .medical,
                    onTap: { switchAppTab(.medical) }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func feedingPulsePill(for pet: PetProfile, isCurrent: Bool) -> some View {
        let summary = store.summary(for: pet.id, on: store.selectedDate)
        let target = Swift.max(1, pet.dailyTargetKcal)
        let pct = Int(((summary.totalKcal / target) * 100).rounded())
        let label = summary.totalKcal <= 0 ? "🥣 待记食" : "🥣 进食 \(pct)%"
        let pillTint: Color = summary.totalKcal <= 0
            ? AppTheme.neutralData
            : (pct >= 90 && pct <= 110 ? AppTheme.success : (pct > 110 ? AppTheme.warning : AppTheme.brand))

        return PulseCapsuleButton(
            text: label,
            tint: pillTint,
            isCurrent: isCurrent,
            showsArrow: !isCurrent
        ) {
            if !isCurrent {
                switchAppTab(.feeding)
            }
        }
    }

    private func walkPulsePill(for pet: PetProfile, isCurrent: Bool) -> some View {
        let isRecordingThisPet = recordingPetID == pet.id
        let sessions = store.walkSessions(for: pet.id, on: store.selectedDate)
        let restMark = store.restDayMark(for: pet.id, on: store.selectedDate)
        let totalDistance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }

        let label: String
        let pillTint: Color
        if isRecordingThisPet {
            label = "🐾 记录中"
            pillTint = AppTheme.danger
        } else if !sessions.isEmpty {
            label = "🐾 \(WalkActivityAnalyzer.distanceText(totalDistance))"
            pillTint = AppTheme.walkTeal
        } else if restMark != nil {
            label = "🐾 休息"
            pillTint = AppTheme.neutralData
        } else if pet.species == .cat {
            label = "🐾 猫咪休息"
            pillTint = AppTheme.neutralData
        } else {
            label = store.isTodaySelected ? "🐾 今日未遛" : "🐾 未遛"
            pillTint = AppTheme.neutralData
        }

        return PulseCapsuleButton(
            text: label,
            tint: pillTint,
            isCurrent: isCurrent,
            showsArrow: !isCurrent
        ) {
            if !isCurrent {
                switchAppTab(.walk)
            }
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
        .foregroundStyle(isSelected ? tint : .primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background(
            isSelected ? AppTheme.soft(tint, opacity: 0.14) : AppTheme.innerFill,
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(isSelected ? tint.opacity(0.85) : Color.clear, lineWidth: 1.1)
        )
        .contentShape(Capsule())
    }
}

private struct MedicalPulsePill: View {
    @ObservedObject var medicalStore: PetMedicalStore
    let pet: PetProfile
    let isCurrent: Bool
    let onTap: () -> Void

    var body: some View {
        let activeMeds = medicalStore.activeMedications(for: pet.id)
        let abnormalCount = medicalStore.recentHighlightedIndicators(for: pet, limit: 6).count
        let visitCount = medicalStore.visits(for: pet.id).count
        let reportCount = medicalStore.reports(for: pet.id).count

        let label: String
        let pillTint: Color
        if !activeMeds.isEmpty && abnormalCount > 0 {
            label = "🩺 用药·\(abnormalCount)异常"
            pillTint = AppTheme.danger
        } else if !activeMeds.isEmpty {
            label = "🩺 用药 \(activeMeds.count)种"
            pillTint = AppTheme.medical
        } else if abnormalCount > 0 {
            label = "🩺 \(abnormalCount)项异常"
            pillTint = AppTheme.danger
        } else if visitCount > 0 || reportCount > 0 {
            label = "🩺 \(visitCount)诊·\(reportCount)单"
            pillTint = AppTheme.medical
        } else {
            label = "🩺 暂无病史"
            pillTint = AppTheme.neutralData
        }

        return PulseCapsuleButton(
            text: label,
            tint: pillTint,
            isCurrent: isCurrent,
            showsArrow: !isCurrent,
            action: onTap
        )
    }
}

private struct PulseCapsuleButton: View {
    let text: String
    let tint: Color
    let isCurrent: Bool
    let showsArrow: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                if showsArrow {
                    Text("→")
                        .opacity(0.65)
                }
            }
            .appFont(.system(size: 10.5, weight: isCurrent ? .bold : .semibold).monospacedDigit())
            .foregroundStyle(isCurrent ? tint : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(
                isCurrent ? AppTheme.soft(tint, opacity: 0.14) : AppTheme.innerFill,
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(
                    isCurrent ? AppTheme.soft(tint, opacity: 0.30) : AppTheme.cardBorder,
                    lineWidth: 0.7
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isCurrent)
    }
}
