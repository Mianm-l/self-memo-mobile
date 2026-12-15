import SwiftUI
import WidgetKit

struct PetFeedingWidgetView: View {
    let entry: PetFeedingEntry
    @Environment(\.widgetFamily) private var family

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")

    private var widgetDeepLinkURL: URL {
        let scheme = TransparentBackgroundStore.urlScheme
        if let pet = entry.pet {
            return URL(string: "\(scheme)://feeding?pet=\(pet.id.uuidString)") ?? URL(string: "\(scheme)://feeding")!
        }
        return URL(string: "\(scheme)://feeding")!
    }

    private var innerCardColor: Color {
        entry.style == .transparent ? Color.primary.opacity(0.06) : Color(uiColor: .secondarySystemBackground)
    }

    var body: some View {
        widgetContent
            .containerBackground(for: .widget) {
                if family == .accessoryRectangular {
                    Color.clear
                } else if entry.style == .transparent {
                    if let slice = entry.transparentSlice {
                        Color.clear
                            .overlay {
                                Image(uiImage: slice)
                                    .resizable()
                                    .scaledToFill()
                            }
                            .clipped()
                    } else {
                        Color.clear
                    }
                } else {
                    Color(uiColor: .systemBackground)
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
        } else if entry.appGroupUnavailable {
            emptyStateView(
                icon: "exclamationmark.triangle",
                title: "共享容器不可用",
                subtitle: "侧载需保留 App Group 权限"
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
        let accent = statusColor(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("\(pet.species.emoji) \(pet.name)")
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(pct)%")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(accent, in: Capsule())
            }

            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 4.5)
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(accent, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text("\(pct)%")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                }
                .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(consumedInt) / \(targetInt)")
                        .font(.system(size: 14, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                    Text(statusText(advice: advice))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .lineLimit(1)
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
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(innerCardColor, in: RoundedRectangle(cornerRadius: 10))
            } else {
                HStack(spacing: 6) {
                    Text("总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g")
                    Text("·")
                    Text("蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g")
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(innerCardColor, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Medium Widget

    private func mediumView(pet: PetProfile, summary: DailyFeedingSummary, advice: FeedingDeficitAdvice) -> some View {
        let ratio = advice.progressRatio
        let clamped = Swift.min(1.0, Swift.max(0.0, ratio))
        let pct = Int((ratio * 100.0).rounded())
        let accent = statusColor(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return HStack(spacing: 10) {
            // 左侧：宠物热量环与状态
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text("\(pet.species.emoji) \(pet.name)")
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 0)

                ZStack {
                    Circle()
                        .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text("\(pct)%")
                            .font(.system(size: 13, weight: .heavy).monospacedDigit())
                        Text("kcal")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 50, height: 50)

                Spacer(minLength: 0)

                VStack(spacing: 2) {
                    Text("\(consumedInt) / \(targetInt)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                    Text(statusText(advice: advice))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .lineLimit(1)
                }
            }
            .padding(9)
            .frame(width: 104)
            .frame(maxHeight: .infinity)
            .background(innerCardColor, in: RoundedRectangle(cornerRadius: 14))

            // 右侧：分餐明细 + 缺口推荐或宏量汇总
            VStack(alignment: .leading, spacing: 5) {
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
                                .background(Self.cobaltBlue, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(innerCardColor, in: RoundedRectangle(cornerRadius: 11))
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
                    .background(innerCardColor, in: RoundedRectangle(cornerRadius: 11))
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
        let accent = statusColor(forRatio: ratio)
        let consumedInt = Int(summary.totalKcal.rounded())
        let targetInt = Int(advice.dailyTargetKcal.rounded())

        return VStack(alignment: .leading, spacing: 10) {
            // 顶部汇总头
            HStack(spacing: 6) {
                Text("\(pet.species.emoji) \(pet.name)")
                    .font(.system(size: 15, weight: .bold))
                Text("\(PetFeedingStore.formatDecimal(pet.weightKg))kg")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                Spacer()
                Text("\(consumedInt) / \(targetInt) kcal")
                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                Text("\(pct)%")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: clamped)
                    .tint(accent)
                HStack(spacing: 8) {
                    Text(statusText(advice: advice))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accent)
                    Spacer()
                    Text("蛋白 \(PetFeedingStore.formatDecimal(summary.proteinG))g · 脂肪 \(PetFeedingStore.formatDecimal(summary.fatG))g · 总重 \(PetFeedingStore.formatGrams(summary.totalGrams))g")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // 缺口喂食建议块
            if advice.hasDeficit, let topSingle = advice.singleSuggestions.first {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(Self.cobaltBlue)
                        Text("今日缺口喂食建议")
                            .font(.system(size: 11.5, weight: .bold))
                        Spacer()
                        Text("差 \(Int(advice.dailyDeficitKcal.rounded())) kcal")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Self.cobaltBlue)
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
                .background(innerCardColor, in: RoundedRectangle(cornerRadius: 12))
            }

            // 今日进食明细
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("今日进食明细")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(summary.entries.count) 笔")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if entry.recentEntries.isEmpty {
                    Text("今天还没有进食记录，点击卡片可快速记一笔")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    let maxLogRows = advice.hasDeficit ? 4 : 7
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
                            Text("\(PetFeedingStore.formatGrams(item.grams))g · \(Int(item.kcal.rounded())) kcal")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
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
                    .padding(.vertical, 4)
                    .background(Self.cobaltBlue, in: Capsule())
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
                    .padding(.vertical, 4)
                    .background(Self.mintGreen, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Lock Screen Rectangular

    @ViewBuilder
    private var lockScreenView: some View {
        if entry.appGroupUnavailable {
            VStack(alignment: .leading, spacing: 2) {
                Text("宠物进食")
                    .font(.system(size: 12, weight: .semibold))
                Text("需要 App Group 权限")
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

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("\(pet.species.emoji) \(pet.name)")
                        .font(.system(size: 12, weight: .bold))
                        .lineLimit(1)
                    Spacer()
                    Text("\(consumedInt)/\(targetInt) kcal · \(pct)%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }

                ProgressView(value: clamped)

                if advice.hasDeficit, let top = advice.singleSuggestions.first {
                    Text("缺\(Int(advice.dailyDeficitKcal.rounded())) · 建议\(top.food.name)\(PetFeedingStore.formatGrams(top.grams))g")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(statusText(advice: advice)) · 蛋白\(PetFeedingStore.formatDecimal(summary.proteinG))g")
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

    private func statusColor(forRatio ratio: Double) -> Color {
        if ratio >= 0.90 && ratio <= 1.10 {
            return Self.mintGreen
        }
        if ratio > 1.10 {
            return Self.amberOrange
        }
        return Self.cobaltBlue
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
