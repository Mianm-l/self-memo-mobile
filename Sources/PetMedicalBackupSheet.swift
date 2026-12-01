import SwiftUI
import UniformTypeIdentifiers

struct PetMedicalBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 宠物病史元数据 JSON 导出与导入视图（轻量快速，含就诊、化验指标、所见印象、用药与健康标签）
struct PetMedicalBackupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore

    @State private var exportDocument: PetMedicalBackupDocument?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var shareFileURL: URL?

    @State private var pendingPayload: PetMedicalBackupPayload?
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
                Section("当前本地病史数据") {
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
                    VStack(alignment: .leading, spacing: 3) {
                        Text("存储位置")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(medicalStore.storageLocationDescription)
                            .font(.caption)
                    }
                }

                Section {
                    Button {
                        prepareFileExport()
                    } label: {
                        Label("保存元数据 JSON 到「文件」", systemImage: "folder.badge.plus")
                    }

                    if let shareFileURL {
                        ShareLink(item: shareFileURL) {
                            Label("发送 JSON 备份（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("元数据 JSON 导出")
                } footer: {
                    Text("导出包含全部就诊记录、用药/疫苗驱虫、报告指标、影像所见印象及宠物过敏/慢性关注标签（不含原始图片与 PDF 二进制附件，体积轻便）。")
                }

                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("从「文件」选择病史 JSON 恢复", systemImage: "tray.and.arrow.down")
                    }
                } header: {
                    Text("元数据 JSON 导入")
                } footer: {
                    Text("选择备份文件后会先预览数量，再由你选择「全量覆盖恢复」或「按 ID 合并补充」。")
                }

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
            .fileExporter(
                isPresented: $showingExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: medicalStore.defaultBackupFilename()
            ) { result in
                switch result {
                case .success:
                    statusMessage = "已导出病史元数据（\(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告）"
                    statusIsError = false
                case .failure(let error):
                    statusMessage = "导出取消或失败：\(error.localizedDescription)"
                    statusIsError = true
                }
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.json],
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
                presenting: pendingPayload
            ) { payload in
                Button("全量覆盖恢复（替换现有病史数据）", role: .destructive) {
                    applyImport(payload, mode: .replaceAll)
                }
                Button("合并补充（保留现有，仅追加新记录）") {
                    applyImport(payload, mode: .mergeByID)
                }
                Button("取消", role: .cancel) {
                    pendingPayload = nil
                }
            } message: { payload in
                Text(importPreviewMessage(for: payload))
            }
        }
    }

    private func prepareFileExport() {
        do {
            let data = try medicalStore.exportBackupData(pets: feedingStore.pets)
            exportDocument = PetMedicalBackupDocument(data: data)
            showingExporter = true
        } catch {
            statusMessage = "生成导出数据失败：\(error.localizedDescription)"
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
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                let parsed = try medicalStore.parseBackup(from: data)
                pendingPayload = parsed
                showingImportChoice = true
            } catch {
                statusMessage = "导入失败：\(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    private func applyImport(_ payload: PetMedicalBackupPayload, mode: BackupImportMode) {
        medicalStore.applyBackup(payload, mode: mode, feedingStore: feedingStore)
        pendingPayload = nil
        refreshShareFileURL()
        let actionName = mode == .replaceAll ? "全量覆盖恢复" : "合并导入"
        statusMessage = "已完成\(actionName)，当前共 \(medicalStore.visits.count) 条就诊 · \(medicalStore.reports.count) 份报告"
        statusIsError = false
    }

    private func importPreviewMessage(for payload: PetMedicalBackupPayload) -> String {
        let timeStr = Self.exportedAtFormatter.string(from: payload.exportedAt)
        return "备份文件含 \(payload.visits.count) 条就诊记录、\(payload.reports.count) 份检测报告（导出时间 \(timeStr)）。"
    }
}
