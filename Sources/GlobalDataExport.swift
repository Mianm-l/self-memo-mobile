import SwiftUI
import UniformTypeIdentifiers
import EventKit
import UIKit

// MARK: - 全量导出模型

/// 单模块导出概况，用于界面展示与 manifest.json
struct GlobalExportModuleInfo: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var itemCount: Int
    var unit: String
    var directory: String
    var files: [String]
    var note: String?

    var countText: String {
        "\(itemCount) \(unit)"
    }
}

struct GlobalExportManifest: Codable {
    var formatVersion: Int
    var appName: String
    var appVersion: String
    var buildNumber: String
    var deviceModel: String
    var systemVersion: String
    var exportedAt: Date
    var modules: [GlobalExportModuleInfo]
}

struct GlobalExportResult {
    var fileURL: URL
    var fileSizeBytes: Int64
    var modules: [GlobalExportModuleInfo]
    var attachmentCount: Int
    var audioCount: Int

    var sizeDescription: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var totalItemsDescription: String {
        modules
            .filter { $0.itemCount > 0 }
            .map { "\($0.title) \($0.countText)" }
            .joined(separator: " · ")
    }
}

/// 待写入 zip 的一个条目：要么是内存数据，要么是磁盘文件
struct GlobalExportFile: Sendable {
    var archivePath: String
    var data: Data?
    var sourceURL: URL?
    var compress: Bool
}

// MARK: - 模块内导出的中间结构

private struct HealthExportPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var devices: [CollarDevice]
    var summaries: [HealthSummary]
    var alerts: [HealthAlert]
}

private struct VoiceExportPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var memos: [VoiceMemoRecord]
}

struct ReminderExportRow: Codable {
    var listName: String
    var title: String
    var notes: String
    var dueDate: Date?
    var hasDueTime: Bool
    var isCompleted: Bool
    var completionDate: Date?
    var priority: Int
    var recurrence: String?
}

private struct ReminderExportPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var items: [ReminderExportRow]
}

// MARK: - 全量导出器

@MainActor
enum GlobalDataExporter {
    static let formatVersion = 1

    static func defaultFileName() -> String {
        "随手备忘-全量数据-\(PetFeedingStore.dayKey(for: Date()))"
    }

