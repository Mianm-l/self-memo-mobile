import SwiftUI
import UniformTypeIdentifiers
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

struct VoiceExportPayload: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var memos: [VoiceMemoRecord]
}

// MARK: - 全量导出器

@MainActor
enum GlobalDataExporter {
    static let formatVersion = 3

    static func defaultFileName() -> String {
        "随手备忘-全量数据-\(PetFeedingStore.dayKey(for: Date()))"
    }

    static func build(
        feeding: PetFeedingStore,
        medical: PetMedicalStore,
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
            files.append(GlobalExportFile(
                archivePath: "01-宠物进食/体重记录.csv",
                data: GlobalCSV.weightLogs(pets: feeding.pets, logs: feeding.weightLogs),
                sourceURL: nil, compress: true
            ))
            files.append(GlobalExportFile(
                archivePath: "01-宠物进食/遛狗记录.csv",
                data: GlobalCSV.walkLogs(pets: feeding.pets, logs: feeding.walkSessions),
                sourceURL: nil, compress: true
            ))
            modules.append(GlobalExportModuleInfo(
                id: "feeding",
                title: "宠物进食",
                itemCount: feeding.logs.count,
                unit: "条记录",
                directory: "01-宠物进食",
                files: ["宠物进食备份.json（可回导，含遛狗记录和路线）", "喂食明细.csv", "体重记录.csv", "遛狗记录.csv"],
                note: "\(feeding.pets.count) 只宠物 · \(feeding.foods.count) 个进食项目 · \(feeding.weightLogs.count) 次称重 · \(feeding.walkSessions.count) 次遛狗"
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

        // 3. 语音备忘
        do {
            let payload = VoiceExportPayload(
                formatVersion: formatVersion,
                exportedAt: exportedAt,
                memos: voice.memos
            )
            let data = try GlobalDataExporter.encodeJSON(payload)
            files.append(GlobalExportFile(
                archivePath: "03-语音备忘/语音备忘索引.json",
                data: data, sourceURL: nil, compress: true
            ))

            for memo in voice.memos {
                let safeTitle = GlobalCSV.safeFileName(memo.title, fallback: memo.id.uuidString)
                files.append(GlobalExportFile(
                    archivePath: "03-语音备忘/转写文本/\(safeTitle)-\(memo.id.uuidString.prefix(8)).md",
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
                        archivePath: "03-语音备忘/音频/\(memo.id.uuidString)/\(fileURL.lastPathComponent)",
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
                directory: "03-语音备忘",
                files: includeVoiceAudio
                    ? ["语音备忘索引.json", "转写文本/（每条一份 .md）", "音频/（原始与增强音轨）"]
                    : ["语音备忘索引.json", "转写文本/（每条一份 .md）"],
                note: includeVoiceAudio ? "含 \(audioCount) 个音频文件" : "未包含音频原文件"
            ))
        } catch {
            modules.append(GlobalExportModuleInfo(
                id: "voice", title: "语音备忘", itemCount: 0, unit: "条备忘",
                directory: "03-语音备忘", files: [], note: "导出失败：\(error.localizedDescription)"
            ))
        }

        // 4. 说明文件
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

    // MARK: 遛狗

    /// 遛狗记录的汇总值。路线能反映住址附近的位置，不进 CSV，只在备份 JSON 里
    static func walkLogs(pets: [PetProfile], logs: [WalkSession]) -> Data {
        var rows: [[String]] = [[
            "宠物", "开始时间", "结束时间", "时长(分钟)", "距离(km)", "来源",
            "移动(分钟)", "停留(分钟)", "中高强度(分钟)", "标记", "备注"
        ]]
        for log in logs.sorted(by: { $0.startedAt < $1.startedAt }) {
            let seconds = log.durationSeconds()
            // 中高强度按这条记录所属宠物的品种/年龄/体重口径算
            let profile = WalkIntensityProfile(pet: pets.first(where: { $0.id == log.petID }))
            rows.append([
                petName(pets, log.petID),
                dateTimeFormatter.string(from: log.startedAt),
                log.endedAt.map { dateTimeFormatter.string(from: $0) } ?? "",
                String(format: "%.0f", seconds / 60),
                String(format: "%.2f", log.effectiveDistanceM / 1000),
                log.source.label,
                String(format: "%.0f", log.movingSeconds / 60),
                String(format: "%.0f", log.stopSeconds / 60),
                String(format: "%.0f", log.moderatePlusSeconds(profile: profile) / 60),
                log.flags.map(\.label).joined(separator: "、"),
                log.note
            ])
        }
        return sheet(rows)
    }

    // MARK: 体重

    static func weightLogs(pets: [PetProfile], logs: [PetWeightEntry]) -> Data {
        var rows: [[String]] = [[
            "宠物", "称重时间", "体重(kg)", "称重条件", "条件来源", "备注"
        ]]
        for log in logs.sorted(by: { $0.measuredAt < $1.measuredAt }) {
            rows.append([
                petName(pets, log.petID),
                dateTimeFormatter.string(from: log.measuredAt),
                String(format: "%.2f", log.weightKg),
                log.condition.label,
                log.isManualCondition ? "手动指定" : "按进食记录推断",
                log.note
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
        lines.append("- `01-宠物进食/宠物进食备份.json`：可在「设置 → 喂食数据备份与恢复（JSON）」中选择「从文件选择 JSON 备份恢复」。遛狗记录和路线也在这个文件里；路线能反映住址附近的位置，分享备份前留意。")
        lines.append("- `02-宠物病史/宠物病史备份.json`：可在「设置 → 病史数据备份与恢复」中选择导入恢复（不含图片与 PDF，附件在同目录 attachments/ 下）。")
        lines.append("- 语音备忘可在「设置 → 全量数据导入（从 zip 恢复）」中回导。")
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
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @State private var includeVoiceAudio = true
    @State private var includeMedicalAttachments = true

    @State private var isPacking = false
    @State private var result: GlobalExportResult?
    @State private var exportDocument: GlobalExportDocument?
    @State private var showingExporter = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private var estimatedAttachmentText: String {
        medicalStore.attachmentsStorageSummary().sizeDescription
    }

    var body: some View {
        NavigationStack {
            Form {
                // 第一步 · 选范围与选项
                Section {
                    moduleRow(
                        icon: "pawprint.fill",
                        tint: AppTheme.brand,
                        title: "宠物进食",
                        detail: "\(feedingStore.logs.count) 条记录 · \(feedingStore.pets.count) 只宠物",
                        files: "备份 JSON + 喂食明细 / 体重记录 CSV"
                    )
                    moduleRow(
                        icon: "cross.case.fill",
                        tint: AppTheme.medical,
                        title: "宠物病史",
                        detail: "\(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告",
                        files: includeMedicalAttachments
                            ? "备份 JSON + 就诊/指标 CSV + 附件 \(estimatedAttachmentText)"
                            : "备份 JSON + 就诊/指标 CSV"
                    )
                    moduleRow(
                        icon: "mic.fill",
                        tint: AppTheme.medical,
                        title: "语音备忘",
                        detail: "\(voiceMemoStore.memos.count) 条备忘 · \(voiceMemoStore.storageSizeDescription())",
                        files: includeVoiceAudio ? "索引 JSON + 转写文本 + 音频" : "索引 JSON + 转写文本"
                    )

                    Divider()

                    Toggle(isOn: $includeVoiceAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含语音原始音频")
                            Text("关闭可显著减小体积，仅导出转写文本")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Toggle(isOn: $includeMedicalAttachments) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("包含病史图片与 PDF 附件")
                            Text("症状图、药盒图、报告原文件（\(estimatedAttachmentText)）")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    SheetStepHeader(step: 1, title: "选择范围与选项", subtitle: "全部模块 · 可裁剪音频与附件")
                } footer: {
                    Text("一次生成一个 .zip，内含 3 个模块的完整数据，按模块分目录存放，并附 manifest.json 与导出说明。")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第二步 · 打包（进度）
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
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在汇总各模块并压缩，语音与附件较多时需要几十秒…")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let result {
                        HStack {
                            Label("已生成", systemImage: "checkmark.circle.fill")
                                .appFont(.footnote.weight(.semibold))
                                .foregroundStyle(AppTheme.success)
                            Spacer()
                            Text(result.sizeDescription)
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text("包含：\(result.totalItemsDescription)")
                            .appFont(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    SheetStepHeader(
                        step: 2,
                        title: "打包",
                        subtitle: isPacking ? "正在压缩…" : (result == nil ? "尚未生成" : "已生成压缩包")
                    )
                } footer: {
                    Text("所有数据都在本机生成，不会上传到任何服务器。")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第三步 · 保存与分享
                Section {
                    if let result {
                        Button {
                            exportDocument = GlobalExportDocument(fileURL: result.fileURL)
                            showingExporter = true
                        } label: {
                            Label("保存到「文件」App", systemImage: "folder.badge.plus")
                        }

                        ShareLink(item: result.fileURL) {
                            Label("发送压缩包（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }
                    } else {
                        Text("先在第二步打包，完成后可保存到「文件」或直接发送。")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    SheetStepHeader(step: 3, title: "保存与分享", subtitle: result == nil ? "等待打包" : "zip 已就绪")
                }
                .listRowBackground(AppTheme.cardBackground)

                if let statusMessage {
                    Section {
                        SheetResultBanner(message: statusMessage, isError: statusIsError)
                            .sheetCardRow()
                    } header: {
                        Text("结果反馈")
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("全量数据导出")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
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
                .appFont(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .appFont(.subheadline.weight(.semibold))
                Text(detail)
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Text(files)
                    .appFont(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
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
