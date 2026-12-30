import Foundation
import SwiftUI

/// 宠物品种大类（猫 / 狗）
enum PetSpecies: String, Codable, CaseIterable, Identifiable {
    case cat
    case dog

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cat: return "猫咪"
        case .dog: return "狗狗"
        }
    }

    var shortLabel: String {
        switch self {
        case .cat: return "猫"
        case .dog: return "狗"
        }
    }

    var emoji: String {
        switch self {
        case .cat: return "🐱"
        case .dog: return "🐶"
        }
    }

    var defaultMERFactor: Double {
        switch self {
        case .cat: return 1.2
        case .dog: return 1.6
        }
    }

    var merFactorPresets: [MERFactorPreset] {
        switch self {
        case .cat:
            return [
                MERFactorPreset(factor: 0.8, label: "0.8× 减重期猫"),
                MERFactorPreset(factor: 1.0, label: "1.0× 室内低活跃绝育猫"),
                MERFactorPreset(factor: 1.2, label: "1.2× 正常成年绝育猫"),
                MERFactorPreset(factor: 1.4, label: "1.4× 未绝育成年猫"),
                MERFactorPreset(factor: 2.0, label: "2.0× 幼猫成长期"),
            ]
        case .dog:
            return [
                MERFactorPreset(factor: 1.0, label: "1.0× 减重期犬"),
                MERFactorPreset(factor: 1.4, label: "1.4× 室内低活跃/老年犬"),
                MERFactorPreset(factor: 1.6, label: "1.6× 已绝育成年犬"),
                MERFactorPreset(factor: 1.8, label: "1.8× 未绝育成年犬"),
                MERFactorPreset(factor: 2.2, label: "2.2× 幼犬/高活跃犬"),
            ]
        }
    }

    /// 静息能量需求 RER = 70 × 体重(kg)^0.75
    static func calculateRER(weightKg: Double) -> Double {
        let safeWeight = Swift.max(0.1, weightKg)
        return 70.0 * pow(safeWeight, 0.75)
    }

    /// 维持能量需求 MER = RER × 生理阶段系数
    static func calculateMER(weightKg: Double, factor: Double) -> Double {
        calculateRER(weightKg: weightKg) * Swift.max(0.5, factor)
    }
}

struct MERFactorPreset: Identifiable, Hashable {
    let factor: Double
    let label: String
    var id: Double { factor }
}

/// 宠物性别与绝育状态
enum PetSex: String, Codable, CaseIterable, Identifiable {
    case unknown
    case male
    case neuteredMale
    case female
    case spayedFemale

    var id: String { rawValue }

    var label: String {
        switch self {
        case .unknown: return "未设置"
        case .male: return "雄性（未绝育）"
        case .neuteredMale: return "雄性（已绝育）"
        case .female: return "雌性（未绝育）"
        case .spayedFemale: return "雌性（已绝育）"
        }
    }

    var shortLabel: String {
        switch self {
        case .unknown: return "未设性别"
        case .male: return "雄"
        case .neuteredMale: return "雄·绝育"
        case .female: return "雌"
        case .spayedFemale: return "雌·绝育"
        }
    }
}

