import XCTest
@testable import MouseMemo

/// 病史模块的纯解析逻辑：检验数值/参考范围/异常判定、指标名清洗与代号归一、检查所见拆分
final class MedicalParsingTests: XCTestCase {

    // MARK: - 检验数值解析

    func testParseNumericValue() {
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("120"), 120)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue(" 12,5 "), 12.5)
        // 前置比较符/箭头与尾部高低标志
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("<10"), 10)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue(">150"), 150)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("≤0.5"), 0.5)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("↑4.552"), 4.552)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("4.552↑"), 4.552)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("12.5 H"), 12.5)
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("1.2*"), 1.2)
        // 负号兼容全角/数学减号
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("−3.5"), -3.5)
        // 区间写法只取第一个数
        XCTAssertEqual(LabIndicatorItem.parseNumericValue("3.5-5.0"), 3.5)
        // 纯符号与定性文字返回 nil
        XCTAssertNil(LabIndicatorItem.parseNumericValue("+"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue("-"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue("±"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue("↑"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue("阴性"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue("abc"))
        XCTAssertNil(LabIndicatorItem.parseNumericValue(""))
    }

    func testParseReferenceRange() {
        let dash = LabIndicatorItem.parseReferenceRange("10-100")
        XCTAssertEqual(dash.min, 10)
        XCTAssertEqual(dash.max, 100)

        let tilde = LabIndicatorItem.parseReferenceRange("3.5~5.5")
        XCTAssertEqual(tilde.min, 3.5)
        XCTAssertEqual(tilde.max, 5.5)

        // 全角波浪线、破折号、连接号都按区间分隔符处理
        let fullWidth = LabIndicatorItem.parseReferenceRange("3.5～5.5")
        XCTAssertEqual(fullWidth.min, 3.5)
        XCTAssertEqual(fullWidth.max, 5.5)

        let emDash = LabIndicatorItem.parseReferenceRange("1.0—3.0")
        XCTAssertEqual(emDash.min, 1.0)
        XCTAssertEqual(emDash.max, 3.0)

        let enDash = LabIndicatorItem.parseReferenceRange("2.0–4.0")
        XCTAssertEqual(enDash.min, 2.0)
        XCTAssertEqual(enDash.max, 4.0)

        // 上界写法：补 0 作为下界
        let lt = LabIndicatorItem.parseReferenceRange("＜5")
        XCTAssertEqual(lt.min, 0)
        XCTAssertEqual(lt.max, 5)

        let le = LabIndicatorItem.parseReferenceRange("≤10")
        XCTAssertEqual(le.min, 0)
        XCTAssertEqual(le.max, 10)

        // 下界写法：只给下限
        let ge = LabIndicatorItem.parseReferenceRange("≥3")
        XCTAssertEqual(ge.min, 3)
        XCTAssertNil(ge.max)

        let gt = LabIndicatorItem.parseReferenceRange(">2.5")
        XCTAssertEqual(gt.min, 2.5)
        XCTAssertNil(gt.max)

        // 定性、空串、倒置区间都解析不出范围
        let qualitative = LabIndicatorItem.parseReferenceRange("阴性")
        XCTAssertNil(qualitative.min)
        XCTAssertNil(qualitative.max)

        let empty = LabIndicatorItem.parseReferenceRange("")
        XCTAssertNil(empty.min)
        XCTAssertNil(empty.max)

        let reversed = LabIndicatorItem.parseReferenceRange("100-10")
        XCTAssertNil(reversed.min)
        XCTAssertNil(reversed.max)
    }

    func testEvaluateFlag() {
        // 数值与区间比较优先
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: 120, valueText: "120", refMin: 10, refMax: 100, hintText: ""), .high)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: 5, valueText: "5", refMin: 10, refMax: 100, hintText: ""), .low)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: 8.5, valueText: "8.5", refMin: 6, refMax: 17, hintText: ""), .normal)
        // 正好在边界上算正常
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: 10, valueText: "10", refMin: nil, refMax: 10, hintText: ""), .normal)
        // 边界上但结论提示偏高时按偏高
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: 10, valueText: "10", refMin: nil, refMax: 10, hintText: "偏高"), .high)

        // 没有数值时看显式标志与结论文字
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "阳性", refMin: nil, refMax: nil, hintText: ""), .abnormal)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "阴性", refMin: nil, refMax: nil, hintText: ""), .normal)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "12", refMin: nil, refMax: nil, hintText: "H"), .high)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "12", refMin: nil, refMax: nil, hintText: "L"), .low)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "5", refMin: nil, refMax: nil, hintText: "+"), .high)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "5", refMin: nil, refMax: nil, hintText: "-"), .low)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "4.5", refMin: nil, refMax: nil, hintText: "偏低"), .low)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "轻度异常", refMin: nil, refMax: nil, hintText: ""), .abnormal)

        // 没数值也没线索 → 待核对
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "", refMin: nil, refMax: nil, hintText: ""), .needsReview)
        XCTAssertEqual(LabIndicatorItem.evaluateFlag(numericValue: nil, valueText: "未查", refMin: nil, refMax: nil, hintText: ""), .needsReview)
    }

    // MARK: - 指标条目初始化与展示

    func testLabIndicatorItemDerivesRangeFlagAndCanonicalCode() {
        let alt = LabIndicatorItem(
            code: "ALT", name: "谷丙转氨酶",
            valueText: "120 ↑", unit: "U/L", referenceText: "10-100"
        )
        XCTAssertEqual(alt.numericValue, 120)
        XCTAssertEqual(alt.refMin, 10)
        XCTAssertEqual(alt.refMax, 100)
        XCTAssertEqual(alt.flag, .high)
        XCTAssertEqual(alt.canonicalCode, "ALT")
        XCTAssertEqual(alt.shortKey, "ALT")

        // 只给名称时按名称归一代号
        let wbc = LabIndicatorItem(name: "白细胞数目", valueText: "8.5", referenceText: "6-17")
        XCTAssertEqual(wbc.canonicalCode, "WBC")
        XCTAssertEqual(wbc.flag, .normal)
        XCTAssertEqual(wbc.shortKey, "WBC")

        // 定性结果
        let crp = LabIndicatorItem(code: "cCRP", name: "犬C反应蛋白", valueText: "阴性")
        XCTAssertNil(crp.numericValue)
        XCTAssertEqual(crp.flag, .normal)

        // 待核对
        let pending = LabIndicatorItem(name: "未知项目", valueText: "")
        XCTAssertEqual(pending.flag, .needsReview)
    }

    func testRangePositionRatio() {
        // 正常范围映射到 0.25...0.75
        let mid = LabIndicatorItem(code: "ALT", name: "谷丙转氨酶", valueText: "55", referenceText: "10-100")
        XCTAssertEqual(mid.rangePositionRatio ?? -1, 0.5, accuracy: 1e-9)

        // 高于上限继续右移，最高夹到 0.96
        let high = LabIndicatorItem(code: "ALT", name: "谷丙转氨酶", valueText: "1000", referenceText: "10-100")
        XCTAssertEqual(high.rangePositionRatio ?? -1, 0.96, accuracy: 1e-9)

        // 只有上限（参考文本为空，显式给 refMax）
        let onlyMax = LabIndicatorItem(code: "X", name: "X", valueText: "5", refMax: 10)
        XCTAssertEqual(onlyMax.rangePositionRatio ?? -1, 0.45, accuracy: 1e-9)

        // 只有下限
        let onlyMin = LabIndicatorItem(code: "X", name: "X", valueText: "5", refMin: 10)
        XCTAssertEqual(onlyMin.rangePositionRatio ?? -1, 0.125, accuracy: 1e-9)

        // 无参考范围与无数值时给 nil
        let noRange = LabIndicatorItem(code: "X", name: "X", valueText: "5")
        XCTAssertNil(noRange.rangePositionRatio)
        let noValue = LabIndicatorItem(code: "X", name: "X", valueText: "阴性", referenceText: "10-100")
        XCTAssertNil(noValue.rangePositionRatio)
    }

    func testRecalculateFlagRespectsManualOverride() {
        var item = LabIndicatorItem(code: "ALT", name: "谷丙转氨酶", valueText: "120", referenceText: "10-100")
        XCTAssertEqual(item.flag, .high)
        item.valueText = "50"
        // 保留人工复核结果时不重算
        item.recalculateFlag(keepingManualReviewOverride: true)
        XCTAssertEqual(item.flag, .high)
        // 正常重算按新值落回正常
        item.recalculateFlag()
        XCTAssertEqual(item.numericValue, 50)
        XCTAssertEqual(item.flag, .normal)
    }

    func testDisplayTitleCleansRepeatedOCRNameAndCode() {
        let repeated = LabIndicatorItem(
            code: "WBC",
            name: "白细胞数 (WBC) 1.白细胞数 (WBC) 8.5",
            valueText: "8.5"
        )
        XCTAssertEqual(repeated.displayTitle, "白细胞数 (WBC)")

        // 尾部误粘数值、首部残留序号、首部重复代号
        XCTAssertEqual(
            LabIndicatorCatalog.sanitizedDisplayTitle(name: "谷丙转氨酶 120", code: "ALT", valueText: "120"),
            "谷丙转氨酶 (ALT)"
        )
        XCTAssertEqual(
            LabIndicatorCatalog.sanitizedDisplayTitle(name: "1.白细胞数", code: "WBC"),
            "白细胞数 (WBC)"
        )
        XCTAssertEqual(
            LabIndicatorCatalog.sanitizedDisplayTitle(name: "Na+ 钠", code: "Na+", canonicalCode: "NA+"),
            "钠 (Na+)"
        )
        // 名称里已带代号时不重复追加
        XCTAssertEqual(
            LabIndicatorCatalog.sanitizedDisplayTitle(name: "ALT 谷丙转氨酶", code: "ALT"),
            "谷丙转氨酶 (ALT)"
        )
        // 没有代号时只返回清洗后的名称
        XCTAssertEqual(
            LabIndicatorCatalog.sanitizedDisplayTitle(name: " 谷丙转氨酶 ", code: ""),
            "谷丙转氨酶"
        )
    }

    func testExtractRepeatedNameAndCode() {
        // 只有一段括号时不算重复拼接
        XCTAssertNil(LabIndicatorCatalog.extractRepeatedNameAndCode(from: "白细胞数 (WBC)"))
        let extracted = LabIndicatorCatalog.extractRepeatedNameAndCode(
            from: "1.白细胞数 (WBC) 2.白细胞数（WBC）"
        )
        XCTAssertEqual(extracted?.name, "白细胞数")
        XCTAssertEqual(extracted?.code, "WBC")
    }

    // MARK: - 指标代号归一

    func testCanonicalCodeFromCodeAndName() {
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "alt", name: ""), "ALT")
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "CRE", name: ""), "CREA")
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "crp", name: ""), "cCRP")
        // 未收录的代号原样保留
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: " X99 ", name: ""), "X99")

        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "谷丙转氨酶"), "ALT")
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "白细胞数目"), "WBC")
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "犬C反应蛋白"), "cCRP")
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "总血红蛋白(估计)"), "tHb(est)")
        // 长关键词优先：「平均红细胞体积」不能被「红细胞」抢先命中
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "平均红细胞体积"), "MCV")
        // 未收录名称原样透传
        XCTAssertEqual(LabIndicatorCatalog.canonicalCode(code: "", name: "未知项目"), "未知项目")
    }

    func testCatalogLookups() {
        XCTAssertTrue(LabIndicatorCatalog.isKnownCanonicalCode("ALT"))
        XCTAssertTrue(LabIndicatorCatalog.isKnownCanonicalCode("ccrp"))
        XCTAssertFalse(LabIndicatorCatalog.isKnownCanonicalCode("UNKNOWN"))
        XCTAssertFalse(LabIndicatorCatalog.isKnownCanonicalCode(""))

        XCTAssertEqual(LabIndicatorCatalog.preferredDisplayCode(forCanonical: "CCRP"), "cCRP")
        XCTAssertEqual(LabIndicatorCatalog.preferredDisplayCode(forCanonical: "ph"), "pH")
        XCTAssertEqual(LabIndicatorCatalog.preferredDisplayCode(forCanonical: "LAC"), "Lac")
        XCTAssertEqual(LabIndicatorCatalog.preferredDisplayCode(forCanonical: "PLT#"), "PLT")
        XCTAssertEqual(LabIndicatorCatalog.preferredDisplayCode(forCanonical: "X99"), "X99")

        XCTAssertEqual(LabIndicatorCatalog.preferredChineseName(forCanonical: "ALT"), "谷丙转氨酶")
        XCTAssertEqual(LabIndicatorCatalog.preferredChineseName(forCanonical: "wbc"), "白细胞数目")
        XCTAssertEqual(LabIndicatorCatalog.preferredChineseName(forCanonical: "CCRP"), "犬C反应蛋白")
        XCTAssertNil(LabIndicatorCatalog.preferredChineseName(forCanonical: "UNKNOWN"))
    }

    // MARK: - 检查所见（影像/描述型报告）

    func testInferOrgan() {
        XCTAssertEqual(ReportFindingItem.inferOrgan(from: "肝脏回声增强，胆囊壁增厚"), "肝脏")
        XCTAssertEqual(ReportFindingItem.inferOrgan(from: "双侧肾脏形态大小正常"), "双侧肾脏")
        XCTAssertEqual(ReportFindingItem.inferOrgan(from: "膀胱内未见结石"), "膀胱")
        XCTAssertEqual(ReportFindingItem.inferOrgan(from: "未见明显异常"), "")
    }

    func testExtractMeasurements() {
        let values = ReportFindingItem.extractMeasurements(from: "膀胱内见 0.3cm 强回声，左肾 12 mm 积液，约 1.5 mL")
        XCTAssertEqual(values, ["0.3cm", "12mm", "1.5mL"])
        XCTAssertEqual(ReportFindingItem.extractMeasurements(from: "实质回声均匀"), [])
    }

    func testDetectAbnormality() {
        XCTAssertTrue(ReportFindingItem.detectAbnormality(in: "肝脏回声增强"))
        XCTAssertTrue(ReportFindingItem.detectAbnormality(in: "膀胱内见结晶"))
        // 否定短语先剔除，不把「未见明显异常」当异常
        XCTAssertFalse(ReportFindingItem.detectAbnormality(in: "未见明显异常"))
        XCTAssertFalse(ReportFindingItem.detectAbnormality(in: "未见异常"))
        XCTAssertFalse(ReportFindingItem.detectAbnormality(in: "未见真菌、未见细菌"))
        // 剔除否定短语后仍保留真正异常的描述
        XCTAssertTrue(ReportFindingItem.detectAbnormality(in: "未见明显扩张，胆囊壁增厚"))
    }

    func testDeduplicateRepeatedTail() {
        let longTail = "肝脏回声增强胆囊壁增厚回声不均"
        XCTAssertEqual(ReportFindingItem.deduplicateRepeatedTail(in: "\(longTail) \(longTail)"), longTail)
        // 重复尾段不足 8 字不去重
        XCTAssertEqual(ReportFindingItem.deduplicateRepeatedTail(in: "肝脏 回声增强"), "肝脏 回声增强")
        // 没有空格时原样返回（只清理首尾空白）
        XCTAssertEqual(ReportFindingItem.deduplicateRepeatedTail(in: "  肝脏回声增强  "), "肝脏回声增强")
    }

    func testFindingItemDerivesOrganMeasurementsAndAbnormality() {
        let finding = ReportFindingItem(content: "膀胱内见 0.3cm 强回声，壁增厚")
        XCTAssertEqual(finding.organOrRegion, "膀胱")
        XCTAssertEqual(finding.measurements, ["0.3cm"])
        XCTAssertTrue(finding.isAbnormal)

        // 显式传入的字段优先
        let explicit = ReportFindingItem(
            organOrRegion: "胆囊", content: "未见明显异常",
            measurements: ["2mm"], isAbnormal: false
        )
        XCTAssertEqual(explicit.organOrRegion, "胆囊")
        XCTAssertEqual(explicit.measurements, ["2mm"])
        XCTAssertFalse(explicit.isAbnormal)
    }

    func testCleanedForDisplaySplitsInlineNumberedFindings() {
        let findings = [
            ReportFindingItem(content: "肝脏回声均匀。8.小肠积气"),
            ReportFindingItem(content: "膀胱壁光滑"),
        ]
        let cleaned = ReportFindingItem.cleanedForDisplay(findings)
        XCTAssertEqual(cleaned.map(\.content), ["肝脏回声均匀。", "小肠积气", "膀胱壁光滑"])
        XCTAssertEqual(cleaned.map(\.indexNumber), ["", "8", ""])
        XCTAssertEqual(cleaned.map(\.isAbnormal), [false, true, false])
        XCTAssertEqual(cleaned[1].organOrRegion, "小肠")

        // 行尾重复子句在拆分前先去重
        let repeated = "肝脏回声增强胆囊壁增厚回声不均 肝脏回声增强胆囊壁增厚回声不均"
        let deduped = ReportFindingItem.cleanedForDisplay([ReportFindingItem(content: repeated)])
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped[0].content, "肝脏回声增强胆囊壁增厚回声不均")
    }

    // MARK: - 报告汇总

    func testMedicalReportSummaryProperties() {
        let petID = UUID()
        let abnormal = LabIndicatorItem(code: "ALT", name: "谷丙转氨酶", valueText: "120", referenceText: "10-100")
        let normal = LabIndicatorItem(code: "WBC", name: "白细胞数目", valueText: "8.5", referenceText: "6-17")
        let report = MedicalReport(petID: petID, title: "生化", labItems: [abnormal, normal])
        XCTAssertEqual(report.abnormalLabItems.count, 1)
        XCTAssertTrue(report.hasAnyAbnormality)
        XCTAssertEqual(report.summaryBadgeText, "1 项异常 / 2 项")

        let imaging = MedicalReport(
            petID: petID, title: "腹超",
            findings: [ReportFindingItem(content: "膀胱壁增厚")]
        )
        XCTAssertEqual(imaging.abnormalFindingsCount, 1)
        XCTAssertEqual(imaging.summaryBadgeText, "1 项所见")

        let empty = MedicalReport(petID: petID, title: "空报告")
        XCTAssertFalse(empty.hasAnyAbnormality)
        XCTAssertEqual(empty.summaryBadgeText, "已归档")
    }
}
