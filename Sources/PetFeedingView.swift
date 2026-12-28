import SwiftUI

/// 宠物进食主视图：支持多宠（猫/狗）切换、按天翻阅、早/中/晚分餐明细、热量环与 7 日趋势。
/// 首屏节奏：顶部上下文 → 热量 Hero（一眼看清今天吃得够不够 + 顺手记一笔）→ 晚间缺口建议
/// → 餐次记录 → 身体与趋势（体重卡 + 近 7 天热量趋势）。
struct PetFeedingView: View {
    @ObservedObject var store: PetFeedingStore
    var medicalStore: PetMedicalStore? = nil

    @State private var showingPetManager = false
    @State private var showingFoodLibrary = false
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
    private static let proteinColor = AppTheme.medical
    private static let fatColor = AppTheme.terracotta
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
            .navigationDestination(isPresented: $showingFoodLibrary) {
                FoodLibraryView(store: store)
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

    // MARK: - Unified Compact Header

    private var feedingHeader: some View {
        AppPageHeader(
            title: "宠物进食"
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

            Menu {
                Button {
                    showingPetManager = true
                } label: {
                    Label("宠物列表", systemImage: "pawprint")
                }

                Button {
                    showingFoodLibrary = true
                } label: {
                    Label("设定进食项目", systemImage: "slider.horizontal.3")
                }

                if store.staleNutritionEntryCount > 0 {
                    Button {
                        showingRecalcSheet = true
                    } label: {
                        Label("按最新营养数据重算", systemImage: "clock.arrow.circlepath")
                    }
                }

                Divider()

                Button {
                    showingBackupSheet = true
                } label: {
                    Label("喂食数据备份与导入", systemImage: "externaldrive")
                }
            } label: {
                AppHeaderIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多管理")
        }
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
                GlobalPetSwitcherStrip(
                    store: store,
                    tint: AppTheme.brand,
                    progressRatio: { pet in
                        let daySummary = store.summary(for: pet.id, on: store.selectedDate)
                        let target = Swift.max(1, pet.dailyTargetKcal)
                        return daySummary.totalKcal / target
                    },
                    badgeText: { pet in
                        let daySummary = store.summary(for: pet.id, on: store.selectedDate)
                        let target = Swift.max(1, pet.dailyTargetKcal)
                        let pct = Int(((daySummary.totalKcal / target) * 100).rounded())
                        return "\(pct)%"
                    },
                    hidesBadgeWhenSelected: true,
                    onAdd: { directPetEditorTarget = .create }
                )
                dateSwitcherBar

                let staleNutritionCount = store.staleNutritionEntryCount
                if staleNutritionCount > 0 {
                    staleNutritionBanner(count: staleNutritionCount)
                }

                // 一眼看清今天吃得够不够 + 顺手记一笔
                heroCard(for: pet, summary: summary)

                // 晚间智能补给：仅 17 点后且今天有缺口时出现
                deficitSuggestionSection(for: pet, summary: summary)

                // 今日餐单手帐（合并早/午/晚/加餐，空餐次自动收折为单行，显著降低首屏滑动）
                dailyMealLedgerCard(for: pet)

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

    // MARK: - Date Switcher (无厚卡行内日期条)

    private var dateSwitcherBar: some View {
        AppInlineDateBar(
            title: PetFeedingStore.displayDateTitle(for: store.selectedDate),
            badge: PetFeedingStore.dateBadgeText(for: store.selectedDate),
            isToday: store.isTodaySelected,
            onPrevious: { store.shiftSelectedDate(by: -1) },
            onNext: { store.shiftSelectedDate(by: 1) },
            onTapDate: { showingDatePicker = true },
            onSelectToday: { store.selectToday() }
        )
    }

    // MARK: - Stale Nutrition Banner (轻量单行提示，不打断首屏层级)

    /// 有进食记录关联的项目在记录后改过成分/热量，这些记录仍按旧数据计算：提示并可一键按最新数据重算
    private func staleNutritionBanner(count: Int) -> some View {
        Button {
            showingRecalcSheet = true
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)
                Text("\(count) 条记录按旧营养数据计算")
                    .appFont(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("重算 →")
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.warning)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                AppTheme.soft(AppTheme.warning, opacity: 0.11),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AppTheme.warning.opacity(0.24), lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hero Card (清屿宠记冷渐变头卡：定制宠物头像 + 唯一进度焦点 + 紧凑 4 列营养条 + 统一录入主入口)

    private func heroCard(for pet: PetProfile, summary: DailyFeedingSummary) -> some View {
        let target = Swift.max(1, pet.dailyTargetKcal)
        let ratio = summary.totalKcal / target
        let clampedProgress = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100).rounded())
        let status = statusPresentation(totalKcal: summary.totalKcal, targetKcal: target)
        let canCopyPreviousDay = summary.entries.isEmpty
            && store.hasPreviousDayEntries(for: pet.id, relativeTo: store.selectedDate)

        return VStack(alignment: .leading, spacing: 12) {
            // 宠物头像身份头行 + 当日缺口/达标徽标
            HStack(alignment: .center, spacing: 10) {
                PetAvatarView(species: pet.species, size: 44, cornerRadius: 14)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(pet.name)
                            .appFont(.subheadline.weight(.bold))
                            .lineLimit(1)
                        Text("\(PetFeedingStore.formatDecimal(pet.weightKg))kg")
                            .appFont(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(heroSubtitleText(for: summary))
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                AppBadge(text: status.text, color: status.color)
            }

            // 进度环 + 核心热量大字
            HStack(alignment: .center, spacing: 16) {
                ZStack {
                    Circle()
                        .stroke(AppTheme.trackFill, lineWidth: 7)
                    Circle()
                        .trim(from: 0, to: clampedProgress)
                        .stroke(
                            LinearGradient(
                                colors: [AppTheme.brand, AppTheme.terracotta],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text("\(pct)%")
                            .appFont(.system(size: 17, weight: .bold).design(.serif).monospacedDigit())
                        Text("今日达标")
                            .appFont(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 76, height: 76)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("今日完成 \(pct)%")

                VStack(alignment: .leading, spacing: 3) {
                    Text("已摄入 / 每日目标")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(Int(summary.totalKcal.rounded()))")
                            .appFont(.system(size: 30, weight: .bold).design(.serif).monospacedDigit())
                        Text("/ \(Int(target.rounded())) kcal")
                            .appFont(.footnote.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 0)
            }

            // 紧凑 4 列内嵌营养条（替代 4 个厚重独立胶囊）
            HStack(spacing: 6) {
                macroColumn(label: "总重", value: "\(PetFeedingStore.formatGrams(summary.totalGrams))g", dotColor: nil)
                macroColumn(label: "蛋白", value: "\(PetFeedingStore.formatDecimal(summary.proteinG))g", dotColor: Self.proteinColor)
                macroColumn(label: "脂肪", value: "\(PetFeedingStore.formatDecimal(summary.fatG))g", dotColor: Self.fatColor)
                macroColumn(label: "碳水", value: "\(PetFeedingStore.formatDecimal(summary.carbG))g", dotColor: Self.carbColor)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(
                AppTheme.innerFill.opacity(0.68),
                in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
            )

            // 明确主次动线：+ 记一笔 居主位（统一录入入口），拍照识食 次之
            HStack(spacing: 8) {
                Button {
                    logSheetTarget = .create(petID: pet.id, mealSlot: defaultMealSlotForCurrentTime())
                } label: {
                    Label("记一笔", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())
                .layoutPriority(1.2)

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
                .buttonStyle(AppSecondaryPillButtonStyle(tint: AppTheme.brand))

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
                        .frame(width: 42, height: 42)
                        .background(AppTheme.innerFill, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("更多记录方式")
            }
        }
        .appCard(padding: 15, heroWash: AppTheme.brand)
    }

    private func macroColumn(label: String, value: String, dotColor: Color?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(label)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .appFont(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    .foregroundStyle(AppTheme.terracotta)
                Text("\(dayLabel)缺口喂食建议")
                    .appFont(.subheadline.weight(.bold))
                AppBadge(text: "缺口 \(deficitInt) kcal", color: AppTheme.terracotta)

                Spacer()

                Button("全部方案 →") {
                    suggestionSheetPet = pet
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.terracotta)
            }

            if let firstSingle = topSingle {
                AppDashedDivider(color: AppTheme.terracotta.opacity(0.24))
                singleSuggestionPreviewRow(pet: pet, suggestion: firstSingle, defaultSlot: defaultSlot)

                if let combo = topCombo {
                    AppDashedDivider(color: AppTheme.terracotta.opacity(0.24))
                    comboSuggestionPreviewRow(pet: pet, combo: combo, defaultSlot: defaultSlot)
                } else if let second = secondSingle {
                    AppDashedDivider(color: AppTheme.terracotta.opacity(0.24))
                    singleSuggestionPreviewRow(pet: pet, suggestion: second, defaultSlot: defaultSlot)
                }
            } else {
                AppDashedDivider(color: AppTheme.terracotta.opacity(0.24))
                HStack {
                    Text("暂无匹配\(pet.species.shortLabel)用的进食项目")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("查看或筛选") {
                        suggestionSheetPet = pet
                    }
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.terracotta)
                }
            }
        }
        .padding(AppTheme.cardPadding)
        .background(
            AppTheme.soft(AppTheme.terracotta, opacity: 0.11),
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .strokeBorder(AppTheme.terracotta.opacity(0.28), lineWidth: 0.8)
        )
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
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.terracotta))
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
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: AppTheme.terracotta))
            .fixedSize()
        }
    }

    // MARK: - Unified Meal Ledger Card (UI 4.0：只展示已记餐次，所有新增统一走 Hero 主入口)

    private func dailyMealLedgerCard(for pet: PetProfile) -> some View {
        let allSlots = MealSlot.mainMeals + [.snack]
        let nonEmptySlots: [(slot: MealSlot, entries: [FeedingLogEntry])] = allSlots.compactMap { slot in
            let entries = store.entries(for: pet.id, on: store.selectedDate, mealSlot: slot)
            return entries.isEmpty ? nil : (slot, entries)
        }
        let totalItemCount = nonEmptySlots.reduce(0) { $0 + $1.entries.count }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(store.isTodaySelected ? "今日餐单" : "当日餐单")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                if !nonEmptySlots.isEmpty {
                    Text("已记 \(nonEmptySlots.count) 餐 · \(totalItemCount) 项")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if nonEmptySlots.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "fork.knife")
                        .appFont(.caption)
                        .foregroundStyle(.tertiary)
                    Text("\(store.isTodaySelected ? "今日" : "当天")还没有进食记录，点击上方「+ 记一笔」添加")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            } else {
                ForEach(Array(nonEmptySlots.enumerated()), id: \.element.slot.id) { index, block in
                    if index > 0 {
                        AppDashedDivider()
                    }
                    mealLedgerSlotBlock(slot: block.slot, entries: block.entries)
                }
            }
        }
        .appCard()
    }

    private func mealLedgerSlotBlock(slot: MealSlot, entries: [FeedingLogEntry]) -> some View {
        let mealGrams = entries.reduce(0.0) { $0 + $1.grams }
        let mealKcal = entries.reduce(0.0) { $0 + $1.kcal }

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Circle()
                    .fill(slot.color)
                    .frame(width: 8, height: 8)
                Text(slot.label)
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                AppBadge(
                    text: "\(PetFeedingStore.formatGrams(mealGrams))g · \(Int(mealKcal.rounded())) kcal",
                    color: AppTheme.deviceBadge
                )
            }

            ForEach(entries) { entry in
                entryRow(entry)
            }
        }
        .padding(.vertical, 1)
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

    /// Hero 卡状态文案与语义色：达标绿 / 超限琥珀 / 未达标使用陶土暖橘提示缺口
    private func statusPresentation(totalKcal: Double, targetKcal: Double) -> (text: String, color: Color) {
        let ratio = totalKcal / Swift.max(1, targetKcal)
        if ratio >= 0.90 && ratio <= 1.10 {
            return ("今日刚好达标", AppTheme.success)
        }
        if ratio > 1.10 {
            return ("超出 \(Int((totalKcal - targetKcal).rounded())) kcal", AppTheme.warning)
        }
        return ("还差 \(Int(Swift.max(0, targetKcal - totalKcal).rounded())) kcal", AppTheme.terracotta)
    }

    private func heroSubtitleText(for summary: DailyFeedingSummary) -> String {
        if summary.entries.isEmpty {
            return store.isTodaySelected ? "今日暂无记录" : "当天暂无记录"
        }
        return "配方 \(summary.ratioSharePct)% / 原料 \(summary.singleSharePct)%"
    }

    private func defaultMealSlotForCurrentTime() -> MealSlot {
        PetFeedingStore.defaultMealSlot()
    }
}
