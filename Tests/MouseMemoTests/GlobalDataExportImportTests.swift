import XCTest
@testable import MouseMemo

/// 全量导出的 CSV / Markdown / manifest 拼装，以及导入解析器对 zip 的拆包规则
final class GlobalDataExportImportTests: XCTestCase {

    private let epoch = Date(timeIntervalSince1970: 1_781_078_400) // 2026-06-10 08:00:00 +0000

    private func csvText(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }

    private func makePet(id: UUID = UUID(), name: String = "测试猫") -> PetProfile {
        PetProfile(id: id, name: name, species: .cat, weightKg: 4.2)
    }

    // MARK: - CSV 基础

    func testCSVEscape() {
        XCTAssertEqual(GlobalCSV.escape("普通文本"), "普通文本")
        XCTAssertEqual(GlobalCSV.escape("含,逗号"), "\"含,逗号\"")
        XCTAssertEqual(GlobalCSV.escape("含\"引号\""), "\"含\"\"引号\"\"\"")
        XCTAssertEqual(GlobalCSV.escape("第一行\n第二行"), "\"第一行\n第二行\"")
        XCTAssertEqual(GlobalCSV.escape("回车\r"), "\"回车\r\"")
    }

    func testCSVSheetAddsBOMAndCRLF() {
        let data = GlobalCSV.sheet([["a", "b,c"], ["d\"e", "f"]])
        let bytes = [UInt8](data.prefix(3))
        XCTAssertEqual(bytes, [0xEF, 0xBB, 0xBF])
        XCTAssertEqual(csvText(data), "\u{FEFF}a,\"b,c\"\r\n\"d\"\"e\",f\r\n")
    }

    func testSafeFileName() {
        XCTAssertEqual(GlobalCSV.safeFileName("  ", fallback: "fallback"), "fallback")
        XCTAssertEqual(GlobalCSV.safeFileName("a/b:c*d?e\"f<g>h|i", fallback: "fb"), "a_b_c_d_e_f_g_h_i")
        XCTAssertEqual(GlobalCSV.safeFileName("标题\r\n\t尾", fallback: "fb"), "标题___尾")
        // 超过 40 字截断，不超长
        let long = String(repeating: "长", count: 60)
        XCTAssertEqual(GlobalCSV.safeFileName(long, fallback: "fb").count, 40)
        // 非法字符替换后仍有内容，不回退
        XCTAssertEqual(GlobalCSV.safeFileName("/", fallback: "fb"), "_")
    }

    // MARK: - 各模块 CSV

    func testFeedingLogsCSV() {
        let petID = UUID()
        let pet = makePet(id: petID)
        let foodID = UUID()
        let early = FeedingLogEntry(
            id: UUID(), petID: petID, dayKey: "2026-06-10", mealSlot: .breakfast,
            foodID: foodID, foodName: "测试罐头", mode: .single, category: .wet,
            kcalPer100g: 100, proteinPct: 9, fatPct: 3, carbPct: 0,
            grams: 80, note: "吃完, 很好", createdAt: epoch, isOneTime: true
        )
        let late = FeedingLogEntry(
            id: UUID(), petID: UUID(), dayKey: "2026-06-10", mealSlot: .snack,
            foodID: foodID, foodName: "测试干粮", mode: .ratio, category: .dry,
            kcalPer100g: 380, proteinPct: 38, fatPct: 18, carbPct: 40,
            grams: 50, note: "", createdAt: epoch.addingTimeInterval(600)
        )
        // 故意乱序传入，输出按记录时间升序
        let text = csvText(GlobalCSV.feedingLogs(pets: [pet], logs: [late, early]))

        XCTAssertTrue(text.hasPrefix("\u{FEFF}宠物,日期,餐次,食物,类别,克数(g),热量(kcal),蛋白质(g),脂肪(g),碳水(g),备注,记录时间,一次性\r\n"))
        XCTAssertTrue(text.contains("测试猫,2026-06-10,早餐,测试罐头,罐头/湿粮,80.0,80.0,7.20,2.40,0.00,\"吃完, 很好\","))
        // 未知宠物回退名称；一次性为「否」
        XCTAssertTrue(text.contains("未命名宠物,2026-06-10,加餐,测试干粮,干粮/烘焙,50.0,190.0,19.00,9.00,20.00,,"))
        XCTAssertTrue(text.hasSuffix(",否\r\n"))
        XCTAssertTrue(text.contains(",是\r\n"))
        XCTAssertLessThan(text.range(of: "测试罐头")!.lowerBound, text.range(of: "测试干粮")!.lowerBound)
    }

