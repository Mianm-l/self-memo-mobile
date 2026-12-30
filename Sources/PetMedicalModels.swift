import Foundation
import SwiftUI

/// 病史时间线事件类型
enum MedicalEventType: String, Codable, CaseIterable, Identifiable {
    case visit
    case checkup
    case medication
    case vaccineDeworm
    case symptom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .visit: return "门诊就诊"
        case .checkup: return "化验/检查"
        case .medication: return "用药记录"
        case .vaccineDeworm: return "疫苗/驱虫"
        case .symptom: return "症状观察"
        }
    }

    var systemImage: String {
        switch self {
        case .visit: return "cross.case.fill"
        case .checkup: return "doc.text.magnifyingglass"
        case .medication: return "pills.fill"
        case .vaccineDeworm: return "syringe.fill"
        case .symptom: return "waveform.path.ecg"
        }
    }

    var colorHex: String {
        switch self {
        case .visit: return "#2563A6"
        case .checkup: return "#248299"
        case .medication: return "#3B6D8C"
        case .vaccineDeworm: return "#258A74"
        case .symptom: return "#B88230"
        }
    }

    var color: Color {
        switch self {
        case .visit: return AppTheme.brand
        case .checkup: return AppTheme.terracotta
        case .medication: return AppTheme.medical
        case .vaccineDeworm: return AppTheme.success
        case .symptom: return AppTheme.warning
        }
    }
}

/// 检测报告大类（用于图标、筛选与版式辅助；具体名称以报告表头识别出的 `title` 为准）
enum MedicalReportCategory: String, Codable, CaseIterable, Identifiable {
    case bloodMorphology
    case immunoassay
    case biochemistry
    case ultrasound
    case radiology
    case urinalysis
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bloodMorphology: return "血常规/形态学"
        case .immunoassay: return "免疫/炎症快检"
        case .biochemistry: return "生化/血气"
        case .ultrasound: return "超声影像"
        case .radiology: return "DR/CT影像"
        case .urinalysis: return "尿检/便检"
        case .other: return "其他检测"
        }
    }

    var shortLabel: String {
        switch self {
        case .bloodMorphology: return "血常规"
        case .immunoassay: return "快检"
        case .biochemistry: return "生化"
        case .ultrasound: return "超声"
        case .radiology: return "影像"
        case .urinalysis: return "尿/便检"
        case .other: return "检测"
        }
    }

    var systemImage: String {
        switch self {
        case .bloodMorphology: return "drop.fill"
        case .immunoassay: return "testtube.2"
        case .biochemistry: return "flask.fill"
        case .ultrasound: return "waveform.circle.fill"
        case .radiology: return "lungs.fill"
        case .urinalysis: return "eyedropper.halffull"
        case .other: return "doc.richtext.fill"
        }
    }

    var colorHex: String {
        switch self {
        case .bloodMorphology: return "#C94D59"
        case .immunoassay: return "#B88230"
        case .biochemistry: return "#3B6D8C"
        case .ultrasound: return "#2563A6"
        case .radiology: return "#237E8A"
        case .urinalysis: return "#258A74"
        case .other: return "#6B7B90"
        }
    }

    var color: Color {
        switch self {
        case .bloodMorphology: return AppTheme.danger
        case .immunoassay: return AppTheme.warning
        case .biochemistry: return AppTheme.medical
        case .ultrasound: return AppTheme.brand
        case .radiology: return AppTheme.walkTeal
        case .urinalysis: return AppTheme.success
        case .other: return AppTheme.deviceBadge
        }
    }

    var isImagingCategory: Bool {
        self == .ultrasound || self == .radiology
    }
}

/// 检验指标异常标记
enum IndicatorFlag: String, Codable, CaseIterable, Identifiable {
    case normal
    case high
    case low
    case abnormal
    case needsReview
    case unknown

    var id: String { rawValue }

    var label: String {
        switch self {
        case .normal: return "正常"
        case .high: return "↑ 偏高"
        case .low: return "↓ 偏低"
        case .abnormal: return "异常"
        case .needsReview: return "待核对"
        case .unknown: return "未判定"
        }
    }

    var shortBadge: String {
        switch self {
        case .normal: return "正常"
        case .high: return "↑ 高"
        case .low: return "↓ 低"
        case .abnormal: return "异常"
        case .needsReview: return "待核对"
        case .unknown: return "—"
        }
    }

    var colorHex: String {
        switch self {
        case .normal: return "#258A74"
        case .high: return "#C94D59"
        case .low: return "#2563A6"
        case .abnormal: return "#B88230"
        case .needsReview: return "#B88230"
        case .unknown: return "#6B7B90"
        }
    }

    var color: Color {
        switch self {
        case .normal: return AppTheme.success
        case .high: return AppTheme.danger
        case .low: return AppTheme.brand
        case .abnormal: return AppTheme.warning
        case .needsReview: return AppTheme.warning
        case .unknown: return AppTheme.deviceBadge
        }
    }

    var isAbnormal: Bool {
        self == .high || self == .low || self == .abnormal
    }
}

