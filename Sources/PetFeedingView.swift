import SwiftUI

/// 宠物进食主视图：支持多宠（猫/狗）切换、按天翻阅、早/中/晚分餐明细、热量环与 7 日趋势。
/// 首屏节奏：顶部上下文 → 热量 Hero（一眼看清今天吃得够不够 + 顺手记一笔）→ 晚间缺口建议
/// → 餐次记录 → 身体与趋势（体重卡 + 近 7 天热量趋势）。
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

    /// 营养素图例小色点：数据系列色，不复用品牌蓝（品牌蓝只留给主按钮/选中态/进度）
    private static let proteinColor = Color(hex: "#6366F1")
    private static let fatColor = AppTheme.warning
    private static let carbColor = AppTheme.success

    var body: some View {
        NavigationStack {
            Group {
                if store.pets.isEmpty {
                    emptyPetsView
                } else if let pet = store.activePet {
                    feedingScrollView(for: pet)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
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

    // MARK: - Unified Compact Header

    private var feedingHeader: some View {
        let status = headerStatusInfo
        return AppPageHeader(
            title: "宠物进食",
            statusText: status.text,
            statusColor: status.color
        ) {
            if !store.pets.isEmpty {
                NavigationLink {
                    FeedingSummaryView(store: store)
                } label: {
                    AppHeaderIcon(systemName: "chart.bar.xaxis")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("进食汇总")

                AppHeaderToolDivider()
            }

            Button {
                showingPetManager = true
            } label: {
                AppHeaderIcon(systemName: "pawprint")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("宠物列表")

            AppHeaderToolDivider()

            NavigationLink {
                FoodLibraryView(store: store)
            } label: {
                AppHeaderIcon(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("设定进食项目")
        }
    }

    private var headerStatusInfo: (text: String?, color: Color) {
        guard let pet = store.activePet else { return (nil, AppTheme.neutralData) }
        let summary = store.summary(for: pet.id, on: store.selectedDate)
        let target = Swift.max(1, pet.dailyTargetKcal)
        let ratio = summary.totalKcal / target
        let pct = Int((ratio * 100).rounded())
        if summary.totalKcal <= 0 {
            return ("待记录", AppTheme.neutralData)
        }
        if ratio >= 0.90 && ratio <= 1.10 {
            return ("达标区间", AppTheme.success)
        }
        if ratio > 1.10 {
            return ("超出目标", AppTheme.warning)
        }
        return ("\(pct)%", AppTheme.brand)
    }

    // MARK: - Empty State

    private var emptyPetsView: some View {
        VStack(spacing: 0) {
            feedingHeader
                .padding(.horizontal)
                .padding(.top, 8)

            ContentUnavailableView {
                Label("还没有添加宠物", systemImage: "pawprint.fill")
            } description: {
                Text("支持同时记录多只猫咪和狗狗的每日进食，按营养比例或单一原料自动算热量")
            } actions: {
                Button("添加第一只宠物") {
                    directPetEditorTarget = .create
                }
                .buttonStyle(AppPrimaryPillButtonStyle())

                Button("从备份导入") {
                    showingBackupSheet = true
                }
                .buttonStyle(AppSecondaryPillButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.pageBackground)
    }

    // MARK: - Main Content

    private func feedingScrollView(for pet: PetProfile) -> some View {
        let summary = store.summary(for: pet.id, on: store.selectedDate)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                feedingHeader
                petSwitcherStrip(activePet: pet)
                dateSwitcherBar

                let staleNutritionCount = store.staleNutritionEntryCount
                if staleNutritionCount > 0 {
                    staleNutritionBanner(count: staleNutritionCount)
                }

                // 一眼看清今天吃得够不够 + 顺手记一笔
                heroCard(for: pet, summary: summary)

                // 晚间智能补给：仅 17 点后且今天有缺口时出现
                deficitSuggestionSection(for: pet, summary: summary)

                // 餐次记录区
                ForEach(MealSlot.mainMeals) { slot in
                    mealSectionCard(for: pet, slot: slot, entries: store.entries(for: pet.id, on: store.selectedDate, mealSlot: slot))
                }

                snackSection(for: pet, entries: store.entries(for: pet.id, on: store.selectedDate, mealSlot: .snack))

                // 身体与趋势区
                PetWeightCard(store: store, pet: pet)
                sevenDayTrendCard(for: pet)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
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
                                .appFont(.caption.weight(.semibold))
                            Circle()
                                .fill(dotColor)
                                .frame(width: 6, height: 6)
                            Text("\(pct)%")
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? AppTheme.soft(AppTheme.brand, opacity: 0.16) : AppTheme.cardBackground,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? AppTheme.brand : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    directPetEditorTarget = .create
                } label: {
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
    }

    // MARK: - Date Switcher

    private var dateSwitcherBar: some View {
        HStack {
            Button {
                store.shiftSelectedDate(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showingDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(PetFeedingStore.displayDateTitle(for: store.selectedDate))
                        .appFont(.subheadline.weight(.semibold))
                    if let badge = PetFeedingStore.dateBadgeText(for: store.selectedDate) {
                        Text(badge)
                            .appFont(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                store.isTodaySelected ? AppTheme.soft(AppTheme.brand, opacity: 0.16) : AppTheme.innerFill,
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
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brand)
            }

            Spacer()

            Button {
                store.shiftSelectedDate(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .foregroundStyle(store.isTodaySelected ? Color.secondary.opacity(0.35) : Color.primary)
            }
            .buttonStyle(.plain)
            .disabled(store.isTodaySelected)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            AppTheme.cardBackground,
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .strokeBorder(AppTheme.cardBorder, lineWidth: 0.5)
        )
        .shadow(color: AppTheme.cardShadow, radius: 6, x: 0, y: 2)
    }

    // MARK: - Stale Nutrition Banner

    /// 有进食记录关联的项目在记录后改过成分/热量，这些记录仍按旧数据计算：提示并可一键按最新数据重算
    private func staleNutritionBanner(count: Int) -> some View {
        Button {
            showingRecalcSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)
                Text("\(count) 条进食记录仍按旧营养数据计算")
                    .appFont(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("按最新数据重算 →")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brand)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                AppTheme.cardBackground,
                in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hero Card

    /// 核心 Hero 卡：左侧主进度环 +「已摄入 / 目标」与达标状态，下方营养素小色点，
    /// 底部 1 个主按钮（+ 记一笔）+ 1 个次按钮（拍照识食），其余动作收进 ⋯ 菜单。
    private func heroCard(for pet: PetProfile, summary: DailyFeedingSummary) -> some View {
        let target = Swift.max(1, pet.dailyTargetKcal)
        let ratio = summary.totalKcal / target
        let clampedProgress = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100).rounded())
        let status = statusPresentation(totalKcal: summary.totalKcal, targetKcal: target)
        let canCopyPreviousDay = summary.entries.isEmpty
            && store.hasPreviousDayEntries(for: pet.id, relativeTo: store.selectedDate)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(AppTheme.innerFill, lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: clampedProgress)
                        .stroke(AppTheme.brand, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .appFont(.system(size: 16, weight: .bold).monospacedDigit())
                }
                .frame(width: 86, height: 86)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("今日完成 \(pct)%")

                VStack(alignment: .leading, spacing: 4) {
                    Text("已摄入 / 目标")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(Int(summary.totalKcal.rounded()))")
                            .appFont(.title.weight(.bold).monospacedDigit())
                        Text("/ \(Int(target.rounded())) kcal")
                            .appFont(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    Text(status.text)
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(status.color)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    macroCapsule(label: "总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g", dotColor: nil)
                    macroCapsule(label: "蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g", dotColor: Self.proteinColor)
                    macroCapsule(label: "脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g", dotColor: Self.fatColor)
                    macroCapsule(label: "碳水 \(PetFeedingStore.formatDecimal(summary.carbG))g", dotColor: Self.carbColor)
                }
            }

            Divider()

            Text(heroFooterText(for: pet, summary: summary))
                .appFont(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 8) {
                Button {
                    photoQuickLogTarget = FoodPhotoQuickLogTarget(
                        petID: pet.id,
                        mealSlot: defaultMealSlotForCurrentTime(),
                        autoStart: .camera
                    )
                } label: {
                    Label("拍照识食", systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppSecondaryPillButtonStyle(tint: AppTheme.success))

                Button {
                    logSheetTarget = .create(petID: pet.id, mealSlot: defaultMealSlotForCurrentTime())
                } label: {
                    Text("+ 记一笔")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())

                Menu {
                    if canCopyPreviousDay {
                        Button {
                            store.copyPreviousDay(for: pet.id, to: store.selectedDate)
                        } label: {
                            Label("复制昨日记录", systemImage: "doc.on.doc")
                        }
                        Divider()
                    }
                    Button {
                        photoQuickLogTarget = FoodPhotoQuickLogTarget(
                            petID: pet.id,
                            mealSlot: defaultMealSlotForCurrentTime(),
                            autoStart: .photoLibrary
                        )
                    } label: {
                        Label("从相册选图识食", systemImage: "photo.on.rectangle")
                    }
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
                    Image(systemName: "ellipsis")
                        .appFont(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background(AppTheme.innerFill, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("更多记录方式")
            }
        }
        .appCard(heroWash: AppTheme.brand)
    }

    private func macroCapsule(label: String, dotColor: Color?) -> some View {
        HStack(spacing: 4) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .appFont(.caption.weight(.medium).monospacedDigit())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            dotColor?.opacity(0.12) ?? AppTheme.innerFill,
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
                // 接近目标：收成单行轻提示条，不占首屏高度
                Button {
                    suggestionSheetPet = pet
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)
                        Text("\(store.isTodaySelected ? "今日" : "当日")已接近目标（还可补 \(Int(advice.dailyDeficitKcal.rounded())) kcal）")
                            .appFont(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Text("补餐建议 →")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.brand)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        AppTheme.cardBackground,
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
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
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.brand)
                Text("\(dayLabel)缺口喂食建议")
                    .appFont(.subheadline.weight(.bold))
                AppBadge(text: "缺口 \(deficitInt) kcal", color: .secondary)

                Spacer()

                Button("全部方案 →") {
                    suggestionSheetPet = pet
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.brand)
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
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看或筛选") {
                        suggestionSheetPet = pet
                    }
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brand)
                }
            }
        }
        .appCard()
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
                            .appFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let tag = suggestion.reasonTags.first {
                            Text(tag)
                                .appFont(.caption2.weight(.medium))
                                .foregroundStyle(AppTheme.success)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(AppTheme.soft(AppTheme.success, opacity: 0.12), in: Capsule())
                        }
                    }

                    let servingSuffix = suggestion.servingHint.map { " (\($0))" } ?? ""
                    Text("建议 \(PetFeedingStore.formatGrams(suggestion.grams))g\(servingSuffix) · 约 \(Int(suggestion.kcal.rounded())) kcal")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("+ 记入\(defaultSlot.label)") {
                store.addLogEntry(
                    petID: pet.id,
                    date: store.selectedDate,
                    mealSlot: defaultSlot,
                    food: suggestion.food,
                    grams: suggestion.grams,
                    note: ""
                )
            }
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
            .fixedSize()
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
                            .appFont(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(combo.subtitleTag)
                            .appFont(.caption2.weight(.medium))
                            .foregroundStyle(AppTheme.brand)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(AppTheme.soft(AppTheme.brand, opacity: 0.12), in: Capsule())
                    }

                    let pHint = combo.primary.servingHint.map { "\($0)/" } ?? ""
                    Text("\(pHint)\(PetFeedingStore.formatGrams(combo.primary.grams))g + \(PetFeedingStore.formatGrams(combo.secondary.grams))g · 约 \(Int(combo.totalKcal.rounded())) kcal")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("+ 记入\(defaultSlot.label)") {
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
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.brand))
            .fixedSize()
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
                    .appFont(.headline)

                if !entries.isEmpty {
                    AppBadge(text: "\(PetFeedingStore.formatGrams(mealGrams))g · \(Int(mealKcal.rounded())) kcal", color: .secondary)
                }

                Spacer()

                Button {
                    logSheetTarget = .create(petID: pet.id, mealSlot: slot)
                } label: {
                    MealQuickAddPill(title: "记一笔")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("记\(slot.label)")
            }

            if entries.isEmpty {
                // 录入入口只保留头部「＋ 记一笔」胶囊，空态行不再重复放按钮
                Text("暂无\(slot.label)记录")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                ForEach(entries) { entry in
                    Divider()
                    entryRow(entry)
                }
            }
        }
        .appCard()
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
                        .appFont(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    MealQuickAddPill(title: "记加餐")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(
                    AppTheme.cardBackground.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                        .strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
                )
            }
            .buttonStyle(.plain)
        } else {
            mealSectionCard(for: pet, slot: .snack, entries: entries)
        }
    }

    /// 记录行：食物名、克重、热量在第一视觉层；营养拆解与备注降到第二行
    private func entryRow(_ entry: FeedingLogEntry) -> some View {
        Button {
            logSheetTarget = .edit(entry)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.foodName)
                            .appFont(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(entry.isOneTime ? "单次识图" : entry.mode.badgeLabel)
                            .appFont(.caption2)
                            .foregroundStyle(entry.isOneTime ? AppTheme.success : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                entry.isOneTime ? AppTheme.soft(AppTheme.success) : AppTheme.innerFill,
                                in: Capsule()
                            )

                        if store.isNutritionStale(entry) {
                            Image(systemName: "clock.arrow.circlepath")
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.warning)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("蛋白 \(PetFeedingStore.formatDecimal(entry.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(entry.fatG))g")
                        if !entry.note.isEmpty {
                            Text("· \(entry.note)")
                                .lineLimit(1)
                        }
                    }
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(Int(entry.kcal.rounded())) kcal")
                        .appFont(.subheadline.weight(.bold).monospacedDigit())
                    Text("\(PetFeedingStore.formatGrams(entry.grams))g")
                        .appFont(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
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
                        .appFont(.caption.weight(.bold))
                    Text("目标 \(Int(target.rounded())) kcal")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                NavigationLink {
                    FeedingSummaryView(store: store, initialGranularity: .week)
                } label: {
                    Text("日/周/月汇总 →")
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brand)
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                ForEach(bars, id: \.date) { item in
                    let isSelected = Calendar.current.isDate(item.date, inSameDayAs: store.selectedDate)
                    let kcal = item.summary.totalKcal
                    let ratioHeight = kcal <= 0 ? 0.08 : Swift.min(1.0, Swift.max(0.12, kcal / maxScale))
                    let barColor: Color = kcal <= 0
                        ? AppTheme.innerFill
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
                                .appFont(.caption2.monospacedDigit())
                                .fontWeight(isSelected ? .bold : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .appCard()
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

    /// 状态圆点 / 趋势柱的语义色：达标 = 成功绿，超限 = 警告琥珀，未达标 = 中性灰（不再用品牌蓝）
    private func statusColor(forRatio ratio: Double) -> Color {
        if ratio >= 0.90 && ratio <= 1.10 {
            return AppTheme.success
        }
        if ratio > 1.10 {
            return AppTheme.warning
        }
        return AppTheme.neutralData
    }

    /// Hero 卡状态文案与语义色：达标绿 / 超限琥珀 / 未达标弱化为次要文字
    private func statusPresentation(totalKcal: Double, targetKcal: Double) -> (text: String, color: Color) {
        let ratio = totalKcal / Swift.max(1, targetKcal)
        if ratio >= 0.90 && ratio <= 1.10 {
            return ("今日刚好达标", AppTheme.success)
        }
        if ratio > 1.10 {
            return ("超出 \(Int((totalKcal - targetKcal).rounded())) kcal", AppTheme.warning)
        }
        return ("还差 \(Int(Swift.max(0, targetKcal - totalKcal).rounded())) kcal", Color.secondary)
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

/// 餐次卡唯一录入入口的胶囊视觉：加号图标 + 文案，浅底 + 1pt 描边，与全局胶囊体系一致。
/// 仅作视觉呈现，外层按钮负责点击与按压反馈。
private struct MealQuickAddPill: View {
    let title: String
    var tint: Color = AppTheme.brand

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "plus")
                .appFont(.system(size: 10, weight: .heavy))
            Text(title)
                .appFont(.caption.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(AppTheme.soft(tint, opacity: 0.12), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.soft(tint, opacity: 0.26), lineWidth: 1)
        )
        .contentShape(Capsule())
    }
}
