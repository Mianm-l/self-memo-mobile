import SwiftUI

/// 根据当天热量缺口，从用户已有进食项目库中智能匹配单品与搭配方案的弹窗
struct FeedingSuggestionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let pet: PetProfile
    let initialMealSlot: MealSlot
    let onCustomizeSingle: (FoodItem, Double, MealSlot) -> Void

    @State private var mealSlot: MealSlot = .dinner
    @State private var splitOption: DeficitSplitOption = .full
    @State private var selectedCategory: FoodCategory? = nil
    @State private var includeAllSpecies: Bool = false
    @State private var includeAllergyMatches: Bool = false

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    private var activePet: PetProfile {
        store.pets.first(where: { $0.id == pet.id }) ?? pet
    }

    private var summary: DailyFeedingSummary {
        store.summary(for: activePet.id, on: store.selectedDate)
    }

    private var baseEligibleFoods: [FoodItem] {
        store.foods.filter { food in
            guard food.nutrition.kcalPer100g > 0.1 else { return false }
            if !includeAllSpecies && !food.suitableFor.matches(activePet.species) {
                return false
            }
            if !includeAllergyMatches && !FeedingDeficitAdvisor.matchedAllergies(for: food, pet: activePet).isEmpty {
                return false
            }
            return true
        }
    }

    private var advice: FeedingDeficitAdvice {
        FeedingDeficitAdvisor.advise(
            pet: activePet,
            summary: summary,
            foods: store.foods,
            recentFoodIDs: store.recentFoodIDs(for: activePet.id),
            mealSlot: mealSlot,
            splitOption: splitOption,
            categoryFilter: selectedCategory,
            includeAllSpecies: includeAllSpecies,
            includeAllergyMatches: includeAllergyMatches
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { // 项目数少,改普通 VStack:自定义标签布局行高预估稳定,避免懒加载留白导致卡片下拉才显示
                    deficitOverviewCard
                    filterSection

                    if !advice.skippedAllergyItems.isEmpty || (includeAllergyMatches && !activePet.allergies.isEmpty) {
                        allergyBanner
                    }

                    if !advice.hasDeficit {
                        noDeficitStateView
                    } else if advice.singleSuggestions.isEmpty && advice.comboSuggestions.isEmpty {
                        emptyMatchView
                    } else {
                        if !advice.comboSuggestions.isEmpty {
                            comboSectionHeader
                            ForEach(advice.comboSuggestions) { combo in
                                comboSuggestionCard(combo)
                            }
                        }

                        if !advice.singleSuggestions.isEmpty {
                            singleSectionHeader
                            ForEach(advice.singleSuggestions) { item in
                                singleSuggestionCard(item)
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .background(AppTheme.pageBackground)
            .navigationTitle("缺口喂食建议")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        FoodLibraryView(store: store)
                    } label: {
                        Label("进食项目", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .onAppear {
                mealSlot = initialMealSlot
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Overview Card

    private var deficitOverviewCard: some View {
        let dayLabel = store.isTodaySelected ? "今日" : "当日"
        let deficitInt = Int(advice.dailyDeficitKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())
        let consumedInt = Int(advice.consumedKcal.rounded())
        let effectiveInt = Int(advice.effectiveTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(activePet.species.emoji) \(activePet.name)")
                            .appFont(.subheadline.weight(.bold))
                        if let badge = PetFeedingStore.dateBadgeText(for: store.selectedDate) {
                            Text(badge)
                                .appFont(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        }
                    }
                    Text("\(dayLabel)已摄入 \(consumedInt) / 目标 \(targetInt) kcal")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(advice.hasDeficit ? "缺口 \(deficitInt) kcal" : "已达标")
                        .appFont(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(advice.hasDeficit ? Self.cobaltBlue : Self.mintGreen)

                    if advice.hasDeficit && splitOption != .full {
                        Text("本顿按 \(effectiveInt) kcal 匹配")
                            .appFont(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Self.mintGreen)
                    }
                }
            }

            if advice.dailyDeficitKcal >= 40 {
                HStack(spacing: 8) {
                    ForEach(DeficitSplitOption.allCases) { option in
                        let isSelected = splitOption == option
                        let optionKcal = Int((advice.dailyDeficitKcal / Double(option.rawValue)).rounded())
                        Button {
                            splitOption = option
                        } label: {
                            VStack(spacing: 2) {
                                Text(option.shortLabel)
                                    .appFont(.caption.weight(.semibold))
                                Text("\(optionKcal) kcal")
                                    .appFont(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? Self.cobaltBlue : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? Self.cobaltBlue.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("记入餐次")
                    .appFont(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(MealSlot.allCases) { slot in
                        let isSelected = mealSlot == slot
                        Button {
                            mealSlot = slot
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(slot.color)
                                    .frame(width: 7, height: 7)
                                Text(slot.label)
                                    .appFont(.caption.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? Self.cobaltBlue.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Filters & Allergy Banner

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("按已有进食项目匹配")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    includeAllSpecies.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text(includeAllSpecies ? "🐾 全部物种" : "\(activePet.species.emoji) 仅\(activePet.species.shortLabel)用+通用")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(includeAllSpecies ? .secondary : Self.cobaltBlue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        includeAllSpecies ? AppTheme.cardBackground : Self.cobaltBlue.opacity(0.14),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            includeAllSpecies ? Color(uiColor: .separator).opacity(0.4) : Self.cobaltBlue.opacity(0.4),
                            lineWidth: 1
                        )
                    )
                }
                .buttonStyle(.plain)
            }

            FoodCategoryFilterStrip(
                selectedCategory: $selectedCategory,
                foods: baseEligibleFoods
            )
        }
    }

    private var allergyBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: includeAllergyMatches ? "exclamationmark.triangle.fill" : "shield.checkmark.fill")
                .appFont(.caption)
                .foregroundStyle(includeAllergyMatches ? Self.amberOrange : Self.mintGreen)

            if includeAllergyMatches {
                Text("当前已包含忌口关键词项目，喂食前请核对配料")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复避开") {
                    includeAllergyMatches = false
                }
                .appFont(.caption.weight(.semibold))
            } else {
                Text("已自动避开含忌口词的项目（\(advice.skippedAllergyItems.count) 项）")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("仍要查看") {
                    includeAllergyMatches = true
                }
                .appFont(.caption.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            (includeAllergyMatches ? Self.amberOrange : Self.mintGreen).opacity(0.10),
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }

    // MARK: - Combo Section

    private var comboSectionHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            Text("推荐组合搭配")
                .appFont(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Text("2 项互补")
                .appFont(.caption2.weight(.medium))
                .foregroundStyle(Self.cobaltBlue)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
            Spacer()
        }
        .padding(.top, 2)
    }

    private func comboSuggestionCard(_ combo: ComboFoodSuggestion) -> some View {
        let projectedTotal = advice.consumedKcal + combo.totalKcal
        let projectedPct = Int(((projectedTotal / advice.dailyTargetKcal) * 100.0).rounded())

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                FoodTagPill(
                    text: combo.subtitleTag,
                    foreground: Self.cobaltBlue,
                    background: Self.cobaltBlue.opacity(0.12)
                )
                Spacer()
                Text("合计 \(Int(combo.totalKcal.rounded())) kcal")
                    .appFont(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
            }

            VStack(spacing: 8) {
                comboItemRow(combo.primary)
                Divider()
                comboItemRow(combo.secondary)
            }

            Divider()

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("+蛋白 \(PetFeedingStore.formatDecimal(combo.proteinG))g · +脂肪 \(PetFeedingStore.formatDecimal(combo.fatG))g")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("记入后当日达 \(projectedPct)%")
                        .appFont(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(projectedPct >= 90 && projectedPct <= 110 ? Self.mintGreen : .secondary)
                }

                Spacer()

                Button("一键记入\(mealSlot.label)") {
                    store.addLogEntries(
                        petID: activePet.id,
                        date: store.selectedDate,
                        mealSlot: mealSlot,
                        items: [
                            (food: combo.primary.food, grams: combo.primary.grams, note: "缺口搭配"),
                            (food: combo.secondary.food, grams: combo.secondary.grams, note: "缺口搭配"),
                        ]
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .appFont(.caption.weight(.semibold))
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func comboItemRow(_ allocation: ComboFoodAllocation) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(allocation.food.category.color)
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                Text(allocation.food.name)
                    .appFont(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(allocation.food.category.label)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    if let hint = allocation.servingHint {
                        Text(hint)
                            .appFont(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text("\(PetFeedingStore.formatGrams(allocation.grams))g")
                        .appFont(.subheadline.weight(.bold).monospacedDigit())
                }
                Text("\(Int(allocation.kcal.rounded())) kcal")
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Single Suggestions Section

    private var singleSectionHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "scalemass")
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("单品直接补齐")
                .appFont(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Text("(\(advice.singleSuggestions.count))")
                .appFont(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 2)
    }

    private func singleSuggestionCard(_ suggestion: SingleFoodSuggestion) -> some View {
        let projectedTotal = advice.consumedKcal + suggestion.kcal
        let projectedPct = Int(((projectedTotal / advice.dailyTargetKcal) * 100.0).rounded())

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(suggestion.food.name)
                        .appFont(.subheadline.weight(.bold))
                        .lineLimit(1)

                    TagFlowLayout(spacing: 5, lineSpacing: 4) {
                        FoodCategoryBadge(category: suggestion.food.category)

                        ForEach(suggestion.reasonTags, id: \.self) { tag in
                            FoodTagPill(
                                text: tag,
                                foreground: Self.mintGreen,
                                background: Self.mintGreen.opacity(0.14)
                            )
                        }

                        if !suggestion.allergyHits.isEmpty {
                            FoodTagPill(
                                text: "忌口：\(suggestion.allergyHits.joined(separator: "、"))",
                                foreground: Self.coralRed,
                                background: Self.coralRed.opacity(0.14)
                            )
                        } else if let warning = suggestion.warningNote {
                            FoodTagPill(
                                text: warning,
                                foreground: Self.amberOrange,
                                background: Self.amberOrange.opacity(0.14)
                            )
                        }
                    }

                    Text("\(Int(suggestion.food.nutrition.kcalPer100g.rounded())) kcal/100g · +蛋白 \(PetFeedingStore.formatDecimal(suggestion.proteinG))g · +脂肪 \(PetFeedingStore.formatDecimal(suggestion.fatG))g")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(PetFeedingStore.formatGrams(suggestion.grams))g")
                        .appFont(.title3.weight(.bold).monospacedDigit())
                    if let hint = suggestion.servingHint {
                        Text(hint)
                            .appFont(.caption2.weight(.medium))
                            .foregroundStyle(Self.mintGreen)
                    }
                    Text("\(Int(suggestion.kcal.rounded())) kcal")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.cobaltBlue)
                }
            }

            Divider()

            HStack(spacing: 8) {
                Text("记入后当日达 \(projectedPct)%")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(projectedPct >= 90 && projectedPct <= 110 ? Self.mintGreen : .secondary)

                Spacer()

                Button("微调") {
                    let food = suggestion.food
                    let grams = suggestion.grams
                    let targetSlot = mealSlot
                    dismiss()
                    onCustomizeSingle(food, grams, targetSlot)
                }
                .buttonStyle(.bordered)
                .appFont(.caption.weight(.semibold))
                .controlSize(.small)

                Button("记入\(mealSlot.label)") {
                    store.addLogEntry(
                        petID: activePet.id,
                        date: store.selectedDate,
                        mealSlot: mealSlot,
                        food: suggestion.food,
                        grams: suggestion.grams,
                        note: ""
                    )
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .appFont(.caption.weight(.semibold))
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Empty States

    private var noDeficitStateView: some View {
        ContentUnavailableView {
            Label("当前已无热量缺口", systemImage: "checkmark.circle.fill")
        } description: {
            Text("已摄入 \(Int(advice.consumedKcal.rounded())) kcal，达到每日目标 \(Int(advice.dailyTargetKcal.rounded())) kcal，无需额外补喂。")
        }
        .padding(.top, 24)
    }

    private var emptyMatchView: some View {
        ContentUnavailableView {
            Label(
                selectedCategory.map { "「\($0.label)」暂无可匹配项目" } ?? "暂无可匹配的进食项目",
                systemImage: "fork.knife.circle"
            )
        } description: {
            if advice.incompatibleSpeciesCount > 0 && !includeAllSpecies {
                Text("当前仅显示\(activePet.species.shortLabel)用及通用项目，可切换显示全部物种或添加新的进食项目。")
            } else {
                Text("请先在进食项目库中添加猫粮、罐头或肉类原料，或重置筛选条件。")
            }
        } actions: {
            if selectedCategory != nil {
                Button("查看全部分类") {
                    selectedCategory = nil
                }
                .buttonStyle(.bordered)
            }

            if advice.incompatibleSpeciesCount > 0 && !includeAllSpecies {
                Button("显示全部物种项目") {
                    includeAllSpecies = true
                }
                .buttonStyle(.bordered)
            }

            NavigationLink("去设定进食项目") {
                FoodLibraryView(store: store)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.top, 20)
    }
}