/// 宠物档案
struct PetProfile: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var species: PetSpecies
    var weightKg: Double
    var merFactor: Double
    var dailyTargetKcal: Double

    // 病史档案可选字段（向后兼容旧版 JSON）
    var sex: PetSex
    var breed: String
    var ageText: String
    var birthDate: Date?
    var allergies: [String]
    var chronicConditions: [String]
    var trackedIndicatorCodes: [String]

    init(
        id: UUID = UUID(),
        name: String,
        species: PetSpecies,
        weightKg: Double,
        merFactor: Double? = nil,
        dailyTargetKcal: Double? = nil,
        sex: PetSex = .unknown,
        breed: String = "",
        ageText: String = "",
        birthDate: Date? = nil,
        allergies: [String] = [],
        chronicConditions: [String] = [],
        trackedIndicatorCodes: [String] = []
    ) {
        let resolvedFactor = merFactor ?? species.defaultMERFactor
        self.id = id
        self.name = name
        self.species = species
        self.weightKg = weightKg
        self.merFactor = resolvedFactor
        self.dailyTargetKcal = dailyTargetKcal ?? PetSpecies.calculateMER(weightKg: weightKg, factor: resolvedFactor).rounded()
        self.sex = sex
        self.breed = breed
        self.ageText = ageText
        self.birthDate = birthDate
        self.allergies = allergies
        self.chronicConditions = chronicConditions
        self.trackedIndicatorCodes = trackedIndicatorCodes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        species = try container.decode(PetSpecies.self, forKey: .species)
        weightKg = try container.decode(Double.self, forKey: .weightKg)
        merFactor = try container.decode(Double.self, forKey: .merFactor)
        dailyTargetKcal = try container.decode(Double.self, forKey: .dailyTargetKcal)
        sex = try container.decodeIfPresent(PetSex.self, forKey: .sex) ?? .unknown
        breed = try container.decodeIfPresent(String.self, forKey: .breed) ?? ""
        ageText = try container.decodeIfPresent(String.self, forKey: .ageText) ?? ""
        birthDate = try container.decodeIfPresent(Date.self, forKey: .birthDate)
        allergies = try container.decodeIfPresent([String].self, forKey: .allergies) ?? []
        chronicConditions = try container.decodeIfPresent([String].self, forKey: .chronicConditions) ?? []
        trackedIndicatorCodes = try container.decodeIfPresent([String].self, forKey: .trackedIndicatorCodes) ?? []
    }

    /// 计算用于界面展示的年龄文本（优先按出生日期实时计算，其次回退手动年龄描述）
    var displayAgeText: String? {
        if let birthDate {
            let comps = Calendar.current.dateComponents([.year, .month], from: birthDate, to: Date())
            let years = Swift.max(0, comps.year ?? 0)
            let months = Swift.max(0, comps.month ?? 0)
            if years > 0 && months > 0 {
                return "\(years)岁\(months)个月"
            }
            if years > 0 {
                return "\(years)岁"
            }
            if months > 0 {
                return "\(months)个月"
            }
            return "不足1个月"
        }
        let trimmed = ageText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 每日餐次分组：早 / 中 / 晚 / 加餐
enum MealSlot: String, Codable, CaseIterable, Identifiable {
    case breakfast
    case lunch
    case dinner
    case snack

    var id: String { rawValue }

    var label: String {
        switch self {
        case .breakfast: return "早餐"
        case .lunch: return "午餐"
        case .dinner: return "晚餐"
        case .snack: return "加餐"
        }
    }

    var colorHex: String {
        switch self {
        case .breakfast: return "#B88230"
        case .lunch: return "#258A74"
        case .dinner: return "#2563A6"
        case .snack: return "#248299"
        }
    }

    var color: Color {
        switch self {
        case .breakfast: return AppTheme.warning
        case .lunch: return AppTheme.success
        case .dinner: return AppTheme.brand
        case .snack: return AppTheme.terracotta
        }
    }

    static var mainMeals: [MealSlot] {
        [.breakfast, .lunch, .dinner]
    }

    var sortOrder: Int {
        switch self {
        case .breakfast: return 0
        case .lunch: return 1
        case .dinner: return 2
        case .snack: return 3
        }
    }
}

/// 进食项目适用物种
enum FoodSuitability: String, Codable, CaseIterable, Identifiable {
    case cat
    case dog
    case both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cat: return "猫用"
        case .dog: return "狗用"
        case .both: return "猫狗通用"
        }
    }

    var emoji: String {
        switch self {
        case .cat: return "🐱"
        case .dog: return "🐶"
        case .both: return "🐾"
        }
    }

    func matches(_ species: PetSpecies) -> Bool {
        switch self {
        case .both: return true
        case .cat: return species == .cat
        case .dog: return species == .dog
        }
    }
}

/// 进食项目分类
enum FoodCategory: String, Codable, CaseIterable, Identifiable {
    case dry
    case wet
    case freeze
    case single
    case treat

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dry: return "干粮/烘焙"
        case .wet: return "罐头/湿粮"
        case .freeze: return "冻干"
        case .single: return "单一原料"
        case .treat: return "零食/营养品"
        }
    }

    var colorHex: String {
        switch self {
        case .dry: return "#2563A6"
        case .wet: return "#258A74"
        case .freeze: return "#248299"
        case .single: return "#B88230"
        case .treat: return "#3B6D8C"
        }
    }

    var color: Color {
        switch self {
        case .dry: return AppTheme.brand
        case .wet: return AppTheme.success
        case .freeze: return AppTheme.terracotta
        case .single: return AppTheme.warning
        case .treat: return AppTheme.medical
        }
    }
}

