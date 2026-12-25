import SwiftUI
import UniformTypeIdentifiers

struct PetFeedingBackupDocument: FileDocument {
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

/// 宠物进食数据全量导出与导入视图
struct PetFeedingBackupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore

    @State private var exportDocument: PetFeedingBackupDocument?
    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var shareFileURL: URL?

    @State private var pendingPayload: PetFeedingBackupPayload?
    @State private var showingImportChoice = false
    @State private var showingPDFExport = false

    @State private var statusMessage: String?
    @State private var statusIsError = false

    private static let exportedAtFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()

    var body: some View {
        NavigationStack {
            Form {
                // 第一步 · 当前本地数据（备份范围）
                Section {
                    HStack {
                        Text("宠物数量")
                        Spacer()
                        Text("\(store.pets.count) 只")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("进食项目")
                        Spacer()
                        Text("\(store.foods.count) 项")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("进食记录")
                        Spacer()
                        Text("\(store.logs.count) 条")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("存储位置")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        Text(store.storageLocationDescription)
                            .appFont(.caption)
                    }
                } header: {
                    SheetStepHeader(step: 1, title: "当前本地数据", subtitle: "备份范围：宠物进食全量")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第二步 · 导出备份
                Section {
                    Button {
                        prepareFileExport()
                    } label: {
                        Label("保存到「文件」App", systemImage: "folder.badge.plus")
                    }

                    if let shareFileURL {
                        ShareLink(item: shareFileURL) {
                            Label("发送备份（微信 / 隔空投送等）", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    SheetStepHeader(step: 2, title: "导出备份", subtitle: "JSON · 可回导")
                } footer: {
                    Text("导出的 JSON 包含全部宠物档案、设定的进食项目（含营养比例与单一原料）以及所有历史喂食明细。如需一次导出全部模块，用「设置 → 全量数据导出」。")
                }
                .listRowBackground(AppTheme.cardBackground)

                // 第三步 · 从备份恢复
                Section {
                    Button {
                        showingImporter = true
                    } label: {
                        Label("从「文件」选择 JSON 备份恢复", systemImage: "tray.and.arrow.down")
                    }
                } header: {
                    SheetStepHeader(step: 3, title: "从备份恢复", subtitle: "先预览，再选覆盖或合并")
                } footer: {
                    Text("选择备份文件后会先解析预览条目数量，再由你选择「全量覆盖恢复」或「按 ID 合并补充」。")
                }
                .listRowBackground(AppTheme.cardBackground)

                if !store.pets.isEmpty {
                    Section {
                        Button {
                            showingPDFExport = true
                        } label: {
                            Label("分宠导出喂食报告 PDF（支持时间区间）", systemImage: "doc.text.fill")
                        }
                    } header: {
                        Text("喂食报告 PDF")
                    } footer: {
                        Text("支持选择单只宠物或全部宠物逐只生成独立 A4 PDF 报告，默认导出全量时间，也可手动选择起止日期。")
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
            .navigationTitle("数据导出与导入")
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
                defaultFilename: store.defaultBackupFilename()
            ) { result in
                switch result {
                case .success:
                    statusMessage = "已导出全量备份（\(store.pets.count) 只宠物 · \(store.foods.count) 项食物 · \(store.logs.count) 条记录）"
                    statusIsError = false
                case .failure(let error):
                    if (error as? CocoaError)?.code == .userCancelled {
                        return
                    }
                    statusMessage = "导出失败：\(error.localizedDescription)"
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
            .sheet(isPresented: $showingPDFExport) {
                FeedingReportExportSheet(store: store, initialPetID: store.activePet?.id)
            }
            .confirmationDialog(
                "确认导入备份",
                isPresented: $showingImportChoice,
                titleVisibility: .visible,
                presenting: pendingPayload
            ) { payload in
                Button("全量覆盖恢复（替换现有全部数据）", role: .destructive) {
                    applyImport(payload, mode: .replaceAll)
                }
                Button("合并补充（保留现有，仅追加新条目）") {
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

    // MARK: - Actions

    private func prepareFileExport() {
        do {
            let data = try store.exportBackupData()
            exportDocument = PetFeedingBackupDocument(data: data)
            showingExporter = true
        } catch {
            statusMessage = "生成导出数据失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func refreshShareFileURL() {
        shareFileURL = store.makeTemporaryBackupFileURL()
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
                let parsed = try store.parseBackup(from: data)
                pendingPayload = parsed
                showingImportChoice = true
            } catch {
                statusMessage = "导入失败：\(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    private func applyImport(_ payload: PetFeedingBackupPayload, mode: BackupImportMode) {
        store.applyBackup(payload, mode: mode)
        pendingPayload = nil
        refreshShareFileURL()
        let actionName = mode == .replaceAll ? "全量覆盖恢复" : "合并导入"
        statusMessage = "已完成\(actionName)，当前共 \(store.pets.count) 只宠物 · \(store.foods.count) 项食物 · \(store.logs.count) 条记录"
        statusIsError = false
    }

    private func importPreviewMessage(for payload: PetFeedingBackupPayload) -> String {
        let timeStr = Self.exportedAtFormatter.string(from: payload.exportedAt)
        return "备份文件含 \(payload.pets.count) 只宠物、\(payload.foods.count) 个进食项目、\(payload.logs.count) 条喂食记录（导出时间 \(timeStr)）。"
    }
}
