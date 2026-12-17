import Charts
import SwiftUI

enum FeedingSummaryGranularity: String, CaseIterable, Identifiable {
    case day
    case week
    case month

    var id: String { rawValue }

    var label: String {
        switch self {
        case .day: return "按日"
        case .week: return "按周"
        case .month: return "按月"
        }
    }
}

enum FeedingSummaryFoodSort: String, CaseIterable, Identifiable {
    case gramsDesc
    case kcalDesc
    case countDesc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gramsDesc: return "按克重"
        case .kcalDesc: return "按热量"
        case .countDesc: return "按次数"
        }
    }
}

private struct FeedingSummaryPeriod {
    let granularity: FeedingSummaryGranularity
    let start: Date
    let end: Date
    let title: String
    let badgeText: String?
    let returnButtonTitle: String
    let totalDays: Int
    let elapsedDays: Int
    let canStepForward: Bool
}

private struct FeedingSummaryDayBucket: Identifiable {
    let dayKey: String
    let date: Date
    let weekdayShortLabel: String
    let dayNumberLabel: String
    let detailTitle: String
    let summary: DailyFeedingSummary
    let isFuture: Bool

    var id: String { dayKey }
}

private struct FeedingSummaryFoodItem: Identifiable {
    let id: String
    let foodName: String
    let category: FoodCategory
    let mode: FoodCalculationMode
    let entryCount: Int
    let dayCount: Int
    let totalGrams: Double
    let totalKcal: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let mealSlotBreakdown: [(slot: MealSlot, grams: Double, kcal: Double, count: Int)]
    let dailyBreakdown: [(dayKey: String, date: Date?, grams: Double, kcal: Double)]
}

private struct FeedingSummaryCategoryBucket: Identifiable {
    let category: FoodCategory
    let totalGrams: Double
    let totalKcal: Double
    let count: Int

    var id: FoodCategory { category }
}

private struct FeedingSummaryMealSlotBucket: Identifiable {
    let slot: MealSlot
    let totalGrams: Double
    let totalKcal: Double
    let count: Int

    var id: MealSlot { slot }
}

private struct FeedingPeriodReport {
    let period: FeedingSummaryPeriod
    let entries: [FeedingLogEntry]
    let dayBuckets: [FeedingSummaryDayBucket]
    let recordedDayBuckets: [FeedingSummaryDayBucket]
    let foodItems: [FeedingSummaryFoodItem]
    let categoryBuckets: [FeedingSummaryCategoryBucket]
    let mealSlotBuckets: [FeedingSummaryMealSlotBucket]
    let totalGrams: Double
    let totalKcal: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let ratioKcal: Double
    let singleKcal: Double
    let onTargetDays: Int
    let underDays: Int
    let overDays: Int
}

private enum FeedingSummaryCalculator {

