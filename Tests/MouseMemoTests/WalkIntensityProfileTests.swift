import XCTest
@testable import MouseMemo

/// 宠物强度口径：体型/年龄/短鼻品种倍率、年龄文本解析、直方图阈值折算。样例全部是虚构数据
final class WalkIntensityProfileTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    private func pet(
        species: PetSpecies = .dog,
        weightKg: Double = 12,
        breed: String = "",
        birthDate: Date? = nil,
        ageText: String = ""
    ) -> PetProfile {
        PetProfile(
            name: "样例",
            species: species,
            weightKg: weightKg,
            breed: breed,
            ageText: ageText,
            birthDate: birthDate
        )
    }

    /// 法斗 4 岁 11kg：短鼻 ×0.85、成年 ×1.00、中型 ×1.00
    private var brachyAdultMedium: WalkIntensityProfile {
        WalkIntensityProfile(pet: pet(weightKg: 11, breed: "法国斗牛犬", ageText: "4岁"), now: now)
    }

    // MARK: 标准口径

    func testStandardProfileMatchesLegacyThresholds() {
        let profile = WalkIntensityProfile.standard
        XCTAssertEqual(profile.factor, 1.0, accuracy: 1e-9)
        XCTAssertEqual(profile.sniffUpperMps, 0.75, accuracy: 1e-9)
        XCTAssertEqual(profile.moderateThresholdMps, 1.5, accuracy: 1e-9)
        XCTAssertEqual(profile.sprintThresholdMps, 3.5, accuracy: 1e-9)
        XCTAssertEqual(profile.zoneBoundaryText, "嗅闻 <0.75 · 散步 0.75–1.5 · 小跑 1.5–3.5 · 冲刺 ≥3.5 m/s")
        XCTAssertEqual(WalkIntensityProfile(pet: nil), .standard)
    }

    func testSpeedText() {
        XCTAssertEqual(WalkIntensityProfile.speedText(0.75), "0.75")
        XCTAssertEqual(WalkIntensityProfile.speedText(1.5), "1.5")
        XCTAssertEqual(WalkIntensityProfile.speedText(1.0), "1")
        XCTAssertEqual(WalkIntensityProfile.speedText(3.5), "3.5")
    }

    // MARK: 档案解析

    func testSizeClassBoundaries() {
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 3), .toy)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 4.99), .toy)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 5), .small)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 9.9), .small)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 10), .medium)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 24.9), .medium)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 25), .large)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 44.9), .large)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 45), .giant)
        // 体重无效按中型犬，不放大也不缩小
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: 0), .medium)
        XCTAssertEqual(WalkIntensityProfile.resolveSizeClass(weightKg: .nan), .medium)
    }

    func testAgeParsing() {
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("2岁半")!, 2.5, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("2岁6个月")!, 2.5, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("8个月")!, 8.0 / 12.0, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("半岁")!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("12岁")!, 12, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.parseAgeText("1.5岁")!, 1.5, accuracy: 1e-9)
        XCTAssertNil(WalkIntensityProfile.parseAgeText(""))
        XCTAssertNil(WalkIntensityProfile.parseAgeText("很小的时候"))
    }

    func testBirthDateWinsOverAgeText() {
        let birth = now.addingTimeInterval(-3 * 365.25 * 24 * 3600)
        let profile = WalkIntensityProfile(pet: pet(weightKg: 12, birthDate: birth, ageText: "12岁"), now: now)
        XCTAssertEqual(profile.ageYears!, 3, accuracy: 0.01)
        XCTAssertEqual(profile.lifeStage, WalkIntensityProfile.LifeStage.adult)
    }

    func testLifeStageThresholds() {
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 0.5, sizeClass: .medium), .puppy)
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 6, sizeClass: .giant), .adult)
        // 大型犬 7 岁起算老年，中型 8 岁，小型 10 岁
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 7, sizeClass: .large), .senior)
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 7, sizeClass: .medium), .adult)
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 8, sizeClass: .medium), .senior)
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 9, sizeClass: .small), .adult)
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: 10, sizeClass: .small), .senior)
        // 年龄没填按成年
        XCTAssertEqual(WalkIntensityProfile.resolveLifeStage(ageYears: nil, sizeClass: .small), .adult)
    }

    func testBrachycephalicBreedMatching() {
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("法斗"))
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("法国斗牛犬"))
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("巴哥"))
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("French Bulldog"))
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("Pug"))
        XCTAssertTrue(WalkIntensityProfile.isBrachycephalicBreed("西施犬"))
        XCTAssertFalse(WalkIntensityProfile.isBrachycephalicBreed("金毛"))
        XCTAssertFalse(WalkIntensityProfile.isBrachycephalicBreed("柯基"))
        XCTAssertFalse(WalkIntensityProfile.isBrachycephalicBreed("斗牛梗"))
        XCTAssertFalse(WalkIntensityProfile.isBrachycephalicBreed(""))
    }

    // MARK: 倍率

    func testBrachycephalicAdultMedium() {
        let profile = brachyAdultMedium
        XCTAssertTrue(profile.isBrachycephalic)
        XCTAssertEqual(profile.factor, 0.85, accuracy: 1e-9)
        XCTAssertEqual(profile.sniffUpperMps, 0.6375, accuracy: 1e-9)
        XCTAssertEqual(profile.moderateThresholdMps, 1.275, accuracy: 1e-9)
        XCTAssertEqual(profile.sprintThresholdMps, 2.975, accuracy: 1e-9)
        XCTAssertNotEqual(profile.zoneBoundaryText, WalkIntensityProfile.standard.zoneBoundaryText)
    }

    /// 泰迪 10 岁 4kg：超小型 ×0.75、老年 ×0.85（小型犬 10 岁起算老年）
    func testSeniorToy() {
        let profile = WalkIntensityProfile(pet: pet(weightKg: 4, breed: "泰迪", ageText: "10岁"), now: now)
        XCTAssertEqual(profile.sizeClass, .toy)
        XCTAssertEqual(profile.lifeStage, .senior)
        XCTAssertFalse(profile.isBrachycephalic)
        XCTAssertEqual(profile.factor, 0.6375, accuracy: 1e-9)
    }

    /// 大丹 2 岁 60kg：超大型 ×1.25；金毛 8 岁 32kg：大型 ×1.15、老年 ×0.85
    func testGiantAndSeniorLarge() {
        let giant = WalkIntensityProfile(pet: pet(weightKg: 60, breed: "大丹", ageText: "2岁"), now: now)
        XCTAssertEqual(giant.sizeClass, .giant)
        XCTAssertEqual(giant.factor, 1.25, accuracy: 1e-9)
        XCTAssertEqual(giant.moderateThresholdMps, 1.875, accuracy: 1e-9)

        let seniorLarge = WalkIntensityProfile(pet: pet(weightKg: 32, breed: "金毛", ageText: "8岁"), now: now)
        XCTAssertEqual(seniorLarge.sizeClass, .large)
        XCTAssertEqual(seniorLarge.lifeStage, .senior)
        XCTAssertEqual(seniorLarge.factor, 1.15 * 0.85, accuracy: 1e-9)
    }

    /// 柯基 3 岁 12kg：体型/年龄都不调整，和标准口径一致
    func testAdultMediumIsUnchanged() {
        let profile = WalkIntensityProfile(pet: pet(weightKg: 12, breed: "柯基", ageText: "3岁"), now: now)
        XCTAssertEqual(profile.factor, 1.0, accuracy: 1e-9)
        XCTAssertEqual(profile.moderateThresholdMps, 1.5, accuracy: 1e-9)
    }

    func testCatAndClamp() {
        // 猫 ×0.65、小型 ×0.85；猫的品种不按短鼻犬算
        let cat = WalkIntensityProfile(pet: pet(species: .cat, weightKg: 5, breed: "加菲", ageText: "1岁"), now: now)
        XCTAssertFalse(cat.isBrachycephalic)
        XCTAssertEqual(cat.factor, 0.65 * 0.85, accuracy: 1e-9)

        // 4kg 超小型猫 ×0.65 × 0.75 = 0.4875，低于下限收到 0.55
        let tinyCat = WalkIntensityProfile(pet: pet(species: .cat, weightKg: 4, breed: "加菲", ageText: "1岁"), now: now)
        XCTAssertEqual(tinyCat.factor, WalkIntensityProfile.minimumFactor, accuracy: 1e-9)

        // 超小型 ×0.75、短鼻 ×0.85、幼年 ×0.85 = 0.5419，低于下限收到 0.55
        let tinyBrachyPuppy = WalkIntensityProfile(pet: pet(weightKg: 2, breed: "巴哥", ageText: "3个月"), now: now)
        XCTAssertEqual(tinyBrachyPuppy.lifeStage, .puppy)
        XCTAssertEqual(tinyBrachyPuppy.factor, WalkIntensityProfile.minimumFactor, accuracy: 1e-9)
    }

    // MARK: 直方图折算

    /// 标准口径下和原来的整数格切分一致：1.5 m/s 起算中高强度
    func testHistogramSplitsMatchLegacyBinsForStandardProfile() {
        var histogram = Array(repeating: 0, count: 20)
        histogram[0] = 10   // 0–0.25，不算移动
        histogram[5] = 100  // 1.25–1.5
        histogram[6] = 200  // 1.5–1.75
        histogram[14] = 300 // 3.5–3.75
        let standard = WalkIntensityProfile.standard
        XCTAssertEqual(WalkIntensityProfile.secondsAtOrAbove(1.5, histogram: histogram), 500, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.secondsBetween(0.75, 1.5, histogram: histogram), 100, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.secondsAtOrAbove(3.5, histogram: histogram), 300, accuracy: 1e-9)

        let zones = WalkZoneBreakdown(duration: 1000, histogram: histogram, profile: standard)
        XCTAssertEqual(zones.sniff, 0, accuracy: 1e-9)
        XCTAssertEqual(zones.stroll, 100, accuracy: 1e-9)
        XCTAssertEqual(zones.trot, 200, accuracy: 1e-9)
        XCTAssertEqual(zones.sprint, 300, accuracy: 1e-9)
        XCTAssertEqual(zones.stay, 400, accuracy: 1e-9)
    }

    /// 阈值落在格子中间按线性比例折算：法斗阈值 1.275，1.25–1.5 这格 100 秒里九成算中高强度
    func testPartialBinInterpolation() {
        var histogram = Array(repeating: 0, count: 8)
        histogram[5] = 100
        histogram[6] = 200
        let brachy = brachyAdultMedium
        XCTAssertEqual(brachy.moderateThresholdMps, 1.275, accuracy: 1e-9)
        XCTAssertEqual(WalkIntensityProfile.secondsAtOrAbove(brachy.moderateThresholdMps, histogram: histogram), 290, accuracy: 1e-6)

        let session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-01-01",
            endedAt: now.addingTimeInterval(600),
            distanceM: 500,
            speedHistogram: histogram,
            source: .appleWatch
        )
        XCTAssertEqual(session.moderatePlusSeconds, 200, accuracy: 1e-6)
        XCTAssertEqual(session.moderatePlusSeconds(profile: brachy), 290, accuracy: 1e-6)

        let zones = WalkZoneBreakdown(duration: 600, histogram: histogram, profile: brachy)
        XCTAssertEqual(zones.stroll, 10, accuracy: 1e-6)
        XCTAssertEqual(zones.trot, 290, accuracy: 1e-6)
        XCTAssertEqual(zones.sprint, 0, accuracy: 1e-6)
        XCTAssertEqual(zones.stay, 300, accuracy: 1e-6)
    }

    func testSpeedZoneUsesProfile() {
        let brachy = brachyAdultMedium
        XCTAssertEqual(WalkSpeedZone(speedMps: 1.3), .stroll)
        XCTAssertEqual(WalkSpeedZone(speedMps: 1.3, profile: brachy), .trot)
        XCTAssertEqual(WalkSpeedZone(speedMps: 3.0), .trot)
        XCTAssertEqual(WalkSpeedZone(speedMps: 3.0, profile: brachy), .sprint)
        XCTAssertEqual(WalkSpeedZone(speedMps: 0.2, profile: brachy), .stay)
    }

    func testDailyStatUsesPetProfile() {
        var histogram = Array(repeating: 0, count: 8)
        histogram[5] = 100
        histogram[6] = 200
        let session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-01-01",
            endedAt: now.addingTimeInterval(600),
            distanceM: 500,
            speedHistogram: histogram,
            speedByMinute: [1.2, 1.2],
            source: .appleWatch
        )
        let standard = WalkActivityAnalyzer.dailyStat(dayKey: "2026-01-01", sessions: [session], hasMark: false, now: now)
        XCTAssertEqual(standard.moderatePlusSeconds!, 200, accuracy: 1e-6)
        let adjusted = WalkActivityAnalyzer.dailyStat(
            dayKey: "2026-01-01",
            sessions: [session],
            hasMark: false,
            now: now,
            profile: brachyAdultMedium
        )
        XCTAssertEqual(adjusted.moderatePlusSeconds!, 290, accuracy: 1e-6)
    }

    /// 无路线的手表导入：没有直方图，退回分段配速整段判定；段平均速度过阈值整段算，慢段不算。
    /// 用 12-18 真实记录的数字：前 3 段过标准阈值 1.5 m/s，末段 1.33 m/s 不过
    func testPaceSplitFallbackForNoRouteImport() {
        let splits = [
            WalkPaceSplit(distanceM: 1000, durationSeconds: 589),  // 9'49" → 1.70 m/s
            WalkPaceSplit(distanceM: 1000, durationSeconds: 384),  // 6'24" → 2.60 m/s
            WalkPaceSplit(distanceM: 1000, durationSeconds: 373),  // 6'13" → 2.68 m/s
            WalkPaceSplit(distanceM: 196, durationSeconds: 147),   // 12'31" → 1.33 m/s
        ]
        let session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-12-18",
            endedAt: now.addingTimeInterval(1588),
            distanceM: 3196,
            source: .appleWatch,
            paceSplits: splits
        )
        XCTAssertEqual(session.moderatePlusSeconds, 1346, accuracy: 1e-9)
        // 法斗阈值 1.275：末段也过，四段全算
        XCTAssertEqual(session.moderatePlusSeconds(profile: brachyAdultMedium), 1493, accuracy: 1e-9)

        // 坏段（距离 0）跳过，不影响合计
        let withBad = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-12-18",
            endedAt: now.addingTimeInterval(600),
            distanceM: 1000,
            source: .appleWatch,
            paceSplits: splits + [WalkPaceSplit(distanceM: 0, durationSeconds: 60)]
        )
        XCTAssertEqual(withBad.moderatePlusSeconds, 1346, accuracy: 1e-9)
    }

    /// 有直方图时照旧走直方图，分段配速不参与，不叠加
    func testHistogramBeatsPaceSplits() {
        var histogram = Array(repeating: 0, count: 8)
        histogram[5] = 100
        histogram[6] = 200
        let session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-01-01",
            endedAt: now.addingTimeInterval(600),
            distanceM: 500,
            speedHistogram: histogram,
            source: .appleWatch,
            paceSplits: [WalkPaceSplit(distanceM: 500, durationSeconds: 600)]
        )
        XCTAssertEqual(session.moderatePlusSeconds, 200, accuracy: 1e-6)
        XCTAssertEqual(session.moderatePlusSeconds(profile: brachyAdultMedium), 290, accuracy: 1e-6)
    }

    /// 日统计口径不变：无路线记录的分段推算只进展示层，日中高强度仍按 hasSpeedData 排除
    func testDailyStatStillIgnoresNoRouteSession() {
        let session = WalkSession(
            petID: UUID(),
            startedAt: now,
            dayKey: "2026-01-01",
            endedAt: now.addingTimeInterval(1588),
            distanceM: 3196,
            source: .appleWatch,
            paceSplits: [WalkPaceSplit(distanceM: 1000, durationSeconds: 384)]
        )
        let stat = WalkActivityAnalyzer.dailyStat(dayKey: "2026-01-01", sessions: [session], hasMark: false, now: now)
        XCTAssertNil(stat.moderatePlusSeconds)
    }
}
