import PhotosUI
import SwiftUI
import UIKit
import WidgetKit

// MARK: - Report Detail View

/// 检测报告详情页：定量指标范围条 + 异常筛选 + 影像所见印象 + 原图/PDF 画廊
struct MedicalReportDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let reportID: UUID

    @State private var showAbnormalOnly = false
    @State private var showingEditSheet = false
    @State private var showingGallery = false
    @State private var showingRawText = false
    @State private var showingDeleteConfirm = false
    @State private var tagSavedFeedback: String? = nil

    private var report: MedicalReport? {
        medicalStore.reports.first(where: { $0.id == reportID })
    }

    private var pet: PetProfile? {
        guard let report else { return nil }
        return feedingStore.pets.first(where: { $0.id == report.petID })
    }

    var body: some View {
        Group {
            if let report {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        headerCard(report)

                        if !report.impressions.isEmpty {
                            impressionsCard(report)
                        }

                        if !report.labItems.isEmpty {
                            labSectionCard(report)
                        }

                        if !report.findings.isEmpty {
                            findingsCard(report)
                        }

                        if !report.clinicalHints.isEmpty {
                            clinicalHintsCard(report)
                        }

                        if !report.note.isEmpty {
                            noteCard(report.note)
                        }

                        attachmentsAndTraceCard(report)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                    .appTabBarBottomInset()
                }
                .background(AppTheme.pageBackground)
                .navigationTitle(report.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                showingEditSheet = true
                            } label: {
                                Label("编辑 / 校对内容", systemImage: "pencil")
                            }

                            if report.visitID != nil && medicalStore.reports(forVisit: report.visitID!).count > 1 {
                                Button {
                                    medicalStore.detachReportToOwnVisit(reportID: report.id)
                                } label: {
                                    Label("拆分为独立就诊卡片", systemImage: "arrow.up.right.square")
                                }
                            }

                            Button(role: .destructive) {
                                showingDeleteConfirm = true
                            } label: {
                                Label("删除此报告", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .sheet(isPresented: $showingEditSheet) {
                    ReportScannerSheet(
                        feedingStore: feedingStore,
                        medicalStore: medicalStore,
                        target: ReportScannerTarget(petID: report.petID, visitID: report.visitID, editingReport: report)
                    )
                }
                .sheet(isPresented: $showingGallery) {
                    gallerySheet(for: report)
                }
                .sheet(isPresented: $showingRawText) {
                    rawTextSheet(report.rawOCRText)
                }
                .alert("确认删除此报告？", isPresented: $showingDeleteConfirm) {
                    Button("删除", role: .destructive) {
                        medicalStore.deleteReport(id: report.id)
                        dismiss()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将同时移除该报告保存的扫描原图或 PDF 附件。")
                }
            } else {
                ContentUnavailableView("报告已被删除", systemImage: "doc.questionmark")
            }
        }
    }

    private func headerCard(_ report: MedicalReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(report.category.label, systemImage: report.category.systemImage)
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(report.category.color)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(report.category.color.opacity(0.14), in: Capsule())

                Spacer()

                Text(report.summaryBadgeText)
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(report.hasAnyAbnormality ? AppTheme.danger : AppTheme.success)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        (report.hasAnyAbnormality ? AppTheme.danger : AppTheme.success).opacity(0.13),
                        in: Capsule()
                    )
            }

            Text(report.title)
                .appFont(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 4) {
                metaRow(label: "检测时间", value: PetMedicalStore.formatDateTime(report.reportDate))
                if !report.hospitalName.isEmpty {
                    metaRow(label: "检查医院", value: report.hospitalName)
                }
                let cleanDoctor = PetMedicalStore.sanitizedDoctorName(report.doctorName)
                if !cleanDoctor.isEmpty {
                    metaRow(label: "报告医生", value: cleanDoctor)
                }
                if !report.sampleType.isEmpty {
                    metaRow(label: "样本类型", value: report.sampleType)
                }
                if !report.reportNumber.isEmpty {
                    metaRow(label: "报告编号", value: report.reportNumber)
                }
            }
        }
        .appCard()
    }

    private func metaRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .appFont(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Spacer()
        }
    }

    private func impressionsCard(_ report: MedicalReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("检查印象 / 诊断结论", systemImage: "exclamationmark.bubble.fill")
                    .appFont(.subheadline.weight(.bold))
                    .foregroundStyle(AppTheme.warning)
                Spacer()
                if let tagSavedFeedback {
                    Text(tagSavedFeedback)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.success)
                }
            }

            ForEach(Array(report.impressions.enumerated()), id: \.offset) { idx, impression in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(idx + 1).")
                        .appFont(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(AppTheme.warning)
                        .padding(.top, 2)
                    Text(impression)
                        .appFont(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let pet {
                        let alreadyAdded = pet.chronicConditions.contains(impression)
                        Button {
                            addChronicTag(impression, to: pet)
                        } label: {
                            Text(alreadyAdded ? "已关注" : "+ 关注")
                                .appFont(.caption2.weight(.semibold))
                        }
                        .buttonStyle(AppTintedCapsuleButtonStyle())
                        .disabled(alreadyAdded)
                    }
                }
                if idx < report.impressions.count - 1 {
                    Divider()
                }
            }
        }
        .padding(AppTheme.cardPadding)
        .background(
            AppTheme.soft(AppTheme.warning, opacity: 0.09),
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                .strokeBorder(AppTheme.soft(AppTheme.warning, opacity: 0.28), lineWidth: 1)
        )
    }

    private func labSectionCard(_ report: MedicalReport) -> some View {
        let abnormalCount = report.abnormalLabItems.count
        let displayed = (showAbnormalOnly && abnormalCount > 0)
            ? report.abnormalLabItems
            : report.labItems
        let reportSpecimen = PetMedicalStore.normalizedSpecimen(for: report)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("检验指标明细")
                    .appFont(.headline)
                Spacer()
                if abnormalCount > 0 {
                    Picker("筛选", selection: $showAbnormalOnly) {
                        Text("全部 (\(report.labItems.count))").tag(false)
                        Text("异常 (\(abnormalCount))").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 175)
                }
            }

            ForEach(Array(displayed.enumerated()), id: \.element.id) { idx, item in
                if idx > 0 {
                    Divider()
                }
                let canonicalKey = PetMedicalStore.resolvedIndicatorCanonicalKey(for: item)
                let isTracked = !canonicalKey.isEmpty && feedingStore.isTrackingIndicator(
                    canonicalKey,
                    specimenLabel: reportSpecimen.label,
                    for: report.petID
                )

                HStack(alignment: .center, spacing: 8) {
                    if let series = medicalStore.labTrendSeries(
                        for: report.petID,
                        canonicalKey: canonicalKey,
                        specimenKey: reportSpecimen.key
                    ),
                       item.numericValue != nil {
                        NavigationLink {
                            LabTrendSeriesDetailView(
                                feedingStore: feedingStore,
                                medicalStore: medicalStore,
                                petID: report.petID,
                                series: series
                            )
                        } label: {
                            labIndicatorRow(item, showTrendHint: true)
                        }
                        .buttonStyle(.plain)
                    } else {
                        labIndicatorRow(item, showTrendHint: false)
                    }

                    if !canonicalKey.isEmpty {
                        Button {
                            feedingStore.toggleTrackedIndicator(
                                canonicalKey,
                                specimenLabel: reportSpecimen.label,
                                for: report.petID
                            )
                        } label: {
                            Image(systemName: isTracked ? "star.fill" : "star")
                                .appFont(.subheadline)
                                .foregroundStyle(isTracked ? AppTheme.warning : Color.secondary.opacity(0.45))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .appCard()
    }

    private func labIndicatorRow(_ item: LabIndicatorItem, showTrendHint: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item.displayTitle)
                            .appFont(.subheadline.weight(.medium))
                            .foregroundStyle(item.flag.isAbnormal ? item.flag.color : .primary)
                        if showTrendHint {
                            Image(systemName: "chart.xyaxis.line")
                                .appFont(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    HStack(spacing: 6) {
                        if !item.sectionName.isEmpty {
                            Text(item.sectionName)
                        }
                        if !item.referenceText.isEmpty {
                            Text("参考 \(item.referenceText)")
                        }
                        if !item.conclusion.isEmpty {
                            Text("· \(item.conclusion)")
                                .foregroundStyle(item.flag.isAbnormal ? item.flag.color : .secondary)
                        }
                    }
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(item.valueText)
                            .appFont(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(item.flag.isAbnormal ? item.flag.color : .primary)
                        if !item.unit.isEmpty {
                            Text(item.unit)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(item.flag.shortBadge)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(item.flag.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.soft(item.flag.color, opacity: 0.14), in: Capsule())
                }
            }

            if let ratio = item.rangePositionRatio {
                IndicatorRangeBar(ratio: ratio, markerColor: item.flag.color)
            }
        }
        .padding(.vertical, 2)
    }

    private func findingsCard(_ report: MedicalReport) -> some View {
        let cleanedFindings = ReportFindingItem.cleanedForDisplay(report.findings)

        return VStack(alignment: .leading, spacing: 10) {
            Text("检查所见")
                .appFont(.headline)

            ForEach(Array(cleanedFindings.enumerated()), id: \.offset) { idx, item in
                if idx > 0 { Divider() }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if !item.indexNumber.isEmpty {
                            Text("\(item.indexNumber).")
                                .appFont(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if !item.organOrRegion.isEmpty {
                            Text(item.organOrRegion)
                                .appFont(.caption.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    (item.isAbnormal ? AppTheme.danger : AppTheme.brand).opacity(0.13),
                                    in: Capsule()
                                )
                                .foregroundStyle(item.isAbnormal ? AppTheme.danger : AppTheme.brand)
                        }
                        ForEach(item.measurements, id: \.self) { size in
                            Text(size)
                                .appFont(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.innerFill, in: Capsule())
                        }
                        Spacer()
                        if item.isAbnormal {
                            Text("关注")
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.danger)
                        }
                    }

                    Text(item.content)
                        .appFont(.subheadline)
                        .foregroundStyle(.primary)
                }
                .padding(.vertical, 2)
            }
        }
        .appCard()
    }

    private func clinicalHintsCard(_ report: MedicalReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup("结果说明与临床诊断提示（\(report.clinicalHints.count) 条）") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.clinicalHints.enumerated()), id: \.offset) { idx, hint in
                        Text(hint)
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if idx < report.clinicalHints.count - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.top, 6)
            }
            .appFont(.subheadline.weight(.semibold))
        }
        .appCard()
    }

    private func noteCard(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("个人备注")
                .appFont(.subheadline.weight(.bold))
            Text(note)
                .appFont(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
    }

    private func attachmentsAndTraceCard(_ report: MedicalReport) -> some View {
        // 小预览图走 ImageIO 缩略图缓存通道；若这里同步解码整张原图，报告带照片附件时明细页会明显卡顿
        let images = report.attachments.compactMap { medicalStore.loadAttachmentThumbnail($0, ownerID: report.id) }
        let pdfAttachment = report.attachments.first(where: { $0.kind == .pdf })

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("原始报告与扫描件")
                    .appFont(.subheadline.weight(.bold))
                Spacer()
                if !report.rawOCRText.isEmpty {
                    Button("查看 OCR 原文") {
                        showingRawText = true
                    }
                    .appFont(.caption.weight(.semibold))
                }
            }

            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(images.enumerated()), id: \.offset) { index, img in
                            Button {
                                showingGallery = true
                            } label: {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 82, height: 108)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(
                                        Text("第\(index + 1)页")
                                            .appFont(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.55), in: Capsule())
                                            .padding(4),
                                        alignment: .bottomLeading
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else if let pdfAtt = pdfAttachment {
                Button {
                    showingGallery = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.richtext.fill")
                            .appFont(.title2)
                            .foregroundStyle(AppTheme.brand)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pdfAtt.caption.isEmpty ? "原始 PDF 报告" : pdfAtt.caption)
                                .appFont(.subheadline.weight(.semibold))
                            Text("点击查看全部页面与超声/分布图")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(AppTheme.innerFill, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Text("未附加原图或 PDF 文件")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .appCard()
    }

    private func gallerySheet(for report: MedicalReport) -> some View {
        // 画廊按屏幕观感降采样到 2048px：放大查看依然清晰,同时避免整张原图同步解码造成的卡顿
        let images = report.attachments.compactMap {
            medicalStore.loadAttachmentThumbnail($0, ownerID: report.id, maxDimension: 2048)
        }
        let pdfURL = report.attachments
            .first(where: { $0.kind == .pdf })
            .flatMap { medicalStore.attachmentURL(for: $0, ownerID: report.id) }
        return AttachmentPreviewGallerySheet(title: report.title, images: images, pdfURL: pdfURL)
    }

    private func rawTextSheet(_ rawText: String) -> some View {
        NavigationStack {
            ScrollView {
                Text(rawText)
                    .appFont(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("OCR 识别原文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingRawText = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addChronicTag(_ tag: String, to pet: PetProfile) {
        var updated = pet
        if !updated.chronicConditions.contains(tag) {
            updated.chronicConditions.append(tag)
            let prev = feedingStore.selectedPetID
            feedingStore.savePet(updated)
            if let prev { feedingStore.selectedPetID = prev }
            tagSavedFeedback = "已加入宠物慢性关注"
        }
    }
}

/// 仿血液形态学「低 | 正常 | 高」三段式区间可视化条
struct IndicatorRangeBar: View {
    let ratio: Double
    let markerColor: Color

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { geo in
                let w = geo.size.width
                let markerX = Swift.max(5, Swift.min(w - 5, w * ratio))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AppTheme.trackFill)
                        .frame(height: 5)

                    // 中段 25% ~ 75% 为正常参考绿区
                    Rectangle()
                        .fill(AppTheme.success.opacity(0.32))
                        .frame(width: w * 0.50, height: 5)
                        .offset(x: w * 0.25)

                    Circle()
                        .fill(markerColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.2))
                        .offset(x: markerX - 4.5)
                }
            }
            .frame(height: 10)

            HStack {
                Text("低")
                Spacer()
                Text("正常")
                Spacer()
                Text("高")
            }
            .appFont(.system(size: 9, weight: .medium))
            .foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Medical Visit Editor & Reminder Sync

enum MedicineBoxScanMode: String {
    case camera
    case photoLibrary
}

enum MedicationEditorTarget: Identifiable {
    case create(autoScan: MedicineBoxScanMode?)
    case edit(MedicationEntry)

    var id: String {
        switch self {
        case .create(let scan):
            return "med-create-\(scan?.rawValue ?? "manual")"
        case .edit(let entry):
            return "med-edit-\(entry.id.uuidString)"
        }
    }
}

struct MedicalVisitEditorTarget: Identifiable {
    let id = UUID()
    let petID: UUID
    let defaultEventType: MedicalEventType
    let editingVisit: MedicalVisit?
    let autoScanBox: MedicineBoxScanMode?

    init(
        petID: UUID,
        defaultEventType: MedicalEventType = .visit,
        editingVisit: MedicalVisit? = nil,
        autoScanBox: MedicineBoxScanMode? = nil
    ) {
        self.petID = petID
        self.defaultEventType = defaultEventType
        self.editingVisit = editingVisit
        self.autoScanBox = autoScanBox
    }
}

struct ReminderSyncDraft: Identifiable {
    let id = UUID()
    let kind: SyncKind
    let defaultTitle: String
    let defaultNotes: String
    let dueDate: Date

    enum SyncKind {
        case followUp
        case preventive
    }
}

/// 新增 / 编辑就诊记录、用药方案、疫苗/驱虫及复诊提醒（支持一键写入系统「提醒事项」联动第一页）
struct MedicalVisitEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let target: MedicalVisitEditorTarget

    @State private var eventType: MedicalEventType = .visit
    @State private var visitDate: Date = Date()
    @State private var title: String = ""
    @State private var hospitalName: String = ""
    @State private var doctorName: String = ""
    @State private var symptoms: String = ""
    @State private var diagnosis: String = ""
    @State private var treatmentPlan: String = ""
    @State private var medications: [MedicationEntry] = []

    // 疫苗 / 驱虫
    @State private var preventiveCategory: PreventiveCategory = .combinedDeworm
    @State private var preventiveBrand: String = ""
    @State private var preventiveProduct: String = ""
    @State private var preventiveDosage: String = ""
    @State private var preventiveWeightRange: String = ""
    @State private var preventiveRawOCR: String = ""
    @State private var hasPreventiveNextDue: Bool = false
    @State private var preventiveNextDue: Date = Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date()
    @State private var preventiveReminderID: String? = nil
    @State private var preventiveReminderList: String? = nil

    // 药盒 / 驱虫盒扫描状态
    @State private var showingPreventiveCamera = false
    @State private var showingPreventivePhotoPicker = false
    @State private var preventivePhotoItem: PhotosPickerItem? = nil
    @State private var isScanningPreventiveBox = false
    @State private var preventiveScanMessage: String? = nil
    @State private var preventiveScanIsError = false
    @State private var showingPreventiveRawOCR = false
    @State private var scannedBoxImages: [UIImage] = []

    // 复诊提醒
    @State private var hasFollowUp: Bool = false
    @State private var followUpDate: Date = Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    @State private var followUpNote: String = ""
    @State private var followUpReminderID: String? = nil
    @State private var followUpReminderList: String? = nil

    private struct SymptomPhotoDraft: Identifiable {
        let id: UUID
        let existingAttachment: MedicalAttachment?
        let newImage: UIImage?
        let previewImage: UIImage?
        var caption: String
        let createdAt: Date
    }

    private struct SymptomGalleryPreviewTarget: Identifiable {
        let id = UUID()
        let initialIndex: Int
    }

    @State private var note: String = ""
    @State private var keptBoxAttachments: [MedicalAttachment] = []
    @State private var symptomDrafts: [SymptomPhotoDraft] = []
    @State private var showingSymptomCamera = false
    @State private var showingSymptomPhotoPicker = false
    @State private var symptomPhotoItems: [PhotosPickerItem] = []
    @State private var isLoadingSymptomPhotos = false
    @State private var symptomPhotoNotice: String? = nil
    @State private var symptomGalleryTarget: SymptomGalleryPreviewTarget? = nil

    @State private var medicationSheetTarget: MedicationEditorTarget? = nil
    @State private var reminderSyncDraft: ReminderSyncDraft? = nil
    @State private var showDeleteConfirm = false
    @State private var syncBanner: String? = nil
    @State private var didAutoStartBoxScan = false
    @State private var didLoadInitial = false

    private var remainingSymptomPhotoSlots: Int {
        Swift.max(0, MedicalVisit.maxSymptomPhotos - symptomDrafts.count)
    }

    private var existingVisit: MedicalVisit? {
        target.editingVisit
    }

    private var petName: String {
        feedingStore.pets.first(where: { $0.id == target.petID })?.name ?? "宠物"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("事件类型与时间") {
                    Picker("类型", selection: $eventType) {
                        ForEach(MedicalEventType.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }

                    DatePicker("记录日期", selection: $visitDate, displayedComponents: [.date, .hourAndMinute])

                    HStack {
                        Text("标题")
                        Spacer()
                        TextField("如：急性肠胃炎复查 / 月度驱虫", text: $title)
                            .multilineTextAlignment(.trailing)
                    }

                    if eventType == .visit || eventType == .checkup {
                        HStack {
                            Text("医院")
                            Spacer()
                            TextField("如：海之大宠物医院世贸总院", text: $hospitalName)
                                .multilineTextAlignment(.trailing)
                        }
                        HStack {
                            Text("医生")
                            Spacer()
                            TextField("可选", text: $doctorName)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                if eventType == .vaccineDeworm {
                    preventiveSection
                    if !medications.isEmpty {
                        medicationsSection
                    }
                    if !symptomDrafts.isEmpty {
                        symptomPhotosSection
                    }
                } else if eventType == .medication {
                    medicationsSection
                    Section {
                        DisclosureGroup("关联症状或医嘱（可选）") {
                            TextField("主诉 / 症状（如：呕吐、精神沉郁）", text: $symptoms, axis: .vertical)
                                .lineLimit(1...3)
                            TextField("诊断结论（如：轻度炎症）", text: $diagnosis, axis: .vertical)
                                .lineLimit(1...3)
                            TextField("医嘱与处置方案", text: $treatmentPlan, axis: .vertical)
                                .lineLimit(1...4)
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                    if !symptomDrafts.isEmpty {
                        symptomPhotosSection
                    }
                } else {
                    clinicalContentSection
                    symptomPhotosSection
                    medicationsSection
                }

                followUpSection

                if let syncBanner {
                    Section {
                        Label(syncBanner, systemImage: "checkmark.circle.fill")
                            .appFont(.footnote)
                            .foregroundStyle(AppTheme.success)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }

                Section("其他备注") {
                    TextField("可选备注", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                }
                .listRowBackground(AppTheme.cardBackground)

                if let existing = existingVisit {
                    let attachedCount = medicalStore.reports(forVisit: existing.id).count
                    Section {
                        Button("删除此条记录", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    } footer: {
                        if attachedCount > 0 {
                            Text("该就诊下关联了 \(attachedCount) 份检测报告，删除就诊时可选择保留报告。")
                        }
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .navigationTitle(existingVisit == nil ? "新增病史记录" : "编辑病史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        saveAndClose()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                loadInitialState()
            }
            .fullScreenCover(isPresented: $showingPreventiveCamera) {
                CameraImagePicker { captured in
                    Task { await runPreventiveBoxOCR(on: captured) }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showingSymptomCamera) {
                CameraImagePicker { captured in
                    appendSymptomImages([captured])
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showingPreventivePhotoPicker, selection: $preventivePhotoItem, matching: .images)
            .photosPicker(
                isPresented: $showingSymptomPhotoPicker,
                selection: $symptomPhotoItems,
                maxSelectionCount: Swift.max(1, remainingSymptomPhotoSlots),
                matching: .images
            )
            .onChange(of: preventivePhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await runPreventiveBoxOCR(on: image)
                    } else {
                        preventiveScanMessage = "读取相册图片失败，请重试"
                        preventiveScanIsError = true
                    }
                    preventivePhotoItem = nil
                }
            }
            .onChange(of: symptomPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    await importSelectedSymptomPhotos(newItems)
                }
            }
            .sheet(item: $symptomGalleryTarget) { preview in
                let galleryItems: [GalleryAttachmentItem] = symptomDrafts.compactMap { draft in
                    let fullImg: UIImage?
                    if let newImg = draft.newImage {
                        fullImg = newImg
                    } else if let existing = draft.existingAttachment, let visitID = existingVisit?.id {
                        fullImg = medicalStore.loadAttachmentImage(existing, ownerID: visitID) ?? draft.previewImage
                    } else {
                        fullImg = draft.previewImage
                    }
                    guard let image = fullImg else { return nil }
                    return GalleryAttachmentItem(
                        id: draft.id,
                        image: image,
                        caption: draft.caption,
                        createdAt: draft.createdAt
                    )
                }
                let tappedID = symptomDrafts.indices.contains(preview.initialIndex) ? symptomDrafts[preview.initialIndex].id : nil
                let resolvedIndex = tappedID.flatMap { id in galleryItems.firstIndex(where: { $0.id == id }) } ?? 0
                AttachmentPreviewGallerySheet(
                    title: "症状图片预览",
                    items: galleryItems,
                    initialIndex: resolvedIndex
                )
            }
            .sheet(isPresented: $showingPreventiveRawOCR) {
                rawOCRTextModal(title: "驱虫/药盒识别原文", text: preventiveRawOCR) {
                    showingPreventiveRawOCR = false
                }
            }
            .sheet(item: $medicationSheetTarget) { medTarget in
                MedicationEntryEditorSheet(target: medTarget) { entry, boxImage in
                    if let idx = medications.firstIndex(where: { $0.id == entry.id }) {
                        medications[idx] = entry
                    } else {
                        medications.append(entry)
                    }
                    if let boxImage {
                        scannedBoxImages.append(boxImage)
                    }
                }
            }
            .sheet(item: $reminderSyncDraft) { draft in
                CreateSystemReminderSheet(
                    initialTitle: draft.defaultTitle,
                    initialNotes: draft.defaultNotes,
                    initialDueDate: draft.dueDate
                ) { itemID, listName in
                    switch draft.kind {
                    case .followUp:
                        followUpReminderID = itemID
                        followUpReminderList = listName
                        syncBanner = "复诊提醒已写入系统「\(listName)」，到期当天将出现在「今日待办」"
                    case .preventive:
                        preventiveReminderID = itemID
                        preventiveReminderList = listName
                        syncBanner = "下次\(preventiveCategory.label)提醒已写入系统「\(listName)」"
                    }
                }
            }
            .alert("删除病史记录？", isPresented: $showDeleteConfirm) {
                if let existing = existingVisit {
                    let attachedCount = medicalStore.reports(forVisit: existing.id).count
                    if attachedCount > 0 {
                        Button("仅删就诊（保留 \(attachedCount) 份报告）") {
                            medicalStore.deleteVisit(id: existing.id, deleteAttachedReports: false)
                            dismiss()
                        }
                        Button("连同报告一起删除", role: .destructive) {
                            medicalStore.deleteVisit(id: existing.id, deleteAttachedReports: true)
                            dismiss()
                        }
                    } else {
                        Button("删除", role: .destructive) {
                            medicalStore.deleteVisit(id: existing.id, deleteAttachedReports: false)
                            dismiss()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private var clinicalContentSection: some View {
        Section("症状、诊断与处置") {
            TextField("主诉 / 症状（如：呕吐、精神沉郁、食欲减退）", text: $symptoms, axis: .vertical)
                .lineLimit(1...3)
            TextField("诊断结论（如：轻度炎症、胃内疑似异物）", text: $diagnosis, axis: .vertical)
                .lineLimit(1...3)
            TextField("医嘱与处置方案（如：禁食观察、清淡饮食、输液）", text: $treatmentPlan, axis: .vertical)
                .lineLimit(1...4)
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var symptomPhotosSection: some View {
        Section {
            HStack(spacing: 8) {
                Button {
                    launchSymptomCamera()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "camera.fill")
                        Text("拍照记录")
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())
                .disabled(remainingSymptomPhotoSlots == 0 || isLoadingSymptomPhotos)

                Button {
                    showingSymptomPhotoPicker = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle")
                        Text("相册选图")
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppSecondaryPillButtonStyle())
                .disabled(remainingSymptomPhotoSlots == 0 || isLoadingSymptomPhotos)
            }
            .appFont(.caption.weight(.semibold))

            if isLoadingSymptomPhotos {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在处理症状图片…")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let symptomPhotoNotice {
                Label(symptomPhotoNotice, systemImage: "exclamationmark.circle")
                    .appFont(.caption)
                    .foregroundStyle(AppTheme.warning)
            }

            ForEach($symptomDrafts) { $draft in
                let draftID = draft.id
                let idx = symptomDrafts.firstIndex(where: { $0.id == draftID }) ?? 0
                HStack(alignment: .top, spacing: 10) {
                    Button {
                        symptomGalleryTarget = SymptomGalleryPreviewTarget(initialIndex: idx)
                    } label: {
                        Group {
                            if let img = draft.previewImage {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                ZStack {
                                    AppTheme.innerFill
                                    Image(systemName: "photo")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            Text("\(idx + 1)")
                                .appFont(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.black.opacity(0.6), in: Capsule())
                                .padding(4),
                            alignment: .topLeading
                        )
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 4) {
                        TextField("添加该图片备注（如：左耳红肿、呕吐物）", text: $draft.caption, axis: .vertical)
                            .appFont(.subheadline)
                            .lineLimit(1...3)

                        HStack(spacing: 4) {
                            Text(PetMedicalStore.formatDateTime(draft.createdAt))
                                .appFont(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            if draft.existingAttachment != nil && draft.previewImage == nil {
                                Text("· 原图未在当前设备")
                                    .appFont(.caption2)
                                    .foregroundStyle(AppTheme.warning)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button(role: .destructive) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            symptomDrafts.removeAll { $0.id == draftID }
                            symptomPhotoNotice = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .appFont(.title3)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除第 \(idx + 1) 张症状图片")
                }
                .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text("当前症状图片")
                Spacer()
                Text("\(symptomDrafts.count)/\(MedicalVisit.maxSymptomPhotos) 张")
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(symptomDrafts.count >= MedicalVisit.maxSymptomPhotos ? AppTheme.warning : .secondary)
            }
        } footer: {
            Text("每条记录最多 \(MedicalVisit.maxSymptomPhotos) 张，可为每张图片单独写备注；点击缩略图可放大查看，图片仅保存在本机。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var preventiveSection: some View {
        Section {
            HStack(spacing: 8) {
                Button {
                    launchPreventiveCamera()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "camera.fill")
                        Text("拍照扫驱虫/疫苗盒")
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())
                .disabled(isScanningPreventiveBox)

                Button {
                    showingPreventivePhotoPicker = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle")
                        Text("相册识图")
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppSecondaryPillButtonStyle())
                .disabled(isScanningPreventiveBox)
            }
            .appFont(.caption.weight(.semibold))

            if isScanningPreventiveBox {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在离线识别药盒品牌、规格与适用体重…")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let preventiveScanMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        preventiveScanMessage,
                        systemImage: preventiveScanIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                    )
                    .appFont(.caption)
                    .foregroundStyle(preventiveScanIsError ? AppTheme.danger : AppTheme.success)

                    if !preventiveRawOCR.isEmpty {
                        Button("查看药盒识别原文") {
                            showingPreventiveRawOCR = true
                        }
                        .appFont(.caption2.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                }
            }

            Picker("预防类别", selection: $preventiveCategory) {
                ForEach(PreventiveCategory.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .onChange(of: preventiveCategory) { _, newCat in
                if existingVisit == nil {
                    preventiveNextDue = Calendar.current.date(byAdding: .day, value: newCat.suggestedIntervalDays, to: visitDate) ?? visitDate
                }
            }

            HStack {
                Text("品牌 / 厂家")
                Spacer()
                TextField("如：勃林格 / 硕腾 / 礼蓝", text: $preventiveBrand)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("药名 / 产品名")
                Spacer()
                TextField("如：超可信 / 大宠爱 / 拜宠清 / 卫佳捌", text: $preventiveProduct)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("规格 / 计量")
                Spacer()
                TextField("如：1粒 / 1支 (0.7ml)", text: $preventiveDosage)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("适用体重")
                Spacer()
                TextField("如：7.5-15kg（可选）", text: $preventiveWeightRange)
                    .multilineTextAlignment(.trailing)
            }

            Toggle("设置下次提醒日期", isOn: $hasPreventiveNextDue)

            if hasPreventiveNextDue {
                DatePicker("下次计划日期", selection: $preventiveNextDue, displayedComponents: .date)

                HStack(spacing: 8) {
                    quickOffsetButton("+30天") {
                        preventiveNextDue = Calendar.current.date(byAdding: .day, value: 30, to: visitDate) ?? visitDate
                    }
                    quickOffsetButton("+90天") {
                        preventiveNextDue = Calendar.current.date(byAdding: .day, value: 90, to: visitDate) ?? visitDate
                    }
                    quickOffsetButton("+1年") {
                        preventiveNextDue = Calendar.current.date(byAdding: .year, value: 1, to: visitDate) ?? visitDate
                    }
                }

                HStack {
                    if let listName = preventiveReminderList {
                        Label("已写入「\(listName)」", systemImage: "checkmark.circle.fill")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)
                    }
                    Spacer()
                    Button(preventiveReminderID == nil ? "一键写入提醒事项" : "重新写入提醒") {
                        let prod = preventiveProduct.trimmingCharacters(in: .whitespacesAndNewlines)
                        let brand = preventiveBrand.trimmingCharacters(in: .whitespacesAndNewlines)
                        let namePart = [brand, prod].filter { !$0.isEmpty }.joined(separator: " ")
                        let dosePart = preventiveDosage.trimmingCharacters(in: .whitespacesAndNewlines)
                        let remTitle = namePart.isEmpty
                            ? "[\(petName)] \(preventiveCategory.label)"
                            : "[\(petName)] \(preventiveCategory.label)（\(namePart)\(dosePart.isEmpty ? "" : " · \(dosePart)")）"
                        reminderSyncDraft = ReminderSyncDraft(
                            kind: .preventive,
                            defaultTitle: remTitle,
                            defaultNotes: "来自宠物病史 · 上次记录 \(PetMedicalStore.formatDate(visitDate))",
                            dueDate: preventiveNextDue
                        )
                    }
                    .buttonStyle(AppPrimaryPillButtonStyle(compact: true))
                }
            }
        } header: {
            Text("疫苗 / 驱虫详情（支持扫盒或手填）")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    /// 停药日期的可选范围：开始日期当天 ~ 今天（都按当天零点比较，避免同日带时刻时选中值落到范围外）
    private func stopDayRange(for med: MedicationEntry) -> ClosedRange<Date> {
        let cal = Calendar.current
        let lower = cal.startOfDay(for: med.startDate)
        let upper = max(lower, cal.startOfDay(for: Date()))
        return lower...upper
    }

    private var medicationsSection: some View {
        Section {
            ForEach(Array(medications.enumerated()), id: \.element.id) { idx, med in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Button {
                            medicationSheetTarget = .edit(med)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(med.displayNameWithBrand)
                                    .appFont(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if !med.summaryLine.isEmpty {
                                    Text(med.summaryLine)
                                        .appFont(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                // 拼好了再给 Text：内联三目加拼接会让类型检查器超时
                                let periodLine: String = medicationDayText(med.startDate) + "起"
                                Text(periodLine)
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                                if !med.activeIngredient.isEmpty {
                                    Text("成分：\(med.activeIngredient)")
                                        .appFont(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Toggle("用药中", isOn: Binding(
                            get: { medications[idx].isOngoing },
                            set: { ongoing in
                                medications[idx].isOngoing = ongoing
                                // 停药记下当天；重新打开清空。停过又关的保留原来的日期
                                if ongoing {
                                    medications[idx].stoppedAt = nil
                                } else if medications[idx].stoppedAt == nil {
                                    medications[idx].stoppedAt = Calendar.current.startOfDay(for: Date())
                                }
                            }
                        ))
                        .labelsHidden()
                    }

                    // 停药日期可就地手工修改（范围限制在开始日期 ~ 今天）
                    if !med.isOngoing {
                        let range = stopDayRange(for: med)
                        DatePicker(
                            "停药日期",
                            selection: Binding(
                                get: {
                                    let raw = medications[idx].stoppedAt ?? range.lowerBound
                                    let day = Calendar.current.startOfDay(for: raw)
                                    return min(max(day, range.lowerBound), range.upperBound)
                                },
                                set: { newDate in
                                    medications[idx].stoppedAt = Calendar.current.startOfDay(for: newDate)
                                }
                            ),
                            in: range,
                            displayedComponents: .date
                        )
                        .appFont(.caption)
                        .datePickerStyle(.compact)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        medications.remove(at: idx)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    medicationSheetTarget = .create(autoScan: .camera)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "camera.fill")
                        Text("扫药盒添加")
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryPillButtonStyle())

                Button {
                    medicationSheetTarget = .create(autoScan: nil)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pills")
                        Text("手动记用药")
                            .lineLimit(1)
                    }
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppSecondaryPillButtonStyle())
            }
            .appFont(.caption.weight(.semibold))
        } header: {
            Text("用药记录（点击条目可修改品牌与计量）")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var followUpSection: some View {
        Section {
            Toggle("需要复诊提醒", isOn: $hasFollowUp)
            if hasFollowUp {
                DatePicker("复诊日期", selection: $followUpDate, displayedComponents: .date)

                HStack(spacing: 8) {
                    quickOffsetButton("+3天") {
                        followUpDate = Calendar.current.date(byAdding: .day, value: 3, to: visitDate) ?? visitDate
                    }
                    quickOffsetButton("+7天") {
                        followUpDate = Calendar.current.date(byAdding: .day, value: 7, to: visitDate) ?? visitDate
                    }
                    quickOffsetButton("+14天") {
                        followUpDate = Calendar.current.date(byAdding: .day, value: 14, to: visitDate) ?? visitDate
                    }
                    quickOffsetButton("+30天") {
                        followUpDate = Calendar.current.date(byAdding: .day, value: 30, to: visitDate) ?? visitDate
                    }
                }

                TextField("复诊项目（如：复查 cCRP / 腹超胃部复查）", text: $followUpNote)

                HStack {
                    if let listName = followUpReminderList {
                        Label("已写入「\(listName)」", systemImage: "checkmark.circle.fill")
                            .appFont(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.success)
                    }
                    Spacer()
                    Button(followUpReminderID == nil ? "一键写入提醒事项" : "重新写入提醒") {
                        let cleanNote = followUpNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        let hosp = hospitalName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let detail = cleanNote.isEmpty ? (title.isEmpty ? "复查复诊" : "\(title)复诊") : cleanNote
                        let remTitle = hosp.isEmpty ? "[\(petName)复诊] \(detail)" : "[\(petName)复诊] \(detail)（\(hosp)）"
                        reminderSyncDraft = ReminderSyncDraft(
                            kind: .followUp,
                            defaultTitle: remTitle,
                            defaultNotes: diagnosis.isEmpty ? "来自宠物病史复诊提醒" : "诊断参考：\(diagnosis)",
                            dueDate: followUpDate
                        )
                    }
                    .buttonStyle(AppPrimaryPillButtonStyle(compact: true))
                }
            }
        } header: {
            Text("复诊提醒（联动系统「提醒事项」与今日待办）")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private func quickOffsetButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(AppTintedCapsuleButtonStyle())
    }

    private func launchSymptomCamera() {
        guard remainingSymptomPhotoSlots > 0 else {
            symptomPhotoNotice = "每条记录最多可添加 \(MedicalVisit.maxSymptomPhotos) 张症状图片"
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            symptomPhotoNotice = "当前设备无法调用相机，请使用右侧「相册选图」"
            return
        }
        showingSymptomCamera = true
    }

    @MainActor
    private func importSelectedSymptomPhotos(_ items: [PhotosPickerItem]) async {
        isLoadingSymptomPhotos = true
        symptomPhotoNotice = nil
        defer {
            isLoadingSymptomPhotos = false
            symptomPhotoItems = []
        }

        let slots = remainingSymptomPhotoSlots
        guard slots > 0 else {
            symptomPhotoNotice = "每条记录最多可添加 \(MedicalVisit.maxSymptomPhotos) 张症状图片"
            return
        }

        var rawDataList: [Data] = []
        for item in items.prefix(slots) {
            if let data = try? await item.loadTransferable(type: Data.self) {
                rawDataList.append(data)
            }
        }

        let decodedImages: [UIImage] = await Task.detached(priority: .userInitiated) {
            rawDataList.compactMap { PetMedicalStore.downsampledImage(from: $0, maxDimension: 1800) }
        }.value

        if decodedImages.isEmpty {
            symptomPhotoNotice = "读取所选图片失败，请重试"
            return
        }

        appendSymptomImages(decodedImages)
        if items.count > slots {
            symptomPhotoNotice = "已达单条记录 \(MedicalVisit.maxSymptomPhotos) 张上限，已添加前 \(slots) 张"
        }
    }

    @MainActor
    private func appendSymptomImages(_ images: [UIImage]) {
        let slots = remainingSymptomPhotoSlots
        guard slots > 0 else {
            symptomPhotoNotice = "每条记录最多可添加 \(MedicalVisit.maxSymptomPhotos) 张症状图片"
            return
        }

        let clipped = Array(images.prefix(slots))
        for img in clipped {
            let normalized = PetMedicalStore.downsampledImageForStorage(img, maxDimension: 1800)
            symptomDrafts.append(SymptomPhotoDraft(
                id: UUID(),
                existingAttachment: nil,
                newImage: normalized,
                previewImage: normalized,
                caption: "",
                createdAt: Date()
            ))
        }

        if images.count > slots {
            symptomPhotoNotice = "已达单条记录 \(MedicalVisit.maxSymptomPhotos) 张上限，已保留前 \(slots) 张"
        } else if symptomPhotoNotice?.contains("上限") != true {
            symptomPhotoNotice = nil
        }
    }

    private func launchPreventiveCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            preventiveScanMessage = "当前设备无法调用相机，请使用右侧「相册识图」"
            preventiveScanIsError = true
            return
        }
        showingPreventiveCamera = true
    }

    @MainActor
    private func runPreventiveBoxOCR(on image: UIImage) async {
        isScanningPreventiveBox = true
        preventiveScanMessage = nil
        preventiveScanIsError = false
        scannedBoxImages.append(image)
        defer { isScanningPreventiveBox = false }

        do {
            let result = try await MedicineBoxOCR.recognize(image: image)
            preventiveRawOCR = result.rawText
            guard result.hasAnyMatch else {
                preventiveScanMessage = "未能从药盒中提取品牌或规格，可点下方查看原文或手动补充"
                preventiveScanIsError = true
                return
            }

            var matched: [String] = []
            if let cat = result.suggestedPreventiveCategory {
                preventiveCategory = cat
                preventiveNextDue = Calendar.current.date(byAdding: .day, value: cat.suggestedIntervalDays, to: visitDate) ?? visitDate
                matched.append(cat.label)
            }
            if !result.brand.isEmpty {
                preventiveBrand = result.brand
                matched.append(result.brand)
            }
            if !result.productName.isEmpty {
                preventiveProduct = result.productName
                matched.append(result.productName)
            }
            let combinedDose = [result.suggestedDosage, result.specification]
                .filter { !$0.isEmpty }
                .joined(separator: " · ")
            if !combinedDose.isEmpty {
                preventiveDosage = combinedDose
                matched.append("规格/计量")
            }
            if !result.targetWeightRange.isEmpty {
                preventiveWeightRange = result.targetWeightRange
                matched.append(result.targetWeightRange)
            }
            preventiveScanMessage = "已识别：\(matched.joined(separator: "、"))，请核对后保存"
            preventiveScanIsError = false
        } catch {
            preventiveScanMessage = "识别失败：\(error.localizedDescription)"
            preventiveScanIsError = true
        }
    }

    private func rawOCRTextModal(title: String, text: String, onClose: @escaping () -> Void) -> some View {
        NavigationStack {
            ScrollView {
                Text(text.isEmpty ? "暂无识别文本" : text)
                    .appFont(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成", action: onClose)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func loadInitialState() {
        guard !didLoadInitial else { return }
        didLoadInitial = true
        if let existing = existingVisit {
            eventType = existing.eventType
            visitDate = existing.visitDate
            title = existing.title
            hospitalName = existing.hospitalName
            doctorName = existing.doctorName
            symptoms = existing.symptoms
            diagnosis = existing.diagnosis
            treatmentPlan = existing.treatmentPlan
            medications = existing.medications
            if let prev = existing.preventive {
                preventiveCategory = prev.category
                preventiveBrand = prev.brand
                preventiveProduct = prev.productName
                preventiveDosage = prev.dosageText
                preventiveWeightRange = prev.targetWeightRange
                preventiveRawOCR = prev.rawOCRText
                if let next = prev.nextDueDate {
                    hasPreventiveNextDue = true
                    preventiveNextDue = next
                }
                preventiveReminderID = prev.linkedReminderID
                preventiveReminderList = prev.linkedReminderListName
            }
            if let fDate = existing.followUpDate {
                hasFollowUp = true
                followUpDate = fDate
            }
            followUpNote = existing.followUpNote
            followUpReminderID = existing.followUpReminderID
            followUpReminderList = existing.followUpReminderListName
            note = existing.note
            keptBoxAttachments = existing.nonSymptomAttachments
            symptomDrafts = existing.symptomAttachments.map { att in
                let thumb = medicalStore.loadAttachmentThumbnail(att, ownerID: existing.id, maxDimension: 260)
                    ?? medicalStore.loadAttachmentImage(att, ownerID: existing.id)
                return SymptomPhotoDraft(
                    id: att.id,
                    existingAttachment: att,
                    newImage: nil,
                    previewImage: thumb,
                    caption: att.caption,
                    createdAt: att.createdAt
                )
            }
        } else {
            eventType = target.defaultEventType
            if eventType == .vaccineDeworm {
                hasPreventiveNextDue = true
                preventiveNextDue = Calendar.current.date(byAdding: .day, value: preventiveCategory.suggestedIntervalDays, to: Date()) ?? Date()
            }
            if let autoScan = target.autoScanBox, !didAutoStartBoxScan {
                didAutoStartBoxScan = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    if eventType == .vaccineDeworm {
                        if autoScan == .camera {
                            launchPreventiveCamera()
                        } else {
                            showingPreventivePhotoPicker = true
                        }
                    } else if eventType == .medication {
                        medicationSheetTarget = .create(autoScan: autoScan)
                    }
                }
            }
        }
    }

    private func saveAndClose() {
        let visitID = existingVisit?.id ?? UUID()

        let preventive: PreventiveDetail?
        if eventType == .vaccineDeworm {
            preventive = PreventiveDetail(
                category: preventiveCategory,
                brand: preventiveBrand.trimmingCharacters(in: .whitespacesAndNewlines),
                productName: preventiveProduct.trimmingCharacters(in: .whitespacesAndNewlines),
                dosageText: preventiveDosage.trimmingCharacters(in: .whitespacesAndNewlines),
                targetWeightRange: preventiveWeightRange.trimmingCharacters(in: .whitespacesAndNewlines),
                nextDueDate: hasPreventiveNextDue ? preventiveNextDue : nil,
                linkedReminderID: preventiveReminderID,
                linkedReminderListName: preventiveReminderList,
                rawOCRText: preventiveRawOCR
            )
        } else {
            preventive = nil
        }

        let resolvedTitle: String
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            resolvedTitle = trimmedTitle
        } else if eventType == .vaccineDeworm {
            let brand = preventiveBrand.trimmingCharacters(in: .whitespacesAndNewlines)
            let prod = preventiveProduct.trimmingCharacters(in: .whitespacesAndNewlines)
            let namePart = [brand, prod].filter { !$0.isEmpty }.joined(separator: " ")
            resolvedTitle = namePart.isEmpty ? preventiveCategory.label : "\(preventiveCategory.label) · \(namePart)"
        } else if eventType == .medication, let firstMed = medications.first {
            resolvedTitle = medications.count > 1
                ? "\(firstMed.displayNameWithBrand) 等 \(medications.count) 种用药"
                : "用药 · \(firstMed.displayNameWithBrand)"
        } else if !hospitalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedTitle = "\(hospitalName.trimmingCharacters(in: .whitespacesAndNewlines)) · \(eventType.label)"
        } else {
            resolvedTitle = eventType.label
        }

        var mergedAttachments = keptBoxAttachments
        if !scannedBoxImages.isEmpty {
            let savedBoxes = medicalStore.saveImageAttachments(
                scannedBoxImages,
                ownerID: visitID,
                existingAttachments: keptBoxAttachments,
                role: .medicineBox
            )
            mergedAttachments.append(contentsOf: savedBoxes)
        }

        var finalSymptomAttachments: [MedicalAttachment] = []
        for draft in symptomDrafts.prefix(MedicalVisit.maxSymptomPhotos) {
            let cleanCaption = draft.caption.trimmingCharacters(in: .whitespacesAndNewlines)
            if var existing = draft.existingAttachment {
                existing.caption = cleanCaption
                existing.role = .symptom
                finalSymptomAttachments.append(existing)
            } else if let newImg = draft.newImage {
                let saved = medicalStore.saveSymptomImageAttachments(
                    [(image: newImg, caption: cleanCaption, createdAt: draft.createdAt)],
                    ownerID: visitID
                )
                finalSymptomAttachments.append(contentsOf: saved)
            }
        }
        mergedAttachments.append(contentsOf: finalSymptomAttachments)

        let finalIDs = Set(mergedAttachments.map(\.id))
        let removedAttachments = (existingVisit?.attachments ?? []).filter { !finalIDs.contains($0.id) }

        let visit = MedicalVisit(
            id: visitID,
            petID: target.petID,
            visitDate: visitDate,
            eventType: eventType,
            title: resolvedTitle,
            hospitalName: hospitalName,
            doctorName: doctorName,
            symptoms: symptoms.trimmingCharacters(in: .whitespacesAndNewlines),
            diagnosis: diagnosis.trimmingCharacters(in: .whitespacesAndNewlines),
            treatmentPlan: treatmentPlan.trimmingCharacters(in: .whitespacesAndNewlines),
            medications: medications,
            preventive: preventive,
            followUpDate: hasFollowUp ? followUpDate : nil,
            followUpNote: followUpNote.trimmingCharacters(in: .whitespacesAndNewlines),
            followUpReminderID: followUpReminderID,
            followUpReminderListName: followUpReminderList,
            attachments: mergedAttachments,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: existingVisit?.createdAt ?? Date(),
            updatedAt: Date()
        )
        medicalStore.saveVisit(visit)
        if !removedAttachments.isEmpty {
            medicalStore.removeAttachmentFiles(removedAttachments, ownerID: visitID)
        }
        dismiss()
    }
}

/// 就诊编辑页的用药行小字用的「M月d日」
private func medicationDayText(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "M月d日"
    formatter.locale = Locale(identifier: "zh_CN")
    return formatter.string(from: date)
}

/// 添加 / 编辑单条用药记录弹窗（支持拍照/相册扫描药盒自动填入品牌、规格与计量）
struct MedicationEntryEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: MedicationEditorTarget
    let onSave: (MedicationEntry, UIImage?) -> Void

    @State private var name: String = ""
    @State private var brand: String = ""
    @State private var specification: String = ""
    @State private var activeIngredient: String = ""
    @State private var dosage: String = ""
    @State private var frequency: String = "每日2次"
    @State private var durationDaysText: String = ""
    @State private var startDate = Date()
    @State private var stoppedAt = Date()
    @State private var isOngoing: Bool = true
    @State private var note: String = ""
    @State private var rawOCRText: String = ""

    @State private var capturedBoxImage: UIImage? = nil
    @State private var showingCamera = false
    @State private var showingPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var isRecognizing = false
    @State private var scanMessage: String? = nil
    @State private var scanIsError = false
    @State private var showingRawOCR = false
    @State private var didAutoStart = false

    private var existingEntry: MedicationEntry? {
        if case .edit(let entry) = target { return entry }
        return nil
    }

    private var startDay: Date {
        Calendar.current.startOfDay(for: startDate)
    }

    private var stopDateUpperBound: Date {
        max(startDay, Calendar.current.startOfDay(for: Date()))
    }

    private var normalizedStoppedAt: Date {
        normalizedStopDate(stoppedAt)
    }

    private func normalizedStopDate(_ raw: Date) -> Date {
        let day = Calendar.current.startOfDay(for: raw)
        return min(max(day, startDay), stopDateUpperBound)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 8) {
                        Button {
                            launchCamera()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "camera.fill")
                                Text("拍照扫药盒")
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppPrimaryPillButtonStyle())
                        .disabled(isRecognizing)

                        Button {
                            showingPhotoPicker = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "photo.on.rectangle")
                                Text("相册识图")
                                    .lineLimit(1)
                            }
                            .foregroundStyle(AppTheme.brand)
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(AppSecondaryPillButtonStyle())
                        .disabled(isRecognizing)
                    }
                    .appFont(.caption.weight(.semibold))

                    if isRecognizing {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在离线识别药盒品牌、规格与剂量…")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let scanMessage {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(
                                scanMessage,
                                systemImage: scanIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                            )
                            .appFont(.caption)
                            .foregroundStyle(scanIsError ? AppTheme.danger : AppTheme.success)

                            if !rawOCRText.isEmpty {
                                Button("查看识别原文") {
                                    showingRawOCR = true
                                }
                                .appFont(.caption2.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("药盒扫描自动填表（可选）")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("药品品牌与规格") {
                    HStack {
                        Text("药品名称")
                        Spacer()
                        TextField("如：速诺 / 奥美拉唑", text: $name)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("品牌 / 厂家")
                        Spacer()
                        TextField("如：硕腾 Zoetis（可选）", text: $brand)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("包装规格")
                        Spacer()
                        TextField("如：50mg×10片（可选）", text: $specification)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("主要成分")
                        Spacer()
                        TextField("如：阿莫西林克拉维酸钾", text: $activeIngredient)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("使用计量与频次") {
                    HStack {
                        Text("单次计量")
                        Spacer()
                        TextField("如：1片 / 0.5片 / 2.5ml", text: $dosage)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("用药频次")
                        Spacer()
                        TextField("如：每日2次", text: $frequency)
                            .multilineTextAlignment(.trailing)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(["每日1次", "每日2次", "每日3次", "每12小时1次", "必要时"], id: \.self) { preset in
                                Button(preset) {
                                    frequency = preset
                                }
                                .buttonStyle(AppTintedCapsuleButtonStyle())
                            }
                        }
                    }
                    HStack {
                        Text("疗程天数")
                        Spacer()
                        TextField("可选，如：7", text: $durationDaysText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 80)
                        Text("天")
                            .foregroundStyle(.secondary)
                    }
                    DatePicker("开始用药日期", selection: $startDate, in: ...Date(), displayedComponents: .date)
                    Toggle("目前仍在用药", isOn: $isOngoing)
                    if !isOngoing {
                        DatePicker("停药日期", selection: $stoppedAt, in: startDay...stopDateUpperBound, displayedComponents: .date)
                    }
                    TextField("备注（如：饭后喂服 / 掰半粒）", text: $note)
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle(existingEntry == nil ? "添加用药记录" : "编辑用药记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(existingEntry == nil ? "添加" : "保存") {
                        let days = Int(durationDaysText.trimmingCharacters(in: .whitespacesAndNewlines))
                        let entry = MedicationEntry(
                            id: existingEntry?.id ?? UUID(),
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            brand: brand.trimmingCharacters(in: .whitespacesAndNewlines),
                            specification: specification.trimmingCharacters(in: .whitespacesAndNewlines),
                            activeIngredient: activeIngredient.trimmingCharacters(in: .whitespacesAndNewlines),
                            dosage: dosage.trimmingCharacters(in: .whitespacesAndNewlines),
                            frequency: frequency.trimmingCharacters(in: .whitespacesAndNewlines),
                            // 只留日期，去掉时刻；startDate 只在这一个保存点用到
                            startDate: Calendar.current.startOfDay(for: startDate),
                            durationDays: (days ?? 0) > 0 ? days : nil,
                            isOngoing: isOngoing,
                            // 手工选的停药日期（规范化到当天，并限制在开始日期 ~ 今天）
                            stoppedAt: isOngoing ? nil : normalizedStoppedAt,
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                            rawOCRText: rawOCRText
                        )
                        onSave(entry, capturedBoxImage)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                loadInitial()
            }
            .onChange(of: startDate) { _, _ in
                // 开始日期改动后，把停药日期夹回「开始日期 ~ 今天」
                let clamped = normalizedStopDate(stoppedAt)
                if clamped != stoppedAt { stoppedAt = clamped }
            }
            .fullScreenCover(isPresented: $showingCamera) {
                CameraImagePicker { captured in
                    Task { await runOCR(on: captured) }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showingPhotoPicker, selection: $selectedPhotoItem, matching: .images)
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        await runOCR(on: image)
                    } else {
                        scanMessage = "读取相册图片失败，请重试"
                        scanIsError = true
                    }
                    selectedPhotoItem = nil
                }
            }
            .sheet(isPresented: $showingRawOCR) {
                NavigationStack {
                    ScrollView {
                        Text(rawOCRText.isEmpty ? "暂无识别文本" : rawOCRText)
                            .appFont(.footnote.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding()
                    }
                    .navigationTitle("药盒识别原文")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showingRawOCR = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func loadInitial() {
        if let entry = existingEntry {
            name = entry.name
            brand = entry.brand
            specification = entry.specification
            activeIngredient = entry.activeIngredient
            dosage = entry.dosage
            frequency = entry.frequency
            durationDaysText = entry.durationDays.map(String.init) ?? ""
            startDate = entry.startDate
            isOngoing = entry.isOngoing
            stoppedAt = normalizedStopDate(entry.stoppedAt ?? Date())
            note = entry.note
            rawOCRText = entry.rawOCRText
        } else if case .create(let autoScan) = target, let autoScan, !didAutoStart {
            didAutoStart = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                if autoScan == .camera {
                    launchCamera()
                } else {
                    showingPhotoPicker = true
                }
            }
        }
    }

    private func launchCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            scanMessage = "当前设备无法调用相机，请使用右侧「相册识图」"
            scanIsError = true
            return
        }
        showingCamera = true
    }

    @MainActor
    private func runOCR(on image: UIImage) async {
        isRecognizing = true
        scanMessage = nil
        scanIsError = false
        capturedBoxImage = image
        defer { isRecognizing = false }

        do {
            let result = try await MedicineBoxOCR.recognize(image: image)
            rawOCRText = result.rawText
            guard result.hasAnyMatch else {
                scanMessage = "未识别出明确的药品名或规格，可查看原文或手动填写"
                scanIsError = true
                return
            }

            var matched: [String] = []
            if !result.productName.isEmpty {
                name = result.productName
                matched.append("药名")
            }
            if !result.brand.isEmpty {
                brand = result.brand
                matched.append("品牌")
            }
            if !result.specification.isEmpty {
                specification = result.specification
                matched.append("规格")
            }
            if !result.activeIngredient.isEmpty {
                activeIngredient = result.activeIngredient
                matched.append("成分")
            }
            if !result.suggestedDosage.isEmpty {
                dosage = result.suggestedDosage
                matched.append("计量")
            }
            if !result.suggestedFrequency.isEmpty {
                frequency = result.suggestedFrequency
                matched.append("频次")
            }
            scanMessage = "已识别：\(matched.joined(separator: "、"))，请按医嘱核对计量"
            scanIsError = false
        } catch {
            scanMessage = "识别失败：\(error.localizedDescription)"
            scanIsError = true
        }
    }
}

/// 一键写入系统「提醒事项」确认弹窗（联动第一页「今日待办」与桌面小组件）
struct CreateSystemReminderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let initialTitle: String
    let initialNotes: String
    let initialDueDate: Date
    let onCreated: (String, String) -> Void

    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var dueDate: Date = Date()
    @State private var includeDueTime: Bool = false
    @State private var availableLists: [(id: String, name: String)] = []
    @State private var selectedListID: String = ""
    @State private var isSaving = false
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("提醒内容") {
                    TextField("提醒标题", text: $title)
                    TextField("备注（可选）", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("时间与所属分类") {
                    Toggle("指定具体时间点", isOn: $includeDueTime)
                    DatePicker(
                        "到期时间",
                        selection: $dueDate,
                        displayedComponents: includeDueTime ? [.date, .hourAndMinute] : [.date]
                    )

                    if !availableLists.isEmpty {
                        Picker("写入提醒列表", selection: $selectedListID) {
                            ForEach(availableLists, id: \.id) { list in
                                Text(list.name).tag(list.id)
                            }
                        }
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .appFont(.footnote)
                            .foregroundStyle(AppTheme.danger)
                    }
                    .listRowBackground(AppTheme.cardBackground)
                }
            }
            .appFormSurface()
            .navigationTitle("写入系统提醒事项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确认写入") {
                        Task { await commitReminder() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                title = initialTitle
                notes = initialNotes
                dueDate = initialDueDate
                availableLists = RemindersStore.reminderLists()
                if let first = availableLists.first {
                    selectedListID = first.id
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @MainActor
    private func commitReminder() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            let result = try await RemindersStore.createReminder(
                title: title,
                notes: notes,
                dueDate: dueDate,
                hasDueTime: includeDueTime,
                listID: selectedListID.isEmpty ? nil : selectedListID
            )
            await MemoLiveActivityManager.refreshAll()
            WidgetCenter.shared.reloadAllTimelines()
            onCreated(result.itemID, result.listName)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 宠物慢性关注与过敏史快速维护弹窗
struct PetHealthTagsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    let petID: UUID

    @State private var chronicConditions: [String] = []
    @State private var allergies: [String] = []
    @State private var trackedIndicatorCodes: [String] = []
    @State private var newChronicText: String = ""
    @State private var newAllergyText: String = ""
    @State private var newTrackedText: String = ""

    private var pet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == petID })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("慢性病 / 重点关注标签") {
                    ForEach(chronicConditions, id: \.self) { tag in
                        Text(tag)
                    }
                    .onDelete { offsets in
                        chronicConditions.remove(atOffsets: offsets)
                    }

                    HStack {
                        TextField("如：前列腺囊性增生 / 肾盂结晶", text: $newChronicText)
                        Button("添加") {
                            let clean = newChronicText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty, !chronicConditions.contains(clean) else { return }
                            chronicConditions.append(clean)
                            newChronicText = ""
                        }
                        .disabled(newChronicText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("过敏史 / 忌口提醒") {
                    ForEach(allergies, id: \.self) { tag in
                        Text(tag)
                    }
                    .onDelete { offsets in
                        allergies.remove(atOffsets: offsets)
                    }

                    HStack {
                        TextField("如：鸡肉敏感 / 青霉素过敏", text: $newAllergyText)
                        Button("添加") {
                            let clean = newAllergyText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty, !allergies.contains(clean) else { return }
                            allergies.append(clean)
                            newAllergyText = ""
                        }
                        .disabled(newAllergyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("关注检验指标（病史首页常驻追踪）") {
                    ForEach(trackedIndicatorCodes, id: \.self) { code in
                        let parsed = PetMedicalStore.parseTrackedIndicatorEntry(code)
                        let info = PetMedicalStore.trackedDisplayTitle(forKey: parsed.canonicalKey)
                        HStack {
                            Text(info.title)
                            Spacer()
                            if let spec = parsed.specimenLabel {
                                Text(spec)
                                    .appFont(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.terracotta)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(AppTheme.soft(AppTheme.terracotta, opacity: 0.12), in: Capsule())
                            } else if info.title != info.shortCode {
                                Text(info.shortCode)
                                    .appFont(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        trackedIndicatorCodes.remove(atOffsets: offsets)
                    }

                    HStack {
                        TextField("输入代码或中文名，如：TT4 / CREA / 谷丙转氨酶", text: $newTrackedText)
                        Button("关注") {
                            let resolved = PetFeedingStore.normalizedTrackedIndicatorKey(newTrackedText)
                            guard !resolved.isEmpty else { return }
                            if !trackedIndicatorCodes.contains(where: { $0.caseInsensitiveCompare(resolved) == .orderedSame }) {
                                trackedIndicatorCodes.append(resolved)
                            }
                            newTrackedText = ""
                        }
                        .disabled(newTrackedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle("\(pet?.name ?? "宠物") · 健康标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if var updated = pet {
                            updated.chronicConditions = chronicConditions
                            updated.allergies = allergies
                            updated.trackedIndicatorCodes = trackedIndicatorCodes
                            let prev = feedingStore.selectedPetID
                            feedingStore.savePet(updated)
                            if let prev { feedingStore.selectedPetID = prev }
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let pet {
                    chronicConditions = pet.chronicConditions
                    allergies = pet.allergies
                    trackedIndicatorCodes = pet.trackedIndicatorCodes
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