/// 单项检验指标（支持定量数值 + 定性结果 + 参考范围解析）
struct LabIndicatorItem: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var indexPrefix: String
    var code: String
    var canonicalCode: String
    var name: String
    var sectionName: String
    var valueText: String
    var numericValue: Double?
    var unit: String
    var referenceText: String
    var refMin: Double?
    var refMax: Double?
    var flag: IndicatorFlag
    var conclusion: String

    init(
        id: UUID = UUID(),
        indexPrefix: String = "",
        code: String = "",
        canonicalCode: String? = nil,
        name: String,
        sectionName: String = "",
        valueText: String,
        numericValue: Double? = nil,
        unit: String = "",
        referenceText: String = "",
        refMin: Double? = nil,
        refMax: Double? = nil,
        flag: IndicatorFlag? = nil,
        conclusion: String = ""
    ) {
        self.id = id
        self.indexPrefix = indexPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.code = trimmedCode
        self.name = trimmedName
        self.canonicalCode = canonicalCode ?? LabIndicatorCatalog.canonicalCode(code: trimmedCode, name: trimmedName)
        self.sectionName = sectionName.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanVal = valueText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.valueText = cleanVal
        let parsedNumeric = numericValue ?? Self.parseNumericValue(cleanVal)
        self.numericValue = parsedNumeric
        self.unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanRef = referenceText.trimmingCharacters(in: .whitespacesAndNewlines)
        self.referenceText = cleanRef
        let parsedRange = Self.parseReferenceRange(cleanRef)
        self.refMin = refMin ?? parsedRange.min
        self.refMax = refMax ?? parsedRange.max

        let cleanConclusion = conclusion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.conclusion = cleanConclusion
        self.flag = flag ?? Self.evaluateFlag(
            numericValue: parsedNumeric,
            valueText: cleanVal,
            refMin: self.refMin,
            refMax: self.refMax,
            hintText: cleanConclusion
        )
    }

    var displayTitle: String {
        LabIndicatorCatalog.sanitizedDisplayTitle(
            name: name,
            code: code,
            canonicalCode: canonicalCode,
            valueText: valueText
        )
    }

    var shortKey: String {
        code.isEmpty ? (canonicalCode.isEmpty ? name : canonicalCode) : code
    }

    /// 映射到 [0, 1] 水平区间条用于展示（正常范围落在 0.25...0.75，便于视觉对齐低/正常/高）
    var rangePositionRatio: Double? {
        guard let value = numericValue else { return nil }
        if let low = refMin, let high = refMax {
            if high <= low {
                return value <= low ? 0.5 : 0.85
            }
            let span = high - low
            let normalized = (value - low) / span
            let mapped = 0.25 + normalized * 0.50
            return Swift.min(0.96, Swift.max(0.04, mapped))
        }
        if let high = refMax, high > 0 {
            let ratio = value / high
            let mapped = ratio <= 1.0
                ? 0.20 + ratio * 0.50
                : 0.70 + Swift.min(0.26, (ratio - 1.0) * 0.20)
            return Swift.min(0.96, Swift.max(0.04, mapped))
        }
        if let low = refMin, low >= 0 {
            let denom = Swift.max(1.0, low)
            let ratio = value / denom
            let mapped = ratio >= 1.0
                ? 0.30 + Swift.min(0.45, (ratio - 1.0) * 0.25)
                : 0.25 * Swift.max(0.1, ratio)
            return Swift.min(0.96, Swift.max(0.04, mapped))
        }
        return nil
    }

    mutating func recalculateFlag(keepingManualReviewOverride: Bool = false) {
        if keepingManualReviewOverride && (flag == .high || flag == .low || flag == .abnormal || flag == .normal) {
            return
        }
        numericValue = Self.parseNumericValue(valueText)
        let parsedRange = Self.parseReferenceRange(referenceText)
        refMin = parsedRange.min
        refMax = parsedRange.max
        flag = Self.evaluateFlag(
            numericValue: numericValue,
            valueText: valueText,
            refMin: refMin,
            refMax: refMax,
            hintText: conclusion
        )
    }

    static func parseNumericValue(_ text: String) -> Double? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
        guard !cleaned.isEmpty else { return nil }

        // 跳过纯符号（如 "+" / "-" / "阴性"）
        if cleaned == "+" || cleaned == "-" || cleaned == "±" || cleaned == "↑" || cleaned == "↓" {
            return nil
        }

        // 去掉前置比较符/箭头 (<10, >150, ≤0.5, ↑4.552) 与尾部高低标志 (↑, ↓, 」, H, L, *)
        var stripped = cleaned.replacingOccurrences(of: #"^[<>≤≥=↑↓▲△▼▽]+"#, with: "", options: .regularExpression)
        stripped = stripped.replacingOccurrences(of: #"[↑↓」』\]】∨▼▽▲△HhLl\*]+$"#, with: "", options: .regularExpression)
        if let direct = Double(stripped) {
            return direct
        }
        if let regex = try? NSRegularExpression(pattern: #"^(-?[0-9]+(?:\.[0-9]+)?)"#),
           let match = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
           let r = Range(match.range(at: 1), in: stripped) {
            return Double(stripped[r])
        }
        return nil
    }

    static func parseReferenceRange(_ text: String) -> (min: Double?, max: Double?) {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "～", with: "~")
            .replacingOccurrences(of: "—", with: "~")
            .replacingOccurrences(of: "–", with: "~")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "－", with: "-")
            .replacingOccurrences(of: "＜", with: "<")
            .replacingOccurrences(of: "＞", with: ">")
            .replacingOccurrences(of: "≤", with: "<=")
            .replacingOccurrences(of: "≥", with: ">=")
            .replacingOccurrences(of: ",", with: ".")

        guard !normalized.isEmpty else { return (nil, nil) }

        if let rangeRegex = try? NSRegularExpression(pattern: #"(-?[0-9]+(?:\.[0-9]+)?)\s*(?:~|--|-|·|•|・)\s*(-?[0-9]+(?:\.[0-9]+)?)"#),
           let match = rangeRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
           let r1 = Range(match.range(at: 1), in: normalized),
           let r2 = Range(match.range(at: 2), in: normalized),
           let low = Double(normalized[r1]),
           let high = Double(normalized[r2]),
           high >= low {
            return (low, high)
        }

        if let upperRegex = try? NSRegularExpression(pattern: #"^<=?\s*(-?[0-9]+(?:\.[0-9]+)?)"#),
           let match = upperRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
           let r = Range(match.range(at: 1), in: normalized),
           let high = Double(normalized[r]) {
            return (0, high)
        }

        if let lowerRegex = try? NSRegularExpression(pattern: #"^>=?\s*(-?[0-9]+(?:\.[0-9]+)?)"#),
           let match = lowerRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
           let r = Range(match.range(at: 1), in: normalized),
           let low = Double(normalized[r]) {
            return (low, nil)
        }

        return (nil, nil)
    }

    static func evaluateFlag(
        numericValue: Double?,
        valueText: String,
        refMin: Double?,
        refMax: Double?,
        hintText: String
    ) -> IndicatorFlag {
        let hint = hintText.trimmingCharacters(in: .whitespacesAndNewlines)
        let valTrimmed = valueText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 优先用数值与区间精准比较
        if let val = numericValue {
            if let maxVal = refMax, val > maxVal + 1e-9 {
                return .high
            }
            if let minVal = refMin, val < minVal - 1e-9 {
                return .low
            }
            if refMin != nil || refMax != nil {
                // 特例：如参考 "<10" 且值正好在边界，先看结论词
                if hint.contains("高") || hint.contains("↑") || hint.contains("炎症") || hint.contains("阳性") {
                    return .high
                }
                return .normal
            }
        }

        // 2. 无完整数值区间时参考显式标志与结论文字
        let combined = "\(valTrimmed) \(hint)"
        let upperHint = hint.uppercased()
        if combined.contains("↑") || combined.contains("偏高") || combined.contains("升高") || upperHint == "H" || upperHint == "HH" || hint == "+" {
            return .high
        }
        if combined.contains("↓") || combined.contains("偏低") || combined.contains("降低") || upperHint == "L" || upperHint == "LL" || hint == "-" {
            return .low
        }
        if combined.contains("阳性") || combined.contains("轻度") || combined.contains("中度") || combined.contains("重度") || combined.contains("异常") {
            return .abnormal
        }
        if combined.contains("阴性") || combined.contains("正常") {
            return .normal
        }
        if valTrimmed.isEmpty {
            return .needsReview
        }
        return numericValue == nil ? .needsReview : .unknown
    }
}

/// 影像/描述型检查所见条目（如超声各器官分段描述）
struct ReportFindingItem: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var indexNumber: String
    var organOrRegion: String
    var content: String
    var measurements: [String]
    var isAbnormal: Bool

    init(
        id: UUID = UUID(),
        indexNumber: String = "",
        organOrRegion: String = "",
        content: String,
        measurements: [String]? = nil,
        isAbnormal: Bool? = nil
    ) {
        self.id = id
        self.indexNumber = indexNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        self.content = cleanContent
        let trimmedOrgan = organOrRegion.trimmingCharacters(in: .whitespacesAndNewlines)
        self.organOrRegion = trimmedOrgan.isEmpty ? Self.inferOrgan(from: cleanContent) : trimmedOrgan
        self.measurements = measurements ?? Self.extractMeasurements(from: cleanContent)
        self.isAbnormal = isAbnormal ?? Self.detectAbnormality(in: cleanContent)
    }

    static func inferOrgan(from text: String) -> String {
        let knownOrgans = [
            "肝脏", "胆囊", "胆管", "胆总管", "胰腺", "脾脏", "双侧肾脏", "左肾", "右肾", "肾脏",
            "膀胱", "胃", "十二指肠", "小肠", "结肠", "大肠", "肾上腺", "前列腺", "子宫", "卵巢",
            "心脏", "肺部", "胸腔", "腹腔", "淋巴结", "腹膜", "甲状腺",
            "皮肤", "耳道", "角膜", "眼部", "口腔", "粪便", "尿沉渣"
        ]
        for organ in knownOrgans where text.contains(organ) {
            return organ
        }
        return ""
    }

    static func extractMeasurements(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\d+(?:\.\d+)?\s*(?:cm|mm|ml|mL)"#, options: .caseInsensitive) else {
            return []
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            return String(text[r]).replacingOccurrences(of: " ", with: "")
        }
    }

    static func detectAbnormality(in text: String) -> Bool {
        let positiveHints = [
            "增厚", "稍强", "回声增强", "低回声", "强回声", "不均匀", "扩张", "积气", "积液",
            "结晶", "钙化", "囊性", "小囊", "结石", "肿物", "占位", "肿大", "萎缩", "异物",
            "梗阻", "混浊", "絮状", "渗出", "变性", "受损", "异常",
            "真菌", "马拉色", "细菌", "杆菌", "球菌", "增殖", "增值", "中性粒细胞", "巨噬细胞",
            "炎性", "脓细胞", "寄生虫", "虫卵", "螨"
        ]
        let negativeOverrides = [
            "未见明显异常", "未见明显扩张", "未见明显梗阻", "未见异常", "无明显异常",
            "未见真菌", "未见细菌", "未见马拉色", "未见虫卵", "未见寄生虫", "未见异常细胞"
        ]
        var working = text
        for safe in negativeOverrides {
            working = working.replacingOccurrences(of: safe, with: "")
        }
        return positiveHints.contains { working.contains($0) }
    }

    /// 清理历史 OCR 残留（如行尾重复子句、同段粘连的 `8.小肠...`），仅在发生拆分时重新判定异常状态
    static func cleanedForDisplay(_ findings: [ReportFindingItem]) -> [ReportFindingItem] {
        var result: [ReportFindingItem] = []
        let inlineSplitRegex = try? NSRegularExpression(
            pattern: #"(?<=[\s。；;，,])(\d{1,2})[\.、]\s*(?=[\u4e00-\u9fff])"#
        )

        for finding in findings {
            let dedupedContent = deduplicateRepeatedTail(in: finding.content)
            guard let inlineSplitRegex else {
                var item = finding
                item.content = dedupedContent
                result.append(item)
                continue
            }

            let nsContent = dedupedContent as NSString
            let matches = inlineSplitRegex.matches(
                in: dedupedContent,
                range: NSRange(location: 0, length: nsContent.length)
            )
            if matches.isEmpty {
                var item = finding
                item.content = dedupedContent
                result.append(item)
                continue
            }

            var currentStart = 0
            var currentIndex = finding.indexNumber
            for match in matches {
                let prefixLen = match.range.location - currentStart
                if prefixLen > 0 {
                    let body = nsContent.substring(with: NSRange(location: currentStart, length: prefixLen))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty {
                        result.append(ReportFindingItem(indexNumber: currentIndex, content: body))
                    }
                }
                currentIndex = nsContent.substring(with: match.range(at: 1))
                currentStart = match.range.location + match.range.length
            }
            if currentStart < nsContent.length {
                let tailBody = nsContent.substring(from: currentStart)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !tailBody.isEmpty {
                    result.append(ReportFindingItem(indexNumber: currentIndex, content: tailBody))
                }
            }
        }
        return result
    }

    static func deduplicateRepeatedTail(in text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains(" ") else { return trimmed }

        let spaceIndices = trimmed.indices.filter { trimmed[$0] == " " }
        for idx in spaceIndices {
            let prefix = String(trimmed[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = String(trimmed[trimmed.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let compactSuffix = suffix.replacingOccurrences(of: " ", with: "")
            let compactPrefix = prefix.replacingOccurrences(of: " ", with: "")
            if compactSuffix.count >= 8 && compactPrefix.contains(compactSuffix) {
                return prefix
            }
        }
        return trimmed
    }
}

/// 附件类型
enum AttachmentKind: String, Codable, Equatable {
    case image
    case pdf
}

/// 附件业务用途（缺省或 nil 时按 .general 兼容旧版 JSON）
enum AttachmentRole: String, Codable, Equatable, Hashable {
    case general
    case symptom
    case medicineBox
    case reportScan
}

/// 报告/病历原始文件附件（图片或 PDF 存储在磁盘独立目录，不在 JSON 里内嵌 Base64）
struct MedicalAttachment: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var fileName: String
    var kind: AttachmentKind
    var role: AttachmentRole?
    var pageCount: Int
    var caption: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        fileName: String,
        kind: AttachmentKind,
        role: AttachmentRole? = nil,
        pageCount: Int = 1,
        caption: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.kind = kind
        self.role = role
        self.pageCount = pageCount
        self.caption = caption
        self.createdAt = createdAt
    }

    var effectiveRole: AttachmentRole {
        role ?? .general
    }
}

/// 结构化检测报告
struct MedicalReport: Identifiable, Codable, Equatable {
    var id: UUID
    var petID: UUID
    var visitID: UUID?
    var category: MedicalReportCategory
    var title: String
    var reportNumber: String
    var hospitalName: String
    var doctorName: String
    var sampleType: String
    var reportDate: Date
    var detectedPetName: String
    var detectedPetInfo: String
    var labItems: [LabIndicatorItem]
    var findings: [ReportFindingItem]
    var impressions: [String]
    var clinicalHints: [String]
    var attachments: [MedicalAttachment]
    var rawOCRText: String
    var note: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        petID: UUID,
        visitID: UUID? = nil,
        category: MedicalReportCategory = .other,
        title: String,
        reportNumber: String = "",
        hospitalName: String = "",
        doctorName: String = "",
        sampleType: String = "",
        reportDate: Date = Date(),
        detectedPetName: String = "",
        detectedPetInfo: String = "",
        labItems: [LabIndicatorItem] = [],
        findings: [ReportFindingItem] = [],
        impressions: [String] = [],
        clinicalHints: [String] = [],
        attachments: [MedicalAttachment] = [],
        rawOCRText: String = "",
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.petID = petID
        self.visitID = visitID
        self.category = category
        self.title = title
        self.reportNumber = reportNumber
        self.hospitalName = hospitalName
        self.doctorName = doctorName
        self.sampleType = sampleType
        self.reportDate = reportDate
        self.detectedPetName = detectedPetName
        self.detectedPetInfo = detectedPetInfo
        self.labItems = labItems
        self.findings = findings
        self.impressions = impressions
        self.clinicalHints = clinicalHints
        self.attachments = attachments
        self.rawOCRText = rawOCRText
        self.note = note
        self.createdAt = createdAt
    }

    var abnormalLabItems: [LabIndicatorItem] {
        labItems.filter { $0.flag.isAbnormal }
    }

    var needsReviewItems: [LabIndicatorItem] {
        labItems.filter { $0.flag == .needsReview }
    }

    var abnormalFindingsCount: Int {
        findings.filter(\.isAbnormal).count
    }

    var hasAnyAbnormality: Bool {
        !abnormalLabItems.isEmpty || !impressions.isEmpty || abnormalFindingsCount > 0
    }

    var summaryBadgeText: String {
        if !labItems.isEmpty {
            let abn = abnormalLabItems.count
            return abn > 0 ? "\(abn) 项异常 / \(labItems.count) 项" : "共 \(labItems.count) 项均正常"
        }
        if !impressions.isEmpty {
            return "\(impressions.count) 条检查印象"
        }
        if !findings.isEmpty {
            return "\(findings.count) 项所见"
        }
        return attachments.isEmpty ? "已归档" : "\(attachments.count) 份附件"
    }
}

/// 单条用药方案
struct MedicationEntry: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var brand: String
    var specification: String
    var activeIngredient: String
    var dosage: String
    var frequency: String
    var startDate: Date
    var durationDays: Int?
    var isOngoing: Bool
    /// 关掉「用药中」时记下的停药日期；重新打开则清空（遛狗页签的用药时间线用它）
    var stoppedAt: Date?
    var note: String
    var rawOCRText: String

    init(
        id: UUID = UUID(),
        name: String,
        brand: String = "",
        specification: String = "",
        activeIngredient: String = "",
        dosage: String = "",
        frequency: String = "",
        startDate: Date = Date(),
        durationDays: Int? = nil,
        isOngoing: Bool = true,
        stoppedAt: Date? = nil,
        note: String = "",
        rawOCRText: String = ""
    ) {
        self.id = id
        self.name = name
        self.brand = brand
        self.specification = specification
        self.activeIngredient = activeIngredient
        self.dosage = dosage
        self.frequency = frequency
        self.startDate = startDate
        self.durationDays = durationDays
        self.isOngoing = isOngoing
        self.stoppedAt = stoppedAt
        self.note = note
        self.rawOCRText = rawOCRText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        brand = try container.decodeIfPresent(String.self, forKey: .brand) ?? ""
        specification = try container.decodeIfPresent(String.self, forKey: .specification) ?? ""
        activeIngredient = try container.decodeIfPresent(String.self, forKey: .activeIngredient) ?? ""
        dosage = try container.decodeIfPresent(String.self, forKey: .dosage) ?? ""
        frequency = try container.decodeIfPresent(String.self, forKey: .frequency) ?? ""
        startDate = try container.decodeIfPresent(Date.self, forKey: .startDate) ?? Date()
        durationDays = try container.decodeIfPresent(Int.self, forKey: .durationDays)
        isOngoing = try container.decodeIfPresent(Bool.self, forKey: .isOngoing) ?? true
        stoppedAt = try container.decodeIfPresent(Date.self, forKey: .stoppedAt)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        rawOCRText = try container.decodeIfPresent(String.self, forKey: .rawOCRText) ?? ""
    }

    var displayNameWithBrand: String {
        let b = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        return b.isEmpty ? name : "[\(b)] \(name)"
    }

    var summaryLine: String {
        var parts: [String] = []
        if !specification.isEmpty { parts.append(specification) }
        if !dosage.isEmpty { parts.append(dosage) }
        if !frequency.isEmpty { parts.append(frequency) }
        if let days = durationDays, days > 0 { parts.append("共\(days)天") }
        return parts.joined(separator: " · ")
    }
}