    static func build(
        feeding: PetFeedingStore,
        medical: PetMedicalStore,
        health: PetHealthStore,
        voice: VoiceMemoStore,
        includeVoiceAudio: Bool,
        includeMedicalAttachments: Bool
    ) async throws -> GlobalExportResult {
        var files: [GlobalExportFile] = []
        var modules: [GlobalExportModuleInfo] = []
        var attachmentCount = 0
        var audioCount = 0
        let exportedAt = Date()

        // 1. 宠物进食
        do {
            let data = try feeding.exportBackupData()
            let csv = GlobalCSV.feedingLogs(pets: feeding.pets, logs: feeding.logs)
            files.append(GlobalExportFile(
                archivePath: "01-宠物进食/宠物进食备份.json",
                data: data, sourceURL: nil, compress: true
            ))
            files.append(GlobalExportFile(
                archivePath: "01-宠物进食/喂食明细.csv",
                data: csv, sourceURL: nil, compress: true
            ))
            modules.append(GlobalExportModuleInfo(
                id: "feeding",
                title: "宠物进食",
                itemCount: feeding.logs.count,
                unit: "条记录",
                directory: "01-宠物进食",
                files: ["宠物进食备份.json（可回导）", "喂食明细.csv"],
                note: "\(feeding.pets.count) 只宠物 · \(feeding.foods.count) 个进食项目"
            ))
        } catch {
            modules.append(GlobalExportModuleInfo(
                id: "feeding", title: "宠物进食", itemCount: 0, unit: "条记录",
                directory: "01-宠物进食", files: [], note: "导出失败：\(error.localizedDescription)"
            ))
        }

        // 2. 宠物病史
        do {
            let pets = feeding.pets
            let data = try medical.exportBackupData(pets: pets)
            files.append(GlobalExportFile(
                archivePath: "02-宠物病史/宠物病史备份.json",
                data: data, sourceURL: nil, compress: true
            ))
            files.append(GlobalExportFile(
                archivePath: "02-宠物病史/就诊记录.csv",
                data: GlobalCSV.medicalVisits(pets: pets, visits: medical.visits),
                sourceURL: nil, compress: true
            ))
            files.append(GlobalExportFile(
                archivePath: "02-宠物病史/检验指标.csv",
                data: GlobalCSV.labItems(pets: pets, reports: medical.reports),
                sourceURL: nil, compress: true
            ))

            if includeMedicalAttachments,
               let snapshot = try? medical.prepareFullBackupSnapshot(pets: pets) {
                for entry in snapshot.attachmentEntries {
                    files.append(GlobalExportFile(
                        archivePath: "02-宠物病史/\(entry.archivePath)",
                        data: nil, sourceURL: entry.sourceURL, compress: false
                    ))
                }
                attachmentCount = snapshot.attachmentEntries.count
            }

            let labCount = medical.reports.reduce(0) { $0 + $1.labItems.count }
            modules.append(GlobalExportModuleInfo(
                id: "medical",
                title: "宠物病史",
                itemCount: medical.visits.count,
                unit: "条就诊",
                directory: "02-宠物病史",
                files: includeMedicalAttachments
                    ? ["宠物病史备份.json（可回导）", "就诊记录.csv", "检验指标.csv", "attachments/（症状图 / 药盒图 / 报告 PDF）"]
                    : ["宠物病史备份.json（可回导）", "就诊记录.csv", "检验指标.csv"],
                note: "\(medical.reports.count) 份报告 · \(labCount) 项指标 · \(attachmentCount) 个附件"
            ))
        } catch {
            modules.append(GlobalExportModuleInfo(
                id: "medical", title: "宠物病史", itemCount: 0, unit: "条就诊",
                directory: "02-宠物病史", files: [], note: "导出失败：\(error.localizedDescription)"
            ))
        }

        // 3. 健康监测
        let healthPayload = HealthExportPayload(
            formatVersion: formatVersion,
            exportedAt: exportedAt,
            devices: health.devices,
            summaries: health.summaries,
            alerts: health.alerts
        )
        if let data = try? GlobalDataExporter.encodeJSON(healthPayload) {
            files.append(GlobalExportFile(
                archivePath: "03-健康监测/健康监测数据.json",
                data: data, sourceURL: nil, compress: true
            ))
            modules.append(GlobalExportModuleInfo(
                id: "health",
                title: "健康监测",
                itemCount: health.summaries.count,
                unit: "只宠物数据",
                directory: "03-健康监测",
                files: ["健康监测数据.json"],
                note: "\(health.devices.count) 台项圈 · \(health.alerts.count) 条告警"
            ))
        }

        // 4. 语音备忘
        do {
            let payload = VoiceExportPayload(
                formatVersion: formatVersion,
                exportedAt: exportedAt,
                memos: voice.memos
            )
            let data = try GlobalDataExporter.encodeJSON(payload)
            files.append(GlobalExportFile(
                archivePath: "04-语音备忘/语音备忘索引.json",
                data: data, sourceURL: nil, compress: true
            ))

            for memo in voice.memos {
                let safeTitle = GlobalCSV.safeFileName(memo.title, fallback: memo.id.uuidString)
                files.append(GlobalExportFile(
                    archivePath: "04-语音备忘/转写文本/\(safeTitle)-\(memo.id.uuidString.prefix(8)).md",
                    data: Data(GlobalCSV.voiceMemoMarkdown(memo).utf8),
                    sourceURL: nil, compress: true
                ))

                guard includeVoiceAudio, let dir = voice.memoDirectory(for: memo.id) else { continue }
                let contents = (try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                for fileURL in contents where fileURL.hasDirectoryPath == false {
                    files.append(GlobalExportFile(
                        archivePath: "04-语音备忘/音频/\(memo.id.uuidString)/\(fileURL.lastPathComponent)",
                        data: nil, sourceURL: fileURL, compress: false
                    ))
                    audioCount += 1
                }
            }

            modules.append(GlobalExportModuleInfo(
                id: "voice",
                title: "语音备忘",
                itemCount: voice.memos.count,
                unit: "条备忘",
                directory: "04-语音备忘",
                files: includeVoiceAudio
                    ? ["语音备忘索引.json", "转写文本/（每条一份 .md）", "音频/（原始与增强音轨）"]
                    : ["语音备忘索引.json", "转写文本/（每条一份 .md）"],
                note: includeVoiceAudio ? "含 \(audioCount) 个音频文件" : "未包含音频原文件"
            ))
        } catch {
            modules.append(GlobalExportModuleInfo(
                id: "voice", title: "语音备忘", itemCount: 0, unit: "条备忘",
                directory: "04-语音备忘", files: [], note: "导出失败：\(error.localizedDescription)"
            ))
        }

        // 5. 今日待办（系统提醒事项）
        let reminders = await fetchAllReminders()
        if reminders.rows.isEmpty {
            modules.append(GlobalExportModuleInfo(
                id: "reminders",
                title: "待办清单",
                itemCount: 0,
                unit: "项待办",
                directory: "05-待办清单",
                files: [],
                note: reminders.authorized ? "当前没有提醒事项" : "未授权提醒事项，已跳过"
            ))
        } else {
            let payload = ReminderExportPayload(
                formatVersion: formatVersion,
                exportedAt: exportedAt,
                items: reminders.rows
            )
            if let data = try? GlobalDataExporter.encodeJSON(payload) {
                files.append(GlobalExportFile(
                    archivePath: "05-待办清单/待办清单.json",
                    data: data, sourceURL: nil, compress: true
                ))
                files.append(GlobalExportFile(
                    archivePath: "05-待办清单/待办清单.csv",
                    data: GlobalCSV.reminders(reminders.rows),
                    sourceURL: nil, compress: true
                ))
                let pending = reminders.rows.filter { !$0.isCompleted }.count
                modules.append(GlobalExportModuleInfo(
                    id: "reminders",
                    title: "待办清单",
                    itemCount: reminders.rows.count,
                    unit: "项待办",
                    directory: "05-待办清单",
                    files: ["待办清单.json", "待办清单.csv"],
                    note: "未完成 \(pending) 项 · 已完成 \(reminders.rows.count - pending) 项"
                ))
            }
        }

        // 6. 说明文件
        let readme = GlobalCSV.readme(modules: modules, exportedAt: exportedAt)
        files.append(GlobalExportFile(
            archivePath: "导出说明.md",
            data: Data(readme.utf8), sourceURL: nil, compress: true
        ))

        let manifest = GlobalExportManifest(
            formatVersion: formatVersion,
            appName: "MouseMemo 随手备忘",
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-",
            buildNumber: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-",
            deviceModel: UIDevice.current.model,
            systemVersion: UIDevice.current.systemVersion,
            exportedAt: exportedAt,
            modules: modules
        )
        let manifestData = try GlobalDataExporter.encodeJSON(manifest)
        files.insert(GlobalExportFile(
            archivePath: "manifest.json",
            data: manifestData, sourceURL: nil, compress: true
        ), at: 0)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(defaultFileName()).zip")
        let snapshotFiles = files
        let sizeBytes = try await Task.detached(priority: .userInitiated) {
            try GlobalDataExporter.writeArchive(files: snapshotFiles, outputURL: outputURL)
        }.value

        return GlobalExportResult(
            fileURL: outputURL,
            fileSizeBytes: sizeBytes,
            modules: modules,
            attachmentCount: attachmentCount,
            audioCount: audioCount
        )
    }

    // MARK: - 内部工具

    nonisolated static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    nonisolated static func writeArchive(files: [GlobalExportFile], outputURL: URL) throws -> Int64 {
        let writer = try PetMedicalZipArchive.Writer(outputURL: outputURL)
        for file in files {
            if let data = file.data {
                try writer.addData(data, archivePath: file.archivePath, compress: file.compress)
            } else if let sourceURL = file.sourceURL {
                try writer.addFile(at: sourceURL, archivePath: file.archivePath, compress: file.compress)
            }
        }
        try writer.finalize()
        let size = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        return size
    }

    private static func fetchAllReminders() async -> (rows: [ReminderExportRow], authorized: Bool) {
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else { return ([], false) }

        let store = EKEventStore()
        let calendars = store.calendars(for: .reminder)
        guard !calendars.isEmpty else { return ([], true) }

        let predicate = store.predicateForReminders(in: calendars)
        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        let calendar = Calendar(identifier: .gregorian)
        let rows: [ReminderExportRow] = reminders.compactMap { reminder in
            let listName = reminder.calendar?.title ?? "未命名分类"
            let dueDate = Self.resolveDueDate(reminder.dueDateComponents, calendar: calendar)
            let hasDueTime = reminder.dueDateComponents?.hour != nil
            let notes = reminder.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return ReminderExportRow(
                listName: listName.isEmpty ? "未命名分类" : listName,
                title: reminder.title ?? "",
                notes: notes,
                dueDate: dueDate,
                hasDueTime: hasDueTime,
                isCompleted: reminder.isCompleted,
                completionDate: reminder.completionDate,
                priority: reminder.priority,
                recurrence: RecurrenceEvaluator.summaryLabel(for: reminder.recurrenceRules)
            )
        }

        let sorted = rows.sorted { lhs, rhs in
            if lhs.listName != rhs.listName { return lhs.listName < rhs.listName }
            if let left = lhs.dueDate, let right = rhs.dueDate {
                if left != right { return left < right }
            } else if lhs.dueDate != nil {
                return true
            } else if rhs.dueDate != nil {
                return false
            }
            return lhs.title < rhs.title
        }
        return (sorted, true)
    }

    private static func resolveDueDate(_ comps: DateComponents?, calendar: Calendar) -> Date? {
        guard let comps else { return nil }
        if comps.hour == nil, let year = comps.year, let month = comps.month, let day = comps.day {
            return calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
        return comps.date ?? calendar.date(from: comps)
    }
}

// MARK: - CSV / Markdown 拼装

enum GlobalCSV {
    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func escape(_ value: String) -> String {
        guard value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// 加 BOM，Excel 打开中文不乱码
    static func sheet(_ rows: [[String]]) -> Data {
        let body = rows.map { $0.map(escape).joined(separator: ",") }.joined(separator: "\r\n")
        return Data(("\u{FEFF}" + body + "\r\n").utf8)
    }

    static func safeFileName(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? fallback : trimmed
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = base.components(separatedBy: illegal).joined(separator: "_")
        let limited = String(cleaned.prefix(40))
        return limited.isEmpty ? fallback : limited
    }

    private static func petName(_ pets: [PetProfile], _ id: UUID) -> String {
        pets.first(where: { $0.id == id })?.name ?? "未命名宠物"
    }

    // MARK: 进食

    static func feedingLogs(pets: [PetProfile], logs: [FeedingLogEntry]) -> Data {
        var rows: [[String]] = [[
            "宠物", "日期", "餐次", "食物", "类别", "克数(g)", "热量(kcal)",
            "蛋白质(g)", "脂肪(g)", "碳水(g)", "备注", "记录时间", "一次性"
        ]]
        for log in logs.sorted(by: { $0.createdAt < $1.createdAt }) {
            let factor = log.grams / 100.0
            rows.append([
                petName(pets, log.petID),
                log.dayKey,
                log.mealSlot.label,
                log.foodName,
                log.category.label,
                String(format: "%.1f", log.grams),
                String(format: "%.1f", log.kcalPer100g * factor),
                String(format: "%.2f", log.proteinPct * factor),
                String(format: "%.2f", log.fatPct * factor),
                String(format: "%.2f", log.carbPct * factor),
                log.note,
                dateTimeFormatter.string(from: log.createdAt),
                log.isOneTime ? "是" : "否"
            ])
        }
        return sheet(rows)
    }

    // MARK: 病史

    static func medicalVisits(pets: [PetProfile], visits: [MedicalVisit]) -> Data {
        var rows: [[String]] = [[
            "宠物", "就诊日期", "类型", "标题", "医院", "医生", "症状", "诊断",
            "治疗方案", "用药", "复诊日期", "复诊备注", "备注"
        ]]
        for visit in visits.sorted(by: { $0.visitDate < $1.visitDate }) {
            let medications = visit.medications
                .map { entry in
                    [entry.name, entry.dosage, entry.frequency]
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                }
                .filter { !$0.isEmpty }
                .joined(separator: "；")
            rows.append([
                petName(pets, visit.petID),
                dateFormatter.string(from: visit.visitDate),
                visit.eventType.label,
                visit.title,
                visit.hospitalName,
                visit.doctorName,
                visit.symptoms,
                visit.diagnosis,
                visit.treatmentPlan,
                medications,
                visit.followUpDate.map { dateFormatter.string(from: $0) } ?? "",
                visit.followUpNote,
                visit.note
            ])
        }
        return sheet(rows)
    }

    static func labItems(pets: [PetProfile], reports: [MedicalReport]) -> Data {
        var rows: [[String]] = [[
            "宠物", "报告日期", "报告标题", "项目", "缩写", "结果", "数值", "单位",
            "参考范围", "异常标记", "结论"
        ]]
        for report in reports.sorted(by: { $0.reportDate < $1.reportDate }) {
            for item in report.labItems {
                rows.append([
                    petName(pets, report.petID),
                    dateFormatter.string(from: report.reportDate),
                    report.title,
                    item.name,
                    item.code,
                    item.valueText,
                    item.numericValue.map { String(format: "%g", $0) } ?? "",
                    item.unit,
                    item.referenceText,
                    item.flag.label,
                    item.conclusion
                ])
            }
        }
        return sheet(rows)
    }

    // MARK: 待办

    static func reminders(_ items: [ReminderExportRow]) -> Data {
        var rows: [[String]] = [[
            "分类", "标题", "备注", "截止时间", "是否完成", "完成时间", "优先级", "重复规则"
        ]]
        for item in items {
            let due: String
            if let date = item.dueDate {
                due = item.hasDueTime
                    ? dateTimeFormatter.string(from: date)
                    : dateFormatter.string(from: date)
            } else {
                due = ""
            }
            rows.append([
                item.listName,
                item.title,
                item.notes,
                due,
                item.isCompleted ? "已完成" : "未完成",
                item.completionDate.map { dateTimeFormatter.string(from: $0) } ?? "",
                item.priority == 0 ? "无" : "\(item.priority)",
                item.recurrence ?? ""
            ])
        }
        return sheet(rows)
    }

    // MARK: 语音备忘

    static func voiceMemoMarkdown(_ memo: VoiceMemoRecord) -> String {
        var lines: [String] = []
        lines.append("# \(memo.title)")
        lines.append("")
        lines.append("- 记录时间：\(dateTimeFormatter.string(from: memo.createdAt))")
        lines.append("- 时长：\(formatDuration(memo.duration))")
        lines.append("- 来源：\(memo.sourceKind == .recorded ? "App 录制" : "外部导入")")
        if !memo.keywords.isEmpty {
            lines.append("- 关键词：\(memo.keywords.joined(separator: "、"))")
        }
        if !memo.speakers.isEmpty {
            lines.append("- 说话人：\(memo.speakers.map(\.name).joined(separator: "、"))")
        }
        lines.append("")

        if !memo.keyPoints.isEmpty {
            lines.append("## 要点")
            for point in memo.keyPoints {
                lines.append("- \(point.text)")
            }
            lines.append("")
        }

        if !memo.actionItems.isEmpty {
            lines.append("## 待办")
            for item in memo.actionItems {
                var suffix: [String] = []
                if !item.ownerHint.isEmpty { suffix.append("负责人：\(item.ownerHint)") }
                if !item.dueHint.isEmpty { suffix.append("时间：\(item.dueHint)") }
                let tail = suffix.isEmpty ? "" : "（\(suffix.joined(separator: " · "))）"
                lines.append("- [\(item.isDone ? "x" : " ")] \(item.title)\(tail)")
            }
            lines.append("")
        }

        lines.append("## 转写全文")
        lines.append("")
        if memo.utterances.isEmpty {
            lines.append(memo.fullTranscript.isEmpty ? "（暂无转写内容）" : memo.fullTranscript)
        } else {
            for utterance in memo.utterances {
                let speaker = memo.speakers.first(where: { $0.id == utterance.speakerID })?.name ?? "说话人"
                lines.append("**\(speaker)** [\(formatDuration(utterance.startTime))] \(utterance.text)")
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let minutes = total / 60
        let secs = total % 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    // MARK: 说明文件

    static func readme(modules: [GlobalExportModuleInfo], exportedAt: Date) -> String {
        var lines: [String] = []
        lines.append("# 随手备忘 · 全量数据导出")
        lines.append("")
        lines.append("导出时间：\(dateTimeFormatter.string(from: exportedAt))")
        lines.append("")
        lines.append("## 目录结构")
        lines.append("")
        for module in modules {
            lines.append("### \(module.directory)")
            lines.append("- 数量：\(module.countText)")
            if let note = module.note, !note.isEmpty {
                lines.append("- 说明：\(note)")
            }
            for file in module.files {
                lines.append("- 文件：\(file)")
            }
            lines.append("")
        }
        lines.append("## 回导提示")
        lines.append("")
        lines.append("- `01-宠物进食/宠物进食备份.json`：可在「宠物进食 → 导出与备份」中选择「从文件选择 JSON 备份恢复」。")
        lines.append("- `02-宠物病史/宠物病史备份.json`：可在「宠物病史 → 备份」中选择导入恢复（不含图片与 PDF，附件在同目录 attachments/ 下）。")
        lines.append("- 语音备忘与健康监测目前仅供查看归档，暂不支持回导。")
        lines.append("- CSV 文件带 UTF-8 BOM，可直接用 Excel / Numbers 打开。")
        return lines.joined(separator: "\n")
    }
}

// MARK: - 文件文档

struct GlobalExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }

    let fileURL: URL

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlobalExport-\(UUID().uuidString).zip")
        try data.write(to: url, options: .atomic)
        self.fileURL = url
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: fileURL, options: .immediate)
    }
}

// MARK: - 全量导出界面

struct GlobalDataExportSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var healthStore: PetHealthStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @State private var includeVoiceAudio = true
    @State private var includeMedicalAttachments = true

    @State private var isPacking = false
    @State private var result: GlobalExportResult?
    @State private var exportDocument: GlobalExportDocument?
    @State private var showingExporter = false
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var reminderDetail: String = "统计中…"

    private var estimatedAttachmentText: String {
        medicalStore.attachmentsStorageSummary().sizeDescription
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    moduleRow(
                        icon: "pawprint.fill",
                        tint: Color(hex: "#2563EB"),
                        title: "宠物进食",
                        detail: "\(feedingStore.logs.count) 条记录 · \(feedingStore.pets.count) 只宠物",
                        files: "备份 JSON + 喂食明细 CSV"
                    )
                    moduleRow(
                        icon: "cross.case.fill",
                        tint: Color(hex: "#EF4444"),
                        title: "宠物病史",
                        detail: "\(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告",
                        files: includeMedicalAttachments
                            ? "备份 JSON + 就诊/指标 CSV + 附件 \(estimatedAttachmentText)"
                            : "备份 JSON + 就诊/指标 CSV"
                    )
                    moduleRow(
                        icon: "waveform.path.ecg",
                        tint: Color(hex: "#10B981"),
                        title: "健康监测",
                        detail: "\(healthStore.summaries.count) 只宠物数据 · \(healthStore.alerts.count) 条告警",
                        files: "健康监测数据 JSON"
                    )
                    moduleRow(
                        icon: "mic.fill",
                        tint: Color(hex: "#8B5CF6"),
                        title: "语音备忘",
                        detail: "\(voiceMemoStore.memos.count) 条备忘 · \(voiceMemoStore.storageSizeDescription())",
                        files: includeVoiceAudio ? "索引 JSON + 转写文本 + 音频" : "索引 JSON + 转写文本"
                    )
                    moduleRow(
                        icon: "checklist",
                        tint: Color(hex: "#F59E0B"),
                        title: "待办清单",
                        detail: reminderDetail,
                        files: "待办清单 JSON + CSV"
                    )
                } header: {
                    Text("将打包的模块")
                } footer: {
                    Text("一次生成一个 .zip，内含 5 个模块的完整数据，按模块分目录存放，并附 manifest.json 与导出说明。")
                }

                Section {
                    Toggle(isOn: $includeVoiceAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含语音原始音频")
                            Text("关闭可显著减小体积，仅导出转写文本")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: $includeMedicalAttachments) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含病史图片与 PDF 附件")
                            Text("症状图、药盒图、报告原文件（\(estimatedAttachmentText)）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("导出选项")
                }

                Section {
                    Button {
                        Task { await pack() }
                    } label: {
                        HStack {
                            Label(
                                result == nil ? "打包全量数据（.zip）" : "重新打包全量数据（.zip）",
                                systemImage: "archivebox.fill"
                            )
                            Spacer()
                            if isPacking { ProgressView() }
                        }
                    }
                    .disabled(isPacking)

                    if isPacking {
                        Text("正在汇总各模块并压缩，语音与附件较多时需要几十秒…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let result {
                        HStack {
                            Text("已生成")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(result.sizeDescription)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            exportDocument = GlobalExportDocument(fileURL: result.fileURL)
                            showingExporter = true
                        } label: {
                            Label("保存到「文件」App", systemImage: "folder.badge.plus")
                        }

                        ShareLink(item: result.fileURL) {
                            Label("发送压缩包（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("生成与导出")
                } footer: {
                    if let result {
                        Text("包含：\(result.totalItemsDescription)")
                    } else {
                        Text("所有数据都在本机生成，不会上传到任何服务器。")
                    }
                }

                if let statusMessage {
                    Section("操作结果") {
                        Label(
                            statusMessage,
                            systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(statusIsError ? Color.red : Color.green)
                    }
                }
            }
            .navigationTitle("全量数据导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                reminderDetail = await loadReminderDetail()
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: exportDocument,
                contentType: .zip,
                defaultFilename: GlobalDataExporter.defaultFileName()
            ) { exportResult in
                switch exportResult {
                case .success:
                    statusMessage = "已保存全量数据压缩包"
                    statusIsError = false
                case .failure(let error):
                    statusMessage = "保存取消或失败：\(error.localizedDescription)"
                    statusIsError = true
                }
            }
        }
    }

    private func moduleRow(icon: String, tint: Color, title: String, detail: String, files: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(files)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func loadReminderDetail() async -> String {
        let status = RemindersStore.authorizationStatus
        guard status == .fullAccess || status == .writeOnly else {
            return "未授权提醒事项，将跳过"
        }
        let groups = try? await RemindersStore.fetchTodayGroups(includeEmpty: true)
        let todayCount = groups?.reduce(0) { $0 + $1.pending.count + $1.completed.count } ?? 0
        return "今日 \(todayCount) 项 · 导出含全部提醒事项"
    }

    @MainActor
    private func pack() async {
        isPacking = true
        statusMessage = nil
        statusIsError = false
        defer { isPacking = false }

        do {
            let packed = try await GlobalDataExporter.build(
                feeding: feedingStore,
                medical: medicalStore,
                health: healthStore,
                voice: voiceMemoStore,
                includeVoiceAudio: includeVoiceAudio,
                includeMedicalAttachments: includeMedicalAttachments
            )
            result = packed
            statusMessage = "已打包 \(packed.sizeDescription)，可保存到「文件」或直接发送"
            statusIsError = false
        } catch {
            result = nil
            statusMessage = "打包失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }
}
