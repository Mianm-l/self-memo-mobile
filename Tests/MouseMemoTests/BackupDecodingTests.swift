import XCTest
@testable import MouseMemo

/// 三类备份文件的解码：当前导出格式、缺可选字段的旧格式都要能读。
/// 样例是冻结在用例里的虚构数据，字段名一旦改动这里会立刻失败
final class BackupDecodingTests: XCTestCase {

    private static let petID = "10000000-0000-4000-8000-000000000001"
    private static let visitID = "10000000-0000-4000-8000-000000000005"

    private var isoDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: 宠物进食

    /// 当前版本导出的宠物进食备份：ISO8601 时间，带称重记录和档案里的可选字段
    private static let feedingCurrent = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-06-10T08:00:00Z",
      "pets": [{
        "id": "10000000-0000-4000-8000-000000000001",
        "name": "测试猫",
        "species": "cat",
        "weightKg": 4.2,
        "merFactor": 1.2,
        "dailyTargetKcal": 245,
        "sex": "neuteredMale",
        "breed": "测试品种",
        "ageText": "3岁",
        "allergies": ["鸡肉"],
        "chronicConditions": [],
        "trackedIndicatorCodes": ["ALT"]
      }],
      "foods": [{
        "id": "10000000-0000-4000-8000-000000000002",
        "name": "测试罐头",
        "suitableFor": "both",
        "category": "wet",
        "mode": "single",
        "formulaType": "modifiedAtwater",
        "isDryMatterBasis": false,
        "proteinPct": 9,
        "fatPct": 3,
        "fiberPct": 1,
        "ashPct": 2,
        "moisturePct": 78,
        "manualKcalPer100g": 100,
        "directKcalPer100g": 100,
        "directCarbPct": 0,
        "servingLabel": "1罐",
        "servingGrams": 80,
        "note": "测试备注"
      }],
      "logs": [{
        "id": "10000000-0000-4000-8000-000000000003",
        "petID": "10000000-0000-4000-8000-000000000001",
        "dayKey": "2026-06-10",
        "mealSlot": "breakfast",
        "foodID": "10000000-0000-4000-8000-000000000002",
        "foodName": "测试罐头",
        "mode": "single",
        "category": "wet",
        "kcalPer100g": 100,
        "proteinPct": 9,
        "fatPct": 3,
        "carbPct": 0,
        "grams": 80,
        "note": "",
        "createdAt": "2026-06-10T08:00:00Z",
        "isOneTime": false
      }],
      "selectedPetID": "10000000-0000-4000-8000-000000000001",
      "weightLogs": [{
        "id": "10000000-0000-4000-8000-000000000004",
        "petID": "10000000-0000-4000-8000-000000000001",
        "measuredAt": "2026-06-10T07:00:00Z",
        "weightKg": 4.18,
        "condition": "fasted",
        "isManualCondition": true,
        "note": ""
      }]
    }
    """

    /// 称重功能和病史档案字段上线之前的备份：没有这些字段，解码时取默认值
    private static let feedingLegacy = """
    {
      "formatVersion": 1,
      "exportedAt": "2025-11-02T01:30:00Z",
      "pets": [{
        "id": "10000000-0000-4000-8000-000000000001",
        "name": "测试猫",
        "species": "cat",
        "weightKg": 4.0,
        "merFactor": 1.2,
        "dailyTargetKcal": 233
      }],
      "foods": [{
        "id": "10000000-0000-4000-8000-000000000002",
        "name": "测试干粮",
        "suitableFor": "cat",
        "category": "dry",
        "mode": "ratio",
        "formulaType": "modifiedAtwater",
        "proteinPct": 38,
        "fatPct": 18,
        "fiberPct": 3,
        "ashPct": 8,
        "moisturePct": 10,
        "manualKcalPer100g": 380,
        "directKcalPer100g": 133,
        "directCarbPct": 0,
        "servingLabel": "",
        "servingGrams": 0,
        "note": ""
      }],
      "logs": [{
        "id": "10000000-0000-4000-8000-000000000003",
        "petID": "10000000-0000-4000-8000-000000000001",
        "dayKey": "2025-11-01",
        "mealSlot": "dinner",
        "foodID": "10000000-0000-4000-8000-000000000002",
        "foodName": "测试干粮",
        "mode": "ratio",
        "category": "dry",
        "kcalPer100g": 366.5,
        "proteinPct": 38,
        "fatPct": 18,
        "carbPct": 23,
        "grams": 40,
        "note": "",
        "createdAt": "2025-11-01T10:00:00Z"
      }]
    }
    """

    /// 更早的版本用系统默认格式写时间（2001-01-01 起的秒数）
    private static let feedingNumericDates = """
    {
      "formatVersion": 1,
      "exportedAt": 800000000,
      "pets": [{
        "id": "10000000-0000-4000-8000-000000000001",
        "name": "测试猫",
        "species": "cat",
        "weightKg": 4.0,
        "merFactor": 1.2,
        "dailyTargetKcal": 233,
        "birthDate": 700000000
      }],
      "foods": [],
      "logs": []
    }
    """

    /// App 自己的存储文件（没有 formatVersion / exportedAt），导入时同样接受
    private static let feedingStorageFile = """
    {
      "pets": [{
        "id": "10000000-0000-4000-8000-000000000001",
        "name": "测试猫",
        "species": "cat",
        "weightKg": 4.0,
        "merFactor": 1.2,
        "dailyTargetKcal": 233
      }],
      "foods": [],
      "logs": [{
        "id": "10000000-0000-4000-8000-000000000003",
        "petID": "10000000-0000-4000-8000-000000000001",
        "dayKey": "2026-06-10",
        "mealSlot": "breakfast",
        "foodID": "10000000-0000-4000-8000-000000000002",
        "foodName": "测试罐头",
        "mode": "single",
        "category": "wet",
        "kcalPer100g": 100,
        "proteinPct": 9,
        "fatPct": 3,
        "carbPct": 0,
        "grams": 80,
        "note": "",
        "createdAt": "2026-06-10T08:00:00Z"
      }],
      "selectedPetID": null
    }
    """

    func testFeedingBackupCurrentFormat() throws {
        let payload = try PetFeedingStore().parseBackup(from: Data(Self.feedingCurrent.utf8))

        XCTAssertEqual(payload.formatVersion, 1)
        XCTAssertEqual(payload.exportedAt, iso("2026-06-10T08:00:00Z"))
        let pet = try XCTUnwrap(payload.pets.first)
        XCTAssertEqual(pet.name, "测试猫")
        XCTAssertEqual(pet.species, .cat)
        XCTAssertEqual(pet.sex, .neuteredMale)
        XCTAssertEqual(pet.allergies, ["鸡肉"])
        XCTAssertEqual(pet.trackedIndicatorCodes, ["ALT"])
        XCTAssertEqual(payload.foods.first?.servingGrams, 80)
        XCTAssertEqual(payload.logs.first?.grams, 80)
        XCTAssertEqual(payload.selectedPetID?.uuidString, Self.petID)
        XCTAssertEqual(payload.weightLogs?.count, 1)
        XCTAssertEqual(payload.weightLogs?.first?.condition, .fasted)
        XCTAssertEqual(payload.weightLogs?.first?.isManualCondition, true)
        XCTAssertEqual(payload.weightLogs?.first?.measuredAt, iso("2026-06-10T07:00:00Z"))
    }

    func testFeedingBackupLegacyFormatDefaultsMissingFields() throws {
        let payload = try PetFeedingStore().parseBackup(from: Data(Self.feedingLegacy.utf8))

        XCTAssertNil(payload.weightLogs)
        let pet = try XCTUnwrap(payload.pets.first)
        XCTAssertEqual(pet.sex, .unknown)
        XCTAssertEqual(pet.breed, "")
        XCTAssertEqual(pet.ageText, "")
        XCTAssertNil(pet.birthDate)
        XCTAssertTrue(pet.allergies.isEmpty)
        XCTAssertTrue(pet.chronicConditions.isEmpty)
        XCTAssertTrue(pet.trackedIndicatorCodes.isEmpty)
        XCTAssertEqual(payload.foods.first?.isDryMatterBasis, false)
        XCTAssertEqual(payload.logs.first?.isOneTime, false)
        XCTAssertNil(payload.selectedPetID)
        // 记录上的热量按记录时快照的密度计算，不随项目库变化
        XCTAssertEqual(payload.logs.first?.kcal ?? 0, 146.6, accuracy: 1e-9)
    }

    func testFeedingBackupWithNumericDates() throws {
        let payload = try PetFeedingStore().parseBackup(from: Data(Self.feedingNumericDates.utf8))

        XCTAssertEqual(payload.exportedAt, Date(timeIntervalSinceReferenceDate: 800000000))
        XCTAssertEqual(payload.pets.first?.birthDate, Date(timeIntervalSinceReferenceDate: 700000000))
        XCTAssertTrue(payload.foods.isEmpty)
        XCTAssertNil(payload.weightLogs)
    }

    func testFeedingStorageFileIsAccepted() throws {
        let payload = try PetFeedingStore().parseBackup(from: Data(Self.feedingStorageFile.utf8))

        XCTAssertEqual(payload.formatVersion, 1)
        XCTAssertEqual(payload.pets.count, 1)
        XCTAssertEqual(payload.logs.count, 1)
        XCTAssertEqual(payload.logs.first?.kcal ?? 0, 80, accuracy: 1e-9)
        XCTAssertNil(payload.selectedPetID)
        XCTAssertNil(payload.weightLogs)
        // 存储文件没有导出时间，取导入当时的时刻
        XCTAssertLessThan(abs(payload.exportedAt.timeIntervalSinceNow), 60)
    }

    func testFeedingBackupRejectsUnrelatedJSON() {
        let store = PetFeedingStore()

        XCTAssertThrowsError(try store.parseBackup(from: Data(#"{"formatVersion": 1}"#.utf8))) { error in
            XCTAssertEqual(error as? PetFeedingBackupError, .invalidFormat)
        }
        XCTAssertThrowsError(try store.parseBackup(from: Data("不是 JSON".utf8)))
    }

    // MARK: 宠物病史

    /// 当前版本导出的宠物病史备份：带随访信息和档案补丁
    private static let medicalCurrent = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-06-10T08:00:00Z",
      "visits": [{
        "id": "10000000-0000-4000-8000-000000000005",
        "petID": "10000000-0000-4000-8000-000000000001",
        "visitDate": "2026-06-09T02:00:00Z",
        "dayKey": "2026-06-09",
        "eventType": "visit",
        "title": "测试就诊",
        "hospitalName": "测试医院",
        "doctorName": "测试医生",
        "symptoms": "打喷嚏",
        "diagnosis": "测试诊断",
        "treatmentPlan": "测试方案",
        "medications": [],
        "followUpDate": "2026-06-16T02:00:00Z",
        "followUpNote": "复诊",
        "attachments": [{
          "id": "10000000-0000-4000-8000-000000000006",
          "fileName": "test-photo.jpg",
          "kind": "image",
          "role": "general",
          "pageCount": 1,
          "caption": "",
          "createdAt": "2026-06-09T02:30:00Z"
        }],
        "note": "",
        "createdAt": "2026-06-09T02:30:00Z",
        "updatedAt": "2026-06-09T02:30:00Z"
      }],
      "reports": [{
        "id": "10000000-0000-4000-8000-000000000007",
        "petID": "10000000-0000-4000-8000-000000000001",
        "visitID": "10000000-0000-4000-8000-000000000005",
        "category": "biochemistry",
        "title": "测试报告",
        "reportNumber": "T-001",
        "hospitalName": "测试医院",
        "doctorName": "",
        "sampleType": "血液",
        "reportDate": "2026-06-09T02:00:00Z",
        "detectedPetName": "",
        "detectedPetInfo": "",
        "labItems": [],
        "findings": [],
        "impressions": [],
        "clinicalHints": [],
        "attachments": [],
        "rawOCRText": "",
        "note": "",
        "createdAt": "2026-06-09T03:00:00Z"
      }],
      "petMedicalProfiles": [{
        "petID": "10000000-0000-4000-8000-000000000001",
        "petName": "测试猫",
        "sex": "female",
        "breed": "测试品种",
        "ageText": "3岁",
        "allergies": ["鸡肉"],
        "chronicConditions": [],
        "trackedIndicatorCodes": ["ALT"]
      }]
    }
    """

    /// 档案补丁上线之前的备份：没有 petMedicalProfiles，就诊也没有可选字段
    private static let medicalLegacy = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-05-01T08:00:00Z",
      "visits": [{
        "id": "10000000-0000-4000-8000-000000000005",
        "petID": "10000000-0000-4000-8000-000000000001",
        "visitDate": "2026-04-30T02:00:00Z",
        "dayKey": "2026-04-30",
        "eventType": "vaccineDeworm",
        "title": "测试疫苗",
        "hospitalName": "",
        "doctorName": "",
        "symptoms": "",
        "diagnosis": "",
        "treatmentPlan": "",
        "medications": [],
        "followUpNote": "",
        "attachments": [],
        "note": "",
        "createdAt": "2026-04-30T02:30:00Z",
        "updatedAt": "2026-04-30T02:30:00Z"
      }],
      "reports": []
    }
    """

    func testMedicalBackupCurrentFormat() throws {
        let payload = try PetMedicalStore.decodeBackupPayload(from: Data(Self.medicalCurrent.utf8))

        XCTAssertEqual(payload.exportedAt, iso("2026-06-10T08:00:00Z"))
        let visit = try XCTUnwrap(payload.visits.first)
        XCTAssertEqual(visit.title, "测试就诊")
        XCTAssertEqual(visit.attachments.count, 1)
        XCTAssertEqual(visit.attachments.first?.kind, .image)
        XCTAssertEqual(visit.followUpDate, iso("2026-06-16T02:00:00Z"))
        XCTAssertEqual(visit.followUpNote, "复诊")
        let report = try XCTUnwrap(payload.reports.first)
        XCTAssertEqual(report.category, .biochemistry)
        XCTAssertEqual(report.visitID?.uuidString, Self.visitID)
        XCTAssertEqual(payload.petMedicalProfiles?.first?.allergies, ["鸡肉"])
        XCTAssertEqual(payload.petMedicalProfiles?.first?.sex, .female)
    }

    func testMedicalBackupLegacyFormatDefaultsMissingFields() throws {
        let payload = try PetMedicalStore.decodeBackupPayload(from: Data(Self.medicalLegacy.utf8))

        XCTAssertNil(payload.petMedicalProfiles)
        let visit = try XCTUnwrap(payload.visits.first)
        XCTAssertEqual(visit.eventType, .vaccineDeworm)
        XCTAssertNil(visit.preventive)
        XCTAssertNil(visit.followUpDate)
        XCTAssertNil(visit.followUpReminderID)
        XCTAssertTrue(visit.attachments.isEmpty)
        XCTAssertTrue(payload.reports.isEmpty)
    }

    func testMedicalBackupRejectsUnrelatedJSON() {
        XCTAssertThrowsError(try PetMedicalStore.decodeBackupPayload(from: Data(#"{"formatVersion": 1}"#.utf8))) { error in
            XCTAssertEqual(error as? PetMedicalBackupError, .invalidFormat)
        }
    }

    // MARK: 语音备忘

    /// 当前版本导出的语音备忘索引（导入时按 ISO8601 解码）
    private static let voiceCurrent = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-06-10T08:00:00Z",
      "memos": [{
        "id": "10000000-0000-4000-8000-000000000008",
        "title": "测试会议",
        "createdAt": "2026-06-10T01:00:00Z",
        "duration": 1850.5,
        "preset": "tabletopFarField",
        "sensitivity": 2,
        "diarizationSensitivity": 3,
        "sourceKind": "imported",
        "rawAudioFileName": "raw.m4a",
        "enhancedAudioFileName": "enhanced.m4a",
        "speakers": [],
        "utterances": [],
        "fullTranscript": "测试转写",
        "keyPoints": [],
        "actionItems": [],
        "keywords": ["测试"],
        "manualBookmarks": [12.5],
        "manualKeySentences": [],
        "processingState": "ready",
        "statusNote": "",
        "noiseFloorDB": -58.5,
        "transcriberEngine": "senseVoice"
      }]
    }
    """

    /// 最早期的索引每条备忘只有 id、标题和时间
    private static let voiceLegacy = """
    {
      "formatVersion": 1,
      "exportedAt": "2026-01-05T08:00:00Z",
      "memos": [{
        "id": "10000000-0000-4000-8000-000000000008",
        "title": "测试备忘",
        "createdAt": "2026-01-05T01:00:00Z"
      }]
    }
    """

    func testVoiceIndexCurrentFormat() throws {
        let payload = try isoDecoder.decode(VoiceExportPayload.self, from: Data(Self.voiceCurrent.utf8))

        XCTAssertEqual(payload.exportedAt, iso("2026-06-10T08:00:00Z"))
        let memo = try XCTUnwrap(payload.memos.first)
        XCTAssertEqual(memo.title, "测试会议")
        XCTAssertEqual(memo.createdAt, iso("2026-06-10T01:00:00Z"))
        XCTAssertEqual(memo.duration, 1850.5, accuracy: 1e-9)
        XCTAssertEqual(memo.preset, .tabletopFarField)
        XCTAssertEqual(memo.sensitivity, .balanced)
        XCTAssertEqual(memo.diarizationSensitivity, .strict)
        XCTAssertEqual(memo.sourceKind, .imported)
        XCTAssertEqual(memo.fullTranscript, "测试转写")
        XCTAssertEqual(memo.keywords, ["测试"])
        XCTAssertEqual(memo.manualBookmarks, [12.5])
        XCTAssertEqual(memo.processingState, .ready)
        XCTAssertEqual(memo.noiseFloorDB ?? 0, -58.5, accuracy: 0.001)
        XCTAssertEqual(memo.transcriberEngine, .senseVoice)
    }

    func testVoiceIndexLegacyFormatDefaultsMissingFields() throws {
        let payload = try isoDecoder.decode(VoiceExportPayload.self, from: Data(Self.voiceLegacy.utf8))

        let memo = try XCTUnwrap(payload.memos.first)
        XCTAssertEqual(memo.title, "测试备忘")
        XCTAssertEqual(memo.duration, 0)
        XCTAssertEqual(memo.preset, .handheldSoftVoice)
        XCTAssertEqual(memo.sensitivity, .strong)
        XCTAssertEqual(memo.diarizationSensitivity, .balanced)
        XCTAssertEqual(memo.sourceKind, .recorded)
        XCTAssertEqual(memo.rawAudioFileName, "raw.m4a")
        XCTAssertEqual(memo.enhancedAudioFileName, "enhanced.m4a")
        XCTAssertTrue(memo.utterances.isEmpty)
        XCTAssertEqual(memo.processingState, .ready)
        XCTAssertNil(memo.noiseFloorDB)
        XCTAssertNil(memo.transcriberEngine)
    }

    // MARK: 全量导出的索引

    func testExportManifestDecodes() throws {
        let json = """
        {
          "formatVersion": 3,
          "appName": "MouseMemo",
          "appVersion": "1.8.0",
          "buildNumber": "75",
          "deviceModel": "测试机型",
          "systemVersion": "26.0",
          "exportedAt": "2026-06-10T08:00:00Z",
          "modules": [{
            "id": "feeding",
            "title": "宠物进食",
            "itemCount": 3,
            "unit": "条",
            "directory": "01-宠物进食",
            "files": ["宠物进食备份.json"],
            "note": null
          }]
        }
        """

        let manifest = try isoDecoder.decode(GlobalExportManifest.self, from: Data(json.utf8))

        // 当前全量导出的格式版本是 3，改版本号时要同步改这里
        XCTAssertEqual(manifest.formatVersion, 3)
        XCTAssertEqual(manifest.buildNumber, "75")
        XCTAssertEqual(manifest.exportedAt, iso("2026-06-10T08:00:00Z"))
        let module = try XCTUnwrap(manifest.modules.first)
        XCTAssertEqual(module.title, "宠物进食")
        XCTAssertEqual(module.itemCount, 3)
        XCTAssertEqual(module.files, ["宠物进食备份.json"])
        XCTAssertNil(module.note)
    }

    // MARK: 夹具

    /// 把写死的时间串转成日期；解析不出来只会是用例本身写错了
    private func iso(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }
}
