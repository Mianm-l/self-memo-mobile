import Foundation

/// 缺口分餐策略：按全部剩余缺口补齐，或拆分到接下来 2~3 顿
enum DeficitSplitOption: Int, CaseIterable, Identifiable {
    case full = 1
    case twoMeals = 2
    case threeMeals = 3

    var id: Int { rawValue }

    var shortLabel: String {
        switch self {
        case .full: return "补齐全部"
        case .twoMeals: return "分 2 顿"
        case .threeMeals: return "分 3 顿"
        }
    }

    var badgeText: String {
        switch self {
        case .full: return "全额缺口"
        case .twoMeals: return "1/2 缺口"
        case .threeMeals: return "1/3 缺口"
        }
    }
}

/// 单品喂食推荐结果
struct SingleFoodSuggestion: Identifiable, Equatable {
    let id: UUID
    let food: FoodItem
    let grams: Double
    let kcal: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let servingHint: String?
    let snappedToServing: Bool
    let reasonTags: [String]
    let warningNote: String?
    let allergyHits: [String]
    let score: Double
}

/// 组合喂食方案中的单项配比
struct ComboFoodAllocation: Equatable {
    let food: FoodItem
    let grams: Double
    let kcal: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let servingHint: String?
}

/// 两项食物组合补缺口方案（如：1罐主食罐 + Xg 干粮）
struct ComboFoodSuggestion: Identifiable, Equatable {
    let id: String
    let primary: ComboFoodAllocation
    let secondary: ComboFoodAllocation
    let totalKcal: Double
    let totalGrams: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let subtitleTag: String
    let score: Double
}

/// 当天热量缺口分析与已有食物库匹配结果
struct FeedingDeficitAdvice {
    let dailyTargetKcal: Double
    let consumedKcal: Double
    let dailyDeficitKcal: Double
    let effectiveTargetKcal: Double
    let progressRatio: Double
    let singleSuggestions: [SingleFoodSuggestion]
    let comboSuggestions: [ComboFoodSuggestion]
    let skippedAllergyItems: [(food: FoodItem, hits: [String])]
    let incompatibleSpeciesCount: Int
    let zeroCalorieCount: Int

    var hasDeficit: Bool {
        dailyDeficitKcal >= 1.0
    }

    var isBelowTargetRange: Bool {
        progressRatio < 0.90
    }
}

/// 根据当日热量缺口，从用户已有进食项目库中匹配实用喂食方案
enum FeedingDeficitAdvisor {

    private static let allergyKeywordExpansions: [(trigger: String, tokens: [String])] = [
        ("鸡肉", ["鸡肉", "鸡胸", "鸡腿", "鸡肝", "鸡心", "鸡脖", "乌鸡"]),
        ("鸭肉", ["鸭肉", "鸭胸", "鸭腿", "鸭肝", "鸭心", "鸭脖"]),
        ("牛肉", ["牛肉", "牛腱", "牛里脊", "牛肝", "牛心", "肥牛"]),
        ("羊肉", ["羊肉", "羊排", "羊肝", "羊腿"]),
        ("猪肉", ["猪肉", "猪里脊", "猪肝", "猪心"]),
        ("鱼", ["鱼", "三文鱼", "巴沙鱼", "金枪鱼", "鳕鱼", "青花鱼", "马鲛鱼", "多春鱼", "秋刀鱼"]),
        ("海鲜", ["鱼", "虾", "蟹", "贝", "贻贝", "扇贝", "三文鱼", "巴沙鱼", "金枪鱼", "鳕鱼"]),
        ("鸡蛋", ["鸡蛋", "蛋黄", "全蛋", "鸡蛋清", "鹌鹑蛋", "鸭蛋", "蛋粉"]),
        ("蛋黄", ["蛋黄", "鸡蛋", "全蛋", "鹌鹑蛋", "鸭蛋"]),
    ]