/// 疫苗/驱虫预防类型
enum PreventiveCategory: String, Codable, CaseIterable, Identifiable {
    case vaccine
    case internalDeworm
    case externalDeworm
    case combinedDeworm
    case other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .vaccine: return "疫苗接种"
        case .internalDeworm: return "体内驱虫"
        case .externalDeworm: return "体外驱虫"
        case .combinedDeworm: return "内外同驱"
        case .other: return "其他预防"
        }
    }

    var suggestedIntervalDays: Int {
        switch self {
        case .vaccine: return 365
        case .internalDeworm: return 90
        case .externalDeworm: return 30
        case .combinedDeworm: return 30
        case .other: return 30
        }
    }
}

/// 疫苗与驱虫记录详情（含品牌、计量、适用体重及下次提醒联动信息）
struct PreventiveDetail: Codable, Equatable, Hashable {
    var category: PreventiveCategory
    var brand: String
    var productName: String
    var dosageText: String
    var targetWeightRange: String
    var nextDueDate: Date?
    var linkedReminderID: String?
    var linkedReminderListName: String?
    var rawOCRText: String

    init(
        category: PreventiveCategory = .combinedDeworm,
        brand: String = "",
        productName: String = "",
        dosageText: String = "",
        targetWeightRange: String = "",
        nextDueDate: Date? = nil,
        linkedReminderID: String? = nil,
        linkedReminderListName: String? = nil,
        rawOCRText: String = ""
    ) {
        self.category = category
        self.brand = brand
        self.productName = productName
        self.dosageText = dosageText
        self.targetWeightRange = targetWeightRange
        self.nextDueDate = nextDueDate
        self.linkedReminderID = linkedReminderID
        self.linkedReminderListName = linkedReminderListName
        self.rawOCRText = rawOCRText
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        category = try container.decode(PreventiveCategory.self, forKey: .category)
        brand = try container.decodeIfPresent(String.self, forKey: .brand) ?? ""
        productName = try container.decodeIfPresent(String.self, forKey: .productName) ?? ""
        dosageText = try container.decodeIfPresent(String.self, forKey: .dosageText) ?? ""
        targetWeightRange = try container.decodeIfPresent(String.self, forKey: .targetWeightRange) ?? ""
        nextDueDate = try container.decodeIfPresent(Date.self, forKey: .nextDueDate)
        linkedReminderID = try container.decodeIfPresent(String.self, forKey: .linkedReminderID)
        linkedReminderListName = try container.decodeIfPresent(String.self, forKey: .linkedReminderListName)
        rawOCRText = try container.decodeIfPresent(String.self, forKey: .rawOCRText) ?? ""
    }