/// 热量计算方式：按营养比例换算 vs 单一原料克重直算
enum FoodCalculationMode: String, Codable, CaseIterable, Identifiable {
    case ratio
    case single

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ratio: return "按营养比例计算"
        case .single: return "单一原料直算"
        }
    }

    var badgeLabel: String {
        switch self {
        case .ratio: return "比例换算"
        case .single: return "单一原料"
        }
    }
}

/// 营养比例推算热量所用系数公式
enum RatioFormulaType: String, Codable, CaseIterable, Identifiable {
    case modifiedAtwater
    case standardAtwater
    case manualME

    var id: String { rawValue }

    var label: String {
        switch self {
        case .modifiedAtwater: return "改良阿特沃特 3.5/8.5/3.5"
        case .standardAtwater: return "标准阿特沃特 4/9/4"
        case .manualME: return "包装实标 ME 覆盖"
        }
    }

    var shortBadge: String {
        switch self {
        case .modifiedAtwater: return "比例3.5/8.5/3.5"
        case .standardAtwater: return "标准4/9/4"
        case .manualME: return "实标ME"
        }
    }
}

/// 食物每 100g 的营养推算结果
struct FoodNutritionSummary: Equatable {
    let kcalPer100g: Double
    let nfePct: Double
    let proteinPct: Double
    let fatPct: Double
    let carbPct: Double
    let dmbProteinPct: Double
    let dmbFatPct: Double
    let pctSum: Double

    var hasPercentOverflow: Bool {
        pctSum > 100.001
    }
}

