import SwiftUI
import UniformTypeIdentifiers
import EventKit

// MARK: - 全量导入：解析结果

enum GlobalImportError: LocalizedError {
    case invalidArchive
    case noSupportedData
    case remindersAccessDenied

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "无法读取该压缩包，请选择本 App 导出的全量数据 .zip。"
        case .noSupportedData:
            return "压缩包内没有找到可恢复的模块数据（进食 / 病史 / 语音 / 待办）。"
        case .remindersAccessDenied:
            return "未获得提醒事项权限，待办清单未能写回系统。"
        }
    }
}

struct GlobalImportCandidate {
    let stagingDirectoryURL: URL
    let manifest: GlobalExportManifest?
    let moduleNames: [String]
    let feedingData: Data?
    let medicalData: Data?
    let voiceData: Data?
    let remindersData: Data?
    let medicalAttachmentRelativePaths: Set<String>
    let voiceAudioCount: Int

    func cleanup() {
        try? FileManager.default.removeItem(at: stagingDirectoryURL)
    }
}

/// 解压并暂存全量导出包。所有文件先落到临时目录，确认后再写回各 store。
enum GlobalImportParser {
    static func parse(from archiveURL: URL) throws -> GlobalImportCandidate {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("GlobalDataImport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            var manifest: GlobalExportManifest?
            var moduleNames: [String] = []
            var feedingData: Data?
            var medicalData: Data?
            var voiceData: Data?
            var remindersData: Data?
            var medicalPaths = Set<String>()
            var voiceAudioCount = 0

            try PetMedicalZipArchive.readEntries(from: archiveURL) { archivePath, data in
                let components = archivePath.split(separator: "/").map(String.init)
                guard let last = components.last,
                      last != ".DS_Store",
                      !components.contains("__MACOSX") else { return }

                switch last {
                case "manifest.json":
                    if components.count <= 2 {
                        let decoder = JSONDecoder()
                        decoder.dateDecodingStrategy = .iso8601
                        if let decoded = try? decoder.decode(GlobalExportManifest.self, from: data) {
                            manifest = decoded
                            moduleNames = decoded.modules.map(\.title)
                        }
                    }
                case "宠物进食备份.json":
                    feedingData = data
                case "宠物病史备份.json":
                    medicalData = data
                case "语音备忘索引.json":
                    voiceData = data
                case "待办清单.json":
                    remindersData = data
                default:
                    break
                }

                // 病史附件：02-宠物病史/attachments/<ownerUUID>/<文件名>
                if let attIndex = components.firstIndex(of: "attachments"),
                   components.count >= attIndex + 3,
                   UUID(uuidString: components[attIndex + 1]) != nil {
                    let owner = components[attIndex + 1]
                    let fileName = components[attIndex + 2]
                    let dir = staging.appendingPathComponent("medical-attachments", isDirectory: true)
                        .appendingPathComponent(owner, isDirectory: true)
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
                    medicalPaths.insert("\(owner)/\(fileName)")
                    return
                }

                // 语音音频：03-语音备忘/音频/<memoUUID>/<文件名>（兼容旧版 04-前缀）
                if let audioIndex = components.firstIndex(of: "音频"),
                   components.count >= audioIndex + 3,
                   UUID(uuidString: components[audioIndex + 1]) != nil {
                    let memoID = components[audioIndex + 1]
                    let fileName = components[audioIndex + 2]
                    let dir = staging.appendingPathComponent("voice-audio", isDirectory: true)
                        .appendingPathComponent(memoID, isDirectory: true)
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    try data.write(to: dir.appendingPathComponent(fileName), options: .atomic)
                    voiceAudioCount += 1
                }
            }

            guard feedingData != nil || medicalData != nil || voiceData != nil || remindersData != nil else {
                try fm.removeItem(at: staging)
                throw GlobalImportError.noSupportedData
            }

            return GlobalImportCandidate(
                stagingDirectoryURL: staging,
                manifest: manifest,
                moduleNames: moduleNames,
                feedingData: feedingData,
                medicalData: medicalData,
                voiceData: voiceData,
                remindersData: remindersData,
                medicalAttachmentRelativePaths: medicalPaths,
                voiceAudioCount: voiceAudioCount
            )
        } catch {
            try? fm.removeItem(at: staging)
            if error is GlobalImportError { throw error }
            throw GlobalImportError.invalidArchive
        }
    }
}

// MARK: - 全量导入：写回各模块

struct GlobalImportStats {
    var lines: [String] = []

    var summary: String {
        lines.joined(separator: "\n")
    }
}