    private static let mondayFirstCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_Hans_CN")
        cal.timeZone = .current
        cal.firstWeekday = 2
        return cal
    }()

    private static let monthYearFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月"
        return formatter
    }()

    private static let shortMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    private static let fullMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private static let fullDayTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy年M月d日 EEEE"
        return formatter
    }()

    static func period(
        for anchorDate: Date,
        granularity: FeedingSummaryGranularity,
        referenceToday: Date = Date()
    ) -> FeedingSummaryPeriod {
        let cal = mondayFirstCalendar
        let todayStart = cal.startOfDay(for: referenceToday)
        let anchorStart = cal.startOfDay(for: anchorDate)

        switch granularity {
        case .day:
            let clamped = Swift.min(anchorStart, todayStart)
            let sameYear = cal.component(.year, from: clamped) == cal.component(.year, from: todayStart)
            let title = sameYear
                ? PetFeedingStore.displayDateTitle(for: clamped)
                : fullDayTitleFormatter.string(from: clamped)
            return FeedingSummaryPeriod(
                granularity: .day,
                start: clamped,
                end: clamped,
                title: title,
                badgeText: PetFeedingStore.dateBadgeText(for: clamped),
                returnButtonTitle: "回今天",
                totalDays: 1,
                elapsedDays: 1,
                canStepForward: clamped < todayStart
            )

        case .week:
            let currentWeekStart = mondayStart(of: todayStart)
            let rawWeekStart = mondayStart(of: anchorStart)
            let start = Swift.min(rawWeekStart, currentWeekStart)
            let end = cal.date(byAdding: .day, value: 6, to: start) ?? start

            let startYear = cal.component(.year, from: start)
            let endYear = cal.component(.year, from: end)
            let todayYear = cal.component(.year, from: todayStart)
            let title: String
            if startYear == endYear && startYear == todayYear {
                title = "\(shortMonthDayFormatter.string(from: start)) - \(shortMonthDayFormatter.string(from: end))"
            } else {
                title = "\(fullMonthDayFormatter.string(from: start)) - \(fullMonthDayFormatter.string(from: end))"
            }

            let weeksDiff = (cal.dateComponents([.day], from: start, to: currentWeekStart).day ?? 0) / 7
            let badge: String?
            if weeksDiff == 0 {
                badge = "本周"
            } else if weeksDiff == 1 {
                badge = "上周"
            } else if weeksDiff > 1 {
                badge = "\(weeksDiff)周前"
            } else {
                badge = nil
            }

            let elapsed: Int
            if start == currentWeekStart {
                let daysIntoWeek = (cal.dateComponents([.day], from: start, to: todayStart).day ?? 0) + 1
                elapsed = Swift.min(7, Swift.max(1, daysIntoWeek))
            } else {
                elapsed = 7
            }

            return FeedingSummaryPeriod(
                granularity: .week,
                start: start,
                end: end,
                title: title,
                badgeText: badge,
                returnButtonTitle: "回本周",
                totalDays: 7,
                elapsedDays: elapsed,
                canStepForward: start < currentWeekStart
            )

        case .month:
            let currentMonthStart = monthStart(of: todayStart)
            let rawMonthStart = monthStart(of: anchorStart)
            let start = Swift.min(rawMonthStart, currentMonthStart)
            let totalDays = cal.range(of: .day, in: .month, for: start)?.count ?? 30
            let end = cal.date(byAdding: .day, value: totalDays - 1, to: start) ?? start

            let monthsDiff = cal.dateComponents([.month], from: start, to: currentMonthStart).month ?? 0
            let badge: String?
            if monthsDiff == 0 {
                badge = "本月"
            } else if monthsDiff == 1 {
                badge = "上月"
            } else if monthsDiff > 1 {
                badge = "\(monthsDiff)个月前"
            } else {
                badge = nil
            }

            let elapsed: Int
            if start == currentMonthStart {
                let dayOfMonth = cal.component(.day, from: todayStart)
                elapsed = Swift.min(totalDays, Swift.max(1, dayOfMonth))
            } else {
                elapsed = totalDays
            }

            return FeedingSummaryPeriod(
                granularity: .month,
                start: start,
                end: end,
                title: monthYearFormatter.string(from: start),
                badgeText: badge,
                returnButtonTitle: "回本月",
                totalDays: totalDays,
                elapsedDays: elapsed,
                canStepForward: start < currentMonthStart
            )
        }
    }

    static func shift(
        anchorDate: Date,
        granularity: FeedingSummaryGranularity,
        by step: Int,
        referenceToday: Date = Date()
    ) -> Date {
        let cal = mondayFirstCalendar
        let currentPeriod = period(for: anchorDate, granularity: granularity, referenceToday: referenceToday)
        let target: Date
        switch granularity {
        case .day:
            target = cal.date(byAdding: .day, value: step, to: currentPeriod.start) ?? currentPeriod.start
        case .week:
            target = cal.date(byAdding: .day, value: step * 7, to: currentPeriod.start) ?? currentPeriod.start
        case .month:
            target = cal.date(byAdding: .month, value: step, to: currentPeriod.start) ?? currentPeriod.start
        }
        return period(for: target, granularity: granularity, referenceToday: referenceToday).start
    }

    static func buildReport(
        pet: PetProfile,
        store: PetFeedingStore,
        anchorDate: Date,
        granularity: FeedingSummaryGranularity,
        foodSort: FeedingSummaryFoodSort
    ) -> FeedingPeriodReport {
        let cal = mondayFirstCalendar
        let todayStart = cal.startOfDay(for: Date())
        let period = period(for: anchorDate, granularity: granularity, referenceToday: todayStart)
        let scopedEntries = store.entries(for: pet.id, from: period.start, to: period.end)
        let groupedByDay = Dictionary(grouping: scopedEntries, by: \.dayKey)

        var dayBuckets: [FeedingSummaryDayBucket] = []
        dayBuckets.reserveCapacity(period.totalDays)

        for offset in 0..<period.totalDays {
            guard let dayDate = cal.date(byAdding: .day, value: offset, to: period.start) else { continue }
            let dayKey = PetFeedingStore.dayKey(for: dayDate)
            let dayLogs = (groupedByDay[dayKey] ?? []).sorted { lhs, rhs in
                if lhs.mealSlot.sortOrder != rhs.mealSlot.sortOrder {
                    return lhs.mealSlot.sortOrder < rhs.mealSlot.sortOrder
                }
                return lhs.createdAt < rhs.createdAt
            }
            let summary = PetFeedingStore.summarize(dayLogs)
            let weekdayLabel = weekdayShort(for: dayDate, calendar: cal)
            let dayNum = cal.component(.day, from: dayDate)
            dayBuckets.append(
                FeedingSummaryDayBucket(
                    dayKey: dayKey,
                    date: dayDate,
                    weekdayShortLabel: weekdayLabel,
                    dayNumberLabel: "\(dayNum)",
                    detailTitle: PetFeedingStore.displayDateTitle(for: dayDate),
                    summary: summary,
                    isFuture: dayDate > todayStart
                )
            )
        }

        let recordedDays = dayBuckets.filter { !$0.summary.entries.isEmpty }
        let recordedDaysNewestFirst = Array(recordedDays.reversed())

        let target = Swift.max(1.0, pet.dailyTargetKcal)
        var onTargetDays = 0
        var underDays = 0
        var overDays = 0
        var totalGrams = 0.0
        var totalKcal = 0.0
        var proteinG = 0.0
        var fatG = 0.0
        var carbG = 0.0
        var ratioKcal = 0.0
        var singleKcal = 0.0

        for bucket in recordedDays {
            let s = bucket.summary
            totalGrams += s.totalGrams
            totalKcal += s.totalKcal
            proteinG += s.proteinG
            fatG += s.fatG
            carbG += s.carbG
            ratioKcal += s.ratioKcal
            singleKcal += s.singleKcal

            let ratio = s.totalKcal / target
            if ratio >= 0.90 && ratio <= 1.10 {
                onTargetDays += 1
            } else if ratio > 1.10 {
                overDays += 1
            } else {
                underDays += 1
            }
        }

        let foodItems = aggregateFoods(entries: scopedEntries, sort: foodSort)
        let categoryBuckets = aggregateCategories(entries: scopedEntries)
        let mealSlotBuckets = aggregateMealSlots(entries: scopedEntries)

        return FeedingPeriodReport(
            period: period,
            entries: scopedEntries,
            dayBuckets: dayBuckets,
            recordedDayBuckets: recordedDaysNewestFirst,
            foodItems: foodItems,
            categoryBuckets: categoryBuckets,
            mealSlotBuckets: mealSlotBuckets,
            totalGrams: totalGrams,
            totalKcal: totalKcal,
            proteinG: proteinG,
            fatG: fatG,
            carbG: carbG,
            ratioKcal: ratioKcal,
            singleKcal: singleKcal,
            onTargetDays: onTargetDays,
            underDays: underDays,
            overDays: overDays
        )
    }

    // MARK: - Private Helpers

    private static func mondayStart(of date: Date) -> Date {
        let cal = mondayFirstCalendar
        let dayStart = cal.startOfDay(for: date)
        let weekday = cal.component(.weekday, from: dayStart) // 1=Sun, 2=Mon...
        let daysFromMonday = (weekday - 2 + 7) % 7
        return cal.date(byAdding: .day, value: -daysFromMonday, to: dayStart) ?? dayStart
    }

    private static func monthStart(of date: Date) -> Date {
        let cal = mondayFirstCalendar
        let comps = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comps) ?? cal.startOfDay(for: date)
    }

    private static func weekdayShort(for date: Date, calendar: Calendar) -> String {
        switch calendar.component(.weekday, from: date) {
        case 2: return "周一"
        case 3: return "周二"
        case 4: return "周三"
        case 5: return "周四"
        case 6: return "周五"
        case 7: return "周六"
        default: return "周日"
        }
    }

    private static func aggregateFoods(
        entries: [FeedingLogEntry],
        sort: FeedingSummaryFoodSort
    ) -> [FeedingSummaryFoodItem] {
        struct Key: Hashable {
            let foodName: String
            let category: FoodCategory
            let mode: FoodCalculationMode
        }

        var groups: [Key: [FeedingLogEntry]] = [:]
        for entry in entries {
            let key = Key(foodName: entry.foodName, category: entry.category, mode: entry.mode)
            groups[key, default: []].append(entry)
        }

        let items: [FeedingSummaryFoodItem] = groups.map { key, groupEntries in
            let distinctDays = Set(groupEntries.map(\.dayKey))
            let totalGrams = groupEntries.reduce(0.0) { $0 + $1.grams }
            let totalKcal = groupEntries.reduce(0.0) { $0 + $1.kcal }
            let proteinG = groupEntries.reduce(0.0) { $0 + $1.proteinG }
            let fatG = groupEntries.reduce(0.0) { $0 + $1.fatG }
            let carbG = groupEntries.reduce(0.0) { $0 + $1.carbG }

            let slotBreakdown: [(slot: MealSlot, grams: Double, kcal: Double, count: Int)] = MealSlot.allCases.compactMap { slot in
                let matched = groupEntries.filter { $0.mealSlot == slot }
                guard !matched.isEmpty else { return nil }
                return (
                    slot: slot,
                    grams: matched.reduce(0.0) { $0 + $1.grams },
                    kcal: matched.reduce(0.0) { $0 + $1.kcal },
                    count: matched.count
                )
            }

            let byDay = Dictionary(grouping: groupEntries, by: \.dayKey)
            let dailyBreakdown: [(dayKey: String, date: Date?, grams: Double, kcal: Double)] = byDay.keys
                .sorted(by: >)
                .compactMap { dayKey in
                    guard let dayEntries = byDay[dayKey] else { return nil }
                    return (
                        dayKey: dayKey,
                        date: PetFeedingStore.date(fromDayKey: dayKey),
                        grams: dayEntries.reduce(0.0) { $0 + $1.grams },
                        kcal: dayEntries.reduce(0.0) { $0 + $1.kcal }
                    )
                }

            return FeedingSummaryFoodItem(
                id: "\(key.foodName)|\(key.category.rawValue)|\(key.mode.rawValue)",
                foodName: key.foodName,
                category: key.category,
                mode: key.mode,
                entryCount: groupEntries.count,
                dayCount: distinctDays.count,
                totalGrams: totalGrams,
                totalKcal: totalKcal,
                proteinG: proteinG,
                fatG: fatG,
                carbG: carbG,
                mealSlotBreakdown: slotBreakdown,
                dailyBreakdown: dailyBreakdown
            )
        }

        return items.sorted { lhs, rhs in
            switch sort {
            case .gramsDesc:
                if abs(lhs.totalGrams - rhs.totalGrams) > 0.05 {
                    return lhs.totalGrams > rhs.totalGrams
                }
                return lhs.totalKcal > rhs.totalKcal
            case .kcalDesc:
                if abs(lhs.totalKcal - rhs.totalKcal) > 0.1 {
                    return lhs.totalKcal > rhs.totalKcal
                }
                return lhs.totalGrams > rhs.totalGrams
            case .countDesc:
                if lhs.entryCount != rhs.entryCount {
                    return lhs.entryCount > rhs.entryCount
                }
                return lhs.totalGrams > rhs.totalGrams
            }
        }
    }

    private static func aggregateCategories(entries: [FeedingLogEntry]) -> [FeedingSummaryCategoryBucket] {
        FoodCategory.allCases.compactMap { category in
            let matched = entries.filter { $0.category == category }
            guard !matched.isEmpty else { return nil }
            return FeedingSummaryCategoryBucket(
                category: category,
                totalGrams: matched.reduce(0.0) { $0 + $1.grams },
                totalKcal: matched.reduce(0.0) { $0 + $1.kcal },
                count: matched.count
            )
        }.sorted { $0.totalGrams > $1.totalGrams }
    }

    private static func aggregateMealSlots(entries: [FeedingLogEntry]) -> [FeedingSummaryMealSlotBucket] {
        MealSlot.allCases.map { slot in
            let matched = entries.filter { $0.mealSlot == slot }
            return FeedingSummaryMealSlotBucket(
                slot: slot,
                totalGrams: matched.reduce(0.0) { $0 + $1.grams },
                totalKcal: matched.reduce(0.0) { $0 + $1.kcal },
                count: matched.count
            )
        }
    }
}

