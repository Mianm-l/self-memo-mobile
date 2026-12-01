import Foundation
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
}

enum PetMedicalBackupError: LocalizedError {
    case invalidFormat

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "文件格式无法识别，请选择本 App 导出的宠物病史 JSON 备份。"
        }
    }
}

/// 本地持久化存储：管理多宠就诊/用药/疫苗病历、检测报告及附件文件
final class PetMedicalStore: ObservableObject {

    private struct StoragePayload: Codable {
        var visits: [MedicalVisit]
        var reports: [MedicalReport]
    }

    @Published var visits: [MedicalVisit] = []
    @Published var reports: [MedicalReport] = []
    @Published var pendingIncomingPDF: IncomingMedicalPDF? = nil
    @Published var incomingPDFError: String? = nil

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

    /// 最近一次带异常指标或关键结果的检测摘要（供宠物健康摘要卡展示）
    func recentHighlightedIndicators(for petID: UUID, limit: Int = 6) -> [(report: MedicalReport, item: LabIndicatorItem)] {
        var collected: [(report: MedicalReport, item: LabIndicatorItem)] = []
        var seenCodes = Set<String>()
        for report in reports(for: petID) {
            for item in report.abnormalLabItems {
                let key = item.canonicalCode.isEmpty ? item.name : item.canonicalCode
                if seenCodes.insert(key).inserted {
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

    func loadAttachmentImage(_ attachment: MedicalAttachment, ownerID: UUID) -> UIImage? {
        guard attachment.kind == .image,
              let url = attachmentURL(for: attachment, ownerID: ownerID),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }

    func saveImageAttachments(_ images: [UIImage], ownerID: UUID) -> [MedicalAttachment] {
        guard let base = Self.attachmentsBaseDirectory() else { return [] }
        let ownerDir = base.appendingPathComponent(ownerID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: ownerDir, withIntermediateDirectories: true)

        var saved: [MedicalAttachment] = []
        for (index, img) in images.enumerated() {
            let attachmentID = UUID()
            let fileName = "\(attachmentID.uuidString).jpg"
            let fileURL = ownerDir.appendingPathComponent(fileName)
            let resized = Self.downsampledImageForStorage(img, maxDimension: 2200)
            if let data = resized.jpegData(compressionQuality: 0.82) {
                try? data.write(to: fileURL, options: .atomic)
                saved.append(MedicalAttachment(
                    id: attachmentID,
                    fileName: fileName,
                    kind: .image,
                    pageCount: 1,
                    caption: "第 \(index + 1) 页"
                ))
            }
        }
        return saved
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

    private static func downsampledImageForStorage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = Swift.max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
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
                chronicConditions: $0.chronicConditions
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
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            return
        }
        self.visits = payload.visits
        self.reports = payload.reports
    }

    private func save() {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(visits: visits, reports: reports)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
