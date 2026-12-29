import EventKit
import SwiftUI
import UIKit

/// 「设置」页：收纳备份、导出、恢复、小组件外观与设备 / 模型配置入口（方案 A：由各页签顶栏右上角 ⚙️ 唤起）。
/// 分组顺序：数据与备份（完整备份 → 单模块 / 报告）→ 通用与小组件 → 遛狗与定位 → 模型与云端。
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var voiceMemoStore: VoiceMemoStore
    @ObservedObject var walkImporter: HealthWorkoutImporter
    @ObservedObject var walkTracking: WalkTrackingManager
    var showsDoneButton: Bool = false
    @ObservedObject private var visionSettings = FoodVisionSettingsStore.shared
    @ObservedObject private var fontStore = FontSizeStore.shared

    @State private var showingGlobalExport = false
    @State private var showingGlobalImport = false
    @State private var showingFeedingBackup = false
    @State private var showingMedicalBackup = false
    @State private var showingFeedingPDFExport = false
    @State private var showingSlicePicker = false
    @State private var showingModelSettings = false
    @State private var showingWalkProbe = false
    @State private var showingWatchSettings = false
    @State private var showingFontSize = false
    @State private var locationDiagnosticsEnabled = WalkLocationDiagnostics.isEnabled
    /// 实时活动强调色（v3.5 §5.5）：自由取色，存 App Group，随 30 秒卡片推送生效
    @State private var walkLiveAccentColor = Color(hex: WalkLiveAccent.storedHex)
    @State private var dismissedUnreadableNotices = false
    @State private var widgetBridgeSyncing = false
    @State private var widgetBridgeFeedback: String?

    var body: some View {
        // 数据文件提示的记录存在 UserDefaults；store 每次保存都会触发本页刷新，每次重读即可
        let saveFailures = DataFileRecovery.saveFailures()
        let unreadableNotices = dismissedUnreadableNotices ? [:] : DataFileRecovery.unreadableNotices()
        NavigationStack {
            List {
                if !saveFailures.isEmpty || !unreadableNotices.isEmpty {
                    Section {
                        if !saveFailures.isEmpty {
                            SettingsNoticeCard(
                                icon: "exclamationmark.triangle.fill",
                                tint: AppTheme.danger,
                                title: "数据保存失败",
                                messages: saveFailures.keys.sorted().map { "\($0)：\(saveFailures[$0] ?? "")" },
                                footer: "最近一次修改没有写进磁盘，重启后会丢失。请检查手机剩余存储空间。"
                            )
                            .sheetCardRow()
                            .listRowSeparator(.hidden)
                        }

                        if !unreadableNotices.isEmpty {
                            SettingsNoticeCard(
                                icon: "archivebox.fill",
                                tint: AppTheme.warning,
                                title: "数据文件损坏留档",
                                messages: unreadableNotices.keys.sorted().map {
                                    "\($0)数据文件无法读取，原文件已保留为 \(unreadableNotices[$0] ?? "")。当前显示的是重新开始的数据。"
                                },
                                actionTitle: "知道了",
                                action: {
                                    for module in unreadableNotices.keys {
                                        DataFileRecovery.clearUnreadableNotice(forModule: module)
                                    }
                                    dismissedUnreadableNotices = true
                                }
                            )
                            .sheetCardRow()
                            .listRowSeparator(.hidden)
                        }
                    }
                }

                Section {
                    rowButton(
                        "archivebox.fill",
                        tint: AppTheme.brand,
                        title: "全量数据导出",
                        subtitle: "进食 · 病史 · 语音打包为 .zip",
                        status: "ZIP"
                    ) {
                        showingGlobalExport = true
                    }
                    rowButton(
                        "square.and.arrow.down.on.square",
                        tint: AppTheme.brand,
                        title: "全量数据导入",
                        subtitle: "从 .zip 恢复，可选覆盖或合并",
                        status: "ZIP"
                    ) {
                        showingGlobalImport = true
                    }
                } header: {
                    Text("完整备份 · 全量")
                        .appFont(.footnote)
                } footer: {
                    Text("一次备份全部模块；导入前先核对模块与数量，再选择覆盖或合并。")
                        .appFont(.footnote)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    rowButton(
                        "arrow.up.arrow.down.circle",
                        tint: AppTheme.brand,
                        title: "喂食数据备份与恢复",
                        subtitle: "宠物档案、进食项目与全部喂食记录",
                        status: "JSON"
                    ) {
                        showingFeedingBackup = true
                    }
                    rowButton(
                        "cross.case",
                        tint: AppTheme.medical,
                        title: "病史数据备份与恢复",
                        subtitle: "就诊、用药、报告与图片 / PDF 附件",
                        status: "JSON / ZIP"
                    ) {
                        showingMedicalBackup = true
                    }
                    rowButton(
                        "doc.richtext",
                        tint: AppTheme.brand,
                        title: "喂食报告 PDF 导出",
                        subtitle: "按宠物、按时间区间生成 A4 报告",
                        status: "PDF"
                    ) {
                        showingFeedingPDFExport = true
                    }
                } header: {
                    Text("单模块导出 · 报告")
                        .appFont(.footnote)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    rowButton(
                        "textformat.size",
                        tint: AppTheme.brand,
                        title: "字体大小",
                        subtitle: "滑块与自定义 pt，全局生效",
                        status: fontStore.displayText
                    ) {
                        showingFontSize = true
                    }
                    rowButton(
                        "photo.on.rectangle.angled",
                        tint: AppTheme.brand,
                        title: "小组件透明背景",
                        subtitle: "壁纸切片与透明 / Liquid Glass 外观"
                    ) {
                        showingSlicePicker = true
                    }
                    if !TransparentBackgroundStore.isAppGroupAvailable {
                        rowButton(
                            "arrow.triangle.2.circlepath",
                            tint: AppTheme.brand,
                            title: "小组件同步桥",
                            subtitle: "免费侧载借「提醒事项」同步进食与遛狗小组件",
                            status: widgetBridgeStatusText,
                            statusColor: widgetBridgeStatusColor
                        ) {
                            handleWidgetBridgeAction()
                        }
                    }
                } header: {
                    Text("通用与小组件")
                        .appFont(.footnote)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    rowButton(
                        "applewatch",
                        tint: AppTheme.deviceBadge,
                        title: "设置手表",
                        subtitle: "绑定手表、自动导入与同步",
                        status: watchStatusText
                    ) {
                        showingWatchSettings = true
                    }

                    // 实时活动强调色（v3.5 §5.5）：自由取色，正在记录时改了 30 秒内生效
                    HStack(spacing: 12) {
                        SettingsIconTile(icon: "paintpalette", tint: AppTheme.walkTeal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("实时活动颜色")
                                .appFont(.body)
                            Text("遛狗锁屏卡片的强调色与玻璃底色")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        ColorPicker("", selection: $walkLiveAccentColor, supportsOpacity: false)
                            .labelsHidden()
                    }
                    .frame(minHeight: 44)
                    .onChange(of: walkLiveAccentColor) { _, color in
                        WalkLiveAccent.set(WalkLiveAccent.hex(from: color))
                    }

                    // 手机定位诊断：正在记没有、有没有报错，排查定位不准时看
                    HStack(spacing: 12) {
                        SettingsIconTile(icon: "location.fill", tint: AppTheme.deviceBadge)
                        Text("手机定位")
                            .appFont(.body)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        SettingsStatusText(text: walkTrackingDiagnostic, color: walkTrackingTint)
                    }
                    .frame(minHeight: 44)

                    // 定位诊断开关（方案 §6.6）：打开后把原始定位样本写进临时文件，用来排查读不到数据
                    HStack(spacing: 12) {
                        SettingsIconTile(icon: "waveform.path.ecg", tint: AppTheme.deviceBadge)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("遛狗定位诊断")
                                .appFont(.body)
                            Text("记录原始定位样本，排查定位不准")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Toggle("", isOn: $locationDiagnosticsEnabled)
                            .labelsHidden()
                            .tint(AppTheme.brand)
                    }
                    .frame(minHeight: 44)
                    .onChange(of: locationDiagnosticsEnabled) { _, enabled in
                        WalkLocationDiagnostics.isEnabled = enabled
                        if !enabled {
                            WalkLocationDiagnostics.reset()
                        }
                    }

                    if locationDiagnosticsEnabled {
                        if let sampleURL = WalkLocationDiagnostics.exportFileURL() {
                            ShareLink(item: sampleURL) {
                                SettingsRow(
                                    icon: "square.and.arrow.up",
                                    tint: AppTheme.brand,
                                    title: "导出定位样本",
                                    subtitle: "原始定位与跟踪事件，JSONL",
                                    status: "\(WalkLocationDiagnostics.sampleCount()) 条"
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            SettingsRow(
                                icon: "square.and.arrow.up",
                                tint: AppTheme.deviceBadge,
                                title: "导出定位样本",
                                subtitle: "开始并结束一次遛狗后生成",
                                status: "暂无",
                                showsChevron: false
                            )
                        }
                    }

                    rowButton(
                        "figure.walk",
                        tint: AppTheme.deviceBadge,
                        title: "手表读取验证",
                        subtitle: "阶段 0 · HealthKit 授权与训练读取诊断"
                    ) {
                        showingWalkProbe = true
                    }
                } header: {
                    Text("遛狗与定位")
                        .appFont(.footnote)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    rowButton(
                        "sparkles",
                        tint: AppTheme.medical,
                        title: "云端模型设置",
                        subtitle: "识图与语音共用 · Base URL / 模型 / Key",
                        status: visionSettings.isConfiguredAndEnabled ? "已就绪" : "未配置",
                        statusColor: visionSettings.isConfiguredAndEnabled ? AppTheme.success : .secondary
                    ) {
                        showingModelSettings = true
                    }
                } header: {
                    Text("模型与云端")
                        .appFont(.footnote)
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppTheme.pageBackground)
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(showsDoneButton ? .inline : .large)
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            dismiss()
                        } label: {
                            Text("完成")
                                .appFont(.body.weight(.semibold))
                        }
                    }
                }
            }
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
        .sheet(isPresented: $showingFontSize) {
            FontSizeSettingsView()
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
        // 设置页以 sheet 呈现，自己按当前字号注入倍率并观察 fontStore：调完字号回到本页立即生效，
        // 行文字、分组标题与脚注、弹层里的文字都跟着缩放
        .environment(\.appFontScale, fontStore.scale)
    }

    /// 已绑定手表名；未绑定显示「未绑定」
    private var watchStatusText: String {
        let name = walkImporter.binding.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未绑定" : name
    }

    private var widgetBridgeStatusText: String {
        if widgetBridgeSyncing { return "同步中…" }
        if let feedback = widgetBridgeFeedback { return feedback }
        switch RemindersStore.authorizationStatus {
        case .fullAccess:
            return "已启用"
        case .notDetermined:
            return "点此授权"
        default:
            return "需开权限"
        }
    }

    private var widgetBridgeStatusColor: Color {
        if widgetBridgeSyncing { return .secondary }
        if widgetBridgeFeedback == "同步失败" { return AppTheme.warning }
        return RemindersStore.authorizationStatus == .fullAccess ? AppTheme.brand : AppTheme.warning
    }

    private func handleWidgetBridgeAction() {
        guard !widgetBridgeSyncing else { return }
        let auth = RemindersStore.authorizationStatus
        switch auth {
        case .notDetermined:
            widgetBridgeSyncing = true
            widgetBridgeFeedback = nil
            Task {
                _ = await RemindersStore.requestAccess()
                let ok = await feedingStore.syncWidgetBridgeNow()
                await MainActor.run {
                    widgetBridgeSyncing = false
                    widgetBridgeFeedback = RemindersStore.authorizationStatus == .fullAccess
                        ? (ok ? "已同步" : "同步失败")
                        : "需开权限"
                }
            }
        case .fullAccess:
            widgetBridgeSyncing = true
            widgetBridgeFeedback = nil
            Task {
                let ok = await feedingStore.syncWidgetBridgeNow()
                await MainActor.run {
                    widgetBridgeSyncing = false
                    widgetBridgeFeedback = ok ? "已同步" : "同步失败"
                }
            }
        default:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
    }

    /// 手机定位的诊断文本（单行截断，不撑高行）
    private var walkTrackingDiagnostic: String {
        var text: String
        switch walkTracking.state {
        case .idle: text = "未在记录"
        case .locating: text = "等定位中"
        case .tracking:
            if walkTracking.locationStale {
                text = "记录中 · 位置未更新"
            } else if let accuracy = walkTracking.liveAccuracyM {
                text = String(format: "记录中 · ±%.0f m", accuracy)
            } else {
                text = "记录中"
            }
        }
        if let error = walkTracking.lastError {
            text += " · \(error)"
        }
        return text
    }

    private var walkTrackingTint: Color {
        (walkTracking.lastError != nil || walkTracking.locationStale) ? AppTheme.warning : .secondary
    }

    private func rowButton(
        _ icon: String,
        tint: Color,
        title: String,
        subtitle: String? = nil,
        status: String? = nil,
        statusColor: Color = .secondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SettingsRow(
                icon: icon,
                tint: tint,
                title: title,
                subtitle: subtitle,
                status: status,
                statusColor: statusColor
            )
        }
        .buttonStyle(.plain)
    }
}