    /// 将理论克重四舍五入为电子秤友好的实用克重
    static func practicalGrams(forExact exact: Double) -> Double {
        guard exact.isFinite && exact > 0 else { return 0 }
        if exact >= 5.0 {
            return Swift.max(1.0, exact.rounded())
        }
        return Swift.max(0.5, (exact * 2.0).rounded() / 2.0)
    }

    /// 检查食物名称或备注是否命中宠物的过敏/忌口词
    static func matchedAllergies(for food: FoodItem, pet: PetProfile) -> [String] {
        let cleanedAllergies = pet.allergies
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedAllergies.isEmpty else { return [] }

        let haystack = "\(food.name) \(food.note)"
        var hits: [String] = []

        for allergy in cleanedAllergies {
            var matched = haystack.localizedCaseInsensitiveContains(allergy)
            if !matched {
                for rule in allergyKeywordExpansions where allergy.localizedCaseInsensitiveContains(rule.trigger) {
                    if rule.tokens.contains(where: { haystack.localizedCaseInsensitiveContains($0) }) {
                        matched = true
                        break
                    }
                }
            }
            if matched && !hits.contains(allergy) {
                hits.append(allergy)
            }
        }
        return hits
    }

    /// 格式化常用份量换算提示（例如："1罐" / "约 1.2 罐"）
    static func formatServingHint(
        grams: Double,
        food: FoodItem,
        isExactSnap: Bool = false
    ) -> String? {
        guard food.servingGrams > 0, grams > 0 else { return nil }
        let count = grams / food.servingGrams
        guard count >= 0.2 else { return nil }

        let unit = servingUnit(from: food.servingLabel)
        let countText = formatServingCount(count)
        let prefix = isExactSnap ? "" : "约 "
        if let first = unit.first, first.isNumber {
            return "\(prefix)\(countText)×\(unit)"
        }
        return "\(prefix)\(countText)\(unit)"
    }