/// 设定的进食项目
struct FoodItem: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var suitableFor: FoodSuitability
    var category: FoodCategory
    var mode: FoodCalculationMode

    // 模式 A：营养成分比例（%）
    var formulaType: RatioFormulaType
    var isDryMatterBasis: Bool
    var proteinPct: Double
    var fatPct: Double
    var fiberPct: Double
    var ashPct: Double
    var moisturePct: Double
    var manualKcalPer100g: Double

    // 模式 B：单一原料（每 100g 热量 + 可选宏量）
    var directKcalPer100g: Double
    var directCarbPct: Double

    // 快捷份量与备注
    var servingLabel: String
    var servingGrams: Double
    var note: String

    init(
        id: UUID = UUID(),
        name: String,
        suitableFor: FoodSuitability = .both,
        category: FoodCategory = .dry,
        mode: FoodCalculationMode = .ratio,
        formulaType: RatioFormulaType = .modifiedAtwater,
        isDryMatterBasis: Bool = false,
        proteinPct: Double = 38.0,
        fatPct: Double = 18.0,
        fiberPct: Double = 3.0,
        ashPct: Double = 8.0,
        moisturePct: Double = 10.0,
        manualKcalPer100g: Double = 380.0,
        directKcalPer100g: Double = 118.0,
        directCarbPct: Double = 0.0,
        servingLabel: String = "",
        servingGrams: Double = 0.0,
        note: String = ""
    ) {
        self.id = id
        self.name = name
        self.suitableFor = suitableFor
        self.category = category
        self.mode = mode
        self.formulaType = formulaType
        self.isDryMatterBasis = isDryMatterBasis
        self.proteinPct = proteinPct
        self.fatPct = fatPct
        self.fiberPct = fiberPct
        self.ashPct = ashPct
        self.moisturePct = moisturePct
        self.manualKcalPer100g = manualKcalPer100g
        self.directKcalPer100g = directKcalPer100g
        self.directCarbPct = directCarbPct
        self.servingLabel = servingLabel
        self.servingGrams = servingGrams
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        suitableFor = try container.decode(FoodSuitability.self, forKey: .suitableFor)
        category = try container.decode(FoodCategory.self, forKey: .category)
        mode = try container.decode(FoodCalculationMode.self, forKey: .mode)
        formulaType = try container.decode(RatioFormulaType.self, forKey: .formulaType)
        isDryMatterBasis = try container.decodeIfPresent(Bool.self, forKey: .isDryMatterBasis) ?? false
        proteinPct = try container.decode(Double.self, forKey: .proteinPct)
        fatPct = try container.decode(Double.self, forKey: .fatPct)
        fiberPct = try container.decode(Double.self, forKey: .fiberPct)
        ashPct = try container.decode(Double.self, forKey: .ashPct)
        moisturePct = try container.decode(Double.self, forKey: .moisturePct)
        manualKcalPer100g = try container.decode(Double.self, forKey: .manualKcalPer100g)
        directKcalPer100g = try container.decode(Double.self, forKey: .directKcalPer100g)
        directCarbPct = try container.decode(Double.self, forKey: .directCarbPct)
        servingLabel = try container.decode(String.self, forKey: .servingLabel)
        servingGrams = try container.decode(Double.self, forKey: .servingGrams)
        note = try container.decode(String.self, forKey: .note)
    }

    var nutrition: FoodNutritionSummary {
        if mode == .single {
            return FoodNutritionSummary(
                kcalPer100g: Swift.max(0, directKcalPer100g),
                nfePct: Swift.max(0, directCarbPct),
                proteinPct: Swift.max(0, proteinPct),
                fatPct: Swift.max(0, fatPct),
                carbPct: Swift.max(0, directCarbPct),
                dmbProteinPct: 0,
                dmbFatPct: 0,
                pctSum: 0
            )
        }

        let p = Swift.max(0, proteinPct)
        let f = Swift.max(0, fatPct)
        let fib = Swift.max(0, fiberPct)
        let ash = Swift.max(0, ashPct)
        let moi = Swift.max(0, moisturePct)

        let sum: Double
        let asFedProtein: Double
        let asFedFat: Double
        let asFedNFE: Double
        let dmbProtein: Double
        let dmbFat: Double

        if isDryMatterBasis {
            sum = p + f + fib + ash
            let dmbNFE = Swift.max(0, 100.0 - sum)
            let dmRatio = Swift.max(0.0, 100.0 - moi) / 100.0
            asFedProtein = p * dmRatio
            asFedFat = f * dmRatio
            asFedNFE = dmbNFE * dmRatio
            dmbProtein = p
            dmbFat = f
        } else {
            sum = p + f + fib + ash + moi
            asFedProtein = p
            asFedFat = f
            asFedNFE = Swift.max(0, 100.0 - sum)
            let dryMatter = Swift.max(1.0, 100.0 - moi)
            dmbProtein = (p / dryMatter) * 100.0
            dmbFat = (f / dryMatter) * 100.0
        }

        let kcal: Double
        switch formulaType {
        case .modifiedAtwater:
            kcal = 3.5 * asFedProtein + 8.5 * asFedFat + 3.5 * asFedNFE
        case .standardAtwater:
            kcal = 4.0 * asFedProtein + 9.0 * asFedFat + 4.0 * asFedNFE
        case .manualME:
            kcal = Swift.max(0, manualKcalPer100g)
        }

        return FoodNutritionSummary(
            kcalPer100g: kcal,
            nfePct: asFedNFE,
            proteinPct: asFedProtein,
            fatPct: asFedFat,
            carbPct: asFedNFE,
            dmbProteinPct: dmbProtein,
            dmbFatPct: dmbFat,
            pctSum: sum
        )
    }

    func intake(forGrams grams: Double) -> (kcal: Double, proteinG: Double, fatG: Double, carbG: Double) {
        let factor = Swift.max(0, grams) / 100.0
        let nut = nutrition
        return (
            kcal: nut.kcalPer100g * factor,
            proteinG: nut.proteinPct * factor,
            fatG: nut.fatPct * factor,
            carbG: nut.carbPct * factor
        )
    }
}

/// 常见生重单一原料快捷模板
struct SingleIngredientTemplate: Identifiable {
    let id: String
    let name: String
    let suitableFor: FoodSuitability
    let kcalPer100g: Double
    let proteinPct: Double
    let fatPct: Double
    let carbPct: Double
    let servingLabel: String
    let servingGrams: Double
    let note: String