    var displayHeadline: String {
        let prod = productName.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        if prod.isEmpty && b.isEmpty {
            return category.label
        }
        if b.isEmpty {
            return "\(category.label) · \(prod)"
        }
        if prod.isEmpty {
            return "\(category.label) · \(b)"
        }
        return "\(category.label) · \(b) \(prod)"
    }

    var detailMetaSummary: String {
        var parts: [String] = []
        if !dosageText.isEmpty { parts.append("计量 \(dosageText)") }
        if !targetWeightRange.isEmpty { parts.append("适用 \(targetWeightRange)") }
        return parts.joined(separator: " · ")
    }
}

/// 病历 / 就诊 / 用药 / 预防事件记录
struct MedicalVisit: Identifiable, Codable, Equatable {
    static let maxSymptomPhotos = 9

    var id: UUID
    var petID: UUID
    var visitDate: Date
    var dayKey: String
    var eventType: MedicalEventType
    var title: String
    var hospitalName: String
    var doctorName: String
    var symptoms: String
    var diagnosis: String
    var treatmentPlan: String
    var medications: [MedicationEntry]
    var preventive: PreventiveDetail?
    var followUpDate: Date?
    var followUpNote: String
    var followUpReminderID: String?
    var followUpReminderListName: String?
    var attachments: [MedicalAttachment]
    var note: String
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        petID: UUID,
        visitDate: Date = Date(),
        dayKey: String? = nil,
        eventType: MedicalEventType = .visit,
        title: String,
        hospitalName: String = "",
        doctorName: String = "",
        symptoms: String = "",
        diagnosis: String = "",
        treatmentPlan: String = "",
        medications: [MedicationEntry] = [],
        preventive: PreventiveDetail? = nil,
        followUpDate: Date? = nil,
        followUpNote: String = "",
        followUpReminderID: String? = nil,
        followUpReminderListName: String? = nil,
        attachments: [MedicalAttachment] = [],
        note: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.petID = petID
        self.visitDate = visitDate
        self.dayKey = dayKey ?? PetFeedingStore.dayKey(for: visitDate)
        self.eventType = eventType
        self.title = title
        self.hospitalName = hospitalName
        self.doctorName = doctorName
        self.symptoms = symptoms
        self.diagnosis = diagnosis
        self.treatmentPlan = treatmentPlan
        self.medications = medications
        self.preventive = preventive
        self.followUpDate = followUpDate
        self.followUpNote = followUpNote
        self.followUpReminderID = followUpReminderID
        self.followUpReminderListName = followUpReminderListName
        self.attachments = attachments
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var symptomAttachments: [MedicalAttachment] {
        attachments.filter { $0.effectiveRole == .symptom }
    }