    private static func servingUnit(from servingLabel: String) -> String {
        let trimmed = servingLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "份" }
        if trimmed.hasPrefix("1"),
           let second = trimmed.dropFirst().first,
           !second.isNumber {
            return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    private static func formatServingCount(_ count: Double) -> String {
        let roundedInt = count.rounded()
        if abs(count - roundedInt) < 0.06 {
            return "\(Int(Swift.max(1, roundedInt)))"
        }
        let roundedHalf = (count * 2.0).rounded() / 2.0
        if abs(count - roundedHalf) < 0.06 {
            return String(format: "%.1f", roundedHalf)
        }
        return String(format: "%.1f", count)
    }

    /// 为指定宠物和日期生成热量缺口匹配建议
    static func advise(
        pet: PetProfile,
        summary: DailyFeedingSummary,
        foods: [FoodItem],
        recentFoodIDs: [UUID],
        mealSlot: MealSlot,
        splitOption: DeficitSplitOption = .full,
        categoryFilter: FoodCategory? = nil,
        includeAllSpecies: Bool = false,
        includeAllergyMatches: Bool = false
    ) -> FeedingDeficitAdvice {
        let dailyTarget = Swift.max(1.0, pet.dailyTargetKcal)
        let consumed = Swift.max(0.0, summary.totalKcal)
        let dailyDeficit = Swift.max(0.0, dailyTarget - consumed)
        let progressRatio = consumed / dailyTarget
        let divisor = Double(Swift.max(1, splitOption.rawValue))
        let effectiveTarget = dailyDeficit / divisor

        var zeroCalorieCount = 0
        var incompatibleSpeciesCount = 0
        var skippedAllergyItems: [(food: FoodItem, hits: [String])] = []
        var eligibleFoods: [(food: FoodItem, allergyHits: [String])] = []

        for food in foods {
            if food.nutrition.kcalPer100g <= 0.1 {
                zeroCalorieCount += 1
                continue
            }
            if !includeAllSpecies && !food.suitableFor.matches(pet.species) {
                incompatibleSpeciesCount += 1
                continue
            }
            let hits = matchedAllergies(for: food, pet: pet)
            if !hits.isEmpty && !includeAllergyMatches {
                skippedAllergyItems.append((food: food, hits: hits))
                continue
            }
            eligibleFoods.append((food: food, allergyHits: hits))
        }

        let recentRank = Dictionary(uniqueKeysWithValues: recentFoodIDs.enumerated().map { ($0.element, $0.offset) })
        let todayFoodIDs = Set(summary.entries.map(\.foodID))
        let maxComfortableGrams = Swift.max(60.0, pet.weightKg * 45.0)

        guard effectiveTarget >= 1.0 else {
            return FeedingDeficitAdvice(
                dailyTargetKcal: dailyTarget,
                consumedKcal: consumed,
                dailyDeficitKcal: dailyDeficit,
                effectiveTargetKcal: effectiveTarget,
                progressRatio: progressRatio,
                singleSuggestions: [],
                comboSuggestions: [],
                skippedAllergyItems: skippedAllergyItems,
                incompatibleSpeciesCount: incompatibleSpeciesCount,
                zeroCalorieCount: zeroCalorieCount
            )
        }

        // 1. 单品匹配（根据 categoryFilter 筛选）
        let filteredForSingle = eligibleFoods.filter { item in
            categoryFilter == nil || item.food.category == categoryFilter
        }
        let singles = buildSingleSuggestions(
            candidates: filteredForSingle,
            targetKcal: effectiveTarget,
            dailyTargetKcal: dailyTarget,
            mealSlot: mealSlot,
            recentRank: recentRank,
            todayFoodIDs: todayFoodIDs,
            maxComfortableGrams: maxComfortableGrams
        )

        // 2. 两项智能搭配（当本次补喂目标 >= 30 kcal 时生成）
        let combos = buildComboSuggestions(
            eligibleFoods: eligibleFoods,
            targetKcal: effectiveTarget,
            categoryFilter: categoryFilter,
            recentRank: recentRank,
            maxComfortableGrams: maxComfortableGrams
        )

        return FeedingDeficitAdvice(
            dailyTargetKcal: dailyTarget,
            consumedKcal: consumed,
            dailyDeficitKcal: dailyDeficit,
            effectiveTargetKcal: effectiveTarget,
            progressRatio: progressRatio,
            singleSuggestions: singles,
            comboSuggestions: combos,
            skippedAllergyItems: skippedAllergyItems,
            incompatibleSpeciesCount: incompatibleSpeciesCount,
            zeroCalorieCount: zeroCalorieCount
        )
    }

    // MARK: - Single Suggestions

    private static func buildSingleSuggestions(
        candidates: [(food: FoodItem, allergyHits: [String])],
        targetKcal: Double,
        dailyTargetKcal: Double,
        mealSlot: MealSlot,
        recentRank: [UUID: Int],
        todayFoodIDs: Set<UUID>,
        maxComfortableGrams: Double
    ) -> [SingleFoodSuggestion] {
        let gapRatio = targetKcal / dailyTargetKcal
        let isSmallGap = mealSlot == .snack || gapRatio <= 0.18 || targetKcal <= 40.0

        var results: [SingleFoodSuggestion] = []
        results.reserveCapacity(candidates.count)

        for entry in candidates {
            let food = entry.food
            let nut = food.nutrition
            let exactGrams = targetKcal / nut.kcalPer100g * 100.0

            // 尝试贴合整份/半份（例如 1罐、0.5颗）
            var chosenGrams = practicalGrams(forExact: exactGrams)
            var snappedToServing = false

            if food.servingGrams > 0 {
                let multiples: [Double] = [0.5, 1.0, 1.5, 2.0, 3.0, 4.0]
                var bestSnap: (grams: Double, diff: Double)? = nil
                for mult in multiples {
                    let g = mult * food.servingGrams
                    guard g <= maxComfortableGrams * 1.1 else { continue }
                    let kcal = food.intake(forGrams: g).kcal
                    let diff = abs(kcal - targetKcal)
                    if let currentBest = bestSnap {
                        if diff < currentBest.diff {
                            bestSnap = (g, diff)
                        }
                    } else {
                        bestSnap = (g, diff)
                    }
                }
                if let snap = bestSnap, snap.diff <= Swift.min(10.0, targetKcal * 0.08) {
                    chosenGrams = snap.grams
                    snappedToServing = true
                }
            }

            let intake = food.intake(forGrams: chosenGrams)
            let servingHint = formatServingHint(grams: chosenGrams, food: food, isExactSnap: snappedToServing)

            // 评分与推荐标签
            var score = 0.0
            var tags: [String] = []
            var warnings: [String] = []

            if !entry.allergyHits.isEmpty {
                score -= 100.0
                warnings.append("含忌口词：\(entry.allergyHits.joined(separator: "、"))")
            }

            if let rank = recentRank[food.id] {
                score += Swift.max(18.0, 40.0 - Double(rank) * 6.0)
                if rank < 3 {
                    tags.append("最近常喂")
                }
            } else if food.mode == .ratio {
                score += 18.0
            }

            if todayFoodIDs.contains(food.id) {
                if food.category == .dry || food.category == .wet || food.category == .freeze {
                    score += 5.0
                }
                tags.append("今日已喂")
            }

            // 分类与缺口匹配度
            let treatSharePct = Int(((intake.kcal / dailyTargetKcal) * 100.0).rounded())
            switch food.category {
            case .dry:
                score += isSmallGap ? 12.0 : 20.0
            case .wet:
                score += 20.0
            case .freeze:
                score += isSmallGap ? 16.0 : 14.0
            case .single:
                if nut.proteinPct >= 10.0 {
                    score += isSmallGap ? 20.0 : 10.0
                } else if nut.kcalPer100g < 60.0 {
                    score -= 15.0
                } else {
                    score += isSmallGap ? 12.0 : 4.0
                }
            case .treat:
                if intake.kcal > dailyTargetKcal * 0.15 && intake.kcal > 20.0 {
                    score -= 35.0
                    warnings.append("零食占日标 \(treatSharePct)%，建议搭主食")
                } else {
                    score += isSmallGap ? 10.0 : -18.0
                }
            }

            // 份量合理性
            if chosenGrams > maxComfortableGrams {
                score -= 45.0
                warnings.append("单次 \(PetFeedingStore.formatGrams(chosenGrams))g 偏大")
            } else if chosenGrams < 2.0 {
                score -= 20.0
                warnings.append("克重极小")
            }

            if snappedToServing, let servingHint {
                score += 12.0
                tags.append("刚好 \(servingHint)")
            }

            if nut.proteinPct >= 18.0 && nut.fatPct <= 8.0 && food.category != .dry {
                tags.append("高蛋白低脂")
            }

            // 热量准确度
            let errorPct = abs(intake.kcal - targetKcal) / Swift.max(1.0, targetKcal)
            score += Swift.max(0.0, 15.0 * (1.0 - errorPct * 5.0))

            results.append(
                SingleFoodSuggestion(
                    id: food.id,
                    food: food,
                    grams: chosenGrams,
                    kcal: intake.kcal,
                    proteinG: intake.proteinG,
                    fatG: intake.fatG,
                    carbG: intake.carbG,
                    servingHint: servingHint,
                    snappedToServing: snappedToServing,
                    reasonTags: Array(tags.prefix(2)),
                    warningNote: warnings.first,
                    allergyHits: entry.allergyHits,
                    score: score
                )
            )
        }

        return results.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.01 {
                return lhs.score > rhs.score
            }
            return lhs.food.name < rhs.food.name
        }
    }

