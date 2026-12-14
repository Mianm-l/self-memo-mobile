import SwiftUI

/// 宠物进食主视图：支持多宠（猫/狗）切换、按天翻阅、早/中/晚分餐明细、热量环与 7 日趋势
struct PetFeedingView: View {
    @ObservedObject var store: PetFeedingStore

    @State private var showingPetManager = false
    @State private var showingBackupSheet = false
    @State private var showingDatePicker = false
    @State private var directPetEditorTarget: PetEditorTarget?
    @State private var logSheetTarget: FeedingLogSheetTarget?
    @State private var photoQuickLogTarget: FoodPhotoQuickLogTarget?
    @State private var suggestionSheetPet: PetProfile?
    @State private var showingRecalcSheet = false
    /// 界面显示用的时间；只在「缺口喂食建议该不该显示」翻转时更新，避免每分钟重绘
    @State private var clockNow = Date()

    /// 每分钟对一次表：跨过 17 点时让当天的缺口喂食建议自动出现。
    /// 用静态常量保证始终是同一个发布者，页面重建时不会重新计时
    private static let clockTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")

    var body: some View {
        NavigationStack {
            Group {
                if store.pets.isEmpty {
                    emptyPetsView
                } else if let pet = store.activePet {
                    feedingScrollView(for: pet)
                }
            }
            .navigationTitle("宠物进食")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        FeedingSummaryView(store: store)
                    } label: {
                        Label("汇总", systemImage: "chart.bar.xaxis")
                    }
                    .disabled(store.pets.isEmpty)

                    Button {
                        showingPetManager = true
                    } label: {
                        Label("宠物", systemImage: "pawprint")
                    }

                    NavigationLink {
                        FoodLibraryView(store: store)
                    } label: {
                        Label("进食项目", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showingPetManager) {
                PetManagerSheet(store: store)
            }
            .sheet(isPresented: $showingBackupSheet) {
                PetFeedingBackupSheet(store: store)
            }
            .sheet(item: $directPetEditorTarget) { target in
                PetEditorSheet(store: store, target: target)
            }
            .sheet(item: $logSheetTarget) { target in
                FeedingLogSheet(store: store, target: target)
            }
            .sheet(item: $photoQuickLogTarget) { target in
                FoodPhotoQuickLogSheet(store: store, target: target)
            }
            .sheet(item: $suggestionSheetPet) { pet in
                FeedingSuggestionSheet(
                    store: store,
                    pet: pet,
                    initialMealSlot: defaultMealSlotForCurrentTime()
                ) { food, grams, targetSlot in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(250))
                        logSheetTarget = .create(
                            petID: pet.id,
                            mealSlot: targetSlot,
                            preselectedFoodID: food.id,
                            initialGrams: grams
                        )
                    }
                }
            }
            .sheet(isPresented: $showingDatePicker) {
                datePickerSheet
            }
            .sheet(isPresented: $showingRecalcSheet) {
                FeedingRecalcSheet(store: store)
            }
            .onReceive(Self.clockTimer) { now in
                let shouldShow = PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: store.isTodaySelected, now: now)
                if shouldShow != showsDeficitSuggestion {
                    clockNow = now
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyPetsView: some View {
        ContentUnavailableView {
            Label("还没有添加宠物", systemImage: "pawprint.fill")
        } description: {
            Text("支持同时记录多只猫咪和狗狗的每日进食，按营养比例或单一原料自动算热量")
        } actions: {
            Button("添加第一只宠物") {
                directPetEditorTarget = .create
            }
            .buttonStyle(.borderedProminent)

            Button("从备份导入") {
                showingBackupSheet = true
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Main Content

    private func feedingScrollView(for pet: PetProfile) -> some View {
        let summary = store.summary(for: pet.id, on: store.selectedDate)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                petSwitcherStrip(activePet: pet)
                dateSwitcherBar

                let staleNutritionCount = store.staleNutritionEntryCount
                if staleNutritionCount > 0 {
                    staleNutritionBanner(count: staleNutritionCount)
                }

                heroCard(for: pet, summary: summary)
                PetWeightCard(store: store, pet: pet)
                deficitSuggestionSection(for: pet, summary: summary)

                ForEach(MealSlot.mainMeals) { slot in
                    mealSectionCard(for: pet, slot: slot, entries: store.entries(for: pet.id, on: store.selectedDate, mealSlot: slot))
                }

                snackSection(for: pet, entries: store.entries(for: pet.id, on: store.selectedDate, mealSlot: .snack))

                sevenDayTrendCard(for: pet)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Pet Switcher

    private func petSwitcherStrip(activePet: PetProfile) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    let isSelected = pet.id == activePet.id
                    let daySummary = store.summary(for: pet.id, on: store.selectedDate)
                    let target = Swift.max(1, pet.dailyTargetKcal)
                    let pct = Int(((daySummary.totalKcal / target) * 100).rounded())
                    let dotColor = statusColor(forRatio: daySummary.totalKcal / target)

                    Button {
                        store.selectPet(id: pet.id)
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(pet.species.emoji) \(pet.name)")
                                .font(.caption.weight(.semibold))
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6, height: 6)
                            Text("\(pct)%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    directPetEditorTarget = .create
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Date Switcher

    private var dateSwitcherBar: some View {
        HStack {
            Button {
                store.shiftSelectedDate(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showingDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(PetFeedingStore.displayDateTitle(for: store.selectedDate))
                        .font(.subheadline.weight(.semibold))
                    if let badge = PetFeedingStore.dateBadgeText(for: store.selectedDate) {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                store.isTodaySelected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                in: Capsule()
                            )
                    }
                }
            }
            .buttonStyle(.plain)

            if !store.isTodaySelected {
                Button("回今天") {
                    store.selectToday()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            Spacer()

            Button {
                store.shiftSelectedDate(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
                    .foregroundStyle(store.isTodaySelected ? Color.secondary.opacity(0.35) : Color.primary)
            }
            .buttonStyle(.plain)
            .disabled(store.isTodaySelected)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Stale Nutrition Banner

    /// 有进食记录关联的项目在记录后改过成分/热量，这些记录仍按旧数据计算：提示并可一键按最新数据重算
    private func staleNutritionBanner(count: Int) -> some View {
        Button {
            showingRecalcSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.amberOrange)
                Text("\(count) 条进食记录仍按旧营养数据计算")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("按最新数据重算 →")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hero Card

    private func heroCard(for pet: PetProfile, summary: DailyFeedingSummary) -> some View {
        let target = Swift.max(1, pet.dailyTargetKcal)
        let ratio = summary.totalKcal / target
        let clampedProgress = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100).rounded())
        let ringColor = statusColor(forRatio: ratio)
        let statusText = statusDescription(totalKcal: summary.totalKcal, targetKcal: target)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 4.5)
                    Circle()
                        .trim(from: 0, to: clampedProgress)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(Int(summary.totalKcal.rounded())) / \(Int(target.rounded())) kcal")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                        Spacer()
                        Text(statusText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            macroCapsule(label: "总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g", dotColor: nil)
                            macroCapsule(label: "蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g", dotColor: Self.cobaltBlue)
                            macroCapsule(label: "脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g", dotColor: Self.amberOrange)
                            macroCapsule(label: "碳水 \(PetFeedingStore.formatDecimal(summary.carbG))g", dotColor: Self.mintGreen)
                        }
                    }
                }
            }

            Divider()

            Text(heroFooterText(for: pet, summary: summary))
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 8) {
                if summary.entries.isEmpty && store.hasPreviousDayEntries(for: pet.id, relativeTo: store.selectedDate) {
                    Button("复制昨日") {
                        store.copyPreviousDay(for: pet.id, to: store.selectedDate)
                    }
                    .buttonStyle(.bordered)
                    .font(.caption.weight(.medium))
                    .controlSize(.small)
                }

                Menu {
                    Button {
                        photoQuickLogTarget = FoodPhotoQuickLogTarget(
                            petID: pet.id,
                            mealSlot: defaultMealSlotForCurrentTime(),
                            autoStart: .camera
                        )
                    } label: {
                        Label("拍照识食（单次记入）", systemImage: "camera.fill")
                    }
                    Button {
                        photoQuickLogTarget = FoodPhotoQuickLogTarget(
                            petID: pet.id,
                            mealSlot: defaultMealSlotForCurrentTime(),
                            autoStart: .photoLibrary
                        )
                    } label: {
                        Label("从相册选图识食（单次记入）", systemImage: "photo.on.rectangle")
                    }
                    Divider()
                    Button {
                        photoQuickLogTarget = FoodPhotoQuickLogTarget(
                            petID: pet.id,
                            mealSlot: defaultMealSlotForCurrentTime(),
                            autoStart: nil
                        )
                    } label: {
                        Label("打开识食面板", systemImage: "viewfinder")
                    }
                } label: {
                    Label("拍照识食", systemImage: "camera.viewfinder")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Self.mintGreen)
                .controlSize(.small)

                Button {
                    logSheetTarget = .create(petID: pet.id, mealSlot: defaultMealSlotForCurrentTime())
                } label: {
                    Text("+ 记一笔")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func macroCapsule(label: String, dotColor: Color?) -> some View {
        HStack(spacing: 4) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(.caption.weight(.medium).monospacedDigit())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            dotColor?.opacity(0.12) ?? Color(uiColor: .tertiarySystemFill),
            in: Capsule()
        )
    }

    // MARK: - Deficit Suggestion Section

    /// 缺口喂食建议只在今天 17 点后显示；历史日期不显示
    private var showsDeficitSuggestion: Bool {
        PetFeedingStore.shouldShowDeficitSuggestion(isTodaySelected: store.isTodaySelected, now: clockNow)
    }

    @ViewBuilder
    private func deficitSuggestionSection(for pet: PetProfile, summary: DailyFeedingSummary) -> some View {
        let defaultSlot = defaultMealSlotForCurrentTime()
        let advice = FeedingDeficitAdvisor.advise(
            pet: pet,
            summary: summary,
            foods: store.foods,
            recentFoodIDs: store.recentFoodIDs(for: pet.id),
            mealSlot: defaultSlot
        )

        if showsDeficitSuggestion, advice.hasDeficit {
            if advice.isBelowTargetRange {
                deficitFullSuggestionCard(pet: pet, advice: advice, defaultSlot: defaultSlot)
            } else {
                Button {
                    suggestionSheetPet = pet
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.mintGreen)
                        Text("\(store.isTodaySelected ? "今日" : "当日")已接近目标（还可补 \(Int(advice.dailyDeficitKcal.rounded())) kcal）")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("补餐建议 →")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func deficitFullSuggestionCard(
        pet: PetProfile,
        advice: FeedingDeficitAdvice,
        defaultSlot: MealSlot
    ) -> some View {
        let dayLabel = store.isTodaySelected ? "今日" : "当日"
        let deficitInt = Int(advice.dailyDeficitKcal.rounded())
        let topSingle = advice.singleSuggestions.first
        let topCombo = advice.comboSuggestions.first
        let secondSingle = advice.singleSuggestions.dropFirst().first

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Self.cobaltBlue)
                Text("\(dayLabel)缺口喂食建议")
                    .font(.subheadline.weight(.bold))
                Text("缺口 \(deficitInt) kcal")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Self.cobaltBlue)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Self.cobaltBlue.opacity(0.12), in: Capsule())

                Spacer()

                Button("全部方案 →") {
                    suggestionSheetPet = pet
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            if let firstSingle = topSingle {
                Divider()
                singleSuggestionPreviewRow(pet: pet, suggestion: firstSingle, defaultSlot: defaultSlot)

                if let combo = topCombo {
                    Divider()
                    comboSuggestionPreviewRow(pet: pet, combo: combo, defaultSlot: defaultSlot)
                } else if let second = secondSingle {
                    Divider()
                    singleSuggestionPreviewRow(pet: pet, suggestion: second, defaultSlot: defaultSlot)
                }
            } else {
                Divider()
                HStack {
                    Text("暂无匹配\(pet.species.shortLabel)用的进食项目")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看或筛选") {
                        suggestionSheetPet = pet
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func singleSuggestionPreviewRow(
        pet: PetProfile,
        suggestion: SingleFoodSuggestion,
        defaultSlot: MealSlot
    ) -> some View {
        HStack(spacing: 10) {
            Button {
                logSheetTarget = .create(
                    petID: pet.id,
                    mealSlot: defaultSlot,
                    preselectedFoodID: suggestion.food.id,
                    initialGrams: suggestion.grams
                )
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(suggestion.food.category.color)
                            .frame(width: 6, height: 6)
                        Text(suggestion.food.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let tag = suggestion.reasonTags.first {
                            Text(tag)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Self.mintGreen)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Self.mintGreen.opacity(0.12), in: Capsule())
                        }
                    }

                    let servingSuffix = suggestion.servingHint.map { " (\($0))" } ?? ""
                    Text("建议 \(PetFeedingStore.formatGrams(suggestion.grams))g\(servingSuffix) · 约 \(Int(suggestion.kcal.rounded())) kcal")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("+ \(defaultSlot.label)") {
                store.addLogEntry(
                    petID: pet.id,
                    date: store.selectedDate,
                    mealSlot: defaultSlot,
                    food: suggestion.food,
                    grams: suggestion.grams,
                    note: ""
                )
            }
            .buttonStyle(.bordered)
            .font(.caption.weight(.semibold))
            .controlSize(.small)
        }
    }

    private func comboSuggestionPreviewRow(
        pet: PetProfile,
        combo: ComboFoodSuggestion,
        defaultSlot: MealSlot
    ) -> some View {
        HStack(spacing: 10) {
            Button {
                suggestionSheetPet = pet
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text("\(combo.primary.food.name) + \(combo.secondary.food.name)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(combo.subtitleTag)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Self.cobaltBlue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
                    }

                    let pHint = combo.primary.servingHint.map { "\($0)/" } ?? ""
                    Text("\(pHint)\(PetFeedingStore.formatGrams(combo.primary.grams))g + \(PetFeedingStore.formatGrams(combo.secondary.grams))g · 约 \(Int(combo.totalKcal.rounded())) kcal")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("+ \(defaultSlot.label)") {
                store.addLogEntries(
                    petID: pet.id,
                    date: store.selectedDate,
                    mealSlot: defaultSlot,
                    items: [
                        (food: combo.primary.food, grams: combo.primary.grams, note: "缺口搭配"),
                        (food: combo.secondary.food, grams: combo.secondary.grams, note: "缺口搭配"),
                    ]
                )
            }
            .buttonStyle(.bordered)
            .font(.caption.weight(.semibold))
            .controlSize(.small)
        }
    }

    // MARK: - Meal Cards

    private func mealSectionCard(for pet: PetProfile, slot: MealSlot, entries: [FeedingLogEntry]) -> some View {
        let mealGrams = entries.reduce(0.0) { $0 + $1.grams }
        let mealKcal = entries.reduce(0.0) { $0 + $1.kcal }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(slot.color)
                    .frame(width: 10, height: 10)
                Text(slot.label)
                    .font(.headline)

                if !entries.isEmpty {
                    Text("\(PetFeedingStore.formatGrams(mealGrams))g · \(Int(mealKcal.rounded())) kcal")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }

                Spacer()

                Button("+ 记\(slot.label)") {
                    logSheetTarget = .create(petID: pet.id, mealSlot: slot)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if entries.isEmpty {
                Button {
                    logSheetTarget = .create(petID: pet.id, mealSlot: slot)
                } label: {
                    HStack {
                        Text("暂无\(slot.label)记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("点击记入 →")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ForEach(entries) { entry in
                    Divider()
                    entryRow(entry)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func snackSection(for pet: PetProfile, entries: [FeedingLogEntry]) -> some View {
        if entries.isEmpty {
            Button {
                logSheetTarget = .create(petID: pet.id, mealSlot: .snack)
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(MealSlot.snack.color)
                        .frame(width: 8, height: 8)
                    Text("加餐 / 零食（暂无）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("+ 记加餐")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
                )
            }
            .buttonStyle(.plain)
        } else {
            mealSectionCard(for: pet, slot: .snack, entries: entries)
        }
    }

    private func entryRow(_ entry: FeedingLogEntry) -> some View {
        Button {
            logSheetTarget = .edit(entry)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.foodName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(entry.isOneTime ? "单次识图" : entry.mode.badgeLabel)
                            .font(.caption2)
                            .foregroundStyle(entry.isOneTime ? Self.mintGreen : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(entry.isOneTime ? Self.mintGreen.opacity(0.14) : Color(uiColor: .tertiarySystemFill), in: Capsule())

                        if store.isNutritionStale(entry) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Self.amberOrange)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("蛋白 \(PetFeedingStore.formatDecimal(entry.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(entry.fatG))g")
                        if !entry.note.isEmpty {
                            Text("· \(entry.note)")
                                .lineLimit(1)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(PetFeedingStore.formatGrams(entry.grams))g")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                    Text("\(Int(entry.kcal.rounded())) kcal")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Self.cobaltBlue)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("编辑") {
                logSheetTarget = .edit(entry)
            }
            Button("删除", role: .destructive) {
                store.deleteLogEntry(id: entry.id)
            }
        }
    }

    // MARK: - 7-Day Trend Card

    private func sevenDayTrendCard(for pet: PetProfile) -> some View {
        let today = Calendar.current.startOfDay(for: Date())
        let daysDiff = Calendar.current.dateComponents([.day], from: store.selectedDate, to: today).day ?? 0
        let anchorDate = daysDiff <= 6 ? today : store.selectedDate
        let bars = store.sevenDaySummaries(for: pet.id, endingOn: anchorDate)
        let target = Swift.max(1, pet.dailyTargetKcal)
        let maxScale = Swift.max(target * 1.25, bars.map(\.summary.totalKcal).max() ?? target)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(pet.name) · 近 7 天热量趋势")
                        .font(.caption.weight(.bold))
                    Text("目标 \(Int(target.rounded())) kcal")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NavigationLink {
                    FeedingSummaryView(store: store, initialGranularity: .week)
                } label: {
                    Text("日/周/月汇总 →")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Self.cobaltBlue)
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                ForEach(bars, id: \.date) { item in
                    let isSelected = Calendar.current.isDate(item.date, inSameDayAs: store.selectedDate)
                    let kcal = item.summary.totalKcal
                    let ratioHeight = kcal <= 0 ? 0.08 : Swift.min(1.0, Swift.max(0.12, kcal / maxScale))
                    let barColor: Color = kcal <= 0
                        ? Color(uiColor: .tertiarySystemFill)
                        : statusColor(forRatio: kcal / target)

                    Button {
                        store.selectedDate = item.date
                    } label: {
                        VStack(spacing: 4) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.clear)
                                    .frame(height: 54)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(barColor.opacity(isSelected ? 1.0 : 0.7))
                                    .frame(width: 20, height: 54 * ratioHeight)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .strokeBorder(isSelected ? Color.primary.opacity(0.6) : Color.clear, lineWidth: 1.5)
                                    )
                            }
                            Text(PetFeedingStore.shortDayLabel(for: item.date))
                                .font(.caption2.monospacedDigit())
                                .fontWeight(isSelected ? .bold : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Date Picker Sheet

    private var datePickerSheet: some View {
        NavigationStack {
            VStack {
                DatePicker(
                    "选择日期",
                    selection: Binding(
                        get: { store.selectedDate },
                        set: { store.selectedDate = Calendar.current.startOfDay(for: $0) }
                    ),
                    in: ...Date(),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .padding()
                Spacer()
            }
            .navigationTitle("选择记录日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("今天") {
                        store.selectToday()
                        showingDatePicker = false
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        showingDatePicker = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Formatting & Status Helpers

    private func statusColor(forRatio ratio: Double) -> Color {
        if ratio >= 0.90 && ratio <= 1.10 {
            return Self.mintGreen
        }
        if ratio > 1.10 {
            return Self.amberOrange
        }
        return Self.cobaltBlue
    }

    private func statusDescription(totalKcal: Double, targetKcal: Double) -> String {
        let ratio = totalKcal / Swift.max(1, targetKcal)
        if ratio >= 0.90 && ratio <= 1.10 {
            return "今日刚好达标"
        }
        if ratio > 1.10 {
            return "超出 \(Int((totalKcal - targetKcal).rounded())) kcal"
        }
        return "还差 \(Int(Swift.max(0, targetKcal - totalKcal).rounded())) kcal"
    }

    private func heroFooterText(for pet: PetProfile, summary: DailyFeedingSummary) -> String {
        let base = "\(pet.species.emoji) \(pet.name) (\(PetFeedingStore.formatDecimal(pet.weightKg))kg)"
        if summary.entries.isEmpty {
            return "\(base) · 暂无记录"
        }
        return "\(base) · 配方 \(summary.ratioSharePct)% / 原料 \(summary.singleSharePct)%"
    }

    private func defaultMealSlotForCurrentTime() -> MealSlot {
        PetFeedingStore.defaultMealSlot()
    }
}