    static let presets: [SingleIngredientTemplate] = [
        SingleIngredientTemplate(
            id: "raw-chicken",
            name: "生鸡胸肉",
            suitableFor: .both,
            kcalPer100g: 118,
            proteinPct: 24.6,
            fatPct: 1.9,
            carbPct: 0,
            servingLabel: "1小份",
            servingGrams: 40,
            note: "生重·去皮称重"
        ),
        SingleIngredientTemplate(
            id: "raw-basa",
            name: "生巴沙鱼",
            suitableFor: .both,
            kcalPer100g: 82,
            proteinPct: 15.0,
            fatPct: 2.0,
            carbPct: 0,
            servingLabel: "1块",
            servingGrams: 50,
            note: "生重·无刺低脂白肉鱼"
        ),
        SingleIngredientTemplate(
            id: "raw-salmon",
            name: "生三文鱼",
            suitableFor: .both,
            kcalPer100g: 208,
            proteinPct: 20.4,
            fatPct: 13.4,
            carbPct: 0,
            servingLabel: "1块",
            servingGrams: 30,
            note: "生重·富含Omega-3"
        ),
        SingleIngredientTemplate(
            id: "raw-duck",
            name: "生鸭胸肉",
            suitableFor: .both,
            kcalPer100g: 123,
            proteinPct: 19.6,
            fatPct: 4.3,
            carbPct: 0,
            servingLabel: "1小份",
            servingGrams: 40,
            note: "生重·去皮低敏肉类"
        ),
        SingleIngredientTemplate(
            id: "raw-beef",
            name: "生瘦牛肉",
            suitableFor: .both,
            kcalPer100g: 125,
            proteinPct: 21.0,
            fatPct: 4.2,
            carbPct: 0,
            servingLabel: "1小份",
            servingGrams: 50,
            note: "生重·去筋膜瘦肉"
        ),
        SingleIngredientTemplate(
            id: "raw-yolk",
            name: "生蛋黄",
            suitableFor: .both,
            kcalPer100g: 322,
            proteinPct: 15.9,
            fatPct: 26.5,
            carbPct: 3.6,
            servingLabel: "1颗",
            servingGrams: 17,
            note: "生重·1颗约17g"
        ),
        SingleIngredientTemplate(
            id: "raw-sweet-potato",
            name: "生地瓜",
            suitableFor: .both,
            kcalPer100g: 86,
            proteinPct: 1.6,
            fatPct: 0.1,
            carbPct: 20.1,
            servingLabel: "1小块",
            servingGrams: 30,
            note: "生重·去皮薯类碳水"
        ),
        SingleIngredientTemplate(
            id: "raw-pumpkin",
            name: "生南瓜",
            suitableFor: .both,
            kcalPer100g: 26,
            proteinPct: 1.0,
            fatPct: 0.1,
            carbPct: 6.5,
            servingLabel: "1勺",
            servingGrams: 30,
            note: "生重·去籽去皮膳食纤维"
        ),
        SingleIngredientTemplate(
            id: "raw-broccoli",
            name: "生西兰花",
            suitableFor: .dog,
            kcalPer100g: 34,
            proteinPct: 2.8,
            fatPct: 0.4,
            carbPct: 6.6,
            servingLabel: "1小份",
            servingGrams: 25,
            note: "生重·蔬菜纤维"
        ),
    ]

    /// 旧版熟重默认预设指纹（仅用于安全迁移未被用户修改过的预置单一原料，保留原 FoodItem.id）
    private static let legacyCookedFingerprints: [(
        name: String,
        kcalPer100g: Double,
        proteinPct: Double,
        fatPct: Double,
        carbPct: Double,
        targetID: String
    )] = [
        ("水煮鸡胸肉", 133, 24.6, 3.1, 0, "raw-chicken"),
        ("水煮巴沙鱼", 91, 18.5, 1.5, 0, "raw-basa"),
        ("水煮三文鱼", 206, 22.1, 12.4, 0, "raw-salmon"),
        ("水煮鸭胸肉", 155, 22.0, 6.5, 0, "raw-duck"),
        ("水煮瘦牛肉", 150, 26.0, 4.5, 0, "raw-beef"),
        ("熟蛋黄", 328, 15.2, 28.2, 3.4, "raw-yolk"),
        ("蒸地瓜", 86, 1.6, 0.1, 20.1, "raw-sweet-potato"),
        ("蒸南瓜", 26, 1.0, 0.1, 6.5, "raw-pumpkin"),
        ("水煮西兰花", 34, 2.8, 0.4, 6.6, "raw-broccoli"),
    ]