    func testWalkLogsCSV() {
        let petID = UUID()
        let pet = makePet(id: petID)
        let session = WalkSession(
            petID: petID,
            startedAt: epoch,
            dayKey: "2026-06-10",
            endedAt: epoch.addingTimeInterval(395),
            distanceM: 429,
            movingSeconds: 300,
            stopSeconds: 95,
            stopCount: 3,
            speedHistogram: [],
            source: .tracked,
            flags: [.suspectedVehicle, .poorAccuracy],
            note: "绕小区"
        )
        let text = csvText(GlobalCSV.walkLogs(pets: [pet], logs: [session]))

        XCTAssertTrue(text.hasPrefix("\u{FEFF}宠物,开始时间,结束时间,时长(分钟),距离(km),来源,移动(分钟),停留(分钟),中高强度(分钟),标记,备注\r\n"))
        // 395 秒 → 7 分钟，429 米 → 0.43 km；标准口径下无速度直方图 → 中高强度 0 分钟
        XCTAssertTrue(text.contains("测试猫,"))
        XCTAssertTrue(text.contains(",7,0.43,手机,5,2,0,含乘车路段、信号差,绕小区\r\n"))
        // 未结束的会话结束时间为空
        let open = WalkSession(petID: petID, startedAt: epoch, dayKey: "2026-06-10", distanceM: 0, source: .manual)
        let openText = csvText(GlobalCSV.walkLogs(pets: [pet], logs: [open]))
        let openRow = openText.components(separatedBy: "\r\n")[1]
        let fields = openRow.components(separatedBy: ",")
        XCTAssertEqual(fields[2], "")
    }

    func testWeightLogsCSV() {
        let petID = UUID()
        let pet = makePet(id: petID)
        let entry = PetWeightEntry(
            petID: petID, measuredAt: epoch, weightKg: 4.18,
            condition: .fasted, isManualCondition: true, note: "晨起"
        )
        let auto = PetWeightEntry(
            petID: petID, measuredAt: epoch.addingTimeInterval(-86_400), weightKg: 4.3,
            condition: .postMeal, isManualCondition: false
        )
        let text = csvText(GlobalCSV.weightLogs(pets: [pet], logs: [entry, auto]))

        XCTAssertTrue(text.hasPrefix("\u{FEFF}宠物,称重时间,体重(kg),称重条件,条件来源,备注\r\n"))
        // 按称重时间升序：先 auto（餐后）后 entry（空腹）
        XCTAssertTrue(text.contains(",4.30,餐后,按进食记录推断,\r\n"))
        XCTAssertTrue(text.contains(",4.18,空腹,手动指定,晨起\r\n"))
        XCTAssertLessThan(text.range(of: "4.30")!.lowerBound, text.range(of: "4.18")!.lowerBound)
    }