    // MARK: - Combo Suggestions

    private static func buildComboSuggestions(
        eligibleFoods: [(food: FoodItem, allergyHits: [String])],
        targetKcal: Double,
        categoryFilter: FoodCategory?,
        recentRank: [UUID: Int],
        maxComfortableGrams: Double
    ) -> [ComboFoodSuggestion] {
        guard targetKcal >= 30.0 else { return [] }

        let cleanPool = eligibleFoods.filter { $0.allergyHits.isEmpty }
        guard cleanPool.count >= 2 else { return [] }

        // 先按熟悉度与主食优先排序候选
        let rankedFoods = cleanPool.map(\.food).sorted { lhs, rhs in
            let lRec = recentRank[lhs.id] ?? Int.max
            let rRec = recentRank[rhs.id] ?? Int.max
            if lRec != rRec { return lRec < rRec }
            if lhs.mode != rhs.mode { return lhs.mode == .ratio }
            return lhs.nutrition.kcalPer100g > rhs.nutrition.kcalPer100g
        }

        // 主配项（优先带常用份量、湿粮、冻干、高蛋白单一原料）
        let anchors = rankedFoods.filter { $0.category != .treat }.prefix(8)
        // 补齐项（必须有较高热量密度且易称重，排除零食和低热量蔬菜）
        let balancers = rankedFoods.filter {
            $0.category != .treat && $0.nutrition.kcalPer100g >= 70.0
        }.prefix(8)

        var bestByUnorderedPair: [String: ComboFoodSuggestion] = [:]

        for anchor in anchors {
            let anchorCandidates = anchorPortions(
                for: anchor,
                targetKcal: targetKcal,
                maxComfortableGrams: maxComfortableGrams
            )

            for (anchorGrams, isWholeServing) in anchorCandidates {
                let anchorIntake = anchor.intake(forGrams: anchorGrams)
                let remKcal = targetKcal - anchorIntake.kcal
                guard remKcal >= 10.0 else { continue }

                for balancer in balancers where balancer.id != anchor.id {
                    if let filter = categoryFilter, anchor.category != filter && balancer.category != filter {
                        continue
                    }

                    let balancerNut = balancer.nutrition
                    let balancerGrams = practicalGrams(forExact: remKcal / balancerNut.kcalPer100g * 100.0)
                    guard balancerGrams >= 3.0,
                          balancerGrams <= maxComfortableGrams,
                          anchorGrams + balancerGrams <= maxComfortableGrams * 1.25 else {
                        continue
                    }

                    let balancerIntake = balancer.intake(forGrams: balancerGrams)
                    let totalKcal = anchorIntake.kcal + balancerIntake.kcal
                    let diff = abs(totalKcal - targetKcal)
                    guard diff <= Swift.max(12.0, targetKcal * 0.12) else { continue }

                    // 如果 anchor 和 balancer 都是未用过的模板单一原料，则不作为智能组合主推
                    let anchorRecent = recentRank[anchor.id]
                    let balancerRecent = recentRank[balancer.id]
                    if anchorRecent == nil && balancerRecent == nil && anchor.mode == .single && balancer.mode == .single {
                        continue
                    }

                    var score = 0.0
                    if let r1 = anchorRecent { score += Swift.max(10.0, 22.0 - Double(r1) * 3.0) }
                    if let r2 = balancerRecent { score += Swift.max(10.0, 22.0 - Double(r2) * 3.0) }
                    if anchor.mode == .ratio || balancer.mode == .ratio { score += 14.0 }
                    if isWholeServing { score += 16.0 }

                    let subtitle = comboSubtitle(primary: anchor.category, secondary: balancer.category)
                    if anchor.category != balancer.category {
                        score += 18.0
                    }

                    let errorPct = diff / Swift.max(1.0, targetKcal)
                    score += Swift.max(0.0, 15.0 * (1.0 - errorPct * 5.0))

                    // 同样克重下优先将“带常用份量/湿粮/鲜食”放前面，“干粮补齐”放后面
                    let primary = ComboFoodAllocation(
                        food: anchor,
                        grams: anchorGrams,
                        kcal: anchorIntake.kcal,
                        proteinG: anchorIntake.proteinG,
                        fatG: anchorIntake.fatG,
                        carbG: anchorIntake.carbG,
                        servingHint: formatServingHint(grams: anchorGrams, food: anchor, isExactSnap: isWholeServing)
                    )
                    let secondary = ComboFoodAllocation(
                        food: balancer,
                        grams: balancerGrams,
                        kcal: balancerIntake.kcal,
                        proteinG: balancerIntake.proteinG,
                        fatG: balancerIntake.fatG,
                        carbG: balancerIntake.carbG,
                        servingHint: formatServingHint(grams: balancerGrams, food: balancer, isExactSnap: false)
                    )

                    let pairKey: String = anchor.id.uuidString < balancer.id.uuidString
                        ? "\(anchor.id.uuidString)-\(balancer.id.uuidString)"
                        : "\(balancer.id.uuidString)-\(anchor.id.uuidString)"

                    let candidate = ComboFoodSuggestion(
                        id: "\(anchor.id.uuidString)+\(balancer.id.uuidString)",
                        primary: primary,
                        secondary: secondary,
                        totalKcal: totalKcal,
                        totalGrams: anchorGrams + balancerGrams,
                        proteinG: anchorIntake.proteinG + balancerIntake.proteinG,
                        fatG: anchorIntake.fatG + balancerIntake.fatG,
                        carbG: anchorIntake.carbG + balancerIntake.carbG,
                        subtitleTag: subtitle,
                        score: score
                    )

                    if let existing = bestByUnorderedPair[pairKey] {
                        if candidate.score > existing.score {
                            bestByUnorderedPair[pairKey] = candidate
                        }
                    } else {
                        bestByUnorderedPair[pairKey] = candidate
                    }
                }
            }
        }

        return Array(
            bestByUnorderedPair.values
                .sorted { $0.score > $1.score }
                .prefix(4)
        )
    }

