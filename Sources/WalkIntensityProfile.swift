import Foundation

/// 遛狗强度口径：按宠物档案（物种、体重、品种、年龄）调整速度分区边界。
/// 原来的 0.75 / 1.5 / 3.5 m/s 是成年中型犬的基准（也是人的快走口径）；
/// 直方图数据不动，所有指标按这只宠物的阈值现算，所以改档案或补上年龄后，历史记录也会按新口径重算
struct WalkIntensityProfile: Equatable {
    /// 体型分档（按体重）
    enum SizeClass: String, Equatable {
        case toy, small, medium, large, giant

        var label: String {
            switch self {
            case .toy: return "超小型犬"
            case .small: return "小型犬"
            case .medium: return "中型犬"
            case .large: return "大型犬"
            case .giant: return "超大型犬"
            }
        }

        /// 体型越大，自然步速和小跑速度越高，同一条速度线的相对强度越低
        var factor: Double {
            switch self {
            case .toy: return 0.75
            case .small: return 0.85
            case .medium: return 1.0
            case .large: return 1.15
            case .giant: return 1.25
            }
        }
    }

    /// 生命阶段
    enum LifeStage: String, Equatable {
        case puppy, adult, senior

        var label: String {
            switch self {
            case .puppy: return "幼年"
            case .adult: return "成年"
            case .senior: return "老年"
            }
        }

        /// 幼犬和老年犬有氧能力、恢复能力较低，同样速度下强度更高
        var factor: Double {
            switch self {
            case .puppy: return 0.85
            case .adult: return 1.0
            case .senior: return 0.85
            }
        }
    }

    // MARK: 基准与系数

    /// 基准阈值：成年中型犬，和改造前的固定口径一致
    static let baseSniffUpperMps = 0.75
    static let baseModerateThresholdMps = 1.5
    static let baseSprintThresholdMps = 3.5
    /// 速度直方图一格（m/s），和 WalkTrackConstants.histogramBinMps 一致。
    /// 这个文件也编进小组件 target，不能引用聚合器里的常数
    static let histogramBinMps = 0.25
    /// 短鼻（短头）品种：气道短、散热差，同样速度下强度更高
    static let brachycephalicFactor = 0.85
    /// 猫的步速整体比狗慢
    static let catFactor = 0.65
    /// 综合倍率的上下限
    static let minimumFactor = 0.55
    static let maximumFactor = 1.3

    /// 短鼻（短头）品种关键词：小写、去掉空白和标点后做包含匹配
    static let brachycephalicKeywords: [String] = [
        "法斗", "法国斗牛", "英斗", "英国斗牛", "斗牛犬", "巴哥", "哈巴狗", "波士顿", "西施", "京巴", "北京犬",
        "松狮", "沙皮", "拳师", "獒", "布鲁塞尔", "日本狆", "拉萨", "恶霸犬",
        "bulldog", "frenchbulldog", "pug", "bostont", "shihtzu", "pekingese", "chowchow", "sharpei",
        "boxer", "mastiff", "brusselsgriffon", "japanesethin", "lhasa", "affenpinscher", "cavalier",
    ]

    // MARK: 结果

    var species: PetSpecies
    var sizeClass: SizeClass
    var lifeStage: LifeStage
    /// 档案里能算出的年龄（岁）；没填出生日期和年龄文本时为 nil
    var ageYears: Double?
    var isBrachycephalic: Bool
    /// 综合倍率：阈值 = 基准 × factor，限制在 [minimumFactor, maximumFactor]
    var factor: Double

    /// 嗅闻 / 散步分界
    var sniffUpperMps: Double { Self.baseSniffUpperMps * factor }
    /// 散步 / 小跑分界，也是「中高强度」的阈值
    var moderateThresholdMps: Double { Self.baseModerateThresholdMps * factor }
    /// 小跑 / 冲刺分界
    var sprintThresholdMps: Double { Self.baseSprintThresholdMps * factor }

