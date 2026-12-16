import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 从微信/文件等外部应用转发传入的待识别 PDF
struct IncomingMedicalPDF: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let originalFileName: String

    init(id: UUID = UUID(), url: URL, originalFileName: String) {
        self.id = id
        self.url = url
        self.originalFileName = originalFileName
    }
}

/// 宠物病史元数据 JSON 备份结构（不含二进制图片，轻量快速导出与恢复）
struct PetMedicalBackupPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var visits: [MedicalVisit]
    var reports: [MedicalReport]
    var petMedicalProfiles: [PetMedicalProfilePatch]?
}

/// 备份附带的宠物医疗标签补丁（过敏史、慢性关注、性别、品种、年龄）
struct PetMedicalProfilePatch: Codable {
    var petID: UUID
    var petName: String
    var sex: PetSex
    var breed: String
    var ageText: String
    var birthDate: Date?
    var allergies: [String]
    var chronicConditions: [String]
    var trackedIndicatorCodes: [String]? = nil
}

enum PetMedicalBackupError: LocalizedError {
    case invalidFormat
    case missingManifestInArchive

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "文件格式无法识别，请选择本 App 导出的宠物病史 JSON 或完整 .zip 备份。"
        case .missingManifestInArchive:
            return "压缩包中未找到宠物病史索引文件（pet-medical-backup.json）。"
        }
    }
}

struct FullMedicalBackupExportResult: Equatable {
    let fileURL: URL
    let fileSizeBytes: Int64
    let attachmentCount: Int

    var sizeDescription: String {
        PetMedicalStore.formatByteSize(fileSizeBytes)
    }
}

struct ParsedFullMedicalBackup {
    let payload: PetMedicalBackupPayload
    let attachmentCount: Int
    let stagingDirectoryURL: URL
    let stagedAttachmentRelativePaths: Set<String>
}

/// 本地持久化存储：管理多宠就诊/用药/疫苗病历、检测报告及附件文件
final class PetMedicalStore: ObservableObject {

    struct ReportMergeStats: Equatable {
        var preservedItemCount: Int = 0
        var filledFieldCount: Int = 0
        var addedItemCount: Int = 0
        var addedFindingCount: Int = 0
        var updatedHeaderFieldCount: Int = 0

        var hasNewContributions: Bool {
            filledFieldCount > 0 || addedItemCount > 0 || addedFindingCount > 0 || updatedHeaderFieldCount > 0
        }
    }

    struct ReportMergeCandidate {
        var report: MedicalReport
        var matchReason: String
        var stats: ReportMergeStats
    }

    private struct StoragePayload: Codable {
        var visits: [MedicalVisit]
        var reports: [MedicalReport]
    }

    @Published var visits: [MedicalVisit] = []
    @Published var reports: [MedicalReport] = [] {
        didSet { labTrendSeriesCache.removeAll() }
    }
    @Published var pendingIncomingPDF: IncomingMedicalPDF? = nil
    @Published var incomingPDFError: String? = nil

    /// 趋势序列聚合缓存（reports 任何变动即失效；明细页逐行查询时避免每次全量重算所有报告）
    var labTrendSeriesCache: [UUID: [LabTrendSeries]] = [:]