    func testMedicalVisitsAndLabItemsCSV() {
        let petID = UUID()
        let pet = makePet(id: petID)
        let visit = MedicalVisit(
            petID: petID,
            visitDate: epoch,
            eventType: .visit,
            title: "复查",
            hospitalName: "测试宠物医院",
            doctorName: "王医生",
            symptoms: "呕吐",
            diagnosis: "轻度胃炎",
            treatmentPlan: "清淡饮食",
            medications: [
                MedicationEntry(name: "速诺", dosage: "1片", frequency: "每日2次"),
                MedicationEntry(name: "益生菌"),
            ],
            followUpDate: epoch.addingTimeInterval(7 * 86_400),
            followUpNote: "复查 cCRP",
            note: "备注"
        )
        let visitsText = csvText(GlobalCSV.medicalVisits(pets: [pet], visits: [visit]))
        XCTAssertTrue(visitsText.hasPrefix("\u{FEFF}宠物,就诊日期,类型,标题,医院,医生,症状,诊断,治疗方案,用药,复诊日期,复诊备注,备注\r\n"))
        XCTAssertTrue(visitsText.contains(",门诊就诊,复查,测试宠物医院,王医生,呕吐,轻度胃炎,清淡饮食,速诺 1片 每日2次；益生菌,"))

        let report = MedicalReport(
            petID: petID,
            category: .biochemistry,
            title: "生化报告",
            reportDate: epoch,
            labItems: [
                LabIndicatorItem(code: "ALT", name: "谷丙转氨酶", valueText: "120", unit: "U/L", referenceText: "10-100"),
                LabIndicatorItem(code: "WBC", name: "白细胞数目", valueText: "8.5", unit: "10^9/L", referenceText: "6-17"),
            ]
        )
        let labsText = csvText(GlobalCSV.labItems(pets: [pet], reports: [report]))
        XCTAssertTrue(labsText.hasPrefix("\u{FEFF}宠物,报告日期,报告标题,项目,缩写,结果,数值,单位,参考范围,异常标记,结论\r\n"))
        XCTAssertTrue(labsText.contains(",生化报告,谷丙转氨酶,ALT,120,120,U/L,10-100,↑ 偏高,\r\n"))
        XCTAssertTrue(labsText.contains(",生化报告,白细胞数目,WBC,8.5,8.5,10^9/L,6-17,正常,\r\n"))
    }

    // MARK: - 语音 Markdown 与说明文件

    func testVoiceMemoMarkdown() {
        let speaker = VoiceSpeakerProfile(name: "说话人 A", colorHex: "#7C3AED")
        let memo = VoiceMemoRecord(
            title: "周会",
            createdAt: epoch,
            duration: 125,
            speakers: [speaker],
            utterances: [
                VoiceUtterance(speakerID: speaker.id, startTime: 5, endTime: 9, text: "先确认预算"),
            ],
            fullTranscript: "先确认预算。",
            keyPoints: [
                VoiceSummaryPoint(category: .decision, text: "预算按 15 万控制", speakerID: speaker.id, speakerName: "说话人 A", timestamp: 12),
            ],
            actionItems: [
                VoiceActionItem(title: "发排期表", ownerHint: "我", dueHint: "周三", timestamp: 65, isDone: false),
                VoiceActionItem(title: "整理纪要", isDone: true),
            ],
            keywords: ["预算", "排期"]
        )
        let markdown = GlobalCSV.voiceMemoMarkdown(memo)

        XCTAssertTrue(markdown.hasPrefix("# 周会\n"))
        XCTAssertTrue(markdown.contains("- 时长：2:05"))
        XCTAssertTrue(markdown.contains("- 来源：App 录制"))
        XCTAssertTrue(markdown.contains("- 关键词：预算、排期"))
        XCTAssertTrue(markdown.contains("- 说话人：说话人 A"))
        XCTAssertTrue(markdown.contains("## 要点\n- 预算按 15 万控制"))
        XCTAssertTrue(markdown.contains("- [ ] 发排期表（负责人：我 · 时间：周三）"))
        XCTAssertTrue(markdown.contains("- [x] 整理纪要"))
        XCTAssertTrue(markdown.contains("## 转写全文"))
        XCTAssertTrue(markdown.contains("**说话人 A** [0:05] 先确认预算"))

        // 没有转写片段也没有全文时给出占位说明
        let empty = VoiceMemoRecord(title: "空备忘", duration: 5)
        XCTAssertTrue(GlobalCSV.voiceMemoMarkdown(empty).contains("（暂无转写内容）"))
    }

