import SwiftUI
import UniformTypeIdentifiers

struct PetMedicalBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .zip] }

    enum Content {
        case data(Data)
        case fileURL(URL)
    }

    let content: Content

    init(data: Data) {
        self.content = .data(data)
    }

    init(fileURL: URL) {
        self.content = .fileURL(fileURL)
    }

    init(configuration: ReadConfiguration) throws {
        self.content = .data(configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch content {
        case .data(let data):
            return FileWrapper(regularFileWithContents: data)
        case .fileURL(let url):
            return try FileWrapper(url: url, options: .immediate)
        }
    }
}

/// 宠物病史导出与导入视图：保留纯 JSON 轻量备份，并支持含图片/PDF 附件的完整 .zip 备份包
struct PetMedicalBackupSheet: View {
    private enum PendingBackupImport {
        case json(PetMedicalBackupPayload)
        case fullArchive(ParsedFullMedicalBackup)

        var payload: PetMedicalBackupPayload {
            switch self {
            case .json(let payload): return payload
            case .fullArchive(let archive): return archive.payload
            }
        }

        var fullArchive: ParsedFullMedicalBackup? {
            if case .fullArchive(let archive) = self { return archive }
            return nil
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore

    @State private var exportDocument: PetMedicalBackupDocument?
    @State private var activeExportContentType: UTType = .json
    @State private var activeExportFilename: String = ""
    @State private var activeExportIsFullBundle = false
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var shareFileURL: URL?

    @State private var isPackingFullBackup = false
    @State private var packedFullBackup: FullMedicalBackupExportResult?
    @State private var isParsingImport = false

    @State private var pendingImport: PendingBackupImport?
    @State private var showingImportChoice = false
    @State private var showingPDFSummaryExport = false

    @State private var statusMessage: String?
    @State private var statusIsError = false

    private static let exportedAtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    private var totalLabItemsCount: Int {
        medicalStore.reports.reduce(0) { $0 + $1.labItems.count }
    }

    var body: some View {
        NavigationStack {
            Form {
                // 第一步 · 当前本地数据（备份范围）
                Section {
                    let attachmentStats = medicalStore.attachmentsStorageSummary()
                    HStack {
                        Text("就诊 / 病历记录")
                        Spacer()
                        Text("\(medicalStore.visits.count) 条")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("检测报告")
                        Spacer()
                        Text("\(medicalStore.reports.count) 份")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("已识别检验指标")
                        Spacer()
                        Text("\(totalLabItemsCount) 项")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("本机附件（图片 / PDF）")
                        Spacer()
                        Text("\(attachmentStats.fileCount) 个 · \(attachmentStats.sizeDescription)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("存储位置")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        Text(medicalStore.storageLocationDescription)
                            .appFont(.caption)
                    }
                } header: {
                    SheetStepHeader(step: 1, title: "当前本地数据", subtitle: "备份范围：宠物病史全量")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第二步 · 导出备份（轻量 JSON / 完整 ZIP 同区两层）
                Section {
                    Button {
                        prepareJSONFileExport()
                    } label: {
                        Label("保存轻量 JSON 到「文件」", systemImage: "folder.badge.plus")
                    }

                    if let shareFileURL {
                        ShareLink(item: shareFileURL) {
                            Label("发送轻量 JSON 备份（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }
                    }

                    Divider()

                    Button {
                        Task { await generateFullBackupArchive() }
                    } label: {
                        HStack {
                            Label(
                                packedFullBackup == nil ? "打包完整备份包（.zip）" : "重新打包完整备份包（.zip）",
                                systemImage: "archivebox.fill"
                            )
                            Spacer()
                            if isPackingFullBackup { ProgressView() }
                        }
                    }
                    .disabled(isPackingFullBackup)

                    if isPackingFullBackup {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在打包病史记录与附件文件…")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let packedFullBackup {
                        HStack {
                            Label("已生成完整备份", systemImage: "checkmark.circle.fill")
                                .appFont(.footnote.weight(.semibold))
                                .foregroundStyle(AppTheme.success)
                            Spacer()
                            Text("\(packedFullBackup.attachmentCount) 个附件 · \(packedFullBackup.sizeDescription)")
                                .appFont(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Button {
                            prepareFullBackupFileExport(packedFullBackup)
                        } label: {
                            Label("保存完整备份包 (.zip) 到「文件」", systemImage: "folder.badge.plus")
                        }

                        ShareLink(item: packedFullBackup.fileURL) {
                            Label("发送完整备份包 (.zip)（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    SheetStepHeader(step: 2, title: "导出备份", subtitle: "轻量 JSON 或完整 ZIP")
                } footer: {
                    Text("轻量 JSON 只含就诊、用药/驱虫、报告指标与健康标签；完整 ZIP 另打包症状图、药盒图与报告 PDF 原文件，适合换机迁移或完整归档。")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第三步 · 从备份恢复
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("从「文件」选择备份恢复（支持 .json / .zip）", systemImage: "tray.and.arrow.down")
                    }
                    .disabled(isParsingImport)

                    if isParsingImport {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在解析备份文件…")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    SheetStepHeader(step: 3, title: "从备份恢复", subtitle: "先预览数据量，再选覆盖或合并")
                } footer: {
                    Text("支持轻量 .json 或完整 .zip 备份包；选择文件后会先预览数据量，再由你选择「全量覆盖恢复」或「按 ID 合并补充」。")
                }
                .listRowBackground(AppTheme.cardBackground)

                if let activePet = feedingStore.activePet {
                    Section {
                        Button {
                            showingPDFSummaryExport = true
                        } label: {
                            Label("一键生成「\(activePet.name)」PDF 病历摘要", systemImage: "doc.text.fill")
                        }
                    } header: {
                        Text("医生问诊摘要")
                    } footer: {
                        Text("把宠物的就诊记录、异常检验结果和影像印象排成 A4 PDF，方便直接发送给宠物医生查看。")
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
            .navigationTitle("病史数据导出与导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                refreshShareFileURL()
            }
            .onDisappear {
                if let archive = pendingImport?.fullArchive {
                    medicalStore.cleanupStagedFullBackup(archive)
                }
                pendingImport = nil
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: exportDocument,
                contentType: activeExportContentType,
                defaultFilename: activeExportFilename
            ) { result in
                switch result {
                case .success:
                    if activeExportIsFullBundle, let packedFullBackup {
                        statusMessage = "已保存完整备份包（\(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告 · \(packedFullBackup.attachmentCount) 个附件）"
                    } else {
                        statusMessage = "已导出纯 JSON 元数据（\(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告）"
                    }
                    statusIsError = false
                case .failure(let error):
                    statusMessage = "导出取消或失败：\(error.localizedDescription)"
                    statusIsError = true
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.json, .zip],
                allowsMultipleSelection: false
            ) { result in
                handleImportSelection(result)
            }
            .sheet(isPresented: $showingPDFSummaryExport) {
                if let activePet = feedingStore.activePet {
                    MedicalSummaryExportSheet(
                        feedingStore: feedingStore,
                        medicalStore: medicalStore,
                        petID: activePet.id
                    )
                }
            }
            .confirmationDialog(
                "确认导入病史备份",
                isPresented: $showingImportChoice,
                titleVisibility: .visible,
                presenting: pendingImport
            ) { item in
                Button(
                    item.fullArchive != nil
                        ? "全量覆盖恢复（替换现有病史与附件）"
                        : "全量覆盖恢复（替换现有病史数据）",
                    role: .destructive
                ) {
                    applyImport(item, mode: .replaceAll)
                }
                Button(
                    item.fullArchive != nil
                        ? "合并补充（保留现有，追加新记录与缺失附件）"
                        : "合并补充（保留现有，仅追加新记录）"
                ) {
                    applyImport(item, mode: .mergeByID)
                }
                Button("取消", role: .cancel) {
                    medicalStore.cleanupStagedFullBackup(item.fullArchive)
                    pendingImport = nil
                }
            } message: { item in
                Text(importPreviewMessage(for: item))
            }
        }
    }

    private func prepareJSONFileExport() {
        do {
            let data = try medicalStore.exportBackupData(pets: feedingStore.pets)
            exportDocument = PetMedicalBackupDocument(data: data)
            activeExportContentType = .json
            activeExportFilename = medicalStore.defaultBackupFilename()
            activeExportIsFullBundle = false
            showingExporter = true
        } catch {
            statusMessage = "生成导出数据失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func prepareFullBackupFileExport(_ packed: FullMedicalBackupExportResult) {
        exportDocument = PetMedicalBackupDocument(fileURL: packed.fileURL)
        activeExportContentType = .zip
        activeExportFilename = medicalStore.defaultFullBackupFilename()
        activeExportIsFullBundle = true
        showingExporter = true
    }

    @MainActor
    private func generateFullBackupArchive() async {
        isPackingFullBackup = true
        statusMessage = nil
        statusIsError = false
        defer { isPackingFullBackup = false }

        do {
            let snapshot = try medicalStore.prepareFullBackupSnapshot(pets: feedingStore.pets)
            let result = try await Task.detached(priority: .userInitiated) {
                try PetMedicalStore.writeFullBackupZip(
                    jsonData: snapshot.jsonData,
                    attachmentEntries: snapshot.attachmentEntries,
                    outputURL: snapshot.outputURL
                )
            }.value
            packedFullBackup = result
            statusMessage = "已打包完整备份包（含 \(result.attachmentCount) 个附件 · \(result.sizeDescription)），可保存到「文件」或直接发送"
            statusIsError = false
        } catch {
            statusMessage = "打包完整备份失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func refreshShareFileURL() {
        shareFileURL = medicalStore.makeTemporaryBackupFileURL(pets: feedingStore.pets)
    }

    private func handleImportSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            statusMessage = "选择文件失败：\(error.localizedDescription)"
            statusIsError = true
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await loadImportCandidate(from: url)
            }
        }
    }

    @MainActor
    private func loadImportCandidate(from url: URL) async {
        isParsingImport = true
        defer { isParsingImport = false }

        if let oldArchive = pendingImport?.fullArchive {
            medicalStore.cleanupStagedFullBackup(oldArchive)
            pendingImport = nil
        }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.lowercased()
        let typeIsZip = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .zip) ?? false

        do {
            let headerBytes: Data
            if let fh = try? FileHandle(forReadingFrom: url) {
                headerBytes = (try? fh.read(upToCount: 4)) ?? Data()
                try? fh.close()
            } else {
                headerBytes = Data()
            }
            let hasZipMagic = headerBytes == Data([0x50, 0x4B, 0x03, 0x04])
                || headerBytes == Data([0x50, 0x4B, 0x05, 0x06])

            if ext == "zip" || typeIsZip || hasZipMagic {
                let stagedZipURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("IncomingBackup-\(UUID().uuidString).zip")
                if FileManager.default.fileExists(atPath: stagedZipURL.path) {
                    try? FileManager.default.removeItem(at: stagedZipURL)
                }
                // 复制放后台，大包也不卡界面
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.copyItem(at: url, to: stagedZipURL)
                }.value
                defer { try? FileManager.default.removeItem(at: stagedZipURL) }

                let parsedArchive = try await Task.detached(priority: .userInitiated) {
                    try PetMedicalStore.parseFullBackupArchive(from: stagedZipURL)
                }.value
                pendingImport = .fullArchive(parsedArchive)
                showingImportChoice = true
            } else {
                let data = try Data(contentsOf: url)
                let parsed = try medicalStore.parseBackup(from: data)
                pendingImport = .json(parsed)
                showingImportChoice = true
            }
        } catch {
            statusMessage = "导入失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func applyImport(_ item: PendingBackupImport, mode: BackupImportMode) {
        let actionName = mode == .replaceAll ? "全量覆盖恢复" : "合并导入"
        switch item {
        case .json(let payload):
            medicalStore.applyBackup(payload, mode: mode, feedingStore: feedingStore)
            statusMessage = "已完成纯 JSON \(actionName)，当前共 \(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告"
        case .fullArchive(let archive):
            let stats = medicalStore.applyFullBackup(archive, mode: mode, feedingStore: feedingStore)
            var message = "已完成完整包\(actionName)，恢复 \(stats.restoredFiles) 个附件；当前共 \(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告"
            if medicalStore.lastAttachmentSnapshotName != nil {
                message += "；导入前的附件已留存快照（7 天）"
            }
            statusMessage = message
        }
        pendingImport = nil
        packedFullBackup = nil
        refreshShareFileURL()
        statusIsError = false
    }

    private func importPreviewMessage(for item: PendingBackupImport) -> String {
        let payload = item.payload
        let timeStr = Self.exportedAtFormatter.string(from: payload.exportedAt)
        if let archive = item.fullArchive {
            return "完整备份包含 \(payload.visits.count) 条就诊记录、\(payload.reports.count) 份检测报告、\(archive.attachmentCount) 个图片/PDF 附件（导出时间 \(timeStr)）。"
        }
        return "纯 JSON 备份含 \(payload.visits.count) 条就诊记录、\(payload.reports.count) 份检测报告，不含图片与 PDF 原文件（导出时间 \(timeStr)）。"
    }
}