    private let thumbnailCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 180
        return cache
    }()

    private static let displayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let displayDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let shortMonthDayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "M月d日"
        return formatter
    }()

    init() {
        load()
        purgeExpiredAttachmentSnapshots()
    }

    // MARK: - Formatting Helpers

    static func formatDate(_ date: Date) -> String {
        displayDateFormatter.string(from: date)
    }

    static func formatDateTime(_ date: Date) -> String {
        displayDateTimeFormatter.string(from: date)
    }

    static func formatShortDate(_ date: Date) -> String {
        shortMonthDayFormatter.string(from: date)
    }

    /// 过滤 OCR 误抓取的报告免责声明、纯日期或残缺括号碎片（如「报告为人工手动输入...」「x)」）
    static func sanitizedDoctorName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let noiseKeywords = [
            "人工", "手动", "笔误", "不影响", "影像诊断", "仅供参考", "仅对此样本",
            "仅对此次", "如有疑问", "请联系", "样本负责", "此报告", "该报告",
            "临床意义", "结果说明"
        ]
        if noiseKeywords.contains(where: { trimmed.localizedCaseInsensitiveContains($0) }) {
            return ""
        }
        let hasSentencePunctuation = trimmed.contains("，") || trimmed.contains("。") || trimmed.contains("；") || trimmed.contains(",")
        if hasSentencePunctuation || trimmed.count > 16 {
            return ""
        }
        let bracketPairs: [(Character, Character)] = [("(", ")"), ("（", "）"), ("[", "]"), ("【", "】")]
        if bracketPairs.contains(where: { pair in
            trimmed.filter { $0 == pair.0 }.count != trimmed.filter { $0 == pair.1 }.count
        }) {
            return ""
        }
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        if !hasCJK {
            let letterCount = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
            if letterCount < 2 {
                return ""
            }
            let unitNoise: Set<String> = ["kg", "ml", "cm", "mm", "fl", "pg", "1x"]
            if unitNoise.contains(trimmed.lowercased()) {
                return ""
            }
        }
        if trimmed.range(of: #"^\d{4}[-/\.]\d{1,2}[-/\.]\d{1,2}"#, options: .regularExpression) != nil {
            return ""
        }
        return trimmed
    }

    static func normalizeHospitalName(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = ["世贸总院", "总院", "分院", "旗舰店", "院区"]
        for suffix in suffixes where s.hasSuffix(suffix) && s.count > suffix.count + 2 {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.replacingOccurrences(of: " ", with: "").lowercased()
    }

    // MARK: - Queries

    func visits(for petID: UUID) -> [MedicalVisit] {
        visits
            .filter { $0.petID == petID }
            .sorted {
                if $0.visitDate != $1.visitDate {
                    return $0.visitDate > $1.visitDate
                }
                return $0.createdAt > $1.createdAt
            }
    }

    func reports(for petID: UUID) -> [MedicalReport] {
        reports
            .filter { $0.petID == petID }
            .sorted { $0.reportDate > $1.reportDate }
    }

    func reports(forVisit visitID: UUID) -> [MedicalReport] {
        reports
            .filter { $0.visitID == visitID }
            .sorted { $0.reportDate > $1.reportDate }
    }

    func standaloneReports(for petID: UUID) -> [MedicalReport] {
        let validVisitIDs = Set(visits.filter { $0.petID == petID }.map(\.id))
        return reports
            .filter { $0.petID == petID && ($0.visitID == nil || !validVisitIDs.contains($0.visitID!)) }
            .sorted { $0.reportDate > $1.reportDate }
    }

    /// 查找同宠物、同一天、同医院（或均可归并）的现有就诊卡片，支持「默认自动归并到同一天同一医院」
    func matchingVisitForAutoMerge(petID: UUID, date: Date, hospitalName: String) -> MedicalVisit? {
        let dayKey = PetFeedingStore.dayKey(for: date)
        let sameDayVisits = visits
            .filter { $0.petID == petID && $0.dayKey == dayKey }
            .sorted { $0.createdAt > $1.createdAt }
        guard !sameDayVisits.isEmpty else { return nil }

        let targetNorm = Self.normalizeHospitalName(hospitalName)
        if targetNorm.isEmpty {
            return sameDayVisits.first { $0.eventType == .visit || $0.eventType == .checkup } ?? sameDayVisits.first
        }

        // 1. 精准或同总院/分院归并（如「海之大宠物医院世贸总院」与「海之大宠物医院」）
        if let exactOrBranch = sameDayVisits.first(where: { visit in
            let vNorm = Self.normalizeHospitalName(visit.hospitalName)
            guard !vNorm.isEmpty else { return false }
            return vNorm == targetNorm || vNorm.contains(targetNorm) || targetNorm.contains(vNorm)
        }) {
            return exactOrBranch
        }

        // 2. 当天已有未填医院的检查就诊记录时直接合并并回填医院名
        if let emptyHospitalVisit = sameDayVisits.first(where: {
            $0.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && ($0.eventType == .visit || $0.eventType == .checkup)
        }) {
            return emptyHospitalVisit
        }

        return nil
    }

    // MARK: - Duplicate Report Detection & Non-Destructive Gap-Fill Merge

    /// 判断两份检测报告是否属于「同一张报告单 / 同项检查同一时间」，并预览合并统计
    func matchingReportForAutoMerge(
        for candidate: MedicalReport,
        preferredVisitID: UUID? = nil
    ) -> ReportMergeCandidate? {
        guard Self.hasSubstantiveContentForDuplicateCheck(candidate) else { return nil }

        let samePetReports = reports.filter { $0.petID == candidate.petID && $0.id != candidate.id }
        guard !samePetReports.isEmpty else { return nil }

        let cal = Calendar.current
        let candNum = Self.normalizedReportNumberParts(candidate.reportNumber)
        let candHosp = Self.normalizeHospitalName(candidate.hospitalName)
        let candMidnight = Self.isMidnightClock(candidate.reportDate)

        var bestMatch: (candidate: ReportMergeCandidate, score: Double)? = nil

        for existing in samePetReports {
            let exNum = Self.normalizedReportNumberParts(existing.reportNumber)
            let numMatch = !candNum.base.isEmpty
                && !exNum.base.isEmpty
                && candNum.base.count >= 5
                && exNum.base.count >= 5
                && (candNum.full == exNum.full || candNum.base == exNum.base)

            let exHosp = Self.normalizeHospitalName(existing.hospitalName)
            let sameHospitalOrUnknown = candHosp.isEmpty || exHosp.isEmpty
                || candHosp == exHosp || candHosp.contains(exHosp) || exHosp.contains(candHosp)
            guard sameHospitalOrUnknown || numMatch else { continue }

            let compat = Self.examCompatibility(between: existing, and: candidate)
            guard compat.compatible else { continue }

            let sameDay = cal.isDate(existing.reportDate, inSameDayAs: candidate.reportDate)
            let timeDiff = abs(existing.reportDate.timeIntervalSince(candidate.reportDate))
            let exMidnight = Self.isMidnightClock(existing.reportDate)
            let daysApart = abs(cal.dateComponents([.day], from: cal.startOfDay(for: existing.reportDate), to: cal.startOfDay(for: candidate.reportDate)).day ?? 999)

            var matchReason: String? = nil
            var score: Double = 0

            if numMatch && (sameDay || daysApart <= 3 || compat.overlapRatio >= 0.45) {
                matchReason = "同报告单号 \(existing.reportNumber.isEmpty ? candidate.reportNumber : existing.reportNumber)"
                score = 100.0 + compat.overlapRatio * 20.0
            } else if sameDay && timeDiff <= 5 * 60 && (compat.overlapRatio >= 0.35 || compat.specificTitleMatch || compat.findingsMatch) {
                matchReason = "同项检查 · 同一时间"
                score = 80.0 + compat.overlapRatio * 20.0 + (compat.specificTitleMatch ? 10.0 : 0.0)
            } else if sameDay && (exMidnight || candMidnight) && (compat.overlapRatio >= 0.45 || (compat.specificTitleMatch && (existing.category == candidate.category || compat.findingsMatch))) {
                matchReason = "同项检查 · 同日报告"
                score = 65.0 + compat.overlapRatio * 20.0
            }

            guard let reason = matchReason else { continue }
            if let preferredVisitID, existing.visitID == preferredVisitID {
                score += 8.0
            }
            if !existing.labItems.isEmpty || !existing.findings.isEmpty {
                score += 2.0
            }

            if bestMatch == nil || score > bestMatch!.score {
                let stats = Self.mergedReport(existing: existing, incoming: candidate).stats
                bestMatch = (ReportMergeCandidate(report: existing, matchReason: reason, stats: stats), score)
            }
        }

        return bestMatch?.candidate
    }

    /// 合并同一报告：严格保留已有报告中的非空数值/内容（含用户手动修改结果），仅从新扫结果补全空缺字段与新增缺失指标
    static func mergedReport(
        existing: MedicalReport,
        incoming: MedicalReport,
        appendedAttachments: [MedicalAttachment] = []
    ) -> (report: MedicalReport, stats: ReportMergeStats) {
        var merged = existing
        var stats = ReportMergeStats()

        // 1. 表头元信息：已有非空保持不动，仅补全空缺项
        let existingTitleInfo = normalizedExamTitleCore(existing.title)
        let incomingTitleInfo = normalizedExamTitleCore(incoming.title)
        if (existing.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || existingTitleInfo.isGeneric)
            && !incoming.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !incomingTitleInfo.isGeneric {
            merged.title = incoming.title.trimmingCharacters(in: .whitespacesAndNewlines)
            stats.updatedHeaderFieldCount += 1
        }
        if merged.category == .other && incoming.category != .other {
            merged.category = incoming.category
            stats.updatedHeaderFieldCount += 1
        }
        if merged.reportNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.reportNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.reportNumber = incoming.reportNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            stats.updatedHeaderFieldCount += 1
        }
        if merged.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.hospitalName = incoming.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines)
            stats.updatedHeaderFieldCount += 1
        }
        if merged.doctorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.doctorName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.doctorName = incoming.doctorName.trimmingCharacters(in: .whitespacesAndNewlines)
            stats.updatedHeaderFieldCount += 1
        }
        if merged.sampleType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.sampleType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.sampleType = incoming.sampleType.trimmingCharacters(in: .whitespacesAndNewlines)
            stats.updatedHeaderFieldCount += 1
        }
        if merged.detectedPetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.detectedPetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.detectedPetName = incoming.detectedPetName
        }
        if merged.detectedPetInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.detectedPetInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.detectedPetInfo = incoming.detectedPetInfo
        }
        if Calendar.current.isDate(existing.reportDate, inSameDayAs: incoming.reportDate),
           isMidnightClock(existing.reportDate),
           !isMidnightClock(incoming.reportDate) {
            merged.reportDate = incoming.reportDate
            stats.updatedHeaderFieldCount += 1
        }

        // 2. 检验指标：匹配并保留已有非空数值，仅补全空缺字段，并在合适位置插入新增指标
        let labOutcome = mergeLabItems(existing: existing.labItems, incoming: incoming.labItems)
        merged.labItems = labOutcome.items
        stats.preservedItemCount = labOutcome.preservedItemCount
        stats.filledFieldCount = labOutcome.filledFieldCount
        stats.addedItemCount = labOutcome.addedItemCount

        // 3. 影像/文本所见与临床印象：保留原有并补充缺失条目
        let findingOutcome = mergeFindings(existing: existing.findings, incoming: incoming.findings)
        merged.findings = findingOutcome.items
        stats.addedFindingCount = findingOutcome.addedCount

        merged.impressions = appendUniqueTextEntries(existing: existing.impressions, incoming: incoming.impressions)
        merged.clinicalHints = appendUniqueTextEntries(existing: existing.clinicalHints, incoming: incoming.clinicalHints)

        let incomingNote = incoming.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !incomingNote.isEmpty {
            if merged.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                merged.note = incomingNote
            } else if !merged.note.contains(incomingNote) {
                merged.note = "\(merged.note)\n\(incomingNote)"
            }
        }

        let incomingRaw = incoming.rawOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !incomingRaw.isEmpty {
            if merged.rawOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                merged.rawOCRText = incomingRaw
            } else if !merged.rawOCRText.contains(incomingRaw) {
                merged.rawOCRText = "\(merged.rawOCRText)\n\n--- 补充扫描原文 ---\n\(incomingRaw)"
            }
        }

        if !appendedAttachments.isEmpty {
            let existingIDs = Set(merged.attachments.map(\.id))
            for att in appendedAttachments where !existingIDs.contains(att.id) {
                merged.attachments.append(att)
            }
        }

        return (merged, stats)
    }

    private static func hasSubstantiveContentForDuplicateCheck(_ report: MedicalReport) -> Bool {
        if !report.labItems.isEmpty || !report.findings.isEmpty || !report.impressions.isEmpty {
            return true
        }
        if normalizedReportNumberParts(report.reportNumber).base.count >= 5 {
            return true
        }
        let titleInfo = normalizedExamTitleCore(report.title)
        return !titleInfo.core.isEmpty && !titleInfo.isGeneric
    }

    private static func isMidnightClock(_ date: Date) -> Bool {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) == 0 && (comps.minute ?? 0) == 0
    }

    private static func normalizedReportNumberParts(_ raw: String) -> (full: String, base: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return ("", "") }
        let stripSeparators: (String) -> String = { text in
            String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        }
        let full = stripSeparators(trimmed)
        let base: String
        if let parenIdx = trimmed.firstIndex(where: { $0 == "(" || $0 == "（" }) {
            let prefix = stripSeparators(String(trimmed[..<parenIdx]))
            base = prefix.count >= 5 ? prefix : full
        } else {
            base = full
        }
        return (full, base)
    }

    private static func normalizedExamTitleCore(_ raw: String) -> (norm: String, core: String, isGeneric: Bool) {
        let norm = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: #"[·•・\s]+"#, with: "", options: .regularExpression)
        guard !norm.isEmpty else { return ("", "", true) }

        var core = norm
        let genericSuffixes = [
            "检测报告单", "检验报告单", "检查报告单", "分析报告单",
            "检测报告", "检验报告", "检查报告", "分析报告",
            "报告单", "检验单", "检查单", "化验单", "报告"
        ]
        for suffix in genericSuffixes where core.hasSuffix(suffix) && core.count > suffix.count {
            core = String(core.dropLast(suffix.count))
            break
        }

        let genericCores: Set<String> = [
            "", "检测", "检验", "检查", "化验", "分析",
            "其他", "其他检测", "免疫/炎症快检", "免疫炎症快检",
            "荧光免疫", "荧光免疫分析", "荧光免疫定量分析", "荧光免疫定量",
            "血常规/形态学", "生化/血气", "尿检/便检", "超声影像", "dr/ct影像"
        ]
        let isGeneric = genericCores.contains(norm) || genericCores.contains(core)
        return (norm, core, isGeneric)
    }

    private static func normalizedIndicatorName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"[\s\(\)（）·•・\.\-_]+"#, with: "", options: .regularExpression)
    }

    private static func effectiveCanonicalKey(for item: LabIndicatorItem) -> String? {
        let noiseNames: Set<String> = [
            "检测项目", "检验项目", "项目名称", "检测项目(中/英文)", "中/英文", "参数指标", "橙蜂项目"
        ]
        let cleanName = item.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let cleanCode = item.code.trimmingCharacters(in: .whitespacesAndNewlines)
        if noiseNames.contains(cleanName) && cleanCode.isEmpty {
            return nil
        }

        let catalogCanon = LabIndicatorCatalog.canonicalCode(code: cleanCode, name: cleanName)
        let candidate = catalogCanon.isEmpty ? item.canonicalCode : catalogCanon
        var normalized = candidate
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
        let legacyCodeAliases: [String: String] = [
            "GLO": "GLOB",
            "NEUN": "NEU#",
            "NST約": "NST#",
            "NSTN": "NST#",
            "NSG8": "NSG#",
            "NSGN": "NSG#",
            "NSHI": "NSH#",
            "NSH1": "NSH#",
            "SLYMN": "SLYM#",
            "LLYMN": "LLYM#",
            "AWBC8": "AWBC#"
        ]
        if let mapped = legacyCodeAliases[normalized] {
            normalized = mapped
        }
        if !normalized.isEmpty {
            return normalized
        }
        let fallback = normalizedIndicatorName(cleanName)
        return fallback.isEmpty ? nil : fallback
    }

    private static func examCompatibility(
        between lhs: MedicalReport,
        and rhs: MedicalReport
    ) -> (compatible: Bool, overlapRatio: Double, specificTitleMatch: Bool, findingsMatch: Bool) {
        let catCompatible = (lhs.category == rhs.category) || lhs.category == .other || rhs.category == .other
        guard catCompatible else {
            return (false, 0, false, false)
        }

        let titleL = normalizedExamTitleCore(lhs.title)
        let titleR = normalizedExamTitleCore(rhs.title)
        let titleOverlap = !titleL.core.isEmpty && !titleR.core.isEmpty
            && (titleL.core == titleR.core
                || (Swift.min(titleL.core.count, titleR.core.count) >= 4
                    && (titleL.core.contains(titleR.core) || titleR.core.contains(titleL.core)))
                || (Swift.min(titleL.core.count, titleR.core.count) >= 4
                    && (titleL.norm.contains(titleR.core) || titleR.norm.contains(titleL.core))))
        let specificTitleMatch = titleOverlap && !titleL.isGeneric && !titleR.isGeneric

        let keysL = Set(lhs.labItems.compactMap { effectiveCanonicalKey(for: $0) })
        let keysR = Set(rhs.labItems.compactMap { effectiveCanonicalKey(for: $0) })

        var overlapRatio = 0.0
        if !keysL.isEmpty && !keysR.isEmpty {
            let intersection = keysL.intersection(keysR)
            let minCount = Swift.min(keysL.count, keysR.count)
            overlapRatio = Double(intersection.count) / Double(Swift.max(1, minCount))

            // 同一诊所同日常见多项不同单项快检（如 TT4 vs cCRP 同叫"荧光免疫分析报告"）：若指标完全零重叠且非明确分页同标题大表，则不强行合并
            if intersection.isEmpty && !specificTitleMatch {
                return (false, 0, false, false)
            }
            if intersection.isEmpty && Swift.min(keysL.count, keysR.count) <= 2 && titleL.isGeneric && titleR.isGeneric {
                return (false, 0, false, false)
            }
        }

        let organsL = Set(lhs.findings.map(\.organOrRegion).filter { !$0.isEmpty })
        let organsR = Set(rhs.findings.map(\.organOrRegion).filter { !$0.isEmpty })
        let findingsMatch: Bool
        if !lhs.findings.isEmpty && !rhs.findings.isEmpty {
            let organOverlap = !organsL.isEmpty && !organsR.isEmpty && !organsL.intersection(organsR).isEmpty
            findingsMatch = titleOverlap || organOverlap
        } else if (lhs.category.isImagingCategory || rhs.category.isImagingCategory) && (!lhs.findings.isEmpty || !rhs.findings.isEmpty) {
            findingsMatch = titleOverlap || specificTitleMatch
        } else {
            findingsMatch = false
        }

        return (true, overlapRatio, specificTitleMatch, findingsMatch)
    }

    private static func mergeLabItems(
        existing: [LabIndicatorItem],
        incoming: [LabIndicatorItem]
    ) -> (items: [LabIndicatorItem], preservedItemCount: Int, filledFieldCount: Int, addedItemCount: Int) {
        if existing.isEmpty {
            return (incoming, 0, 0, incoming.count)
        }
        if incoming.isEmpty {
            return (existing, existing.count, 0, 0)
        }

        var usedExisting = Set<Int>()
        var incomingToExisting: [Int: Int] = [:]
        var existingToIncoming: [Int: Int] = [:]

        for (inIdx, inItem) in incoming.enumerated() {
            if let exIdx = itemMatchCandidateIndex(inItem, in: existing, usedIndices: usedExisting) {
                usedExisting.insert(exIdx)
                incomingToExisting[inIdx] = exIdx
                existingToIncoming[exIdx] = inIdx
            }
        }

        var preservedCount = 0
        var totalFilledFields = 0
        var mergedExistingByIndex: [Int: LabIndicatorItem] = [:]

        for (exIdx, exItem) in existing.enumerated() {
            if let inIdx = existingToIncoming[exIdx] {
                let outcome = mergeSingleLabItem(existing: exItem, incoming: incoming[inIdx])
                mergedExistingByIndex[exIdx] = outcome.item
                totalFilledFields += outcome.filledCount
                if !exItem.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    preservedCount += 1
                }
            } else {
                mergedExistingByIndex[exIdx] = exItem
                if !exItem.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    preservedCount += 1
                }
            }
        }

        // 若新扫比旧扫更完整且有重合锚点（例如原先33项漏成1项，重扫出33项），按新表自然行序插入缺漏项并保留所有原有项
        if incoming.count > existing.count && !incomingToExisting.isEmpty {
            var leadingUnmatched: [LabIndicatorItem] = []
            var trailingAfterMatch: [Int: [LabIndicatorItem]] = [:]
            var lastMatchedExIdx: Int? = nil

            for exIdx in existing.indices {
                guard let mergedItem = mergedExistingByIndex[exIdx] else { continue }
                if existingToIncoming[exIdx] != nil {
                    lastMatchedExIdx = exIdx
                } else if let anchor = lastMatchedExIdx {
                    trailingAfterMatch[anchor, default: []].append(mergedItem)
                } else {
                    leadingUnmatched.append(mergedItem)
                }
            }

            var ordered: [LabIndicatorItem] = leadingUnmatched
            var addedCount = 0
            for inIdx in incoming.indices {
                if let exIdx = incomingToExisting[inIdx],
                   let mergedItem = mergedExistingByIndex[exIdx] {
                    ordered.append(mergedItem)
                    if let tail = trailingAfterMatch[exIdx] {
                        ordered.append(contentsOf: tail)
                    }
                } else {
                    ordered.append(incoming[inIdx])
                    addedCount += 1
                }
            }
            return (ordered, preservedCount, totalFilledFields, addedCount)
        } else {
            var ordered = existing.indices.compactMap { mergedExistingByIndex[$0] }
            var addedCount = 0
            for (inIdx, inItem) in incoming.enumerated() where incomingToExisting[inIdx] == nil {
                ordered.append(inItem)
                addedCount += 1
            }
            return (ordered, preservedCount, totalFilledFields, addedCount)
        }
    }

    private static func itemMatchCandidateIndex(
        _ incoming: LabIndicatorItem,
        in existing: [LabIndicatorItem],
        usedIndices: Set<Int>
    ) -> Int? {
        let inPrefix = normalizedIndexPrefix(incoming.indexPrefix)
        let inKey = effectiveCanonicalKey(for: incoming)
        let inName = normalizedIndicatorName(incoming.name)

        // 1. 同编号前缀 + 同规范键或同名
        if !inPrefix.isEmpty {
            for (idx, ex) in existing.enumerated() where !usedIndices.contains(idx) {
                let exPrefix = normalizedIndexPrefix(ex.indexPrefix)
                guard !exPrefix.isEmpty && exPrefix == inPrefix else { continue }
                let exKey = effectiveCanonicalKey(for: ex)
                let exName = normalizedIndicatorName(ex.name)
                if (inKey != nil && exKey == inKey) || (!inName.isEmpty && exName == inName) {
                    return idx
                }
            }
        }

        // 2. 同规范缩写键（若双方都有明确且冲突的分组序号如 1-2 vs 4-2，则不错误合并）
        if let inKey {
            for (idx, ex) in existing.enumerated() where !usedIndices.contains(idx) {
                guard effectiveCanonicalKey(for: ex) == inKey else { continue }
                let exPrefix = normalizedIndexPrefix(ex.indexPrefix)
                if !inPrefix.isEmpty && !exPrefix.isEmpty && inPrefix != exPrefix {
                    let inGroup = inPrefix.split(separator: "-").first
                    let exGroup = exPrefix.split(separator: "-").first
                    if inGroup != exGroup {
                        continue
                    }
                }
                return idx
            }
        }

        // 3. 名称兜底匹配
        if !inName.isEmpty {
            for (idx, ex) in existing.enumerated() where !usedIndices.contains(idx) {
                if normalizedIndicatorName(ex.name) == inName {
                    return idx
                }
            }
        }

        return nil
    }

    private static func normalizedIndexPrefix(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".、 "))
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "－", with: "-")
    }

    private static func mergeSingleLabItem(
        existing: LabIndicatorItem,
        incoming: LabIndicatorItem
    ) -> (item: LabIndicatorItem, filledCount: Int) {
        var merged = existing
        var filledCount = 0

        if merged.indexPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.indexPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.indexPrefix = incoming.indexPrefix
            filledCount += 1
        }
        if merged.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.code = incoming.code
            filledCount += 1
        }
        if merged.canonicalCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let resolvedCanon = incoming.canonicalCode.isEmpty
                ? LabIndicatorCatalog.canonicalCode(code: merged.code, name: merged.name)
                : incoming.canonicalCode
            if !resolvedCanon.isEmpty {
                merged.canonicalCode = resolvedCanon
            }
        }
        if merged.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.name = incoming.name
            filledCount += 1
        }
        if merged.sectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.sectionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.sectionName = incoming.sectionName
            filledCount += 1
        }

        // 严格保留已有检测值（包含用户手动修改过的结果）；仅在原值为空时补全
        var shouldReevaluateFlag = false
        if merged.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.valueText = incoming.valueText
            merged.numericValue = incoming.numericValue ?? LabIndicatorItem.parseNumericValue(incoming.valueText)
            filledCount += 1
            shouldReevaluateFlag = true
        }
        if merged.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.unit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.unit = incoming.unit
            filledCount += 1
        }
        if merged.referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.referenceText = incoming.referenceText
            let parsedRange = LabIndicatorItem.parseReferenceRange(incoming.referenceText)
            merged.refMin = incoming.refMin ?? parsedRange.min
            merged.refMax = incoming.refMax ?? parsedRange.max
            filledCount += 1
            shouldReevaluateFlag = true
        }
        if merged.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !incoming.conclusion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            merged.conclusion = incoming.conclusion
            filledCount += 1
            shouldReevaluateFlag = true
        }

        if shouldReevaluateFlag {
            merged.recalculateFlag(keepingManualReviewOverride: true)
        }
        return (merged, filledCount)
    }

    private static func mergeFindings(
        existing: [ReportFindingItem],
        incoming: [ReportFindingItem]
    ) -> (items: [ReportFindingItem], addedCount: Int) {
        if existing.isEmpty {
            return (incoming, incoming.count)
        }
        var result = existing
        var added = 0
        for item in incoming {
            let normIdx = normalizedIndexPrefix(item.indexNumber)
            let normContent = normalizedIndicatorName(item.content)
            if let matchIdx = result.firstIndex(where: { ex in
                let exIdx = normalizedIndexPrefix(ex.indexNumber)
                let exContent = normalizedIndicatorName(ex.content)
                if !normContent.isEmpty && !exContent.isEmpty && (exContent == normContent || exContent.contains(normContent) || normContent.contains(exContent)) {
                    return true
                }
                if !normIdx.isEmpty && exIdx == normIdx && (ex.organOrRegion == item.organOrRegion || ex.organOrRegion.isEmpty || item.organOrRegion.isEmpty) {
                    return true
                }
                return false
            }) {
                if result[matchIdx].indexNumber.isEmpty && !item.indexNumber.isEmpty {
                    result[matchIdx].indexNumber = item.indexNumber
                }
                if result[matchIdx].organOrRegion.isEmpty && !item.organOrRegion.isEmpty {
                    result[matchIdx].organOrRegion = item.organOrRegion
                }
                if result[matchIdx].measurements.isEmpty && !item.measurements.isEmpty {
                    result[matchIdx].measurements = item.measurements
                }
            } else {
                result.append(item)
                added += 1
            }
        }
        return (result, added)
    }

    private static func appendUniqueTextEntries(existing: [String], incoming: [String]) -> [String] {
        var result = existing
        var seenNorm = existing.map { normalizedIndicatorName($0) }
        for text in incoming {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let norm = normalizedIndicatorName(trimmed)
            guard !norm.isEmpty else { continue }
            let alreadyCovered = seenNorm.contains { $0 == norm || $0.contains(norm) || norm.contains($0) }
            if !alreadyCovered {
                result.append(trimmed)
                seenNorm.append(norm)
            }
        }
        return result
    }

    struct SpecimenDescriptor: Equatable, Hashable {
        let key: String
        let label: String
    }

    static func normalizedSpecimen(
        sampleType: String,
        category: MedicalReportCategory = .other,
        title: String = "",
        items: [LabIndicatorItem] = []
    ) -> SpecimenDescriptor {
        var cleaned = sampleType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: #"\s*\(\s*(?:1x|\d+:\d+|稀释|原液)\s*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = cleaned.lowercased()

        if !lower.isEmpty {
            if lower.contains("动脉血") || lower.contains("arterial") {
                return SpecimenDescriptor(key: "arterial_blood", label: "动脉血")
            }
            if lower.contains("静脉血") || lower.contains("venous") {
                return SpecimenDescriptor(key: "venous_blood", label: "静脉血")
            }
            if lower.contains("血浆") || lower.contains("plasma") {
                return SpecimenDescriptor(key: "plasma", label: "血浆")
            }
            if lower.contains("血清") || lower.contains("serum") {
                return SpecimenDescriptor(key: "serum", label: "血清")
            }
            if lower.contains("全血") || lower.contains("edta") || lower.contains("抗凝血") || lower.contains("末梢血") || lower.contains("血液") || lower == "血" {
                return SpecimenDescriptor(key: "whole_blood", label: "全血")
            }
            if lower.contains("胸水") || lower.contains("胸腔积液") {
                return SpecimenDescriptor(key: "pleural_fluid", label: "胸水")
            }
            if lower.contains("腹水") || lower.contains("腹腔积液") {
                return SpecimenDescriptor(key: "ascitic_fluid", label: "腹水")
            }
            if lower.contains("积液") || lower.contains("穿刺液") || lower.contains("脑脊液") || lower.contains("关节液") || lower.contains("体液") {
                return SpecimenDescriptor(key: "body_fluid", label: "体液/穿刺液")
            }
            if lower.contains("粪") || lower.contains("大便") || lower.contains("稀便") || (lower.contains("便") && !lower.contains("尿")) || lower.contains("肛拭子") {
                return SpecimenDescriptor(key: "feces", label: "粪便")
            }
            if lower.contains("尿") {
                return SpecimenDescriptor(key: "urine", label: "尿液")
            }
            if lower.contains("血气") {
                return SpecimenDescriptor(key: "blood_gas", label: "血气样本")
            }
            if lower.contains("耳") || lower.contains("眼") || lower.contains("鼻") || lower.contains("皮肤") || lower.contains("拭子") || lower.contains("分泌物") || lower.contains("组织") {
                return SpecimenDescriptor(key: "swab_tissue", label: "分泌物/拭子")
            }
            if lower.contains("未标明") || lower.contains("未知") {
                return SpecimenDescriptor(key: "unspecified", label: "未标明标本")
            }
            return SpecimenDescriptor(key: "custom_\(lower)", label: cleaned)
        }

        // 未填写样本类型时，仅在报告特征非常明确时安全推断，防止不同标本混用
        let titleLower = title.lowercased()
        let unitBlob = items.map(\.unit).joined(separator: " ").lowercased()
        if titleLower.contains("粪") || titleLower.contains("便检") || unitBlob.contains("个/ug") || unitBlob.contains("/lpf") {
            return SpecimenDescriptor(key: "feces", label: "粪便")
        }
        if titleLower.contains("尿") || titleLower.contains("尿沉渣") {
            return SpecimenDescriptor(key: "urine", label: "尿液")
        }
        if category == .bloodMorphology || titleLower.contains("血常规") || titleLower.contains("血液形态学") {
            return SpecimenDescriptor(key: "whole_blood", label: "全血")
        }
        return SpecimenDescriptor(key: "unspecified", label: "未标明标本")
    }

    static func normalizedSpecimen(for report: MedicalReport) -> SpecimenDescriptor {
        normalizedSpecimen(
            sampleType: report.sampleType,
            category: report.category,
            title: report.title,
            items: report.labItems
        )
    }

    static func parseTrackedIndicatorEntry(_ raw: String) -> (canonicalKey: String, specimenLabel: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }
        if let sep = trimmed.range(of: "::") {
            let keyPart = String(trimmed[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let specPart = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanKey = PetFeedingStore.normalizedTrackedIndicatorKey(keyPart)
            let normSpec = specPart.isEmpty ? nil : normalizedSpecimen(sampleType: specPart).label
            return (cleanKey, normSpec)
        }
        return (PetFeedingStore.normalizedTrackedIndicatorKey(trimmed), nil)
    }

    static func formatTrackedIndicatorEntry(canonicalKey: String, specimenLabel: String?) -> String {
        let cleanKey = PetFeedingStore.normalizedTrackedIndicatorKey(canonicalKey)
        guard !cleanKey.isEmpty else { return "" }
        guard let specRaw = specimenLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !specRaw.isEmpty else {
            return cleanKey
        }
        let spec = normalizedSpecimen(sampleType: specRaw)
        return "\(cleanKey)::\(spec.label)"
    }

    struct TrackedIndicatorSnapshot: Identifiable {
        let id: String
        let rawEntry: String
        let canonicalKey: String
        let specimenKey: String
        let specimenLabel: String?
        let displayTitle: String
        let shortCode: String
        let latestValueText: String?
        let unit: String
        let referenceText: String
        let flag: IndicatorFlag?
        let latestDate: Date?
        let pointCount: Int
        let deltaText: String?
        let latestReportID: UUID?
        let series: LabTrendSeries?
    }

    struct IndicatorCatalogOption: Identifiable {
        let id: String
        let canonicalKey: String
        let specimenKey: String
        let specimenLabel: String
        let shortCode: String
        let displayTitle: String
        let latestValueText: String?
        let unit: String
        let flag: IndicatorFlag?
        let latestDate: Date?
        let recordCount: Int
    }

    static func resolvedIndicatorCanonicalKey(for item: LabIndicatorItem) -> String {
        let dynamic = LabIndicatorCatalog.canonicalCode(code: item.code, name: item.name)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !dynamic.isEmpty {
            return dynamic
        }
        let stored = item.canonicalCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty {
            return stored
        }
        return item.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func trackedDisplayTitle(forKey rawKey: String) -> (shortCode: String, title: String) {
        let parsed = parseTrackedIndicatorEntry(rawKey)
        let key = parsed.canonicalKey
        guard !key.isEmpty else { return (rawKey, rawKey) }
        let displayCode = LabIndicatorCatalog.preferredDisplayCode(forCanonical: key)
        if let cn = LabIndicatorCatalog.preferredChineseName(forCanonical: key) {
            if !displayCode.isEmpty && !cn.localizedCaseInsensitiveContains(displayCode) {
                return (displayCode, "\(cn) (\(displayCode))")
            }
            return (displayCode.isEmpty ? key : displayCode, cn)
        }
        return (displayCode.isEmpty ? key : displayCode, displayCode.isEmpty ? key : displayCode)
    }

    /// 根据宠物保存的「关注指标」生成最新快照（按采样标本隔离展示，不混合不同标本的数值）
    func trackedIndicatorSnapshots(for pet: PetProfile) -> [TrackedIndicatorSnapshot] {
        guard !pet.trackedIndicatorCodes.isEmpty else { return [] }
        let petReports = reports(for: pet.id) // 已按 reportDate 降序
        let allSeries = labTrendSeries(for: pet.id)

        var seenIds = Set<String>()
        var results: [TrackedIndicatorSnapshot] = []

        for rawEntry in pet.trackedIndicatorCodes {
            let parsed = Self.parseTrackedIndicatorEntry(rawEntry)
            let key = parsed.canonicalKey
            guard !key.isEmpty else { continue }
            let targetSpec = parsed.specimenLabel.map { Self.normalizedSpecimen(sampleType: $0) }

            // 找出匹配的 (report, item, specimen) 与对应的 trendSeries
            struct SpecBucket {
                let spec: SpecimenDescriptor
                var latestReportItem: (report: MedicalReport, item: LabIndicatorItem)?
                var count: Int = 0
                var series: LabTrendSeries?
            }
            var specBuckets: [String: SpecBucket] = [:]
            var specOrder: [String] = []

            for report in petReports {
                let repSpec = Self.normalizedSpecimen(for: report)
                if let targetSpec, repSpec.key != targetSpec.key {
                    continue
                }
                for item in report.labItems {
                    let itemKey = Self.resolvedIndicatorCanonicalKey(for: item)
                    let matches = itemKey.caseInsensitiveCompare(key) == .orderedSame
                        || item.code.caseInsensitiveCompare(key) == .orderedSame
                        || item.name.caseInsensitiveCompare(key) == .orderedSame
                    guard matches else { continue }

                    if specBuckets[repSpec.key] == nil {
                        specOrder.append(repSpec.key)
                        specBuckets[repSpec.key] = SpecBucket(
                            spec: repSpec,
                            latestReportItem: (report, item),
                            count: 1,
                            series: allSeries.first {
                                ($0.canonicalCode.caseInsensitiveCompare(key) == .orderedSame
                                    || $0.id.lowercased().hasPrefix("\(key.lowercased())::"))
                                    && $0.specimenKey == repSpec.key
                            }
                        )
                    } else {
                        specBuckets[repSpec.key]?.count += 1
                    }
                }
            }

            if specOrder.isEmpty {
                let specKey = targetSpec?.key ?? "any"
                let uniqueId = "\(key.lowercased())::\(specKey)"
                guard seenIds.insert(uniqueId).inserted else { continue }
                let catalogInfo = Self.trackedDisplayTitle(forKey: key)
                results.append(TrackedIndicatorSnapshot(
                    id: uniqueId,
                    rawEntry: rawEntry,
                    canonicalKey: key,
                    specimenKey: specKey,
                    specimenLabel: targetSpec?.label,
                    displayTitle: catalogInfo.title,
                    shortCode: catalogInfo.shortCode,
                    latestValueText: nil,
                    unit: "",
                    referenceText: "",
                    flag: nil,
                    latestDate: nil,
                    pointCount: 0,
                    deltaText: nil,
                    latestReportID: nil,
                    series: nil
                ))
            } else {
                for specKey in specOrder {
                    guard let bucket = specBuckets[specKey] else { continue }
                    let uniqueId = "\(key.lowercased())::\(specKey)"
                    guard seenIds.insert(uniqueId).inserted else { continue }

                    let catalogInfo = Self.trackedDisplayTitle(forKey: key)
                    let shortCode: String
                    let displayTitle: String
                    if let item = bucket.latestReportItem?.item {
                        shortCode = item.shortKey.isEmpty ? catalogInfo.shortCode : item.shortKey
                        displayTitle = item.displayTitle
                    } else if let s = bucket.series {
                        shortCode = s.canonicalCode
                        displayTitle = s.displayName
                    } else {
                        shortCode = catalogInfo.shortCode
                        displayTitle = catalogInfo.title
                    }

                    let latestPoint = bucket.series?.latestPoint
                    let latestValueText = bucket.latestReportItem?.item.valueText ?? latestPoint?.valueText
                    let unit = bucket.latestReportItem?.item.unit ?? latestPoint?.unit ?? bucket.series?.unit ?? ""
                    let referenceText = bucket.latestReportItem?.item.referenceText ?? latestPoint?.referenceText ?? ""
                    let flag = bucket.latestReportItem?.item.flag ?? latestPoint?.flag
                    let latestDate = bucket.latestReportItem?.report.reportDate ?? latestPoint?.date
                    let pointCount = Swift.max(bucket.series?.points.count ?? 0, bucket.count)
                    let latestReportID = bucket.latestReportItem?.report.id ?? latestPoint?.reportID

                    results.append(TrackedIndicatorSnapshot(
                        id: uniqueId,
                        rawEntry: rawEntry,
                        canonicalKey: key,
                        specimenKey: specKey,
                        specimenLabel: bucket.spec.label,
                        displayTitle: displayTitle,
                        shortCode: shortCode,
                        latestValueText: latestValueText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : latestValueText,
                        unit: unit,
                        referenceText: referenceText,
                        flag: flag,
                        latestDate: latestDate,
                        pointCount: pointCount,
                        deltaText: bucket.series?.deltaText,
                        latestReportID: latestReportID,
                        series: bucket.series
                    ))
                }
            }
        }
        return results
    }

    /// 汇总该宠物历史报告里出现过的所有「指标 × 采样标本」组合
    func availableIndicatorOptions(for petID: UUID) -> [IndicatorCatalogOption] {
        let petReports = reports(for: petID)
        struct Bucket {
            let key: String
            let specimen: SpecimenDescriptor
            let latestItem: LabIndicatorItem
            let latestDate: Date
            var count: Int
        }
        var buckets: [String: Bucket] = [:]

        for report in petReports {
            let repSpec = Self.normalizedSpecimen(for: report)
            for item in report.labItems {
                let key = Self.resolvedIndicatorCanonicalKey(for: item)
                guard !key.isEmpty else { continue }
                let norm = PetFeedingStore.normalizedTrackedIndicatorKey(key)
                guard !norm.isEmpty else { continue }
                let bucketKey = "\(norm.lowercased())::\(repSpec.key)"
                if var existing = buckets[bucketKey] {
                    existing.count += 1
                    buckets[bucketKey] = existing
                } else {
                    buckets[bucketKey] = Bucket(
                        key: norm,
                        specimen: repSpec,
                        latestItem: item,
                        latestDate: report.reportDate,
                        count: 1
                    )
                }
            }
        }

        return buckets.values.map { bucket in
            let fallback = Self.trackedDisplayTitle(forKey: bucket.key)
            let shortCode = bucket.latestItem.shortKey.isEmpty ? fallback.shortCode : bucket.latestItem.shortKey
            let valClean = bucket.latestItem.valueText.trimmingCharacters(in: .whitespacesAndNewlines)
            return IndicatorCatalogOption(
                id: "\(bucket.key.lowercased())::\(bucket.specimen.key)",
                canonicalKey: bucket.key,
                specimenKey: bucket.specimen.key,
                specimenLabel: bucket.specimen.label,
                shortCode: shortCode,
                displayTitle: bucket.latestItem.displayTitle,
                latestValueText: valClean.isEmpty ? nil : valClean,
                unit: bucket.latestItem.unit,
                flag: bucket.latestItem.flag,
                latestDate: bucket.latestDate,
                recordCount: bucket.count
            )
        }.sorted { lhs, rhs in
            let lhsAbn = lhs.flag?.isAbnormal == true
            let rhsAbn = rhs.flag?.isAbnormal == true
            if lhsAbn != rhsAbn {
                return lhsAbn && !rhsAbn
            }
            if lhs.recordCount != rhs.recordCount {
                return lhs.recordCount > rhs.recordCount
            }
            if lhs.displayTitle != rhs.displayTitle {
                return lhs.displayTitle < rhs.displayTitle
            }
            return lhs.specimenLabel < rhs.specimenLabel
        }
    }

    /// 最近一次异常且「该宠物已关注」的指标摘要（供宠物健康摘要卡展示）。
    /// 关注关系按宠物隔离，绝不读取其他宠物的关注列表；未关注任何指标时返回空。
    func recentHighlightedIndicators(for pet: PetProfile, limit: Int = 6) -> [(report: MedicalReport, item: LabIndicatorItem)] {
        let trackedEntries: [(key: String, specimenKey: String?)] = pet.trackedIndicatorCodes.compactMap { raw -> (key: String, specimenKey: String?)? in
            let parsed = Self.parseTrackedIndicatorEntry(raw)
            let key = parsed.canonicalKey
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            guard !key.isEmpty else { return nil }
            let specKey = parsed.specimenLabel.map { Self.normalizedSpecimen(sampleType: $0).key }
            return (key, specKey)
        }
        guard !trackedEntries.isEmpty else { return [] }

        var collected: [(report: MedicalReport, item: LabIndicatorItem)] = []
        var seenCodes = Set<String>()
        for report in reports(for: pet.id) {
            let spec = Self.normalizedSpecimen(for: report)
            for item in report.abnormalLabItems {
                let key = Self.resolvedIndicatorCanonicalKey(for: item)
                let lowerKey = key.lowercased()
                let lowerCode = item.code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let lowerName = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isTrackedByThisPet = trackedEntries.contains { entry in
                    let keyMatches = entry.key == lowerKey
                        || (!lowerCode.isEmpty && entry.key == lowerCode)
                        || (!lowerName.isEmpty && entry.key == lowerName)
                    guard keyMatches else { return false }
                    if let trackedSpec = entry.specimenKey {
                        return trackedSpec == spec.key
                    }
                    return true
                }
                guard isTrackedByThisPet else { continue }
                let dedupKey = "\(lowerKey)::\(spec.key)"
                if seenCodes.insert(dedupKey).inserted {
                    collected.append((report, item))
                    if collected.count >= limit {
                        return collected
                    }
                }
            }
        }
        return collected
    }

    func activeMedications(for petID: UUID) -> [MedicationEntry] {
        visits(for: petID)
            .flatMap(\.medications)
            .filter(\.isOngoing)
    }

    func upcomingRemindersSummary(for petID: UUID) -> [(visitID: UUID, title: String, date: Date, linkedReminderID: String?)] {
        var items: [(UUID, String, Date, String?)] = []
        let todayStart = Calendar.current.startOfDay(for: Date())
        for visit in visits(for: petID) {
            if let followUp = visit.followUpDate, followUp >= todayStart {
                let label = visit.followUpNote.isEmpty ? "\(visit.title) · 复诊" : visit.followUpNote
                items.append((visit.id, label, followUp, visit.followUpReminderID))
            }
            if let nextPreventive = visit.preventive?.nextDueDate, nextPreventive >= todayStart {
                let prod = visit.preventive?.productName ?? ""
                let cat = visit.preventive?.category.label ?? "疫苗/驱虫"
                let label = prod.isEmpty ? "下次\(cat)" : "下次\(cat)：\(prod)"
                items.append((visit.id, label, nextPreventive, visit.preventive?.linkedReminderID))
            }
        }
        return items.sorted { $0.2 < $1.2 }
    }

    // MARK: - Mutations: Visits

    @discardableResult
    func saveVisit(_ visit: MedicalVisit) -> MedicalVisit {
        var cleaned = visit
        cleaned.dayKey = PetFeedingStore.dayKey(for: visit.visitDate)
        cleaned.title = visit.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.title.isEmpty {
            cleaned.title = cleaned.hospitalName.isEmpty ? cleaned.eventType.label : "\(cleaned.hospitalName) \(cleaned.eventType.label)"
        }
        cleaned.hospitalName = visit.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.doctorName = visit.doctorName.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.updatedAt = Date()

        if let idx = visits.firstIndex(where: { $0.id == cleaned.id }) {
            visits[idx] = cleaned
        } else {
            visits.insert(cleaned, at: 0)
        }
        save()
        return cleaned
    }

    func deleteVisit(id: UUID, deleteAttachedReports: Bool = false) {
        if deleteAttachedReports {
            let toRemove = reports.filter { $0.visitID == id }
            for rep in toRemove {
                removeAttachmentDirectory(for: rep.id)
            }
            reports.removeAll { $0.visitID == id }
        } else {
            for idx in reports.indices where reports[idx].visitID == id {
                reports[idx].visitID = nil
            }
        }
        removeAttachmentDirectory(for: id)
        visits.removeAll { $0.id == id }
        save()
    }

    // MARK: - Mutations: Reports & Auto-Merge

    /// 保存检测报告，并按策略自动归并到同日同医院就诊记录（或单独新建就诊记录）
    @discardableResult
    func saveReport(
        _ report: MedicalReport,
        mergeIntoVisitID: UUID? = nil,
        autoMergeSameDayHospital: Bool = true
    ) -> MedicalReport {
        var resolvedReport = report
        resolvedReport.title = report.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if resolvedReport.title.isEmpty {
            resolvedReport.title = report.category.label
        }
        resolvedReport.hospitalName = report.hospitalName.trimmingCharacters(in: .whitespacesAndNewlines)
        resolvedReport.doctorName = report.doctorName.trimmingCharacters(in: .whitespacesAndNewlines)

        // 若已经关联有效就诊则保留，否则按同日同医院策略自动归并或新建
        if let explicitVisitID = mergeIntoVisitID,
           let vIdx = visits.firstIndex(where: { $0.id == explicitVisitID }) {
            resolvedReport.visitID = explicitVisitID
            if visits[vIdx].hospitalName.isEmpty && !resolvedReport.hospitalName.isEmpty {
                visits[vIdx].hospitalName = resolvedReport.hospitalName
            }
            if visits[vIdx].doctorName.isEmpty && !resolvedReport.doctorName.isEmpty {
                visits[vIdx].doctorName = resolvedReport.doctorName
            }
            visits[vIdx].updatedAt = Date()
        } else if let currentVisitID = resolvedReport.visitID,
                  let vIdx = visits.firstIndex(where: { $0.id == currentVisitID }) {
            if visits[vIdx].hospitalName.isEmpty && !resolvedReport.hospitalName.isEmpty {
                visits[vIdx].hospitalName = resolvedReport.hospitalName
            }
            if visits[vIdx].doctorName.isEmpty && !resolvedReport.doctorName.isEmpty {
                visits[vIdx].doctorName = resolvedReport.doctorName
            }
            if visits[vIdx].diagnosis.isEmpty && !resolvedReport.impressions.isEmpty {
                visits[vIdx].diagnosis = resolvedReport.impressions.joined(separator: "；")
            }
            visits[vIdx].updatedAt = Date()
        } else if autoMergeSameDayHospital,
                  let existing = matchingVisitForAutoMerge(
                    petID: resolvedReport.petID,
                    date: resolvedReport.reportDate,
                    hospitalName: resolvedReport.hospitalName
                  ),
                  let vIdx = visits.firstIndex(where: { $0.id == existing.id }) {
            resolvedReport.visitID = existing.id
            if visits[vIdx].hospitalName.isEmpty && !resolvedReport.hospitalName.isEmpty {
                visits[vIdx].hospitalName = resolvedReport.hospitalName
            }
            if visits[vIdx].doctorName.isEmpty && !resolvedReport.doctorName.isEmpty {
                visits[vIdx].doctorName = resolvedReport.doctorName
            }
            // 若现有诊断为空而报告有印象，顺手补充到诊断摘要
            if visits[vIdx].diagnosis.isEmpty && !resolvedReport.impressions.isEmpty {
                visits[vIdx].diagnosis = resolvedReport.impressions.joined(separator: "；")
            }
            visits[vIdx].updatedAt = Date()
        } else {
            // 新建同日就诊卡片承接本次扫描报告
            let visitTitle = resolvedReport.hospitalName.isEmpty
                ? resolvedReport.title
                : "\(resolvedReport.hospitalName) · 检查就诊"
            let newVisit = MedicalVisit(
                petID: resolvedReport.petID,
                visitDate: resolvedReport.reportDate,
                eventType: .checkup,
                title: visitTitle,
                hospitalName: resolvedReport.hospitalName,
                doctorName: resolvedReport.doctorName,
                diagnosis: resolvedReport.impressions.joined(separator: "；")
            )
            resolvedReport.visitID = newVisit.id
            visits.insert(newVisit, at: 0)
        }

        if let idx = reports.firstIndex(where: { $0.id == resolvedReport.id }) {
            reports[idx] = resolvedReport
        } else {
            reports.insert(resolvedReport, at: 0)
        }

        save()
        return resolvedReport
    }

    func deleteReport(id: UUID) {
        removeAttachmentDirectory(for: id)
        reports.removeAll { $0.id == id }
        save()
    }

    /// 把某份报告从原就诊拆出成独立就诊卡片
    func detachReportToOwnVisit(reportID: UUID) {
        guard let rIdx = reports.firstIndex(where: { $0.id == reportID }) else { return }
        let report = reports[rIdx]
        let newVisit = MedicalVisit(
            petID: report.petID,
            visitDate: report.reportDate,
            eventType: .checkup,
            title: report.title,
            hospitalName: report.hospitalName,
            doctorName: report.doctorName,
            diagnosis: report.impressions.joined(separator: "；")
        )
        reports[rIdx].visitID = newVisit.id
        visits.insert(newVisit, at: 0)
        save()
    }

    // MARK: - Attachment File Storage

    static func attachmentsBaseDirectory() -> URL? {
        let fileManager = FileManager.default
        let baseDir: URL?
        if let groupContainer = TransparentBackgroundStore.appGroupContainerURL {
            baseDir = groupContainer.appendingPathComponent("medical/attachments", isDirectory: true)
        } else {
            baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("MouseMemoMedical/attachments", isDirectory: true)
        }
        guard let dir = baseDir else { return nil }
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func attachmentURL(for attachment: MedicalAttachment, ownerID: UUID) -> URL? {
        Self.attachmentsBaseDirectory()?
            .appendingPathComponent(ownerID.uuidString, isDirectory: true)
            .appendingPathComponent(attachment.fileName)
    }

    func attachmentExists(_ attachment: MedicalAttachment, ownerID: UUID) -> Bool {
        guard let url = attachmentURL(for: attachment, ownerID: ownerID) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // MARK: - 覆盖导入前的附件快照

    private static let attachmentSnapshotPrefix = "attachments-snapshot-"

    /// 最近一次「全量覆盖」导入前留存的附件快照目录名；合并导入或没有可留存的附件时为 nil
    private(set) var lastAttachmentSnapshotName: String? = nil

    /// 删除超过保留期的附件快照，启动时调用
    func purgeExpiredAttachmentSnapshots() {
        guard let baseDir = Self.attachmentsBaseDirectory() else { return }
        DataFileRecovery.purgeSnapshots(
            in: baseDir.deletingLastPathComponent(),
            prefix: Self.attachmentSnapshotPrefix,
            keepingOnlyLatest: false
        )
    }

    /// 把现有附件目录整体改名为新的快照，并清掉更早的快照（只保留最近一份）。
    /// 没有附件或改名失败时返回 nil
    private static func makeAttachmentSnapshot(from baseDir: URL) -> URL? {
        let fileManager = FileManager.default
        let parent = baseDir.deletingLastPathComponent()
        DataFileRecovery.purgeSnapshots(
            in: parent,
            prefix: Self.attachmentSnapshotPrefix,
            keepingOnlyLatest: true
        )

        guard let items = try? fileManager.contentsOfDirectory(atPath: baseDir.path),
              !items.isEmpty else { return nil }
        let snapshotDir = parent.appendingPathComponent(
            DataFileRecovery.snapshotDirectoryName(prefix: Self.attachmentSnapshotPrefix),
            isDirectory: true
        )
        do {
            try fileManager.moveItem(at: baseDir, to: snapshotDir)
            return snapshotDir
        } catch {
            return nil
        }
    }

    func loadAttachmentImage(_ attachment: MedicalAttachment, ownerID: UUID) -> UIImage? {
        guard attachment.kind == .image,
              let url = attachmentURL(for: attachment, ownerID: ownerID),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }

    /// 优先用 ImageIO 直接解码缩略图并走内存缓存，避免列表滑动反复解码整张大图
    func loadAttachmentThumbnail(
        _ attachment: MedicalAttachment,
        ownerID: UUID,
        maxDimension: CGFloat = 320
    ) -> UIImage? {
        guard attachment.kind == .image,
              let url = attachmentURL(for: attachment, ownerID: ownerID),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        let cacheKey = "\(ownerID.uuidString)/\(attachment.id.uuidString)/\(Int(maxDimension))" as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) {
            return cached
        }

        let thumb: UIImage?
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                thumb = UIImage(cgImage: cgImage)
            } else {
                thumb = UIImage(contentsOfFile: url.path).map { Self.downsampledImageForStorage($0, maxDimension: maxDimension) }
            }
        } else {
            thumb = UIImage(contentsOfFile: url.path).map { Self.downsampledImageForStorage($0, maxDimension: maxDimension) }
        }

        if let thumb {
            thumbnailCache.setObject(thumb, forKey: cacheKey)
        }
        return thumb
    }

    func saveImageAttachments(
        _ images: [UIImage],
        ownerID: UUID,
        existingAttachments: [MedicalAttachment] = [],
        role: AttachmentRole? = nil
    ) -> [MedicalAttachment] {
        let startOrdinal = existingAttachments.count
        let items = images.enumerated().map { idx, img in
            (image: img, caption: "第 \(startOrdinal + idx + 1) 页", createdAt: Date())
        }
        return writeImageAttachments(
            items,
            ownerID: ownerID,
            existingAttachments: existingAttachments,
            role: role,
            maxDimension: 2200,
            compressionQuality: 0.82,
            deduplicate: true,
            autoNumberPageCaptions: true
        )
    }

    func saveSymptomImageAttachments(
        _ items: [(image: UIImage, caption: String, createdAt: Date)],
        ownerID: UUID
    ) -> [MedicalAttachment] {
        writeImageAttachments(
            items,
            ownerID: ownerID,
            existingAttachments: [],
            role: .symptom,
            maxDimension: 1800,
            compressionQuality: 0.80,
            deduplicate: false,
            autoNumberPageCaptions: false
        )
    }

    private func writeImageAttachments(
        _ items: [(image: UIImage, caption: String, createdAt: Date)],
        ownerID: UUID,
        existingAttachments: [MedicalAttachment],
        role: AttachmentRole?,
        maxDimension: CGFloat,
        compressionQuality: CGFloat,
        deduplicate: Bool,
        autoNumberPageCaptions: Bool
    ) -> [MedicalAttachment] {
        guard !items.isEmpty, let base = Self.attachmentsBaseDirectory() else { return [] }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: ownerDir, withIntermediateDirectories: true)

        var existingDatas: [Data] = deduplicate ? existingAttachments.compactMap { att in
            guard att.kind == .image else { return nil }
            let url = ownerDir.appendingPathComponent(att.fileName)
            return try? Data(contentsOf: url)
        } : []

        var saved: [MedicalAttachment] = []
        let startOrdinal = existingAttachments.count
        for item in items {
            let resized = Self.downsampledImageForStorage(item.image, maxDimension: maxDimension)
            guard let data = resized.jpegData(compressionQuality: compressionQuality) else { continue }
            if deduplicate && existingDatas.contains(data) {
                continue
            }
            let attachmentID = UUID()
            let fileName = "\(attachmentID.uuidString).jpg"
            let fileURL = ownerDir.appendingPathComponent(fileName)
            do {
                try data.write(to: fileURL, options: .atomic)
            } catch {
                continue
            }
            if deduplicate {
                existingDatas.append(data)
            }
            let resolvedCaption: String
            if autoNumberPageCaptions {
                resolvedCaption = "第 \(startOrdinal + saved.count + 1) 页"
            } else {
                resolvedCaption = item.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            saved.append(MedicalAttachment(
                id: attachmentID,
                fileName: fileName,
                kind: .image,
                role: role,
                pageCount: 1,
                caption: resolvedCaption,
                createdAt: item.createdAt
            ))
        }
        return saved
    }

    func removeAttachmentFiles(_ attachmentsToRemove: [MedicalAttachment], ownerID: UUID) {
        guard !attachmentsToRemove.isEmpty,
              let base = Self.attachmentsBaseDirectory() else {
            return
        }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        for att in attachmentsToRemove {
            let fileURL = ownerDir.appendingPathComponent(att.fileName)
            try? FileManager.default.removeItem(at: fileURL)
        }
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: ownerDir.path),
           remaining.isEmpty {
            try? FileManager.default.removeItem(at: ownerDir)
        }
    }

    func attachmentsStorageSummary() -> (fileCount: Int, sizeDescription: String) {
        guard let base = Self.attachmentsBaseDirectory(),
              let enumerator = FileManager.default.enumerator(
                at: base,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
              ) else {
            return (0, "0 KB")
        }
        var count = 0
        var totalBytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                continue
            }
            count += 1
            totalBytes += Int64(values.fileSize ?? 0)
        }
        return (count, Self.formatByteSize(totalBytes))
    }

    static func formatByteSize(_ totalBytes: Int64) -> String {
        if totalBytes <= 0 {
            return "0 KB"
        }
        if totalBytes < 1024 * 1024 {
            let kb = Swift.max(1, Int((Double(totalBytes) / 1024.0).rounded()))
            return "\(kb) KB"
        }
        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }

    func containsIdenticalPDF(_ sourceURL: URL, in existingAttachments: [MedicalAttachment], ownerID: UUID) -> Bool {
        let pdfAttachments = existingAttachments.filter { $0.kind == .pdf }
        guard !pdfAttachments.isEmpty,
              let base = Self.attachmentsBaseDirectory() else {
            return false
        }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: sourceURL), !data.isEmpty else {
            return false
        }
        for att in pdfAttachments {
            let url = ownerDir.appendingPathComponent(att.fileName)
            if let existingData = try? Data(contentsOf: url), existingData == data {
                return true
            }
        }
        return false
    }

    func savePDFAttachment(from sourceURL: URL, ownerID: UUID, pageCount: Int) -> MedicalAttachment? {
        guard let base = Self.attachmentsBaseDirectory() else { return nil }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: ownerDir, withIntermediateDirectories: true)

        let attachmentID = UUID()
        let fileName = "\(attachmentID.uuidString).pdf"
        let destURL = ownerDir.appendingPathComponent(fileName)

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }
        guard let data = try? Data(contentsOf: sourceURL) else { return nil }
        do {
            try data.write(to: destURL, options: .atomic)
            return MedicalAttachment(
                id: attachmentID,
                fileName: fileName,
                kind: .pdf,
                pageCount: pageCount,
                caption: "原始 PDF (\(pageCount) 页)"
            )
        } catch {
            return nil
        }
    }

    /// 接收来自微信「用其他应用打开」或系统分享的 PDF 文件，转存至沙盒临时目录供扫描弹窗直接解析
    @MainActor
    @discardableResult
    func stageIncomingPDF(from sourceURL: URL) -> Bool {
        guard sourceURL.isFileURL else { return false }

        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let extIsPDF = sourceURL.pathExtension.lowercased() == "pdf"
        let typeIsPDF = (try? sourceURL.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .pdf) ?? false

        guard let data = try? Data(contentsOf: sourceURL), !data.isEmpty else {
            if extIsPDF || typeIsPDF {
                incomingPDFError = "无法读取传入的 PDF 文件，请先在微信中打开预览确认下载完成后再转发。"
                return true
            }
            return false
        }

        let pdfMagic = Data("%PDF-".utf8)
        let hasPDFHeader = data.prefix(pdfMagic.count) == pdfMagic
        guard extIsPDF || typeIsPDF || hasPDFHeader else {
            return false
        }

        let rawBaseName = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBaseName = rawBaseName.isEmpty ? "导入报告" : rawBaseName
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("IncomingPDF", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let destURL = stagingDir.appendingPathComponent("\(safeBaseName).pdf")
            try data.write(to: destURL, options: .atomic)

            // 清理系统拷贝进 Documents/Inbox 的原始临时副本
            if let docsInbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
                .appendingPathComponent("Inbox", isDirectory: true)
                .standardizedFileURL,
               sourceURL.standardizedFileURL.path.hasPrefix(docsInbox.path) {
                try? FileManager.default.removeItem(at: sourceURL)
            }

            incomingPDFError = nil
            pendingIncomingPDF = IncomingMedicalPDF(url: destURL, originalFileName: safeBaseName)
            return true
        } catch {
            incomingPDFError = "转存 PDF 失败：\(error.localizedDescription)"
            return true
        }
    }

    private func removeAttachmentDirectory(for ownerID: UUID) {
        guard let base = Self.attachmentsBaseDirectory() else { return }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: ownerDir)
    }

    /// 从二进制数据按目标长边直接解码下采样（避免先解码 48MP 全图占用峰值内存）
    static func downsampledImage(from data: Data, maxDimension: CGFloat = 1800) -> UIImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension)
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        return UIImage(data: data).map { downsampledImageForStorage($0, maxDimension: maxDimension) }
    }

    static func downsampledImageForStorage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = Swift.max(size.width, size.height)
        guard longest > 0 else { return image }
        let needsResize = longest > maxDimension
        let needsOrientationFix = image.imageOrientation != .up
        guard needsResize || needsOrientationFix else { return image }

        let scale = needsResize ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    // MARK: - Metadata JSON Export & Import

    var storageLocationDescription: String {
        if TransparentBackgroundStore.isAppGroupAvailable {
            return "App Group 共享容器 (medical/pet-medical-v1.json)"
        }
        return "App 沙盒目录 (MouseMemoMedical/pet-medical-v1.json)"
    }

    func defaultBackupFilename() -> String {
        "随手备忘-宠物病史元数据备份-\(PetFeedingStore.dayKey(for: Date()))"
    }

    func defaultFullBackupFilename() -> String {
        "随手备忘-宠物病史完整备份-\(PetFeedingStore.dayKey(for: Date()))"
    }

    func exportBackupData(pets: [PetProfile]) throws -> Data {
        let patches = pets.map {
            PetMedicalProfilePatch(
                petID: $0.id,
                petName: $0.name,
                sex: $0.sex,
                breed: $0.breed,
                ageText: $0.ageText,
                birthDate: $0.birthDate,
                allergies: $0.allergies,
                chronicConditions: $0.chronicConditions,
                trackedIndicatorCodes: $0.trackedIndicatorCodes
            )
        }
        let payload = PetMedicalBackupPayload(
            formatVersion: 1,
            exportedAt: Date(),
            visits: visits,
            reports: reports,
            petMedicalProfiles: patches
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    func makeTemporaryBackupFileURL(pets: [PetProfile]) -> URL? {
        guard let data = try? exportBackupData(pets: pets) else { return nil }
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(defaultBackupFilename()).json")
        do {
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    func parseBackup(from data: Data) throws -> PetMedicalBackupPayload {
        try Self.decodeBackupPayload(from: data)
    }

    /// 按当前格式、旧时间格式依次尝试解码；供单元测试直接调用
    static func decodeBackupPayload(from data: Data) throws -> PetMedicalBackupPayload {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        if let decoded = try? isoDecoder.decode(PetMedicalBackupPayload.self, from: data) {
            return decoded
        }

        let defaultDecoder = JSONDecoder()
        if let decoded = try? defaultDecoder.decode(PetMedicalBackupPayload.self, from: data) {
            return decoded
        }

        throw PetMedicalBackupError.invalidFormat
    }

    // MARK: - Full Backup Bundle (.zip with Attachments)

    func prepareFullBackupSnapshot(
        pets: [PetProfile]
    ) throws -> (jsonData: Data, attachmentEntries: [(archivePath: String, sourceURL: URL)], outputURL: URL) {
        let jsonData = try exportBackupData(pets: pets)
        var attachmentEntries: [(archivePath: String, sourceURL: URL)] = []
        var seenPaths = Set<String>()

        func collect(attachments: [MedicalAttachment], ownerID: UUID) {
            for att in attachments {
                let archivePath = "attachments/\(ownerID.uuidString)/\(att.fileName)"
                guard !seenPaths.contains(archivePath),
                      let url = attachmentURL(for: att, ownerID: ownerID),
                      FileManager.default.fileExists(atPath: url.path) else {
                    continue
                }
                seenPaths.insert(archivePath)
                attachmentEntries.append((archivePath: archivePath, sourceURL: url))
            }
        }

        for visit in visits {
            collect(attachments: visit.attachments, ownerID: visit.id)
        }
        for report in reports {
            collect(attachments: report.attachments, ownerID: report.id)
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(defaultFullBackupFilename()).zip")
        return (jsonData, attachmentEntries, outputURL)
    }

    nonisolated static func writeFullBackupZip(
        jsonData: Data,
        attachmentEntries: [(archivePath: String, sourceURL: URL)],
        outputURL: URL
    ) throws -> FullMedicalBackupExportResult {
        let writer = try PetMedicalZipArchive.Writer(outputURL: outputURL)
        try writer.addData(jsonData, archivePath: "pet-medical-backup.json", compress: true)
        for entry in attachmentEntries {
            try writer.addFile(at: entry.sourceURL, archivePath: entry.archivePath, compress: false)
        }
        try writer.finalize()

        let fileSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return FullMedicalBackupExportResult(
            fileURL: outputURL,
            fileSizeBytes: fileSize,
            attachmentCount: attachmentEntries.count
        )
    }

    nonisolated static func parseFullBackupArchive(from archiveURL: URL) throws -> ParsedFullMedicalBackup {
        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("MedicalBackupImport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        do {
            var manifestData: Data? = nil
            var manifestDepth = Int.max
            var stagedPaths = Set<String>()

            try PetMedicalZipArchive.readEntries(from: archiveURL) { archivePath, data in
                let components = archivePath.split(separator: "/").map(String.init)
                guard let first = components.first,
                      first != "__MACOSX",
                      components.last != ".DS_Store" else {
                    return
                }

                if components.last == "pet-medical-backup.json" && components.count <= 2 {
                    if components.count < manifestDepth {
                        manifestData = data
                        manifestDepth = components.count
                    }
                    return
                }

                if let attIdx = components.firstIndex(of: "attachments"),
                   components.count == attIdx + 3 {
                    let ownerStr = components[attIdx + 1]
                    let fileName = components[attIdx + 2]
                    guard UUID(uuidString: ownerStr) != nil, !fileName.isEmpty else {
                        return
                    }
                    let ownerDir = stagingDir.appendingPathComponent(ownerStr, isDirectory: true)
                    try fm.createDirectory(at: ownerDir, withIntermediateDirectories: true)
                    let destURL = ownerDir.appendingPathComponent(fileName)
                    try data.write(to: destURL, options: .atomic)
                    stagedPaths.insert("\(ownerStr)/\(fileName)")
                }
            }

            guard let resolvedManifestData = manifestData else {
                throw PetMedicalBackupError.missingManifestInArchive
            }
            let payload = try decodeBackupPayload(from: resolvedManifestData)
            return ParsedFullMedicalBackup(
                payload: payload,
                attachmentCount: stagedPaths.count,
                stagingDirectoryURL: stagingDir,
                stagedAttachmentRelativePaths: stagedPaths
            )
        } catch {
            try? fm.removeItem(at: stagingDir)
            throw error
        }
    }

    func cleanupStagedFullBackup(_ backup: ParsedFullMedicalBackup?) {
        guard let dir = backup?.stagingDirectoryURL else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func applyFullBackup(
        _ backup: ParsedFullMedicalBackup,
        mode: BackupImportMode,
        feedingStore: PetFeedingStore
    ) -> (restoredFiles: Int, missingReferencedFiles: Int) {
        defer {
            cleanupStagedFullBackup(backup)
        }

        let fm = FileManager.default
        let stagingDir = backup.stagingDirectoryURL
        guard let baseDir = Self.attachmentsBaseDirectory() else {
            applyBackup(backup.payload, mode: mode, feedingStore: feedingStore)
            return (0, 0)
        }

        var restoredCount = 0
        var missingCount = 0

        func restoreFiles(for attachments: [MedicalAttachment], ownerID: UUID, overwriteMissingOnly: Bool) {
            let ownerFolder = ownerID.uuidString
            let destOwnerDir = baseDir.appendingPathComponent(ownerFolder, isDirectory: true)
            for att in attachments {
                let stagedFile = stagingDir
                    .appendingPathComponent(ownerFolder, isDirectory: true)
                    .appendingPathComponent(att.fileName)
                let destFile = destOwnerDir.appendingPathComponent(att.fileName)

                if overwriteMissingOnly && fm.fileExists(atPath: destFile.path) {
                    continue
                }
                guard fm.fileExists(atPath: stagedFile.path) else {
                    missingCount += 1
                    continue
                }
                try? fm.createDirectory(at: destOwnerDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destFile.path) {
                    try? fm.removeItem(at: destFile)
                }
                if (try? fm.copyItem(at: stagedFile, to: destFile)) != nil {
                    restoredCount += 1
                }
            }
        }

        lastAttachmentSnapshotName = nil
        switch mode {
        case .replaceAll:
            // 现有附件先整体挪进快照再恢复：包里没带附件、或复制中途失败时，原文件都还在快照里。
            // 没能留快照时不删现有附件，只让同名文件被覆盖
            lastAttachmentSnapshotName = Self.makeAttachmentSnapshot(from: baseDir)?.lastPathComponent
            for visit in backup.payload.visits {
                restoreFiles(for: visit.attachments, ownerID: visit.id, overwriteMissingOnly: false)
            }
            for report in backup.payload.reports {
                restoreFiles(for: report.attachments, ownerID: report.id, overwriteMissingOnly: false)
            }
        case .mergeByID:
            let existingVisitIDs = Set(visits.map(\.id))
            for visit in visits {
                restoreFiles(for: visit.attachments, ownerID: visit.id, overwriteMissingOnly: true)
            }
            for visit in backup.payload.visits where !existingVisitIDs.contains(visit.id) {
                restoreFiles(for: visit.attachments, ownerID: visit.id, overwriteMissingOnly: true)
            }

            let existingReportIDs = Set(reports.map(\.id))
            for report in reports {
                restoreFiles(for: report.attachments, ownerID: report.id, overwriteMissingOnly: true)
            }
            for report in backup.payload.reports where !existingReportIDs.contains(report.id) {
                restoreFiles(for: report.attachments, ownerID: report.id, overwriteMissingOnly: true)
            }
        }

        applyBackup(backup.payload, mode: mode, feedingStore: feedingStore)
        thumbnailCache.removeAllObjects()
        return (restoredCount, missingCount)
    }

    func applyBackup(_ payload: PetMedicalBackupPayload, mode: BackupImportMode, feedingStore: PetFeedingStore) {
        switch mode {
        case .replaceAll:
            visits = payload.visits
            reports = payload.reports
        case .mergeByID:
            var existingVisitIDs = Set(visits.map(\.id))
            for visit in payload.visits where !existingVisitIDs.contains(visit.id) {
                visits.append(visit)
                existingVisitIDs.insert(visit.id)
            }

            var existingReportIDs = Set(reports.map(\.id))
            for report in payload.reports where !existingReportIDs.contains(report.id) {
                reports.append(report)
                existingReportIDs.insert(report.id)
            }
        }

        if let patches = payload.petMedicalProfiles {
            let previousSelected = feedingStore.selectedPetID
            for patch in patches {
                if let idx = feedingStore.pets.firstIndex(where: { $0.id == patch.petID }) {
                    var updated = feedingStore.pets[idx]
                    updated.sex = patch.sex
                    if !patch.breed.isEmpty { updated.breed = patch.breed }
                    if !patch.ageText.isEmpty { updated.ageText = patch.ageText }
                    if let birth = patch.birthDate { updated.birthDate = birth }
                    updated.allergies = Array(Set(updated.allergies + patch.allergies)).sorted()
                    updated.chronicConditions = Array(Set(updated.chronicConditions + patch.chronicConditions)).sorted()
                    if let restoredTracked = patch.trackedIndicatorCodes, !restoredTracked.isEmpty {
                        var merged = updated.trackedIndicatorCodes
                        var seenLower = Set(merged.map { $0.lowercased() })
                        for code in restoredTracked {
                            let clean = PetFeedingStore.normalizedTrackedIndicatorKey(code)
                            guard !clean.isEmpty else { continue }
                            if seenLower.insert(clean.lowercased()).inserted {
                                merged.append(clean)
                            }
                        }
                        updated.trackedIndicatorCodes = merged
                    }
                    feedingStore.savePet(updated)
                }
            }
            if let previousSelected {
                feedingStore.selectedPetID = previousSelected
            }
        }
        save()
    }

    // MARK: - Persistence

    private static func storageFileURL() -> URL? {
        let fileManager = FileManager.default
        let baseDir: URL?
        if let groupContainer = TransparentBackgroundStore.appGroupContainerURL {
            baseDir = groupContainer.appendingPathComponent("medical", isDirectory: true)
        } else {
            baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("MouseMemoMedical", isDirectory: true)
        }
        guard let dir = baseDir else { return nil }
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pet-medical-v1.json")
    }

    private func load() {
        guard let url = Self.storageFileURL(),
              FileManager.default.fileExists(atPath: url.path) else { return }
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            // 文件在却读不出（损坏，或旧版本写出的结构已无法解码）：改名留档，
            // 否则下一次保存会把它覆盖掉，原有数据再也找不回
            DataFileRecovery.quarantineUnreadableFile(at: url, moduleName: "宠物病史")
            return
        }
        self.visits = payload.visits
        self.reports = payload.reports
    }

    private func save() {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(visits: visits, reports: reports)
        guard let data = try? JSONEncoder().encode(payload) else {
            DataFileRecovery.setSaveFailure("宠物病史数据编码失败，本次修改未能保存", forModule: "宠物病史")
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            DataFileRecovery.setSaveFailure(nil, forModule: "宠物病史")
        } catch {
            // 磁盘满等情况下不能让界面看起来像已保存，留一条记录在设置页提示
            DataFileRecovery.setSaveFailure("宠物病史数据写入磁盘失败：\(error.localizedDescription)", forModule: "宠物病史")
        }
    }
}

// MARK: - PetFeedingStore + Tracked Medical Indicators (App Target Only)

extension PetFeedingStore {
    static func normalizedTrackedIndicatorKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let sep = trimmed.range(of: "::") {
            let keyPart = String(trimmed[..<sep.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let specPart = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let base = normalizedTrackedIndicatorKey(keyPart)
            guard !base.isEmpty else { return "" }
            if specPart.isEmpty { return base }
            let specLabel = PetMedicalStore.normalizedSpecimen(sampleType: specPart).label
            return "\(base)::\(specLabel)"
        }
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let resolved = hasCJK
            ? LabIndicatorCatalog.canonicalCode(code: "", name: trimmed)
            : LabIndicatorCatalog.canonicalCode(code: trimmed, name: trimmed)
        let candidate = resolved.isEmpty ? trimmed : resolved
        return candidate.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func trackedIndicatorCodes(for petID: UUID) -> [String] {
        pets.first(where: { $0.id == petID })?.trackedIndicatorCodes ?? []
    }

    func isTrackingIndicator(_ key: String, specimenLabel: String? = nil, for petID: UUID) -> Bool {
        let baseKey = PetMedicalStore.parseTrackedIndicatorEntry(key).canonicalKey
        guard !baseKey.isEmpty else { return false }
        let targetSpecKey = specimenLabel.map { PetMedicalStore.normalizedSpecimen(sampleType: $0).key }

        return trackedIndicatorCodes(for: petID).contains { entry in
            let parsed = PetMedicalStore.parseTrackedIndicatorEntry(entry)
            guard parsed.canonicalKey.caseInsensitiveCompare(baseKey) == .orderedSame else {
                return false
            }
            if let targetSpecKey, let entrySpec = parsed.specimenLabel {
                return PetMedicalStore.normalizedSpecimen(sampleType: entrySpec).key == targetSpecKey
            }
            return true
        }
    }

    func addTrackedIndicator(_ key: String, specimenLabel: String? = nil, for petID: UUID) {
        let parsedInput = PetMedicalStore.parseTrackedIndicatorEntry(key)
        let resolvedSpec = specimenLabel ?? parsedInput.specimenLabel
        let formatted = PetMedicalStore.formatTrackedIndicatorEntry(
            canonicalKey: parsedInput.canonicalKey,
            specimenLabel: resolvedSpec
        )
        guard !formatted.isEmpty else { return }
        let parsedFormatted = PetMedicalStore.parseTrackedIndicatorEntry(formatted)

        updateTrackedIndicators(for: petID) { codes in
            let alreadyExists = codes.contains { entry in
                let parsedEntry = PetMedicalStore.parseTrackedIndicatorEntry(entry)
                guard parsedEntry.canonicalKey.caseInsensitiveCompare(parsedFormatted.canonicalKey) == .orderedSame else {
                    return false
                }
                let entrySpecKey = parsedEntry.specimenLabel.map { PetMedicalStore.normalizedSpecimen(sampleType: $0).key }
                let targetSpecKey = parsedFormatted.specimenLabel.map { PetMedicalStore.normalizedSpecimen(sampleType: $0).key }
                return entrySpecKey == targetSpecKey
            }
            if !alreadyExists {
                codes.append(formatted)
            }
        }
    }

    func removeTrackedIndicator(_ key: String, specimenLabel: String? = nil, for petID: UUID) {
        let parsedInput = PetMedicalStore.parseTrackedIndicatorEntry(key)
        let baseKey = parsedInput.canonicalKey
        guard !baseKey.isEmpty else { return }
        let resolvedSpec = specimenLabel ?? parsedInput.specimenLabel
        let targetSpecKey = resolvedSpec.map { PetMedicalStore.normalizedSpecimen(sampleType: $0).key }
        let rawTrimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        updateTrackedIndicators(for: petID) { codes in
            codes.removeAll { entry in
                if entry.caseInsensitiveCompare(rawTrimmed) == .orderedSame && specimenLabel == nil {
                    return true
                }
                let parsedEntry = PetMedicalStore.parseTrackedIndicatorEntry(entry)
                guard parsedEntry.canonicalKey.caseInsensitiveCompare(baseKey) == .orderedSame else {
                    return false
                }
                guard let targetSpecKey else {
                    return true
                }
                if let entrySpec = parsedEntry.specimenLabel {
                    return PetMedicalStore.normalizedSpecimen(sampleType: entrySpec).key == targetSpecKey
                }
                // 通配条目也一并移除，确保点 ☆ 取消关注能生效
                return true
            }
        }
    }

    func toggleTrackedIndicator(_ key: String, specimenLabel: String? = nil, for petID: UUID) {
        if isTrackingIndicator(key, specimenLabel: specimenLabel, for: petID) {
            removeTrackedIndicator(key, specimenLabel: specimenLabel, for: petID)
        } else {
            addTrackedIndicator(key, specimenLabel: specimenLabel, for: petID)
        }
    }

    func setTrackedIndicators(_ keys: [String], for petID: UUID) {
        var seen = Set<String>()
        var deduped: [String] = []
        for raw in keys {
            let clean = Self.normalizedTrackedIndicatorKey(raw)
            guard !clean.isEmpty else { continue }
            let lower = clean.lowercased()
            if seen.insert(lower).inserted {
                deduped.append(clean)
            }
        }
        updateTrackedIndicators(for: petID) { codes in
            codes = deduped
        }
    }
}