    var nonSymptomAttachments: [MedicalAttachment] {
        attachments.filter { $0.effectiveRole != .symptom }
    }
}

/// 常见宠物检验指标规范化字典：跨不同医院/设备统一代号，未收录项目原样透传
enum LabIndicatorCatalog {
    private static let aliasMap: [String: String] = [
        // 炎症、免疫与内分泌
        "CCRP": "cCRP",
        "CRP": "cCRP",
        "犬C反应蛋白": "cCRP",
        "FSAA": "fSAA",
        "SAA": "SAA",
        "血清淀粉样蛋白": "SAA",
        "CPL": "cPL",
        "FPL": "fPL",
        "犬胰腺脂肪酶": "cPL",
        "猫胰腺脂肪酶": "fPL",
        "CORTISOL": "Cortisol",
        "CANINE CORTISOL": "Cortisol",
        "CANINECORTISOL": "Cortisol",
        "犬皮质醇": "Cortisol",
        "皮质醇": "Cortisol",
        // 血常规白细胞系
        "WBC": "WBC",
        "白细胞": "WBC",
        "白细胞数": "WBC",
        "白细胞数目": "WBC",
        "NEU#": "NEU#",
        "中性粒细胞绝对值": "NEU#",
        "中性粒细胞数目": "NEU#",
        "NST#": "NST#",
        "中性杆状核粒细胞绝对值": "NST#",
        "NSG#": "NSG#",
        "中性分叶核粒细胞绝对值": "NSG#",
        "NSH#": "NSH#",
        "中性多分叶核粒细胞绝对值": "NSH#",
        "LYM#": "LYM#",
        "淋巴细胞绝对值": "LYM#",
        "淋巴细胞数目": "LYM#",
        "SLYM#": "SLYM#",
        "小淋巴细胞绝对值": "SLYM#",
        "LLYM#": "LLYM#",
        "大淋巴细胞绝对值": "LLYM#",
        "MON#": "MON#",
        "单核细胞绝对值": "MON#",
        "单核细胞数目": "MON#",
        "EOS#": "EOS#",
        "嗜酸性粒细胞绝对值": "EOS#",
        "嗜酸性粒细胞数目": "EOS#",
        "BAS#": "BAS#",
        "嗜碱性粒细胞绝对值": "BAS#",
        "嗜碱性粒细胞数目": "BAS#",
        "NEU%": "NEU%",
        "中性粒细胞百分比": "NEU%",
        "NST/WBC": "NST/WBC",
        "中性杆状核粒细胞百分比": "NST/WBC",
        "NST/NEU": "NST/NEU",
        "NSH/WBC": "NSH/WBC",
        "中性多分叶核粒细胞百分比": "NSH/WBC",
        "NSH/NEU": "NSH/NEU",
        "LYM%": "LYM%",
        "淋巴细胞百分比": "LYM%",
        "MON%": "MON%",
        "单核细胞百分比": "MON%",
        "EOS%": "EOS%",
        "嗜酸性粒细胞百分比": "EOS%",
        "BAS%": "BAS%",
        "嗜碱性粒细胞百分比": "BAS%",
        "AWBC#": "AWBC#",
        "未典型白细胞绝对值": "AWBC#",
        // 红细胞与血小板系
        "RBC": "RBC",
        "红细胞": "RBC",
        "红细胞数": "RBC",
        "红细胞数目": "RBC",
        "HGB": "HGB",
        "血红蛋白": "HGB",
        "血红蛋白浓度": "HGB",
        "THB": "tHb(est)",
        "THB(EST)": "tHb(est)",
        "总血红蛋白": "tHb(est)",
        "总血红蛋白(估计)": "tHb(est)",
        "HCT": "HCT",
        "红细胞压积": "HCT",
        "红细胞比积": "HCT",
        "MCV": "MCV",
        "平均红细胞体积": "MCV",
        "MCH": "MCH",
        "平均红细胞血红蛋白含量": "MCH",
        "MCHC": "MCHC",
        "平均红细胞血红蛋白浓度": "MCHC",
        "RDW-SD": "RDW-SD",
        "红细胞体积分布宽度(RDW-SD)": "RDW-SD",
        "红细胞分布宽度标准差": "RDW-SD",
        "RDW-CV": "RDW-CV",
        "红细胞分布宽度变异系数": "RDW-CV",
        "HDW-SD": "HDW-SD",
        "HDW-CV": "HDW-CV",
        "RET#": "RET#",
        "网织红细胞绝对值": "RET#",
        "RET%": "RET%",
        "网织红细胞百分比": "RET%",
        "NRBC#": "NRBC#",
        "有核红细胞绝对值": "NRBC#",
        "NRBC/WBC": "NRBC/WBC",
        "有核红细胞比率": "NRBC/WBC",
        "ETG#": "ETG#",
        "影红细胞绝对值": "ETG#",
        "ETG%": "ETG%",
        "影红细胞百分比": "ETG%",
        "SPH#": "SPH#",
        "球形红细胞绝对值": "SPH#",
        "SPH%": "SPH%",
        "球形红细胞百分比": "SPH%",
        "ACA#": "ACA#",
        "棘形红细胞绝对值": "ACA#",
        "ACA%": "ACA%",
        "棘形红细胞百分比": "ACA%",
        "AGG#": "AGG#",
        "凝集红细胞绝对值": "AGG#",
        "AGG%": "AGG%",
        "凝集红细胞百分比": "AGG%",
        "HEB#": "HEB#",
        "海因茨小体绝对值": "HEB#",
        "HEB%": "HEB%",
        "海因茨小体百分比": "HEB%",
        "EPLT": "EPLT",
        "总血小板数": "EPLT",
        "PLT": "PLT#",
        "PLT#": "PLT#",
        "血小板绝对值": "PLT#",
        "血小板数目": "PLT#",
        "APLT#": "APLT#",
        "凝集血小板绝对值": "APLT#",
        "LPLT#": "LPLT#",
        "大血小板绝对值": "LPLT#",
        "LPLT%": "LPLT%",
        "大血小板百分比": "LPLT%",
        "LPLT/EPLT": "LPLT/EPLT",
        "大血小板比率": "LPLT/EPLT",
        "PCT": "PCT",
        "血小板压积": "PCT",
        "MPV": "MPV",
        "平均血小板体积": "MPV",
        "PDW": "PDW",
        "PDW-SD": "PDW-SD",
        "PDW-CV": "PDW-CV",
        "血小板分布宽度": "PDW",
        // 血气与电解质
        "PH": "pH",
        "酸碱度": "pH",
        "PH(T)": "pH(T)",
        "温度纠正的酸碱度": "pH(T)",
        "PCO2": "pCO2",
        "二氧化碳分压": "pCO2",
        "PCO2(T)": "pCO2(T)",
        "温度纠正的二氧化碳分压": "pCO2(T)",
        "CH+": "cH+",
        "氢离子浓度": "cH+",
        "CH+(T)": "cH+(T)",
        "温度纠正的氢离子浓度": "cH+(T)",
        "LAC": "Lac",
        "乳酸": "Lac",
        "NA+": "Na+",
        "K+": "K+",
        "CA++": "Ca++",
        "CA++(7.4)": "Ca++(7.4)",
        "酸碱度7.4下的钙离子": "Ca++(7.4)",
        "酸碱度7.4下钙离子": "Ca++(7.4)",
        "CL-": "Cl-",
        "HCO3-ACT": "HCO3-act",
        "实际碳酸氢根": "HCO3-act",
        "HCO3-STD": "HCO3-std",
        "标准碳酸氢根": "HCO3-std",
        "BE(ECF)": "BE(ecf)",
        "细胞外液剩余碱": "BE(ecf)",
        "BE(B)": "BE(B)",
        "血液剩余碱": "BE(B)",
        "BB(B)": "BB(B)",
        "血液缓冲碱": "BB(B)",
        "CTCO2": "ctCO2",
        "总二氧化碳浓度": "ctCO2",
        "ANGAP": "AnGap",
        "阴离子间隙": "AnGap",
        "MOSM": "mOsm",
        "渗透压": "mOsm",
        "NA+/K+": "Na+/K+",
        "钠/钾比值": "Na+/K+",
        // 常见生化 / 肝肾
        "ALT": "ALT",
        "谷丙转氨酶": "ALT",
        "丙氨酸氨基转移酶": "ALT",
        "AST": "AST",
        "谷草转氨酶": "AST",
        "天门冬氨酸氨基转移酶": "AST",
        "天冬氨酸氨基转移酶": "AST",
        "AST/ALT": "AST/ALT",
        "谷草谷丙比": "AST/ALT",
        "ALP": "ALP",
        "ALKP": "ALP",
        "碱性磷酸酶": "ALP",
        "GGT": "GGT",
        "γ-谷氨酰基转移酶": "GGT",
        "谷氨酰基转移酶": "GGT",
        "r-谷氨酰基转移酶": "GGT",
        "y-谷氨酰基转移酶": "GGT",
        "谷氨酰转肽酶": "GGT",
        "TBA": "TBA",
        "总胆汁酸": "TBA",
        "TBIL": "TBIL",
        "总胆红素": "TBIL",
        "BUN": "BUN",
        "UREA": "BUN",
        "尿素氮": "BUN",
        "CREA": "CREA",
        "CRE": "CREA",
        "肌酐": "CREA",
        "BUN/CRE": "BUN/CRE",
        "尿素氮/肌酐比": "BUN/CRE",
        "CK": "CK",
        "肌酸激酶": "CK",
        "SDMA": "SDMA",
        "对称二甲基精氨酸": "SDMA",
        "GLU": "GLU",
        "血糖": "GLU",
        "葡萄糖": "GLU",
        "TP": "TP",
        "总蛋白": "TP",
        "ALB": "ALB",
        "白蛋白": "ALB",
        "GLOB": "GLOB",
        "GLO": "GLOB",
        "球蛋白": "GLOB",
        "A/G": "A/G",
        "白球比": "A/G",
        "CA": "Ca",
        "CA*P": "Ca*P",
        "钙磷乘积": "Ca*P",
        "PHOS": "PHOS",
        "无机磷": "PHOS",
        "TCO2": "tCO2",
        "总二氧化碳": "tCO2",
        "镁": "Mg",
        "AMY": "AMY",
        "淀粉酶": "AMY",
        "LIPA": "LIPA",
        "脂肪酶": "LIPA",
        "CHOL": "CHOL",
        "总胆固醇": "CHOL",
        "TG": "TG",
        "甘油三酯": "TG",
        "TT4": "TT4",
        "T4": "TT4",
        "7T4": "TT4",
        "T74": "TT4",
        "总甲状腺素": "TT4",
        "犬总甲状腺素": "TT4",
        "CANINE TT4": "TT4",
        "CANINETT4": "TT4",
        "CANINE T4": "TT4",
        "CANINE 7T4": "TT4",
        "CANINE7T4": "TT4",
        "FT4": "FT4",
        "FREE T4": "FT4",
        "游离甲状腺素": "FT4",
        "犬游离甲状腺素": "FT4",
        "TSH": "TSH",
        "CTSH": "TSH",
        "促甲状腺激素": "TSH",
        "犬促甲状腺激素": "TSH",
        "NT-PROBNP": "NT-proBNP",
        "UPC": "UPC"
    ]

