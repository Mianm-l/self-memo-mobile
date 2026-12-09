import SwiftUI

/// 底部导航第 5 个页签「设置」：收纳原先散落在各页签工具栏里的备份、恢复、导出与模型配置入口
struct SettingsView: View {
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore

    @State private var showingGlobalExport = false
    @State private var showingGlobalImport = false
    @State private var showingFeedingBackup = false
    @State private var showingMedicalBackup = false
    @State private var showingFeedingPDFExport = false
    @State private var showingSlicePicker = false
    @State private var showingModelSettings = false

    var body: some View {
        NavigationStack {
            List {
                Section("数据与备份") {
                    entryRow("全量数据导出（zip · 全部模块）", icon: "archivebox") {
                        showingGlobalExport = true
                    }
                    entryRow("全量数据导入（从 zip 恢复）", icon: "square.and.arrow.down.on.square") {
                        showingGlobalImport = true
                    }
                    entryRow("喂食数据备份与恢复（JSON）", icon: "arrow.up.arrow.down.circle") {
                        showingFeedingBackup = true
                    }
                    entryRow("病史数据备份与恢复", icon: "arrow.up.arrow.down.circle") {
                        showingMedicalBackup = true
                    }
                    entryRow("喂食报告 PDF 导出", icon: "doc.richtext") {
                        showingFeedingPDFExport = true
                    }
                }

                Section("通用") {
                    entryRow("小组件透明背景", icon: "photo.on.rectangle.angled") {
                        showingSlicePicker = true
                    }
                }

                Section("模型与云端") {
                    entryRow("云端模型设置（识图 / 语音共用）", icon: "sparkles") {
                        showingModelSettings = true
                    }
                }
            }
            .navigationTitle("设置")
        }
        .sheet(isPresented: $showingGlobalExport) {
            GlobalDataExportSheet(
                feedingStore: feedingStore,
                medicalStore: medicalStore,
                voiceMemoStore: voiceMemoStore
            )
        }
        .sheet(isPresented: $showingGlobalImport) {
            GlobalDataImportSheet(
                feedingStore: feedingStore,
                medicalStore: medicalStore,
                voiceMemoStore: voiceMemoStore
            )
        }
        .sheet(isPresented: $showingFeedingBackup) {
            PetFeedingBackupSheet(store: feedingStore)
        }
        .sheet(isPresented: $showingMedicalBackup) {
            PetMedicalBackupSheet(feedingStore: feedingStore, medicalStore: medicalStore)
        }
        .sheet(isPresented: $showingFeedingPDFExport) {
            FeedingReportExportSheet(store: feedingStore, initialPetID: feedingStore.activePet?.id)
        }
        .sheet(isPresented: $showingSlicePicker) {
            SlicePickerView()
        }
        .sheet(isPresented: $showingModelSettings) {
            FoodVisionSettingsSheet()
        }
    }

    private func entryRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: icon)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