    func testReadmeListsModules() {
        let modules = [
            GlobalExportModuleInfo(
                id: "feeding", title: "宠物进食", itemCount: 2, unit: "条记录",
                directory: "01-宠物进食", files: ["宠物进食备份.json（可回导，含遛狗记录和路线）", "喂食明细.csv"],
                note: "1 只宠物 · 3 个进食项目"
            ),
            GlobalExportModuleInfo(
                id: "medical", title: "宠物病史", itemCount: 0, unit: "条就诊",
                directory: "02-宠物病史", files: [], note: nil
            ),
        ]
        let readme = GlobalCSV.readme(modules: modules, exportedAt: epoch)

        XCTAssertTrue(readme.hasPrefix("# 随手备忘 · 全量数据导出\n"))
        XCTAssertTrue(readme.contains("### 01-宠物进食"))
        XCTAssertTrue(readme.contains("- 数量：2 条记录"))
        XCTAssertTrue(readme.contains("- 说明：1 只宠物 · 3 个进食项目"))
        XCTAssertTrue(readme.contains("- 文件：喂食明细.csv"))
        // 没有说明和文件的模块只输出标题与数量
        XCTAssertTrue(readme.contains("### 02-宠物病史\n- 数量：0 条就诊\n"))
        XCTAssertFalse(readme.contains("### 02-宠物病史\n- 数量：0 条就诊\n- 说明"))
        XCTAssertTrue(readme.contains("## 回导提示"))
    }

    func testEncodeJSONIsISO8601AndSortedKeys() throws {
        let manifest = GlobalExportManifest(
            formatVersion: GlobalDataExporter.formatVersion,
            appName: "MouseMemo 随手备忘",
            appVersion: "1.8.0",
            buildNumber: "84",
            deviceModel: "iPhone",
            systemVersion: "18.0",
            exportedAt: epoch,
            modules: [
                GlobalExportModuleInfo(
                    id: "feeding", title: "宠物进食", itemCount: 1, unit: "条记录",
                    directory: "01-宠物进食", files: ["a.json"], note: nil
                ),
            ]
        )
        let data = try GlobalDataExporter.encodeJSON(manifest)
        let text = csvText(data)

        XCTAssertTrue(text.contains("\"exportedAt\" : \"2026-06-10T08:00:00Z\""))
        XCTAssertTrue(text.contains("\"formatVersion\" : 3"))
        // sortedKeys：appName 在 formatVersion 之前，appVersion 在 buildNumber 之前
        XCTAssertLessThan(text.range(of: "\"appName\"")!.lowerBound, text.range(of: "\"formatVersion\"")!.lowerBound)
        XCTAssertLessThan(text.range(of: "\"appVersion\"")!.lowerBound, text.range(of: "\"buildNumber\"")!.lowerBound)
        // 回读可还原
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(GlobalExportManifest.self, from: data)
        XCTAssertEqual(decoded.exportedAt, epoch)
        XCTAssertEqual(decoded.modules.count, 1)
    }

    // MARK: - 导入解析器

