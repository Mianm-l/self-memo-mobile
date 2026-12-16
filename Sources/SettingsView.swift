import SwiftUI

/// 底部导航第 5 个页签「设置」：收纳原先散落在各页签工具栏里的备份、恢复、导出与模型配置入口
struct SettingsView: View {
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore
    @ObservedObject var walkImporter: HealthWorkoutImporter
    @ObservedObject var walkTracking: WalkTrackingManager

    @State private var showingGlobalExport = false
    @State private var showingGlobalImport = false
    @State private var showingFeedingBackup = false
    @State private var showingMedicalBackup = false
    @State private var showingFeedingPDFExport = false
    @State private var showingSlicePicker = false
    @State private var showingModelSettings = false
    @State private var showingWalkProbe = false
    @State private var showingWatchSettings = false
    @State private var dismissedUnreadableNotices = false

    var body: some View {
        // 数据文件提示的记录存在 UserDefaults；store 每次保存都会触发本页刷新，每次重读即可
        let saveFailures = DataFileRecovery.saveFailures()
        let unreadableNotices = dismissedUnreadableNotices ? [:] : DataFileRecovery.unreadableNotices()
        NavigationStack {
            List {
                if !saveFailures.isEmpty {
                    Section {
                        ForEach(saveFailures.keys.sorted(), id: \.self) { module in
                            Label("\(module)：\(saveFailures[module] ?? "")", systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("数据保存失败")
                    } footer: {
                        Text("最近一次修改没有写进磁盘，重启后会丢失。请检查手机剩余存储空间。")
                    }
                }

                if !unreadableNotices.isEmpty {
                    Section {
                        ForEach(unreadableNotices.keys.sorted(), id: \.self) { module in
                            Label(
                                "\(module)数据文件无法读取，原文件已保留为 \(unreadableNotices[module] ?? "")。当前显示的是重新开始的数据。",
                                systemImage: "archivebox"
                            )
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        }
                        Button("知道了") {
                            for module in unreadableNotices.keys {
                                DataFileRecovery.clearUnreadableNotice(forModule: module)
                            }
                            dismissedUnreadableNotices = true
                        }
                    } header: {
                        Text("数据文件损坏留档")
                    }
                }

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

                // 遛狗方案阶段 0：只验证侧载后能不能读 Apple 健康里的训练和路线
                Section("遛狗") {
                    entryRow("设置手表", icon: "applewatch") {
                        showingWatchSettings = true
                    }
                    // 手机定位诊断：正在记没有、有没有报错，排查定位不准时看
                    HStack {
                        Text("手机定位")
                        Spacer()
                        Text(walkTrackingDiagnostic)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    entryRow("手表读取验证（阶段 0）", icon: "figure.walk") {
                        showingWalkProbe = true
                    }
                }

                Section("模型与云端") {
                    entryRow("云端模型设置（识图 / 语音共用）", icon: "sparkles") {
                        showingModelSettings = true
                    }
                }
            }
            .contentMargins(.bottom, AppTheme.tabBarClearance, for: .scrollContent)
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
        .sheet(isPresented: $showingWatchSettings) {
            WatchSettingsSheet(store: feedingStore, importer: walkImporter)
        }
        .sheet(isPresented: $showingWalkProbe) {
            WalkHealthKitProbeView()
        }
    }

    /// 手机定位的诊断文本
    private var walkTrackingDiagnostic: String {
        var text: String
        switch walkTracking.state {
        case .idle: text = "未在记录"
        case .locating: text = "等定位中"
        case .tracking: text = "记录中"
        }
        if let error = walkTracking.lastError {
            text += " · \(error)"
        }
        return text
    }

    private func entryRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {            HStack {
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