/// 单宠进食汇总页：支持按日 / 按周 / 按月切换，查看进食项目克重汇总、热量摄入趋势与分餐明细
struct FeedingSummaryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    var initialGranularity: FeedingSummaryGranularity = .week

    @State private var granularity: FeedingSummaryGranularity = .week
    @State private var anchorDate: Date = Calendar.current.startOfDay(for: Date())
    @State private var foodSort: FeedingSummaryFoodSort = .gramsDesc
    @State private var selectedCategory: FoodCategory? = nil
    @State private var expandedFoodID: String? = nil
    @State private var showingDatePicker = false
    @State private var showingPDFExport = false
    @State private var showingRecalcSheet = false
    @State private var didInitialize = false

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning

    private static let shortDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "M/d"
        return formatter
    }()

    var body: some View {
        Group {
            if let pet = store.activePet {
                let report = FeedingSummaryCalculator.buildReport(
                    pet: pet,
                    store: store,
                    anchorDate: anchorDate,
                    granularity: granularity,
                    foodSort: foodSort
                )

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        petSwitcherStrip(activePet: pet)
                        granularityPicker
                        periodSwitcherBar(period: report.period)
                        intakeOverviewCard(pet: pet, report: report)
                        calorieChartCard(pet: pet, report: report)
                        foodSummaryCard(report: report)
                        mealSlotSummaryCard(report: report)
                        detailSectionCard(pet: pet, report: report)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .appTabBarBottomInset()
                }
                .background(AppTheme.pageBackground)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            showingRecalcSheet = true
                        } label: {
                            Label("重算", systemImage: "arrow.triangle.2.circlepath")
                        }

                        Button {
                            showingPDFExport = true
                        } label: {
                            Label("导出 PDF", systemImage: "doc.richtext")
                        }
                    }
                }
                .sheet(isPresented: $showingDatePicker) {
                    dateJumpSheet
                }
                .sheet(isPresented: $showingRecalcSheet) {
                    FeedingRecalcSheet(
                        store: store,
                        initialScope: FeedingRecalcScope(
                            petID: pet.id,
                            from: report.period.start,
                            to: report.period.end
                        )
                    )
                }
                .sheet(isPresented: $showingPDFExport) {
                    FeedingReportExportSheet(
                        store: store,
                        initialPetID: pet.id,
                        initialTimeRangeMode: .custom,
                        initialStartDate: report.period.start,
                        initialEndDate: report.period.end
                    )
                }
            } else {
                ContentUnavailableView {
                    Label("还没有添加宠物", systemImage: "pawprint")
                } description: {
                    Text("请先添加宠物后再查看进食汇总。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.pageBackground)
            }
        }
        .navigationTitle("进食汇总")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !didInitialize {
                didInitialize = true
                granularity = initialGranularity
                anchorDate = store.selectedDate
            }
        }
        .onChange(of: granularity) { _, _ in
            selectedCategory = nil
            expandedFoodID = nil
        }
        .onChange(of: store.activePet?.id) { _, _ in
            selectedCategory = nil
            expandedFoodID = nil
        }
    }

    // MARK: - Top Controls

    private func petSwitcherStrip(activePet: PetProfile) -> some View {
        let currentPeriod = FeedingSummaryCalculator.period(for: anchorDate, granularity: granularity)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    let isSelected = pet.id == activePet.id
                    let periodEntries = store.entries(for: pet.id, from: currentPeriod.start, to: currentPeriod.end)
                    let periodGrams = periodEntries.reduce(0.0) { $0 + $1.grams }

                    Button {
                        store.selectPet(id: pet.id)
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(pet.species.emoji) \(pet.name)")
                                .appFont(.caption.weight(.semibold))
                            Text("\(PetFeedingStore.formatGrams(periodGrams))g")
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Self.cobaltBlue.opacity(0.16) : AppTheme.cardBackground,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var granularityPicker: some View {
        Picker("汇总维度", selection: $granularity) {
            ForEach(FeedingSummaryGranularity.allCases) { item in
                Text(item.label).tag(item)
            }
        }
        .pickerStyle(.segmented)
    }

    private func periodSwitcherBar(period: FeedingSummaryPeriod) -> some View {
        HStack {
            Button {
                anchorDate = FeedingSummaryCalculator.shift(anchorDate: anchorDate, granularity: granularity, by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showingDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(period.title)
                        .appFont(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let badge = period.badgeText {
                        Text(badge)
                            .appFont(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                !period.canStepForward ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                in: Capsule()
                            )
                    }
                }
            }
            .buttonStyle(.plain)

            if period.canStepForward {
                Button(period.returnButtonTitle) {
                    anchorDate = Calendar.current.startOfDay(for: Date())
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            Spacer()

            Button {
                anchorDate = FeedingSummaryCalculator.shift(anchorDate: anchorDate, granularity: granularity, by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .appFont(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
                    .foregroundStyle(!period.canStepForward ? Color.secondary.opacity(0.35) : Color.primary)
            }
            .buttonStyle(.plain)
            .disabled(!period.canStepForward)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    // MARK: - Calorie & Intake Overview Card

    private func intakeOverviewCard(pet: PetProfile, report: FeedingPeriodReport) -> some View {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        let recordedCount = report.recordedDayBuckets.count
        let avgKcal = recordedCount > 0 ? (report.totalKcal / Double(recordedCount)) : 0.0
        let avgGrams = recordedCount > 0 ? (report.totalGrams / Double(recordedCount)) : 0.0
        let avgProtein = recordedCount > 0 ? (report.proteinG / Double(recordedCount)) : 0.0
        let avgFat = recordedCount > 0 ? (report.fatG / Double(recordedCount)) : 0.0
        let avgCarb = recordedCount > 0 ? (report.carbG / Double(recordedCount)) : 0.0

        let displayKcal = granularity == .day ? report.totalKcal : avgKcal
        let ratio = displayKcal / target
        let clampedProgress = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100.0).rounded())
        let ringColor = statusColor(forRatio: ratio, hasData: !report.entries.isEmpty)

        let ratioSharePct = report.totalKcal > 0
            ? Int(((report.ratioKcal / report.totalKcal) * 100.0).rounded())
            : 0
        let singleSharePct = report.totalKcal > 0 ? (100 - ratioSharePct) : 0

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: clampedProgress)
                        .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .appFont(.system(size: 11.5, weight: .bold).monospacedDigit())
                }
                .frame(width: 50, height: 50)

                VStack(alignment: .leading, spacing: 6) {
                    if granularity == .day {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(Int(report.totalKcal.rounded())) / \(Int(target.rounded())) kcal")
                                .appFont(.subheadline.weight(.bold).monospacedDigit())
                            Spacer()
                            Text(statusDescription(kcal: report.totalKcal, targetKcal: target, hasData: !report.entries.isEmpty))
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("日均 \(Int(avgKcal.rounded())) / \(Int(target.rounded())) kcal")
                                .appFont(.subheadline.weight(.bold).monospacedDigit())
                            Spacer()
                            Text(statusDescription(kcal: avgKcal, targetKcal: target, hasData: recordedCount > 0))
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Text("累计摄入 \(Int(report.totalKcal.rounded())) kcal · 总克重 \(PetFeedingStore.formatGrams(report.totalGrams))g")
                            .appFont(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Self.cobaltBlue)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if granularity == .day {
                                macroCapsule(label: "总重 \(PetFeedingStore.formatGrams(report.totalGrams))g", dotColor: nil)
                                macroCapsule(label: "蛋白 \(PetFeedingStore.formatDecimal(report.proteinG))g", dotColor: Self.cobaltBlue)
                                macroCapsule(label: "脂肪 \(PetFeedingStore.formatDecimal(report.fatG))g", dotColor: Self.amberOrange)
                                macroCapsule(label: "碳水 \(PetFeedingStore.formatDecimal(report.carbG))g", dotColor: Self.mintGreen)
                            } else {
                                macroCapsule(label: "日均食量 \(PetFeedingStore.formatGrams(avgGrams))g", dotColor: nil)
                                macroCapsule(label: "日均蛋白 \(PetFeedingStore.formatDecimal(avgProtein))g", dotColor: Self.cobaltBlue)
                                macroCapsule(label: "日均脂肪 \(PetFeedingStore.formatDecimal(avgFat))g", dotColor: Self.amberOrange)
                                macroCapsule(label: "日均碳水 \(PetFeedingStore.formatDecimal(avgCarb))g", dotColor: Self.mintGreen)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                if granularity == .day {
                    Text(
                        report.entries.isEmpty
                            ? "\(pet.species.emoji) \(pet.name) · 当日暂无进食记录"
                            : "\(pet.species.emoji) \(pet.name) · 共 \(report.entries.count) 笔 · 配方 \(ratioSharePct)% / 原料 \(singleSharePct)%"
                    )
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    Text("已记录 \(recordedCount)/\(report.period.elapsedDays) 天 · 达标 \(report.onTargetDays) · 偏低 \(report.underDays) · 超标 \(report.overDays)")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(report.entries.count) 笔")
                        .appFont(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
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
            dotColor?.opacity(0.12) ?? Color(uiColor: .tertiarySystemFill),
            in: Capsule()
        )
    }

    // MARK: - Calorie Chart Card

    @ViewBuilder
    private func calorieChartCard(pet: PetProfile, report: FeedingPeriodReport) -> some View {
        let target = Swift.max(1.0, pet.dailyTargetKcal)

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(chartCardTitle)
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                if granularity != .day {
                    Text("绿线：目标 \(Int(target.rounded())) kcal")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if report.entries.isEmpty {
                Text("当前\(granularity.label)暂无热量记录")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
            } else if granularity == .day {
                dailyMealSlotChart(report: report)
            } else if granularity == .week {
                weeklyCalorieChart(buckets: report.dayBuckets, targetKcal: target)
            } else {
                monthlyCalorieChart(buckets: report.dayBuckets, targetKcal: target)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var chartCardTitle: String {
        switch granularity {
        case .day: return "当日分餐热量与克重分布"
        case .week: return "本周每日热量趋势"
        case .month: return "本月每日热量趋势"
        }
    }

    private func dailyMealSlotChart(report: FeedingPeriodReport) -> some View {
        let maxSlotKcal = Swift.max(1.0, report.mealSlotBuckets.map(\.totalKcal).max() ?? 1.0)
        return VStack(spacing: 8) {
            ForEach(report.mealSlotBuckets) { bucket in
                let ratio = bucket.totalKcal / maxSlotKcal
                let sharePct = report.totalKcal > 0
                    ? Int(((bucket.totalKcal / report.totalKcal) * 100.0).rounded())
                    : 0

                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(bucket.slot.color)
                            .frame(width: 7, height: 7)
                        Text(bucket.slot.label)
                            .appFont(.caption.weight(.medium))
                    }
                    .frame(width: 48, alignment: .leading)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(uiColor: .tertiarySystemFill))
                            if bucket.totalKcal > 0 {
                                Capsule()
                                    .fill(bucket.slot.color.opacity(0.85))
                                    .frame(width: Swift.max(8, geo.size.width * ratio))
                            }
                        }
                    }
                    .frame(height: 8)

                    Text(
                        bucket.count == 0
                            ? "—"
                            : "\(PetFeedingStore.formatGrams(bucket.totalGrams))g · \(Int(bucket.totalKcal.rounded())) kcal (\(sharePct)%)"
                    )
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(bucket.count == 0 ? Color(uiColor: .tertiaryLabel) : Color.secondary)
                    .frame(minWidth: 118, alignment: .trailing)
                }
            }
        }
    }

    private func weeklyCalorieChart(buckets: [FeedingSummaryDayBucket], targetKcal: Double) -> some View {
        let maxKcal = Swift.max(targetKcal * 1.25, buckets.map(\.summary.totalKcal).max() ?? targetKcal)
        return Chart {
            RuleMark(y: .value("每日目标", targetKcal))
                .foregroundStyle(Self.mintGreen.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))

            ForEach(buckets) { bucket in
                let kcal = bucket.summary.totalKcal
                let barColor: Color = kcal <= 0
                    ? Color(uiColor: .tertiarySystemFill)
                    : statusColor(forRatio: kcal / targetKcal, hasData: true)

                BarMark(
                    x: .value("星期", bucket.weekdayShortLabel),
                    y: .value("热量", kcal)
                )
                .foregroundStyle(barColor)
                .cornerRadius(4)
                .annotation(position: .top, spacing: 3) {
                    if kcal > 0 {
                        Text("\(Int(kcal.rounded()))")
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartYScale(domain: 0...maxKcal)
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .frame(height: 170)
    }

    private func monthlyCalorieChart(buckets: [FeedingSummaryDayBucket], targetKcal: Double) -> some View {
        let maxKcal = Swift.max(targetKcal * 1.25, buckets.map(\.summary.totalKcal).max() ?? targetKcal)
        let axisLabels = monthlyAxisLabels(for: buckets)
        return Chart {
            RuleMark(y: .value("每日目标", targetKcal))
                .foregroundStyle(Self.mintGreen.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))

            ForEach(buckets) { bucket in
                let kcal = bucket.summary.totalKcal
                let barColor: Color = kcal <= 0
                    ? Color(uiColor: .tertiarySystemFill)
                    : statusColor(forRatio: kcal / targetKcal, hasData: true)

                BarMark(
                    x: .value("日期", bucket.dayNumberLabel),
                    y: .value("热量", kcal)
                )
                .foregroundStyle(barColor)
                .cornerRadius(2)
            }
        }
        .chartYScale(domain: 0...maxKcal)
        .chartXAxis {
            AxisMarks(values: axisLabels) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel()
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .frame(height: 170)
    }

    private func monthlyAxisLabels(for buckets: [FeedingSummaryDayBucket]) -> [String] {
        let available = buckets.map(\.dayNumberLabel)
        let preferred = ["1", "5", "10", "15", "20", "25"]
        var labels = preferred.filter { available.contains($0) }
        if let last = available.last, !labels.contains(last) {
            labels.append(last)
        }
        return labels
    }

    // MARK: - Food Item Weight Summary Card

    private func foodSummaryCard(report: FeedingPeriodReport) -> some View {
        let filteredItems: [FeedingSummaryFoodItem] = {
            guard let selectedCategory else { return report.foodItems }
            return report.foodItems.filter { $0.category == selectedCategory }
        }()

        let denominatorGrams: Double = {
            if let selectedCategory {
                return Swift.max(0.1, report.categoryBuckets.first(where: { $0.category == selectedCategory })?.totalGrams ?? report.totalGrams)
            }
            return Swift.max(0.1, report.totalGrams)
        }()

        let denominatorKcal: Double = {
            if let selectedCategory {
                return Swift.max(0.1, report.categoryBuckets.first(where: { $0.category == selectedCategory })?.totalKcal ?? report.totalKcal)
            }
            return Swift.max(0.1, report.totalKcal)
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("进食项目克重汇总")
                        .appFont(.subheadline.weight(.bold))
                    Text("\(report.foodItems.count) 种食物 · 累计 \(PetFeedingStore.formatGrams(report.totalGrams))g · \(Int(report.totalKcal.rounded())) kcal")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Menu {
                    Picker("排序方式", selection: $foodSort) {
                        ForEach(FeedingSummaryFoodSort.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(foodSort.label)
                        Image(systemName: "chevron.up.chevron.down")
                            .appFont(.caption2)
                    }
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(Self.cobaltBlue)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Self.cobaltBlue.opacity(0.12), in: Capsule())
                }
            }

            if report.categoryBuckets.count >= 2 {
                categoryFilterStrip(buckets: report.categoryBuckets, totalGrams: report.totalGrams)
            } else if let singleCat = report.categoryBuckets.first {
                HStack(spacing: 6) {
                    Circle()
                        .fill(singleCat.category.color)
                        .frame(width: 7, height: 7)
                    Text("分类：\(singleCat.category.label) \(PetFeedingStore.formatGrams(singleCat.totalGrams))g")
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if filteredItems.isEmpty {
                Text("当前筛选范围内暂无进食项目记录")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider() }
                    foodAggregateRow(
                        item,
                        totalGramsBase: denominatorGrams,
                        totalKcalBase: denominatorKcal
                    )
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func categoryFilterStrip(
        buckets: [FeedingSummaryCategoryBucket],
        totalGrams: Double
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                categoryFilterPill(
                    title: "全部 \(PetFeedingStore.formatGrams(totalGrams))g",
                    dotColor: nil,
                    isSelected: selectedCategory == nil
                ) {
                    selectedCategory = nil
                }

                ForEach(buckets) { bucket in
                    let pct = totalGrams > 0 ? Int(((bucket.totalGrams / totalGrams) * 100.0).rounded()) : 0
                    categoryFilterPill(
                        title: "\(bucket.category.label) \(PetFeedingStore.formatGrams(bucket.totalGrams))g (\(pct)%)",
                        dotColor: bucket.category.color,
                        isSelected: selectedCategory == bucket.category
                    ) {
                        selectedCategory = (selectedCategory == bucket.category) ? nil : bucket.category
                    }
                }
            }
        }
    }

    private func categoryFilterPill(
        title: String,
        dotColor: Color?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .appFont(.caption2.weight(isSelected ? .semibold : .medium).monospacedDigit())
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isSelected ? Self.cobaltBlue : Color(uiColor: .tertiarySystemFill),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }

    private func foodAggregateRow(
        _ item: FeedingSummaryFoodItem,
        totalGramsBase: Double,
        totalKcalBase: Double
    ) -> some View {
        let isExpanded = expandedFoodID == item.id
        let gramShare = totalGramsBase > 0 ? Swift.min(1.0, Swift.max(0.0, item.totalGrams / totalGramsBase)) : 0.0
        let kcalShare = totalKcalBase > 0 ? Swift.min(1.0, Swift.max(0.0, item.totalKcal / totalKcalBase)) : 0.0
        let barRatio = foodSort == .kcalDesc ? kcalShare : gramShare
        let gramSharePct = Int((gramShare * 100.0).rounded())
        let kcalSharePct = Int((kcalShare * 100.0).rounded())

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    expandedFoodID = isExpanded ? nil : item.id
                }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(item.category.color)
                                    .frame(width: 7, height: 7)
                                Text(item.foodName)
                                    .appFont(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.category.label)
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            }

                            if granularity == .day {
                                Text("共 \(item.entryCount) 次 · 蛋白 \(PetFeedingStore.formatDecimal(item.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(item.fatG))g · 碳水 \(PetFeedingStore.formatDecimal(item.carbG))g")
                                    .appFont(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                let avgPerDay = item.dayCount > 0 ? (item.totalGrams / Double(item.dayCount)) : item.totalGrams
                                Text("共 \(item.entryCount) 次（\(item.dayCount) 天 · 日均 \(PetFeedingStore.formatGrams(avgPerDay))g）· 蛋白 \(PetFeedingStore.formatDecimal(item.proteinG))g")
                                    .appFont(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 8)

                        VStack(alignment: .trailing, spacing: 2) {
                            Text("\(PetFeedingStore.formatGrams(item.totalGrams))g")
                                .appFont(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.primary)
                            Text("\(Int(item.totalKcal.rounded())) kcal · 重\(gramSharePct)%/热\(kcalSharePct)%")
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(Self.cobaltBlue)
                        }
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(Color(uiColor: .tertiarySystemFill))
                            Capsule()
                                .fill(item.category.color.opacity(0.85))
                                .frame(width: Swift.max(4, geo.size.width * barRatio))
                        }
                    }
                    .frame(height: 5)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !item.mealSlotBreakdown.isEmpty {
                        HStack(spacing: 6) {
                            Text("餐次：")
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(item.mealSlotBreakdown, id: \.slot) { part in
                                        Text("\(part.slot.label) \(PetFeedingStore.formatGrams(part.grams))g (\(part.count)次)")
                                            .appFont(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(part.slot.color.opacity(0.12), in: Capsule())
                                    }
                                }
                            }
                        }
                    }

                    if granularity != .day && !item.dailyBreakdown.isEmpty {
                        let previewDays = Array(item.dailyBreakdown.prefix(8))
                        let textParts = previewDays.map { day in
                            let label = day.date.map { Self.shortDayFormatter.string(from: $0) } ?? day.dayKey
                            return "\(label) \(PetFeedingStore.formatGrams(day.grams))g"
                        }
                        let suffix = item.dailyBreakdown.count > 8 ? " 等共 \(item.dailyBreakdown.count) 天" : ""
                        Text("按天记录：\(textParts.joined(separator: " · "))\(suffix)")
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Meal Slot Summary Card

    private func mealSlotSummaryCard(report: FeedingPeriodReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按餐次汇总")
                .appFont(.subheadline.weight(.bold))

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                ForEach(report.mealSlotBuckets) { bucket in
                    let kcalPct = report.totalKcal > 0
                        ? Int(((bucket.totalKcal / report.totalKcal) * 100.0).rounded())
                        : 0
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(bucket.slot.color)
                                .frame(width: 7, height: 7)
                            Text(bucket.slot.label)
                                .appFont(.caption.weight(.semibold))
                            Spacer()
                            Text("\(bucket.count) 笔")
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Text("\(PetFeedingStore.formatGrams(bucket.totalGrams))g · \(Int(bucket.totalKcal.rounded())) kcal")
                            .appFont(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(bucket.count == 0 ? Color(uiColor: .tertiaryLabel) : Color.primary)

                        Text(bucket.count == 0 ? "暂无记录" : "热量占比 \(kcalPct)%")
                            .appFont(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Detail Section Card

    @ViewBuilder
    private func detailSectionCard(pet: PetProfile, report: FeedingPeriodReport) -> some View {
        if granularity == .day {
            dayEntriesDetailCard(pet: pet, report: report)
        } else {
            periodDaysListCard(pet: pet, report: report)
        }
    }

    private func dayEntriesDetailCard(pet: PetProfile, report: FeedingPeriodReport) -> some View {
        let grouped = Dictionary(grouping: report.entries, by: \.mealSlot)
        let activeSlots = MealSlot.allCases.filter { !(grouped[$0] ?? []).isEmpty }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("当日进食明细（\(report.entries.count) 笔）")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Button("去进食页编辑 →") {
                    store.selectPet(id: pet.id)
                    store.selectedDate = report.period.start
                    dismiss()
                }
                .appFont(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            if activeSlots.isEmpty {
                Text("当日暂无进食明细")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(activeSlots) { slot in
                    let slotEntries = (grouped[slot] ?? []).sorted { $0.createdAt < $1.createdAt }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(slot.color)
                                .frame(width: 7, height: 7)
                            Text(slot.label)
                                .appFont(.caption.weight(.bold))
                            Spacer()
                            let slotG = slotEntries.reduce(0.0) { $0 + $1.grams }
                            let slotK = slotEntries.reduce(0.0) { $0 + $1.kcal }
                            Text("\(PetFeedingStore.formatGrams(slotG))g · \(Int(slotK.rounded())) kcal")
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        ForEach(slotEntries) { entry in
                            HStack(spacing: 8) {
                                Text(entry.foodName)
                                    .appFont(.caption)
                                    .lineLimit(1)
                                if entry.isOneTime {
                                    Text("单次")
                                        .appFont(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(Self.mintGreen)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Self.mintGreen.opacity(0.14), in: Capsule())
                                }
                                if !entry.note.isEmpty {
                                    Text("· \(entry.note)")
                                        .appFont(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text("\(PetFeedingStore.formatGrams(entry.grams))g · \(Int(entry.kcal.rounded())) kcal")
                                    .appFont(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(10)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private func periodDaysListCard(pet: PetProfile, report: FeedingPeriodReport) -> some View {
        let target = Swift.max(1.0, pet.dailyTargetKcal)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("逐日进食明细（\(report.recordedDayBuckets.count) 天）")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                Text("点单日查看详情")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }

            if report.recordedDayBuckets.isEmpty {
                Text("当前\(granularity.label)暂无每日记录")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(report.recordedDayBuckets.enumerated()), id: \.element.id) { idx, bucket in
                    if idx > 0 { Divider() }
                    let s = bucket.summary
                    let ratio = s.totalKcal / target
                    let pct = Int((ratio * 100.0).rounded())
                    let badgeColor = statusColor(forRatio: ratio, hasData: true)
                    let foodPreview = Array(Set(s.entries.map(\.foodName))).sorted().prefix(3).joined(separator: "、")

                    Button {
                        anchorDate = bucket.date
                        granularity = .day
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(bucket.detailTitle)
                                        .appFont(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(pct)%")
                                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(badgeColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(badgeColor.opacity(0.14), in: Capsule())
                                }
                                Text("\(s.entries.count) 笔 · \(foodPreview)")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(PetFeedingStore.formatGrams(s.totalGrams))g")
                                    .appFont(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Text("\(Int(s.totalKcal.rounded())) kcal")
                                    .appFont(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(Self.cobaltBlue)
                            }

                            Image(systemName: "chevron.right")
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    // MARK: - Date Jump Sheet

    private var dateJumpSheet: some View {
        NavigationStack {
            VStack {
                DatePicker(
                    "选择日期",
                    selection: Binding(
                        get: { anchorDate },
                        set: { anchorDate = Calendar.current.startOfDay(for: $0) }
                    ),
                    in: ...Date(),
                    displayedComponents: .date
                )
                .datePickerStyle(.graphical)
                .padding()
                Spacer()
            }
            .navigationTitle("跳转到日期所在\(granularity.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("回到当前") {
                        anchorDate = Calendar.current.startOfDay(for: Date())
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

    // MARK: - Status Helpers

    private func statusColor(forRatio ratio: Double, hasData: Bool) -> Color {
        guard hasData else { return Color.secondary.opacity(0.4) }
        if ratio >= 0.90 && ratio <= 1.10 {
            return Self.mintGreen
        }
        if ratio > 1.10 {
            return Self.amberOrange
        }
        return Self.cobaltBlue
    }

    private func statusDescription(kcal: Double, targetKcal: Double, hasData: Bool) -> String {
        guard hasData else { return "暂无记录" }
        let ratio = kcal / Swift.max(1, targetKcal)
        if ratio >= 0.90 && ratio <= 1.10 {
            return "接近目标"
        }
        if ratio > 1.10 {
            return "超出 \(Int((kcal - targetKcal).rounded())) kcal"
        }
        return "低于目标 \(Int(Swift.max(0, targetKcal - kcal).rounded())) kcal"
    }
}
