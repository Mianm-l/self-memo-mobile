import SwiftUI
import WidgetKit

/// 宠物进食小组件：与主 App「宠物进食」同一套语义色与数字层级。
/// - 进度环 / 进度条固定品牌蓝表示当前进度，百分比数字用主色；
/// - 达标薄荷绿、超限琥珀、未达标中性灰（状态文字弱化为次要色）；
/// - 快捷记一笔统一品牌蓝胶囊 / 圆形加号，缺口建议用 14pt 内嵌块承载。
struct PetFeedingWidgetView: View {
    let entry: PetFeedingEntry
    @Environment(\.widgetFamily) private var family

    private var widgetDeepLinkURL: URL {
        let scheme = TransparentBackgroundStore.urlScheme
        if let pet = entry.pet {
            return URL(string: "\(scheme)://feeding?pet=\(pet.id.uuidString)") ?? URL(string: "\(scheme)://feeding")!
        }
        return URL(string: "\(scheme)://feeding")!
    }

    private var isTransparent: Bool {
        entry.style == .transparent
    }

    private var innerFill: Color {
        WidgetTheme.innerFill(isTransparent: isTransparent)
    }

    private var trackColor: Color {
        WidgetTheme.track(isTransparent: isTransparent)
    }

    var body: some View {
        widgetContent
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular {
                    Color.clear
                } else if entry.style == .transparent {
                    // 壁纸切片上垫一层半透明系统底色：透明 / Liquid Glass 外观下仍保证数字与图标可读
                    Color.clear
                        .overlay {
                            if let slice = entry.transparentSlice {
                                Image(uiImage: slice)
                                    .resizable()
                                    .scaledToFill()
                            }
                        }
                        .overlay {
                            WidgetTheme.containerFill(isTransparent: true)
                        }
                        .clipped()
                } else {
                    AppTheme.cardBackground
                }
            }
            .widgetURL(widgetDeepLinkURL)
    }

    // MARK: - Root Layout Router

    @ViewBuilder
    private var widgetContent: some View {
        if family == .accessoryRectangular {
            lockScreenView
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
        } else if entry.unavailableReason == .needsRemindersPermission {
            emptyStateView(
                icon: "checklist",
                title: "需要提醒事项权限",
                subtitle: "无 App Group 时借提醒事项同步，点此打开 App 授权"
            )
            .padding(12)
        } else if entry.unavailableReason == .awaitingInitialSync {
            emptyStateView(
                icon: "arrow.triangle.2.circlepath",
                title: "等待首次同步",
                subtitle: "打开一次随手备忘即可同步进食数据"
            )
            .padding(12)
        } else if let pet = entry.pet, let summary = entry.summary, let advice = entry.advice {
            switch family {
            case .systemMedium:
                mediumView(pet: pet, summary: summary, advice: advice)
                    .padding(12)
            case .systemLarge:
                largeView(pet: pet, summary: summary, advice: advice)
                    .padding(14)
            default:
                smallView(pet: pet, summary: summary, advice: advice)
                    .padding(12)
            }
        } else {
            emptyStateView(
                icon: "pawprint.fill",
                title: "还没有添加宠物",
                subtitle: "打开随手备忘 → 宠物进食"
            )
            .padding(12)
        }
    }

    // MARK: - Small Widget

    private func smallView(pet: PetProfile, summary: DailyFeedingSummary, advice: FeedingDeficitAdvice) -> some View {
        let ratio = advice.progressRatio
        let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100.0).rounded())
        let statusTint = WidgetTheme.feedingStatusTint(forRatio: ratio)
        let statusTextColor = WidgetTheme.feedingStatusText(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PetAvatarView(species: pet.species, size: 20)
                Text(pet.name)
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                WidgetCountBadge(text: "\(pct)%", color: statusTint)
            }

            HStack(spacing: 10) {
                WidgetProgressRing(progress: clamped, lineWidth: 4.5, tint: WidgetTheme.brand, track: trackColor) {
                    Text("\(pct)%")
                        .font(.system(size: 10, weight: .bold, design: .serif).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(consumedInt) / \(targetInt)")
                        .font(.system(size: 15, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(statusText(advice: advice))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(statusTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }

            Spacer(minLength: 0)

            if advice.hasDeficit, let top = advice.singleSuggestions.first {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("建议 \(top.food.name)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                        Text("\(PetFeedingStore.formatGrams(top.grams))g · \(Int(top.kcal.rounded())) kcal")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    Button(intent: singleLogIntent(pet: pet, suggestion: top)) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(WidgetTheme.brand, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.smallInnerRadius, style: .continuous))
            } else {
                HStack(spacing: 5) {
                    Text("总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g")
                    Text("·")
                    Text("蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g")
                }
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.smallInnerRadius, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Medium Widget

    private func mediumView(pet: PetProfile, summary: DailyFeedingSummary, advice: FeedingDeficitAdvice) -> some View {
        let ratio = advice.progressRatio
        let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100.0).rounded())
        let statusTextColor = WidgetTheme.feedingStatusText(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return HStack(spacing: 10) {
            // 左侧：宠物热量环与状态
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    PetAvatarView(species: pet.species, size: 20)
                    Text(pet.name)
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                WidgetProgressRing(progress: clamped, lineWidth: 5, tint: WidgetTheme.brand, track: trackColor) {
                    VStack(spacing: 0) {
                        Text("\(pct)%")
                            .font(.system(size: 13, weight: .heavy, design: .serif).monospacedDigit())
                        Text("kcal")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 52, height: 52)

                Spacer(minLength: 0)

                VStack(spacing: 2) {
                    Text("\(consumedInt) / \(targetInt)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .minimumScaleFactor(0.85)
                        .lineLimit(1)
                    Text(statusText(advice: advice))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(statusTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(9)
            .frame(width: 104)
            .frame(maxHeight: .infinity)
            .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))

            // 右侧：分餐明细 + 缺口推荐或宏量汇总
            VStack(alignment: .leading, spacing: 6) {
                ForEach(displayedMediumMealSlots()) { item in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(item.slot.color)
                            .frame(width: 6, height: 6)
                        Text(item.slot.label)
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer(minLength: 4)
                        if item.count > 0 {
                            Text("\(PetFeedingStore.formatGrams(item.grams))g · \(Int(item.kcal.rounded())) kcal")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        } else {
                            Text("暂无")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Spacer(minLength: 2)

                if advice.hasDeficit, let top = advice.singleSuggestions.first {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("缺口建议 · \(top.food.name)")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            let hint = top.servingHint.map { " (\($0))" } ?? ""
                            Text("\(PetFeedingStore.formatGrams(top.grams))g\(hint) · \(Int(top.kcal.rounded())) kcal")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button(intent: singleLogIntent(pet: pet, suggestion: top)) {
                            Text("+\(entry.defaultSlot.label)")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(WidgetTheme.brand, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))
                } else {
                    HStack(spacing: 6) {
                        Text("蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g")
                        Text("·")
                        Text("脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g")
                        Spacer()
                        Text("总 \(PetFeedingStore.formatGrams(summary.totalGrams))g")
                    }
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Large Widget

    private func largeView(pet: PetProfile, summary: DailyFeedingSummary, advice: FeedingDeficitAdvice) -> some View {
        let ratio = advice.progressRatio
        let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100.0).rounded())
        let statusTint = WidgetTheme.feedingStatusTint(forRatio: ratio)
        let statusTextColor = WidgetTheme.feedingStatusText(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 10) {
            // 顶部汇总头
            HStack(spacing: 7) {
                PetAvatarView(species: pet.species, size: 24, cornerRadius: 8)
                Text(pet.name)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
                Text("\(PetFeedingStore.formatDecimal(pet.weightKg))kg")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(trackColor, in: Capsule())
                Spacer(minLength: 4)
                Text("\(consumedInt) / \(targetInt) kcal")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                WidgetCountBadge(text: "\(pct)%", color: statusTint)
            }

            // 进度条与状态
            VStack(alignment: .leading, spacing: 5) {
                WidgetProgressBar(progress: clamped, tint: WidgetTheme.brand, track: trackColor, height: 6)
                HStack(spacing: 8) {
                    Text(statusText(advice: advice))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(statusTextColor)
                    Spacer()
                    Text("蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g · 总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }

            // 缺口喂食建议块
            if advice.hasDeficit, let topSingle = advice.singleSuggestions.first {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(WidgetTheme.brand)
                        Text("今日缺口喂食建议")
                            .font(.system(size: 11.5, weight: .bold))
                        Spacer()
                        WidgetCountBadge(
                            text: "差 \(Int(advice.dailyDeficitKcal.rounded())) kcal",
                            color: WidgetTheme.brand,
                            filled: false
                        )
                    }

                    largeSingleSuggestionRow(pet: pet, suggestion: topSingle)

                    if let combo = advice.comboSuggestions.first {
                        Divider()
                        largeComboSuggestionRow(pet: pet, combo: combo)
                    } else if let second = advice.singleSuggestions.dropFirst().first {
                        Divider()
                        largeSingleSuggestionRow(pet: pet, suggestion: second)
                    }
                }
                .padding(10)
                .background(innerFill, in: RoundedRectangle(cornerRadius: WidgetTheme.innerRadius, style: .continuous))
            }

            // 今日进食明细：行距透气，热量为主、克重为辅
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("今日进食明细")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    WidgetCountBadge(text: "\(summary.entries.count) 笔", color: .secondary, filled: false)
                }

                if entry.recentEntries.isEmpty {
                    Text("今天还没有进食记录，点击卡片可快速记一笔")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    let maxLogRows = advice.hasDeficit ? 4 : 7
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(entry.recentEntries.prefix(maxLogRows)) { item in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(item.mealSlot.color)
                                    .frame(width: 6, height: 6)
                                Text(item.mealSlot.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Text(item.foodName)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text("\(Int(item.kcal.rounded())) kcal")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .lineLimit(1)
                                Text("\(PetFeedingStore.formatGrams(item.grams))g")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func largeSingleSuggestionRow(pet: PetProfile, suggestion: SingleFoodSuggestion) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(suggestion.food.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                let hint = suggestion.servingHint.map { " (\($0))" } ?? ""
                Text("建议 \(PetFeedingStore.formatGrams(suggestion.grams))g\(hint) · 约 \(Int(suggestion.kcal.rounded())) kcal")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(intent: singleLogIntent(pet: pet, suggestion: suggestion)) {
                Text("+\(entry.defaultSlot.label)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(WidgetTheme.brand, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func largeComboSuggestionRow(pet: PetProfile, combo: ComboFoodSuggestion) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(combo.primary.food.name) + \(combo.secondary.food.name)")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text("\(PetFeedingStore.formatGrams(combo.primary.grams))g + \(PetFeedingStore.formatGrams(combo.secondary.grams))g · 约 \(Int(combo.totalKcal.rounded())) kcal")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(intent: comboLogIntent(pet: pet, combo: combo)) {
                Text("+\(entry.defaultSlot.label)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(WidgetTheme.brand, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Lock Screen Rectangular

    @ViewBuilder
    private var lockScreenView: some View {
        if entry.unavailableReason != .none {
            VStack(alignment: .leading, spacing: 2) {
                Text("宠物进食")
                    .font(.system(size: 12, weight: .semibold))
                Text(entry.unavailableReason == .needsRemindersPermission ? "需开启提醒事项权限" : "打开 App 即可同步")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else if let pet = entry.pet, let summary = entry.summary, let advice = entry.advice {
            let ratio = advice.progressRatio
            let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
            let pct = Int((ratio * 100.0).rounded())
            let consumedInt = Int(summary.totalKcal.rounded())
            let targetInt = Int(advice.dailyTargetKcal.rounded())

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("\(pet.species.emoji) \(pet.name)")
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    Spacer()
                    Text("\(consumedInt)/\(targetInt) kcal · \(pct)%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                WidgetProgressBar(
                    progress: clamped,
                    tint: WidgetTheme.brand,
                    track: Color.primary.opacity(0.16),
                    height: 4
                )

                if advice.hasDeficit, let top = advice.singleSuggestions.first {
                    Text("缺 \(Int(advice.dailyDeficitKcal.rounded())) · 建议 \(top.food.name) \(PetFeedingStore.formatGrams(top.grams))g")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(statusText(advice: advice)) · 蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text("宠物进食")
                    .font(.system(size: 12, weight: .semibold))
                Text("打开 App 添加宠物档案")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    // MARK: - Empty State & Helpers

    private func emptyStateView(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func displayedMediumMealSlots() -> [PetFeedingMealSlotSummary] {
        let main = entry.mealSummaries.filter { $0.slot != .snack }
        if let snack = entry.mealSummaries.first(where: { $0.slot == .snack && $0.count > 0 }) {
            // 如果加餐有记录且三餐里有空餐次，替换最后一个空餐次以展示加餐
            var result = main
            if let emptyIdx = result.lastIndex(where: { $0.count == 0 }) {
                result[emptyIdx] = snack
            }
            return result
        }
        return main
    }

    private func singleLogIntent(pet: PetProfile, suggestion: SingleFoodSuggestion) -> QuickLogSuggestedFeedingIntent {
        let intent = QuickLogSuggestedFeedingIntent()
        intent.petID = pet.id.uuidString
        intent.mealSlotRaw = entry.defaultSlot.rawValue
        intent.primaryFoodID = suggestion.food.id.uuidString
        intent.primaryGrams = suggestion.grams
        intent.note = ""
        return intent
    }

    private func comboLogIntent(pet: PetProfile, combo: ComboFoodSuggestion) -> QuickLogSuggestedFeedingIntent {
        let intent = QuickLogSuggestedFeedingIntent()
        intent.petID = pet.id.uuidString
        intent.mealSlotRaw = entry.defaultSlot.rawValue
        intent.primaryFoodID = combo.primary.food.id.uuidString
        intent.primaryGrams = combo.primary.grams
        intent.secondaryFoodID = combo.secondary.food.id.uuidString
        intent.secondaryGrams = combo.secondary.grams
        intent.note = "缺口搭配"
        return intent
    }

    private func statusText(advice: FeedingDeficitAdvice) -> String {
        if advice.progressRatio >= 0.90 && advice.progressRatio <= 1.10 {
            return advice.hasDeficit ? "接近达标 差\(Int(advice.dailyDeficitKcal.rounded()))" : "今日刚好达标"
        }
        if advice.progressRatio > 1.10 {
            let excess = Int((advice.consumedKcal - advice.dailyTargetKcal).rounded())
            return "超出 \(excess) kcal"
        }
        return "还差 \(Int(advice.dailyDeficitKcal.rounded())) kcal"
    }
}