    /// 若某条已存项目与旧版熟重默认预设完全一致，返回替换后的生重预设（保留原 id，避免断开历史记录关联）
    static func migratedToRawPresetIfNeeded(_ item: FoodItem) -> FoodItem? {
        guard item.mode == .single && item.category == .single else { return nil }
        guard let legacy = legacyCookedFingerprints.first(where: {
            $0.name == item.name
                && abs($0.kcalPer100g - item.directKcalPer100g) < 0.05
                && abs($0.proteinPct - item.proteinPct) < 0.05
                && abs($0.fatPct - item.fatPct) < 0.05
                && abs($0.carbPct - item.directCarbPct) < 0.05
        }), let replacement = presets.first(where: { $0.id == legacy.targetID }) else {
            return nil
        }
        var updated = item
        updated.name = replacement.name
        updated.suitableFor = replacement.suitableFor
        updated.directKcalPer100g = replacement.kcalPer100g
        updated.proteinPct = replacement.proteinPct
        updated.fatPct = replacement.fatPct
        updated.directCarbPct = replacement.carbPct
        updated.servingLabel = replacement.servingLabel
        updated.servingGrams = replacement.servingGrams
        updated.note = replacement.note
        return updated
    }

    func toFoodItem() -> FoodItem {
        FoodItem(
            name: name,
            suitableFor: suitableFor,
            category: .single,
            mode: .single,
            proteinPct: proteinPct,
            fatPct: fatPct,
            directKcalPer100g: kcalPer100g,
            directCarbPct: carbPct,
            servingLabel: servingLabel,
            servingGrams: servingGrams,
            note: note
        )
    }
}

/// 进食记录上保存的营养密度快照（每 100g 热量与三大营养），记入时取自进食项目；用于比对项目库当前值是否已被修改
struct LogNutritionSnapshot: Hashable {
    var kcalPer100g: Double
    var proteinPct: Double
    var fatPct: Double
    var carbPct: Double

    init(kcalPer100g: Double, proteinPct: Double, fatPct: Double, carbPct: Double) {
        self.kcalPer100g = kcalPer100g
        self.proteinPct = proteinPct
        self.fatPct = fatPct
        self.carbPct = carbPct
    }

    /// 进食项目库当前的营养值
    init(food: FoodItem) {
        let nut = food.nutrition
        self.init(kcalPer100g: nut.kcalPer100g, proteinPct: nut.proteinPct, fatPct: nut.fatPct, carbPct: nut.carbPct)
    }

    /// 进食记录上保存的快照
    init(entry: FeedingLogEntry) {
        self.init(kcalPer100g: entry.kcalPer100g, proteinPct: entry.proteinPct, fatPct: entry.fatPct, carbPct: entry.carbPct)
    }

    /// 容差内的差异视为一致（与记录编辑页「项目库已更新」的判定同口径）
    func differs(from other: LogNutritionSnapshot) -> Bool {
        abs(kcalPer100g - other.kcalPer100g) > 0.05
            || abs(proteinPct - other.proteinPct) > 0.05
            || abs(fatPct - other.fatPct) > 0.05
            || abs(carbPct - other.carbPct) > 0.05
    }
}

/// 单条进食记录（记录时快照热量与营养密度，默认不随项目修改而变化；可在项目保存时或按范围用项目库最新值重算。
/// 支持拍照识图单次记入，不写入进食项目库）
struct FeedingLogEntry: Identifiable, Codable, Equatable {
    var id: UUID
    var petID: UUID
    var dayKey: String
    var mealSlot: MealSlot
    var foodID: UUID
    var foodName: String
    var mode: FoodCalculationMode
    var category: FoodCategory
    var kcalPer100g: Double
    var proteinPct: Double
    var fatPct: Double
    var carbPct: Double
    var grams: Double
    var note: String
    var createdAt: Date
    var isOneTime: Bool = false