    private func makeArchive(_ build: (PetMedicalZipArchive.Writer) throws -> Void) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlobalImportTest-\(UUID().uuidString).zip")
        let writer = try PetMedicalZipArchive.Writer(outputURL: url)
        try build(writer)
        try writer.finalize()
        return url
    }

    private func makeManifest() -> GlobalExportManifest {
        GlobalExportManifest(
            formatVersion: GlobalDataExporter.formatVersion,
            appName: "MouseMemo 随手备忘",
            appVersion: "1.8.0",
            buildNumber: "84",
            deviceModel: "iPhone",
            systemVersion: "18.0",
            exportedAt: epoch,
            modules: [
                GlobalExportModuleInfo(id: "feeding", title: "宠物进食", itemCount: 1, unit: "条记录", directory: "01-宠物进食", files: [], note: nil),
                GlobalExportModuleInfo(id: "medical", title: "宠物病史", itemCount: 1, unit: "条就诊", directory: "02-宠物病史", files: [], note: nil),
                GlobalExportModuleInfo(id: "voice", title: "语音备忘", itemCount: 1, unit: "条备忘", directory: "03-语音备忘", files: [], note: nil),
            ]
        )
    }

    func testImportParserUnpacksModulesAttachmentsAndAudio() throws {
        let manifestData = try GlobalDataExporter.encodeJSON(makeManifest())
        let feedingData = Data("{\"pets\":[]}".utf8)
        let medicalData = Data("{\"visits\":[]}".utf8)
        let voiceData = Data("{\"memos\":[]}".utf8)
        let ownerID = UUID().uuidString
        let memoID = UUID().uuidString
        let attachmentData = Data("fake-jpeg".utf8)
        let audioData = Data("fake-m4a".utf8)

        let archiveURL = try makeArchive { writer in
            try writer.addData(manifestData, archivePath: "manifest.json", compress: true)
            try writer.addData(feedingData, archivePath: "01-宠物进食/宠物进食备份.json", compress: true)
            try writer.addData(medicalData, archivePath: "02-宠物病史/宠物病史备份.json", compress: true)
            try writer.addData(voiceData, archivePath: "03-语音备忘/语音备忘索引.json", compress: true)
            try writer.addData(attachmentData, archivePath: "02-宠物病史/attachments/\(ownerID)/symptom.jpg", compress: false)
            try writer.addData(audioData, archivePath: "03-语音备忘/音频/\(memoID)/raw.m4a", compress: false)
            // 系统垃圾文件应被忽略
            try writer.addData(Data("junk".utf8), archivePath: ".DS_Store", compress: true)
            try writer.addData(Data("junk".utf8), archivePath: "__MACOSX/01-宠物进食/._宠物进食备份.json", compress: true)
        }
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let candidate = try GlobalImportParser.parse(from: archiveURL)
        defer { candidate.cleanup() }

        XCTAssertEqual(candidate.manifest?.formatVersion, GlobalDataExporter.formatVersion)
        XCTAssertEqual(candidate.moduleNames, ["宠物进食", "宠物病史", "语音备忘"])
        XCTAssertEqual(candidate.feedingData, feedingData)
        XCTAssertEqual(candidate.medicalData, medicalData)
        XCTAssertEqual(candidate.voiceData, voiceData)
        XCTAssertEqual(candidate.medicalAttachmentRelativePaths, ["\(ownerID)/symptom.jpg"])
        XCTAssertEqual(candidate.voiceAudioCount, 1)

        // 附件与音频落到暂存目录，文件名保持原名
        let stagedAttachment = candidate.stagingDirectoryURL
            .appendingPathComponent("medical-attachments/\(ownerID)/symptom.jpg")
        XCTAssertEqual(try Data(contentsOf: stagedAttachment), attachmentData)
        let stagedAudio = candidate.stagingDirectoryURL
            .appendingPathComponent("voice-audio/\(memoID)/raw.m4a")
        XCTAssertEqual(try Data(contentsOf: stagedAudio), audioData)

        let staging = candidate.stagingDirectoryURL
        XCTAssertTrue(FileManager.default.fileExists(atPath: staging.path))
        candidate.cleanup()
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testImportParserRejectsArchiveWithoutSupportedData() throws {
        let archiveURL = try makeArchive { writer in
            try writer.addData(Data("hello".utf8), archivePath: "notes.txt", compress: true)
        }
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        XCTAssertThrowsError(try GlobalImportParser.parse(from: archiveURL)) { error in
            guard case GlobalImportError.noSupportedData = error else {
                XCTFail("期望 noSupportedData，实际 \(error)")
                return
            }
        }
    }

    func testImportParserRejectsInvalidArchive() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlobalImportTest-broken-\(UUID().uuidString).zip")
        try Data("not a zip".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try GlobalImportParser.parse(from: url)) { error in
            guard case GlobalImportError.invalidArchive = error else {
                XCTFail("期望 invalidArchive，实际 \(error)")
                return
            }
        }
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlobalImportTest-missing-\(UUID().uuidString).zip")
        XCTAssertThrowsError(try GlobalImportParser.parse(from: missing)) { error in
            guard case GlobalImportError.invalidArchive = error else {
                XCTFail("期望 invalidArchive，实际 \(error)")
                return
            }
        }
    }
}