    /// 标准口径：成年中型犬，等同改造前的固定阈值
    static let standard = WalkIntensityProfile(
        species: .dog,
        sizeClass: .medium,
        lifeStage: .adult,
        ageYears: nil,
        isBrachycephalic: false
    )

    init(species: PetSpecies, sizeClass: SizeClass, lifeStage: LifeStage, ageYears: Double?, isBrachycephalic: Bool) {
        self.species = species
        self.sizeClass = sizeClass
        self.lifeStage = lifeStage
        self.ageYears = ageYears
        self.isBrachycephalic = isBrachycephalic
        var combined = species == .cat ? Self.catFactor : 1.0
        combined *= sizeClass.factor
        if isBrachycephalic { combined *= Self.brachycephalicFactor }
        combined *= lifeStage.factor
        self.factor = min(Self.maximumFactor, max(Self.minimumFactor, combined))
    }

    /// 从宠物档案推算；传 nil 时退回标准口径
    init(pet: PetProfile?, now: Date = Date()) {
        guard let pet else {
            self = .standard
            return
        }
        let size = Self.resolveSizeClass(weightKg: pet.weightKg)
        let age = Self.resolveAgeYears(pet: pet, now: now)
        self.init(
            species: pet.species,
            sizeClass: size,
            lifeStage: Self.resolveLifeStage(ageYears: age, sizeClass: size),
            ageYears: age,
            isBrachycephalic: pet.species == .dog && Self.isBrachycephalicBreed(pet.breed)
        )
    }

    // MARK: 档案解析

    /// 按体重分体型档：<5 超小、5–<10 小、10–<25 中、25–<45 大、≥45 超大；体重无效按中型犬
    static func resolveSizeClass(weightKg: Double) -> SizeClass {
        guard weightKg.isFinite, weightKg > 0 else { return .medium }
        if weightKg < 5 { return .toy }
        if weightKg < 10 { return .small }
        if weightKg < 25 { return .medium }
        if weightKg < 45 { return .large }
        return .giant
    }

    /// 年龄（岁）：出生日期优先，其次解析手动填写的年龄文本
    static func resolveAgeYears(pet: PetProfile, now: Date = Date()) -> Double? {
        if let birthDate = pet.birthDate {
            let years = now.timeIntervalSince(birthDate) / (365.25 * 24 * 3600)
            return years >= 0 ? years : nil
        }
        return parseAgeText(pet.ageText)
    }

    /// 「12岁」「2岁半」「2岁6个月」「8个月」「半岁」「1.5岁」这类写法；认不出返回 nil
    static func parseAgeText(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let numbers = trimmed
            .components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .filter { !$0.isEmpty }
            .compactMap { Double($0) }
            .filter { $0.isFinite }
        let hasMonth = trimmed.contains("月")
        let hasYear = trimmed.contains("岁")
        guard let first = numbers.first else {
            return hasYear && trimmed.contains("半") ? 0.5 : nil
        }
        if hasMonth && !hasYear {
            return first / 12.0
        }
        if hasYear && hasMonth && numbers.count >= 2 {
            return first + numbers[1] / 12.0
        }
        return first + (hasYear && trimmed.contains("半") ? 0.5 : 0)
    }

    /// 生命阶段：不足 1 岁算幼年；老年门槛按体型分——小型犬 10 岁、中型 8 岁、大型/超大型 7 岁。年龄未知按成年
    static func resolveLifeStage(ageYears: Double?, sizeClass: SizeClass) -> LifeStage {
        guard let ageYears, ageYears.isFinite, ageYears >= 0 else { return .adult }
        if ageYears < 1 { return .puppy }
        let seniorAge: Double
        switch sizeClass {
        case .toy, .small: seniorAge = 10
        case .medium: seniorAge = 8
        case .large, .giant: seniorAge = 7
        }
        return ageYears >= seniorAge ? .senior : .adult
    }