    private static let sortedAliasEntries: [(key: String, canonical: String)] = {
        aliasMap
            .map { (key: $0.key, canonical: $0.value) }
            .sorted { $0.key.count > $1.key.count }
    }()

    private static let knownCanonicalCodesLower: Set<String> = {
        Set(aliasMap.values.map { $0.lowercased() })
    }()

    static func isKnownCanonicalCode(_ canonical: String) -> Bool {
        let trimmed = canonical.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return knownCanonicalCodesLower.contains(trimmed)
    }

    static func preferredDisplayCode(forCanonical canonical: String) -> String {
        switch canonical.uppercased() {
        case "CCRP": return "cCRP"
        case "FSAA": return "fSAA"
        case "CPL": return "cPL"
        case "FPL": return "fPL"
        case "CORTISOL": return "Cortisol"
        case "PH": return "pH"
        case "PH(T)": return "pH(T)"
        case "PCO2": return "pCO2"
        case "PCO2(T)": return "pCO2(T)"
        case "THB(EST)": return "tHb(est)"
        case "CH+": return "cH+"
        case "CH+(T)": return "cH+(T)"
        case "LAC": return "Lac"
        case "NA+": return "Na+"
        case "K+": return "K+"
        case "CA++": return "Ca++"
        case "CA++(7.4)": return "Ca++(7.4)"
        case "CL-": return "Cl-"
        case "HCO3-ACT": return "HCO3-act"
        case "HCO3-STD": return "HCO3-std"
        case "BE(ECF)": return "BE(ecf)"
        case "CTCO2": return "ctCO2"
        case "TCO2": return "tCO2"
        case "CA*P": return "Ca*P"
        case "ANGAP": return "AnGap"
        case "MOSM": return "mOsm"
        case "NA+/K+": return "Na+/K+"
        case "NEU#": return "Neu#"
        case "LYM#": return "Lym#"
        case "MON#": return "Mon#"
        case "EOS#": return "Eos#"
        case "BAS#": return "Bas#"
        case "NEU%": return "Neu%"
        case "LYM%": return "Lym%"
        case "MON%": return "Mon%"
        case "EOS%": return "Eos%"
        case "BAS%": return "Bas%"
        case "PLT#": return "PLT"
        default: return canonical
        }
    }