@MainActor
enum GlobalDataImporter {
    static func apply(
        _ candidate: GlobalImportCandidate,
        mode: BackupImportMode,
        feeding: PetFeedingStore,
        medical: PetMedicalStore,
        voice: VoiceMemoStore
    ) async -> GlobalImportStats {
        defer { candidate.cleanup() }
        var stats = GlobalImportStats()
        let staging = candidate.stagingDirectoryURL

        // 1. 宠物进食（先恢复，病史的宠物档案补丁再叠加到它上面）
        if let data = candidate.feedingData {
            do {
                let payload = try feeding.parseBackup(from: data)
                feeding.applyBackup(payload, mode: mode)
                stats.lines.append("宠物进食：\(payload.pets.count) 只宠物 · \(payload.logs.count) 条记录")
            } catch {
                stats.lines.append("宠物进食：恢复失败（\(error.localizedDescription)）")
            }
        }

        // 2. 宠物病史（含图片 / PDF 附件）
        if let data = candidate.medicalData {
            do {
                let payload = try medical.parseBackup(from: data)
                let archive = ParsedFullMedicalBackup(
                    payload: payload,
                    attachmentCount: candidate.medicalAttachmentRelativePaths.count,
                    stagingDirectoryURL: staging.appendingPathComponent("medical-attachments", isDirectory: true),
                    stagedAttachmentRelativePaths: candidate.medicalAttachmentRelativePaths
                )
                let result = medical.applyFullBackup(archive, mode: mode, feedingStore: feeding)
                stats.lines.append("宠物病史：\(payload.visits.count) 条就诊 · \(payload.reports.count) 份报告 · \(result.restoredFiles) 个附件")
            } catch {
                stats.lines.append("宠物病史：恢复失败（\(error.localizedDescription)）")
            }
        }

        // 3. 语音备忘（含原始音频）
        if let data = candidate.voiceData {
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let payload = try decoder.decode(VoiceExportPayload.self, from: data)
                voice.applyBackup(
                    payload,
                    mode: mode,
                    audioDirectory: staging.appendingPathComponent("voice-audio", isDirectory: true)
                )
                stats.lines.append("语音备忘：\(payload.memos.count) 条备忘 · \(candidate.voiceAudioCount) 个音频")
            } catch {
                stats.lines.append("语音备忘：恢复失败（\(error.localizedDescription)）")
            }
        }

        // 4. 待办清单（写回系统提醒事项）
        if let data = candidate.remindersData {
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let payload = try decoder.decode(ReminderExportPayload.self, from: data)
                let result = try await GlobalReminderImporter.apply(payload.items, mode: mode)
                var text = "待办清单：恢复 \(result.created) 项"
                if result.removed > 0 { text += " · 覆盖清理 \(result.removed) 项" }
                if result.skipped > 0 { text += " · 跳过重复 \(result.skipped) 项" }
                stats.lines.append(text)
            } catch {
                stats.lines.append("待办清单：恢复失败（\(error.localizedDescription)）")
            }
        }

        return stats
    }
}

// MARK: - 待办写回系统提醒事项

enum GlobalReminderImporter {
    struct ImportResult {
        var created = 0
        var removed = 0
        var skipped = 0
    }

    @MainActor
    static func apply(_ rows: [ReminderExportRow], mode: BackupImportMode) async throws -> ImportResult {
        guard await RemindersStore.requestAccess() else {
            throw GlobalImportError.remindersAccessDenied
        }

        let store = EKEventStore()
        var calendarsByList: [String: EKCalendar] = [:]
        for name in Set(rows.map(\.listName)) {
            if let found = store.calendars(for: .reminder).first(where: { $0.title == name }) {
                calendarsByList[name] = found
            } else {
                let calendar = EKCalendar(for: .reminder, eventStore: store)
                calendar.title = name
                if let source = store.defaultCalendarForNewReminders?.source {
                    calendar.source = source
                } else if let source = store.sources.first(where: { $0.sourceType == .local }) {
                    calendar.source = source
                }
                try store.saveCalendar(calendar, commit: false)
                calendarsByList[name] = calendar
            }
        }

        let targetCalendars = Array(calendarsByList.values)
        let existing: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: targetCalendars)) { items in
                continuation.resume(returning: items ?? [])
            }
        }

        var result = ImportResult()
        var existingTitles = Set<String>()

        for reminder in existing {
            guard let listName = reminder.calendar?.title else { continue }
            let key = "\(listName)\u{1F}\(reminder.title ?? "")"
            if mode == .replaceAll {
                try store.remove(reminder, commit: false)
                result.removed += 1
            } else {
                existingTitles.insert(key)
            }
        }

        let calendar = Calendar(identifier: .gregorian)
        for row in rows {
            guard let targetCalendar = calendarsByList[row.listName] else { continue }
            let key = "\(row.listName)\u{1F}\(row.title)"
            if mode == .mergeByID && existingTitles.contains(key) {
                result.skipped += 1
                continue
            }

            let reminder = EKReminder(store: store)
            reminder.calendar = targetCalendar
            reminder.title = row.title
            var notes = row.notes
            if let recurrence = row.recurrence, !recurrence.isEmpty {
                notes = notes.isEmpty
                    ? "原重复规则：\(recurrence)"
                    : "\(notes)\n原重复规则：\(recurrence)"
            }
            reminder.notes = notes
            reminder.priority = row.priority
            if let date = row.dueDate {
                let units: Set<Calendar.Component> = row.hasDueTime
                    ? [.year, .month, .day, .hour, .minute]
                    : [.year, .month, .day]
                reminder.dueDateComponents = calendar.dateComponents(units, from: date)
            }
            reminder.isCompleted = row.isCompleted
            if row.isCompleted { reminder.completionDate = row.completionDate ?? row.dueDate }
            try store.add(reminder, commit: false)
            result.created += 1
        }

        try store.commit()
        return result
    }
}