    /// 品种文本是否命中短鼻关键词（自由文本，按关键词包含匹配）
    static func isBrachycephalicBreed(_ breed: String) -> Bool {
        let normalized = breed
            .lowercased()
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
        guard !normalized.isEmpty else { return false }
        return brachycephalicKeywords.contains { normalized.contains($0) }
    }

    // MARK: 直方图换算

    /// 直方图里速度低于 threshold 的秒数；阈值落在某一格内时按格内线性比例折算
    static func secondsBelow(_ threshold: Double, histogram: [Int]) -> Double {
        guard threshold > 0 else { return 0 }
        let width = histogramBinMps
        var total = 0.0
        for (index, seconds) in histogram.enumerated() where seconds > 0 {
            let lower = Double(index) * width
            let upper = lower + width
            if threshold >= upper {
                total += Double(seconds)
            } else if threshold > lower {
                total += Double(seconds) * (threshold - lower) / width
                break
            } else {
                break
            }
        }
        return total
    }

    /// 直方图里速度 ≥ threshold 的秒数
    static func secondsAtOrAbove(_ threshold: Double, histogram: [Int]) -> Double {
        let all = histogram.reduce(0.0) { $0 + Double(max(0, $1)) }
        return max(0, all - secondsBelow(threshold, histogram: histogram))
    }

    /// 直方图里速度在 [lower, upper) 之间的秒数
    static func secondsBetween(_ lower: Double, _ upper: Double, histogram: [Int]) -> Double {
        guard upper > lower else { return 0 }
        return max(0, secondsBelow(upper, histogram: histogram) - secondsBelow(lower, histogram: histogram))
    }

    // MARK: 文案

    /// 0.75 / 1.5 / 3.5 这种短写法，最多两位小数
    static func speedText(_ mps: Double) -> String {
        guard mps.isFinite else { return "—" }
        var text = String(format: "%.2f", (mps * 100).rounded() / 100)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func factorText(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    /// 「嗅闻 <0.75 · 散步 0.75–1.5 · 小跑 1.5–3.5 · 冲刺 ≥3.5 m/s」
    var zoneBoundaryText: String {
        let sniff = Self.speedText(sniffUpperMps)
        let moderate = Self.speedText(moderateThresholdMps)
        let sprint = Self.speedText(sprintThresholdMps)
        return "嗅闻 <\(sniff) · 散步 \(sniff)–\(moderate) · 小跑 \(moderate)–\(sprint) · 冲刺 ≥\(sprint) m/s"
    }

    /// 调整依据：物种（猫）、短鼻品种、年龄阶段、体型
    var adjustmentParts: [String] {
        var parts: [String] = []
        if species == .cat {
            parts.append("猫 ×\(Self.factorText(Self.catFactor))")
        }
        if isBrachycephalic {
            parts.append("短鼻犬 ×\(Self.factorText(Self.brachycephalicFactor))")
        }
        switch lifeStage {
        case .puppy:
            parts.append("幼年 ×\(Self.factorText(LifeStage.puppy.factor))")
        case .senior:
            parts.append("老年 ×\(Self.factorText(LifeStage.senior.factor))")
        case .adult:
            parts.append(ageYears == nil ? "成年（年龄未填） ×1.00" : "成年 ×1.00")
        }
        parts.append("\(sizeClass.label) ×\(Self.factorText(sizeClass.factor))")
        return parts
    }

    /// 详情页口径说明
    var basisText: String {
        "按 \(adjustmentParts.joined(separator: "、")) 调整：中高强度阈值 \(Self.speedText(moderateThresholdMps)) m/s（成年中型犬标准 1.5 m/s）"
    }

    /// 统计页脚注
    var thresholdSummaryText: String {
        "中高强度按速度 ≥ \(Self.speedText(moderateThresholdMps)) m/s 计（\(adjustmentParts.joined(separator: "、"))）；成年中型犬标准 1.5 m/s"
    }
}
