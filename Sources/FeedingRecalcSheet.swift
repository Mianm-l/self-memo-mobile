import SwiftUI

/// 一次重算的执行结果（保留重算前的原始记录供撤销）
struct FeedingRecalcOutcome {
    let entryCount: Int
    let previousKcal: Double
    let updatedKcal: Double
    let originals: [FeedingLogEntry]
}

/// 按范围重算进食记录：选定 宠物 × 进食项目 × 时间范围 后，用进食项目库的最新成分/热量重新计算已有记录。
/// 先预览重算前后的热量，确认后执行，关闭页面前可撤销
struct FeedingRecalcSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    /// 打开时预置的范围（如从项目编辑页带入单个项目、从汇总页带入当前日/周/月区间）
    var initialScope: FeedingRecalcScope = .all
    /// 打开前已经执行过的重算（如项目编辑页点了「重算全部」），用于展示结果并提供撤销
    var initialOutcome: FeedingRecalcOutcome? = nil

    private enum DateRangeMode: String, CaseIterable, Identifiable {
        case all
        case last7Days
        case last30Days
        case custom

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return "全部时间"
            case .last7Days: return "近 7 天"
            case .last30Days: return "近 30 天"
            case .custom: return "自定义"
            }
        }
    }

    @State private var selectedPetID: UUID? = nil
    @State private var selectedFoodID: UUID? = nil
    @State private var dateRangeMode: DateRangeMode = .all
    @State private var customStartDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var customEndDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var didInitialize = false
    /// 等待确认执行的重算计划：由 alert 的按钮动作读取，不走 isPresented 回写清空
    @State private var planToConfirm: FeedingRecalcPlan?
    @State private var showingConfirmAlert = false
    @State private var lastOutcome: FeedingRecalcOutcome?

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success

    private var today: Date {
        Calendar.current.startOfDay(for: Date())
    }

    /// 有历史关联记录的进食项目（当前选中的项目即使没有记录也保留，避免选择器出现空值）
    private var scopedFoods: [FoodItem] {
        store.foods.filter { store.hasLinkedLogEntries(foodID: $0.id) || $0.id == selectedFoodID }
    }

    /// 日期选择器的可选区间：不早于最早一条记录（初始区间早于它时放宽），不晚于今天
    private var customDateBounds: ClosedRange<Date> {
        let earliest = store.feedingDateBounds(for: nil)?.earliest ?? today
        let lower = Swift.min(earliest, customStartDate, customEndDate)
        let upper = Swift.max(today, customStartDate, customEndDate)
        return lower...upper
    }

    private var scope: FeedingRecalcScope {
        var value = FeedingRecalcScope(petID: selectedPetID, foodID: selectedFoodID)
        switch dateRangeMode {
        case .all:
            break
        case .last7Days:
            value.from = Calendar.current.date(byAdding: .day, value: -6, to: today)
            value.to = today
        case .last30Days:
            value.from = Calendar.current.date(byAdding: .day, value: -29, to: today)
            value.to = today
        case .custom:
            value.from = customStartDate
            value.to = customEndDate
        }
        return value
    }

    private var plan: FeedingRecalcPlan {
        store.recalcPlan(scope: scope)
    }

    var body: some View {
        NavigationStack {
            Form {
                scopeSection
                if let outcome = lastOutcome {
                    outcomeSection(outcome)
                }
                previewSection(plan)
            }
            .appFormSurface()
            .navigationTitle("重算进食记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("重算") {
                        planToConfirm = plan
                        showingConfirmAlert = true
                    }
                    .fontWeight(.semibold)
                    .disabled(plan.isEmpty)
                }
            }
            .onAppear {
                initializeIfNeeded()
            }
            .onChange(of: customStartDate) { _, newStart in
                if newStart > customEndDate {
                    customEndDate = newStart
                }
            }
            .onChange(of: customEndDate) { _, newEnd in
                if newEnd < customStartDate {
                    customStartDate = newEnd
                }
            }
            .alert(
                "确认重算 \(planToConfirm?.entryCount ?? 0) 条记录？",
                isPresented: $showingConfirmAlert
            ) {
                Button("重算", role: .destructive) {
                    if let confirmed = planToConfirm {
                        apply(confirmed)
                    }
                    planToConfirm = nil
                }
                Button("取消", role: .cancel) {
                    planToConfirm = nil
                }
            } message: {
                Text("将按进食项目库的最新数据覆盖这些记录的热量与营养成分，克重、餐次与备注保持不变。关闭本页面前可撤销。")
            }
        }
    }

    // MARK: - Sections

    private var scopeSection: some View {
        Section {
            if store.pets.count > 1 {
                Picker("宠物", selection: $selectedPetID) {
                    Text("全部宠物").tag(Optional<UUID>.none)
                    ForEach(store.pets) { pet in
                        Text("\(pet.species.emoji) \(pet.name)").tag(Optional<UUID>.some(pet.id))
                    }
                }
            }

            Picker("进食项目", selection: $selectedFoodID) {
                Text("全部项目").tag(Optional<UUID>.none)
                ForEach(scopedFoods) { food in
                    Text(food.name).tag(Optional<UUID>.some(food.id))
                }
            }

            Picker("时间范围", selection: $dateRangeMode) {
                ForEach(DateRangeMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if dateRangeMode == .custom {
                DatePicker("开始日期", selection: $customStartDate, in: customDateBounds, displayedComponents: .date)
                DatePicker("结束日期", selection: $customEndDate, in: customDateBounds, displayedComponents: .date)
            }
        } header: {
            Text("重算范围")
        } footer: {
            Text("只重算关联了进食项目的记录。单次识图记录与已删除项目的记录没有最新数据可依，不会被改动。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private func previewSection(_ plan: FeedingRecalcPlan) -> some View {
        Section {
            if plan.isEmpty {
                Text("所选范围内没有需要重算的记录")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("涉及记录")
                    Spacer()
                    Text("\(plan.entryCount) 条")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("重算前热量")
                    Spacer()
                    Text("\(Int(plan.previousKcal.rounded())) kcal")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("重算后热量")
                    Spacer()
                    Text("\(Int(plan.updatedKcal.rounded())) kcal（\(signedKcal(plan.updatedKcal - plan.previousKcal))）")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ForEach(plan.groups) { group in
                    groupRow(group)
                }
            }
        } header: {
            Text("重算预览")
        } footer: {
            Text("重算只更新记录的热量与蛋白/脂肪/碳水，并同步项目的计算方式与分类；克重、餐次与备注保持不变。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private func groupRow(_ group: FeedingRecalcGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(group.food.name)
                    .appFont(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text("\(group.entryIDs.count) 条")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Text(changeText(group.previous.kcalPer100g, group.updated.kcalPer100g) + " kcal/100g")
                .appFont(.caption.monospacedDigit())
                .foregroundStyle(Self.cobaltBlue)

            Text(
                "蛋白 \(changeText(group.previous.proteinPct, group.updated.proteinPct))%"
                    + " · 脂肪 \(changeText(group.previous.fatPct, group.updated.fatPct))%"
                    + " · 碳水 \(changeText(group.previous.carbPct, group.updated.carbPct))%"
            )
            .appFont(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            Text("这些记录小计 \(Int(group.previousKcal.rounded())) → \(Int(group.updatedKcal.rounded())) kcal")
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func outcomeSection(_ outcome: FeedingRecalcOutcome) -> some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Self.mintGreen)
                VStack(alignment: .leading, spacing: 3) {
                    Text("已重算 \(outcome.entryCount) 条记录")
                        .appFont(.subheadline.weight(.semibold))
                    Text(
                        "\(Int(outcome.previousKcal.rounded())) → \(Int(outcome.updatedKcal.rounded())) kcal"
                            + "（\(signedKcal(outcome.updatedKcal - outcome.previousKcal))）"
                    )
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button("撤销") {
                    store.restoreLogEntries(outcome.originals)
                    lastOutcome = nil
                }
                .buttonStyle(AppSecondaryPillButtonStyle(compact: true))
            }
        } header: {
            Text("重算结果")
        } footer: {
            Text("关闭本页面后无法再撤销。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - Helpers

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        didInitialize = true
        selectedPetID = initialScope.petID
        selectedFoodID = initialScope.foodID
        lastOutcome = initialOutcome

        if let from = initialScope.from, let to = initialScope.to {
            dateRangeMode = .custom
            customEndDate = Swift.min(Swift.max(from, to), today)
            customStartDate = Swift.min(Swift.min(from, to), customEndDate)
        } else {
            // 自定义区间默认取最早记录与近 30 天中较晚的一天
            let earliest = store.feedingDateBounds(for: nil)?.earliest ?? today
            let monthAgo = Calendar.current.date(byAdding: .day, value: -29, to: today) ?? today
            customStartDate = Swift.max(earliest, monthAgo)
            customEndDate = today
        }
    }

    private func apply(_ confirmed: FeedingRecalcPlan) {
        let originals = store.applyRecalcPlan(confirmed)
        guard !originals.isEmpty else { return }
        lastOutcome = FeedingRecalcOutcome(
            entryCount: originals.count,
            previousKcal: confirmed.previousKcal,
            updatedKcal: confirmed.updatedKcal,
            originals: originals
        )
    }

    /// 「旧值 → 新值」，两者一致时显示「=」
    private func changeText(_ previous: Double, _ updated: Double) -> String {
        let separator = abs(previous - updated) < 0.05 ? " = " : " → "
        return PetFeedingStore.formatDecimal(previous) + separator + PetFeedingStore.formatDecimal(updated)
    }

    private func signedKcal(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded >= 0 ? "+\(rounded)" : "\(rounded)"
    }
}