    static func preferredChineseName(forCanonical canonical: String) -> String? {
        switch canonical.uppercased() {
        case "CCRP": return "犬C反应蛋白"
        case "FSAA": return "猫血清淀粉样蛋白"
        case "SAA": return "血清淀粉样蛋白"
        case "CPL": return "犬胰腺脂肪酶"
        case "FPL": return "猫胰腺脂肪酶"
        case "CORTISOL": return "犬皮质醇"
        case "WBC": return "白细胞数目"
        case "NEU#": return "中性粒细胞绝对值"
        case "NST#": return "中性杆状核粒细胞绝对值"
        case "NSG#": return "中性分叶核粒细胞绝对值"
        case "NSH#": return "中性多分叶核粒细胞绝对值"
        case "LYM#": return "淋巴细胞绝对值"
        case "SLYM#": return "小淋巴细胞绝对值"
        case "LLYM#": return "大淋巴细胞绝对值"
        case "MON#": return "单核细胞绝对值"
        case "EOS#": return "嗜酸性粒细胞绝对值"
        case "BAS#": return "嗜碱性粒细胞绝对值"
        case "NEU%": return "中性粒细胞百分比"
        case "NST/WBC": return "中性杆状核粒细胞百分比"
        case "NST/NEU": return "中性杆状核粒细胞百分比"
        case "NSH/WBC": return "中性多分叶核粒细胞百分比"
        case "NSH/NEU": return "中性多分叶核粒细胞百分比"
        case "LYM%": return "淋巴细胞百分比"
        case "MON%": return "单核细胞百分比"
        case "EOS%": return "嗜酸性粒细胞百分比"
        case "BAS%": return "嗜碱性粒细胞百分比"
        case "AWBC#": return "未典型白细胞绝对值"
        case "RBC": return "红细胞数目"
        case "HGB": return "血红蛋白浓度"
        case "THB(EST)": return "总血红蛋白(估计)"
        case "HCT": return "红细胞压积"
        case "MCV": return "平均红细胞体积"
        case "MCH": return "平均红细胞血红蛋白含量"
        case "MCHC": return "平均红细胞血红蛋白浓度"
        case "RDW-SD": return "红细胞体积分布宽度"
        case "RDW-CV": return "红细胞体积分布宽度"
        case "HDW-SD": return "红细胞血红蛋白分布宽度"
        case "HDW-CV": return "红细胞血红蛋白分布宽度"
        case "RET#": return "网织红细胞绝对值"
        case "RET%": return "网织红细胞百分比"
        case "NRBC#": return "有核红细胞绝对值"
        case "NRBC/WBC": return "有核红细胞比率"
        case "ETG#": return "影红细胞绝对值"
        case "ETG%": return "影红细胞百分比"
        case "SPH#": return "球形红细胞绝对值"
        case "SPH%": return "球形红细胞百分比"
        case "ACA#": return "棘形红细胞绝对值"
        case "ACA%": return "棘形红细胞百分比"
        case "AGG#": return "凝集红细胞绝对值"
        case "AGG%": return "凝集红细胞百分比"
        case "HEB#": return "海因茨小体绝对值"
        case "HEB%": return "海因茨小体百分比"
        case "EPLT": return "总血小板数"
        case "PLT#": return "血小板绝对值"
        case "APLT#": return "凝集血小板绝对值"
        case "LPLT#": return "大血小板绝对值"
        case "LPLT%": return "大血小板百分比"
        case "LPLT/EPLT": return "大血小板比率"
        case "PCT": return "血小板压积"
        case "MPV": return "平均血小板体积"
        case "PDW": return "血小板分布宽度"
        case "PDW-SD": return "血小板体积分布宽度"
        case "PDW-CV": return "血小板体积分布宽度"
        case "PH": return "酸碱度"
        case "PH(T)": return "温度纠正的酸碱度"
        case "PCO2": return "二氧化碳分压"
        case "PCO2(T)": return "温度纠正的二氧化碳分压"
        case "CH+": return "氢离子浓度"
        case "CH+(T)": return "温度纠正的氢离子浓度"
        case "LAC": return "乳酸"
        case "NA+": return "钠"
        case "K+": return "钾"
        case "CA++": return "钙"
        case "CA++(7.4)": return "酸碱度7.4下的钙离子"
        case "CL-": return "氯"
        case "HCO3-ACT": return "实际碳酸氢根"
        case "HCO3-STD": return "标准碳酸氢根"
        case "BE(ECF)": return "细胞外液剩余碱"
        case "BE(B)": return "血液剩余碱"
        case "BB(B)": return "血液缓冲碱"
        case "CTCO2": return "总二氧化碳浓度"
        case "ANGAP": return "阴离子间隙"
        case "MOSM": return "渗透压"
        case "NA+/K+": return "钠/钾比值"
        case "GLU": return "葡萄糖"
        case "ALT": return "谷丙转氨酶"
        case "AST": return "谷草转氨酶"
        case "ALP": return "碱性磷酸酶"
        case "GGT": return "谷氨酰转肽酶"
        case "TBIL": return "总胆红素"
        case "BUN": return "尿素氮"
        case "CREA": return "肌酐"
        case "SDMA": return "对称二甲基精氨酸"
        case "TP": return "总蛋白"
        case "ALB": return "白蛋白"
        case "GLOB": return "球蛋白"
        case "A/G": return "白球比"
        case "TT4": return "犬总甲状腺素"
        case "FT4": return "游离甲状腺素"
        case "TSH": return "促甲状腺激素"
        default: return nil
        }
    }