    init(
        id: UUID,
        petID: UUID,
        dayKey: String,
        mealSlot: MealSlot,
        foodID: UUID,
        foodName: String,
        mode: FoodCalculationMode,
        category: FoodCategory,
        kcalPer100g: Double,
        proteinPct: Double,
        fatPct: Double,
        carbPct: Double,
        grams: Double,
        note: String,
        createdAt: Date,
        isOneTime: Bool = false
    ) {
        self.id = id
        self.petID = petID
        self.dayKey = dayKey
        self.mealSlot = mealSlot
        self.foodID = foodID
        self.foodName = foodName
        self.mode = mode
        self.category = category
        self.kcalPer100g = kcalPer100g
        self.proteinPct = proteinPct
        self.fatPct = fatPct
        self.carbPct = carbPct
        self.grams = grams
        self.note = note
        self.createdAt = createdAt
        self.isOneTime = isOneTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        petID = try container.decode(UUID.self, forKey: .petID)
        dayKey = try container.decode(String.self, forKey: .dayKey)
        mealSlot = try container.decode(MealSlot.self, forKey: .mealSlot)
        foodID = try container.decode(UUID.self, forKey: .foodID)
        foodName = try container.decode(String.self, forKey: .foodName)
        mode = try container.decode(FoodCalculationMode.self, forKey: .mode)
        category = try container.decode(FoodCategory.self, forKey: .category)
        kcalPer100g = try container.decode(Double.self, forKey: .kcalPer100g)
        proteinPct = try container.decode(Double.self, forKey: .proteinPct)
        fatPct = try container.decode(Double.self, forKey: .fatPct)
        carbPct = try container.decode(Double.self, forKey: .carbPct)
        grams = try container.decode(Double.self, forKey: .grams)
        note = try container.decode(String.self, forKey: .note)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isOneTime = try container.decodeIfPresent(Bool.self, forKey: .isOneTime) ?? false
    }

    var kcal: Double {
        kcalPer100g * grams / 100.0
    }

    var proteinG: Double {
        proteinPct * grams / 100.0
    }

    var fatG: Double {
        fatPct * grams / 100.0
    }

    var carbG: Double {
        carbPct * grams / 100.0
    }

    /// 用新的营养密度快照覆盖本条记录的计算口径，并同步项目的计算方式与分类标签（克重、餐次、备注不变）
    mutating func applyNutrition(_ snapshot: LogNutritionSnapshot, mode: FoodCalculationMode, category: FoodCategory) {
        self.mode = mode
        self.category = category
        kcalPer100g = snapshot.kcalPer100g
        proteinPct = snapshot.proteinPct
        fatPct = snapshot.fatPct
        carbPct = snapshot.carbPct
    }
}

/// 单次识别进食草稿（仅用于记入进食日志，不存入进食项目库）
struct OneTimeFeedingDraft: Identifiable, Equatable {
    var id: UUID = UUID()
    var foodName: String
    var category: FoodCategory = .single
    var mode: FoodCalculationMode = .single
    var kcalPer100g: Double
    var proteinPct: Double = 0
    var fatPct: Double = 0
    var carbPct: Double = 0
    var grams: Double
    var note: String = ""

    var kcal: Double {
        Swift.max(0, kcalPer100g) * Swift.max(0, grams) / 100.0
    }

    var proteinG: Double {
        Swift.max(0, proteinPct) * Swift.max(0, grams) / 100.0
    }

    var fatG: Double {
        Swift.max(0, fatPct) * Swift.max(0, grams) / 100.0
    }

    var carbG: Double {
        Swift.max(0, carbPct) * Swift.max(0, grams) / 100.0
    }
}

/// 当日汇总数据
struct DailyFeedingSummary: Equatable {
    let entries: [FeedingLogEntry]
    let totalKcal: Double
    let totalGrams: Double
    let proteinG: Double
    let fatG: Double
    let carbG: Double
    let ratioKcal: Double
    let singleKcal: Double

    var ratioSharePct: Int {
        guard totalKcal > 0 else { return 0 }
        return Int(((ratioKcal / totalKcal) * 100.0).rounded())
    }

    var singleSharePct: Int {
        guard totalKcal > 0 else { return 0 }
        return 100 - ratioSharePct
    }
}

enum QuickWeightPresets {
    static let gramsList: [Double] = [10, 20, 30, 50, 70, 100, 150]
}
