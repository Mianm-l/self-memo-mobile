import SwiftUI
import UniformTypeIdentifiers

// MARK: - 全量导入：解析结果

enum GlobalImportError: LocalizedError {
    case invalidArchive
    case noSupportedData

    var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "无法读取该压缩包，请选择本 App 导出的全量数据 .zip。"
        case .noSupportedData:
            return "压缩包内没有找到可恢复的模块数据（进食 / 病史 / 语音）。"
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

            guard feedingData != nil || medicalData != nil || voiceData != nil else {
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
                var feedingLine = "宠物进食：\(payload.pets.count) 只宠物 · \(payload.logs.count) 条记录"
                let walkCount = payload.walkSessions?.count ?? 0
                if walkCount > 0 {
                    feedingLine += " · \(walkCount) 次遛狗"
                }
                if feeding.lastWalkRouteSnapshotName != nil {
                    feedingLine += " · 导入前的路线已留存快照（7 天）"
                }
                stats.lines.append(feedingLine)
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
                var medicalLine = "宠物病史：\(payload.visits.count) 条就诊 · \(payload.reports.count) 份报告 · \(result.restoredFiles) 个附件"
                if medical.lastAttachmentSnapshotName != nil {
                    medicalLine += " · 导入前的附件已留存快照（7 天）"
                }
                stats.lines.append(medicalLine)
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
                var voiceLine = "语音备忘：\(payload.memos.count) 条备忘 · \(candidate.voiceAudioCount) 个音频"
                if voice.lastImportSnapshotName != nil {
                    voiceLine += " · 导入前的音频已留存快照（7 天）"
                }
                stats.lines.append(voiceLine)
            } catch {
                stats.lines.append("语音备忘：恢复失败（\(error.localizedDescription)）")
            }
        }

        return stats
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
            ModuleRow(title: "语音备忘", available: candidate.voiceData != nil)
        ]
    }

    var body: some View {
        NavigationStack {
            Form {
                // 第一步 · 选范围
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
                    SheetStepHeader(step: 1, title: "选择压缩包", subtitle: "仅在本机解压")
                } footer: {
                    Text("只在本机解压与恢复，不会上传到任何服务器。旧版本导出的包同样可识别。")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第二步 · 预览（核对模块与数量）
                if let candidate {
                    Section {
                        ForEach(moduleRows) { row in
                            HStack {
                                Label(row.title, systemImage: row.available ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(row.available ? AppTheme.success : Color.secondary)
                                Spacer()
                                AppBadge(
                                    text: row.available ? "可恢复" : "未包含",
                                    color: row.available ? AppTheme.success : .secondary
                                )
                            }
                        }
                        if !candidate.medicalAttachmentRelativePaths.isEmpty {
                            Text("病史附件 \(candidate.medicalAttachmentRelativePaths.count) 个")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        } else if candidate.medicalData != nil {
                            Text("病史附件：备份包未包含")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if candidate.voiceAudioCount > 0 {
                            Text("语音音频 \(candidate.voiceAudioCount) 个")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        } else if candidate.voiceData != nil {
                            Text("语音音频：备份包未包含")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        SheetStepHeader(step: 2, title: "核对内容", subtitle: candidate.manifest == nil ? "未找到 manifest，按识别到的模块列出" : "已读取压缩包")
                    }
                    .listRowBackground(AppTheme.cardBackground)

                    // 第三步 · 选择恢复方式并执行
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
                        SheetStepHeader(step: 3, title: "选择恢复方式并执行", subtitle: "覆盖或合并")
                    } footer: {
                        Text("全量覆盖会替换对应模块的现有数据；按 ID 合并只追加新条目。")
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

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
                Text(confirmMessage)
            }
            .onDisappear {
                candidate?.cleanup()
                candidate = nil
            }
        }
    }

    /// 确认弹窗的说明：通用警告之外，逐条写明全量覆盖会把本机哪些现有内容移出
    private var confirmMessage: String {
        var lines = ["恢复后无法撤销。全量覆盖会替换进食、病史与语音的现有数据。"]
        lines.append(contentsOf: replaceAllConsequenceLines)
        return lines.joined(separator: "\n")
    }

    /// 备份包没带附件或音频时，覆盖会让本机现有内容被移出，这里算出具体数量
    private var replaceAllConsequenceLines: [String] {
        guard let candidate else { return [] }
        var lines: [String] = []

        if candidate.medicalData != nil, candidate.medicalAttachmentRelativePaths.isEmpty {
            let existing = medicalStore.visits.reduce(0) { $0 + $1.attachments.count }
                + medicalStore.reports.reduce(0) { $0 + $1.attachments.count }
            if existing > 0 {
                lines.append("该备份包不含病史附件，覆盖后本机现有 \(existing) 个附件会移出（保留 7 天快照）。")
            }
        }

        if let data = candidate.voiceData, candidate.voiceAudioCount == 0 {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let payload = try? decoder.decode(VoiceExportPayload.self, from: data) {
                let backupIDs = Set(payload.memos.map(\.id))
                let affected = voiceMemoStore.memos.filter { memo in
                    !backupIDs.contains(memo.id) && voiceMemoStore.hasStoredAudioFiles(for: memo)
                }.count
                if affected > 0 {
                    lines.append("该备份包不含语音音频，覆盖后备份里没有的 \(affected) 条备忘的音频会移出（保留 7 天快照）。")
                }
            }
        }

        return lines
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
            let staged = FileManager.default.temporaryDirectory
                .appendingPathComponent("IncomingGlobalExport-\(UUID().uuidString).zip")
            defer { try? FileManager.default.removeItem(at: staged) }
            // 只复制文件，不把整个压缩包读进内存；复制放后台，大包也不卡界面
            let copyError: Error? = await Task.detached(priority: .userInitiated) { () -> Error? in
                do {
                    try FileManager.default.copyItem(at: url, to: staged)
                    return nil
                } catch {
                    return error
                }
            }.value
            if let copyError {
                throw copyError
            }

            let parsed = try await Task.detached(priority: .userInitiated) {
                try GlobalImportParser.parse(from: staged)
            }.value
            candidate = parsed
            statusIsError = false
            statusMessage = nil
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