    static func canonicalCode(code: String, name: String) -> String {
        let cleanCode = code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        if !cleanCode.isEmpty {
            if let mapped = aliasMap[cleanCode] {
                return mapped
            }
            return code.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let compactName = cleanName
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let upperName = cleanName.uppercased()
        if let exact = aliasMap[upperName] ?? aliasMap[compactName.uppercased()] {
            return exact
        }
        // 按关键词长度降序匹配，防止 "红细胞" 抢先截胡 "平均红细胞体积" 或 "T4" 误命中 "FT4"
        for entry in sortedAliasEntries where matchesAliasEntry(entry.key, in: cleanName, compactText: compactName) {
            return entry.canonical
        }
        return cleanName
    }

    private static func matchesAliasEntry(_ key: String, in text: String, compactText: String) -> Bool {
        let hasCJK = key.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        if hasCJK {
            return text.localizedCaseInsensitiveContains(key)
                || compactText.localizedCaseInsensitiveContains(key)
        }
        if compactText.caseInsensitiveCompare(key) == .orderedSame {
            return true
        }
        let escaped = NSRegularExpression.escapedPattern(for: key)
        let rightGuard = key.contains("+") ? "(?![A-Za-z0-9])" : "(?![A-Za-z0-9+])"
        let pattern = "(?<![A-Za-z0-9])\(escaped)\(rightGuard)"
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 清理重复拼接的 OCR 指标名（如「白细胞数 (WBC) 1.白细胞数 (WBC) ... 22.27」）并规范化缩写括号
    static func sanitizedDisplayTitle(
        name: String,
        code: String,
        canonicalCode: String = "",
        valueText: String = ""
    ) -> String {
        var working = name
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCanonical = canonicalCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanVal = valueText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. 剥离误粘连到名称末尾的检测数值
        if !cleanVal.isEmpty, working.hasSuffix(" \(cleanVal)") {
            working = String(working.dropLast(cleanVal.count + 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if working.contains("(") || working.contains("（") {
            working = working.replacingOccurrences(
                of: #"\s+\d+\.\d+$"#,
                with: "",
                options: .regularExpression
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 2. 若名称内包含多段重复的「中文名 (CODE)」，提纯为单段干净名称
        if let extracted = extractRepeatedNameAndCode(from: working) {
            let finalCode = cleanCode.isEmpty ? (extracted.code.isEmpty ? cleanCanonical : extracted.code) : cleanCode
            if !finalCode.isEmpty && !extracted.name.localizedCaseInsensitiveContains(finalCode) {
                return "\(extracted.name) (\(finalCode))"
            }
            return extracted.name
        }

        // 3. 剥离意外残留在首部的序号（如 "1.白细胞数"）
        if let idxRegex = try? NSRegularExpression(pattern: #"^\d{1,2}(?:-\d{1,2})?\s*[\.\、]\s*(.+)$"#),
           let m = idxRegex.firstMatch(in: working, range: NSRange(location: 0, length: (working as NSString).length)),
           let r = Range(m.range(at: 1), in: working) {
            let stripped = String(working[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                working = stripped
            }
        }

        // 4. 折叠相邻重复或整段重复的空格词段
        let tokens = working.split(separator: " ").map(String.init)
        if tokens.count >= 2 {
            if tokens.count % 2 == 0 {
                let half = tokens.count / 2
                let firstHalf = tokens[0..<half].joined(separator: " ")
                let secondHalf = tokens[half...].joined(separator: " ")
                if firstHalf.caseInsensitiveCompare(secondHalf) == .orderedSame {
                    working = firstHalf
                }
            }
            let currentTokens = working.split(separator: " ").map(String.init)
            var collapsed: [String] = []
            for tok in currentTokens {
                if let prev = collapsed.last, prev.caseInsensitiveCompare(tok) == .orderedSame {
                    continue
                }
                collapsed.append(tok)
            }
            working = collapsed.joined(separator: " ")
        }

        var base = working.isEmpty ? (cleanCode.isEmpty ? cleanCanonical : cleanCode) : working
        let targetCode = cleanCode.isEmpty ? cleanCanonical : cleanCode
        // 若名称首部意外残留了与缩写相同的英文代号前缀（如 "Na+ 钠" / "Ca++ (7.4) 酸碱度 7.4下钙离子" / "tHb (est) 总血红蛋白(估计)"），剥离后再规范渲染为「中文名 (CODE)」
        if !targetCode.isEmpty {
            let compactPrefix = targetCode
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
            if let leadRegex = try? NSRegularExpression(pattern: #"^([A-Za-z][A-Za-z0-9#%+/.\-]{0,16}(?:\s*[\(（][A-Za-z0-9.+#%\-]{1,10}[\)）])?)\s+(.+)$"#),
               let m = leadRegex.firstMatch(in: base, range: NSRange(location: 0, length: (base as NSString).length)),
               let rLead = Range(m.range(at: 1), in: base),
               let rTail = Range(m.range(at: 2), in: base) {
                let leadCompact = String(base[rLead])
                    .replacingOccurrences(of: " ", with: "")
                    .replacingOccurrences(of: "（", with: "(")
                    .replacingOccurrences(of: "）", with: ")")
                let tail = String(base[rTail]).trimmingCharacters(in: .whitespacesAndNewlines)
                if leadCompact.caseInsensitiveCompare(compactPrefix) == .orderedSame && !tail.isEmpty {
                    base = tail
                }
            }
        }
        let compactBase = base
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let compactTarget = targetCode
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        if !targetCode.isEmpty
            && !base.localizedCaseInsensitiveContains(targetCode)
            && !compactBase.localizedCaseInsensitiveContains(compactTarget) {
            return "\(base) (\(targetCode))"
        }
        return base
    }

    static func extractRepeatedNameAndCode(from working: String) -> (name: String, code: String)? {
        guard let segRegex = try? NSRegularExpression(
            pattern: #"(?:\d{1,2}(?:-\d{1,2})?\s*[\.\、]\s*)?([^\(（]+?)\s*[\(（]\s*([A-Za-z0-9#%/\-]{1,16})\s*[\)）]"#
        ) else {
            return nil
        }
        let nsWorking = working as NSString
        let matches = segRegex.matches(in: working, range: NSRange(location: 0, length: nsWorking.length))
        guard matches.count >= 2 else { return nil }

        var bestName = ""
        var bestCode = ""
        for m in matches {
            let segName = nsWorking.substring(with: m.range(at: 1))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"^\d{1,2}(?:-\d{1,2})?\s*[\.\、]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let segCode = nsWorking.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if bestName.isEmpty || segName.count > bestName.count {
                bestName = segName
            }
            if bestCode.isEmpty {
                bestCode = segCode
            }
        }
        guard !bestName.isEmpty else { return nil }
        return (bestName, bestCode)
    }
}