    private static func anchorPortions(
        for food: FoodItem,
        targetKcal: Double,
        maxComfortableGrams: Double
    ) -> [(grams: Double, isWholeServing: Bool)] {
        let kcalPer100g = food.nutrition.kcalPer100g
        var options: [(grams: Double, isWholeServing: Bool)] = []

        if food.servingGrams > 0 {
            for mult in [1.0, 0.5, 2.0] {
                let g = mult * food.servingGrams
                let kcal = kcalPer100g * g / 100.0
                if g <= maxComfortableGrams * 0.75,
                   kcal >= targetKcal * 0.15,
                   kcal <= targetKcal * 0.85 {
                    options.append((g, true))
                }
            }
        }

        if options.isEmpty {
            let shareKcal = targetKcal * 0.45
            let exactG = shareKcal / kcalPer100g * 100.0
            let stepped = exactG >= 15.0 ? (exactG / 5.0).rounded() * 5.0 : practicalGrams(forExact: exactG)
            let kcal = kcalPer100g * stepped / 100.0
            if stepped >= 3.0,
               stepped <= maxComfortableGrams * 0.75,
               kcal >= targetKcal * 0.15,
               kcal <= targetKcal * 0.80 {
                options.append((stepped, false))
            }
        }

        return options
    }

    private static func comboSubtitle(primary: FoodCategory, secondary: FoodCategory) -> String {
        let pair: Set<FoodCategory> = [primary, secondary]
        if pair == [.wet, .dry] {
            return "干湿搭配"
        }
        if pair.contains(.freeze) && (pair.contains(.dry) || pair.contains(.wet)) {
            return "主食+冻干"
        }
        if pair.contains(.single) && (pair.contains(.dry) || pair.contains(.wet) || pair.contains(.freeze)) {
            return "主食+鲜食"
        }
        return "均衡搭配"
    }
}