// MARK: - 全量导入界面

struct GlobalDataImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @State private var showingImporter = false
    @State private var isReading = false
    @State private var isApplying = false
    @State private var candidate: GlobalImportCandidate?
    @State private var showingApplyChoice = false
    @State private var statusMessage: String?
    @State private var statusIsError = false

    private struct ModuleRow: Identifiable {
        let title: String
        let available: Bool
        var id: String { title }
    }

    private var moduleRows: [ModuleRow] {
        guard let candidate else { return [] }
        return [
            ModuleRow(title: "宠物进食", available: candidate.feedingData != nil),
            ModuleRow(title: "宠物病史", available: candidate.medicalData != nil),
            ModuleRow(title: "语音备忘", available: candidate.voiceData != nil),
            ModuleRow(title: "待办清单", available: candidate.remindersData != nil)
        ]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        HStack {
                            Label("从「文件」选择全量数据 .zip", systemImage: "square.and.arrow.down")
                            Spacer()
                            if isReading { ProgressView() }
                        }
                    }
                    .disabled(isReading || isApplying)
                } header: {
                    Text("第一步 · 选择压缩包")
                } footer: {
                    Text("只在本机解压与恢复，不会上传到任何服务器。旧版本导出的包同样可识别。")
                }

                if let candidate {
                    Section {
                        ForEach(moduleRows) { row in
                            HStack {
                                Label(row.title, systemImage: row.available ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(row.available ? Color(hex: "#10B981") : .secondary)
                                Spacer()
                                Text(row.available ? "可恢复" : "未包含")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !candidate.medicalAttachmentRelativePaths.isEmpty {
                            Text("病史附件 \(candidate.medicalAttachmentRelativePaths.count) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if candidate.voiceAudioCount > 0 {
                            Text("语音音频 \(candidate.voiceAudioCount) 个")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("识别到的模块")
                    }

                    Section {
                        Button {
                            showingApplyChoice = true
                        } label: {
                            HStack {
                                Label("恢复数据", systemImage: "arrow.clockwise.doc.on.clipboard")
                                Spacer()
                                if isApplying { ProgressView() }
                            }
                        }
                        .disabled(isApplying)
                    } header: {
                        Text("第二步 · 选择恢复方式")
                    } footer: {
                        Text("全量覆盖会替换对应模块的现有数据；按 ID 合并只追加新条目。待办会写回系统「提醒事项」，重复规则以备注保留。")
                    }
                }

                if let statusMessage {
                    Section("恢复结果") {
                        Text(statusMessage)
                            .font(.footnote)
                            .foregroundStyle(statusIsError ? Color.red : Color.green)
                    }
                }
            }
            .navigationTitle("全量数据导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.zip, .data],
                allowsMultipleSelection: false
            ) { result in
                handleSelection(result)
            }
            .confirmationDialog(
                "确认恢复方式",
                isPresented: $showingApplyChoice,
                titleVisibility: .visible
            ) {
                Button("全量覆盖（替换现有对应模块数据）", role: .destructive) {
                    Task { await apply(mode: .replaceAll) }
                }
                Button("按 ID 合并（保留现有，仅追加）") {
                    Task { await apply(mode: .mergeByID) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("恢复后无法撤销。全量覆盖会清理待办清单中被恢复分类下的现有提醒事项。")
            }
            .onDisappear {
                candidate?.cleanup()
                candidate = nil
            }
        }
    }

    private func handleSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            statusMessage = "选择文件失败：\(error.localizedDescription)"
            statusIsError = true
        case .success(let urls):
            guard let url = urls.first else { return }
            Task { await readArchive(from: url) }
        }
    }

    @MainActor
    private func readArchive(from url: URL) async {
        isReading = true
        statusMessage = nil
        defer { isReading = false }

        candidate?.cleanup()
        candidate = nil

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let data = try Data(contentsOf: url)
            let staged = FileManager.default.temporaryDirectory
                .appendingPathComponent("IncomingGlobalExport-\(UUID().uuidString).zip")
            try data.write(to: staged, options: .atomic)
            defer { try? FileManager.default.removeItem(at: staged) }

            let parsed = try await Task.detached(priority: .userInitiated) {
                try GlobalImportParser.parse(from: staged)
            }.value
            candidate = parsed
            statusIsError = false
            statusMessage = "已读取压缩包，请选择恢复方式"
        } catch {
            statusMessage = "读取失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    @MainActor
    private func apply(mode: BackupImportMode) async {
        guard let candidate else { return }
        isApplying = true
        defer { isApplying = false }

        let stats = await GlobalDataImporter.apply(
            candidate,
            mode: mode,
            feeding: feedingStore,
            medical: medicalStore,
            voice: voiceMemoStore
        )
        self.candidate = nil
        statusIsError = false
        statusMessage = "恢复完成：\n\(stats.summary)"
    }
}
