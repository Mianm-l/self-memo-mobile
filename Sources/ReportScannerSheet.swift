import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 扫描页缩略图：只解码出 240px 的小图来显示。
/// 每页原图解码后有几十 MB，直接放进 72×96 的格子会让十来页的缩略图条占掉几百 MB
private struct ScannedPageThumbnail: View {
    let image: UIImage
    @State private var thumbnail: UIImage? = nil

    var body: some View {
        Group {
            if let thumbnail = thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                AppTheme.innerFill
            }
        }
        .task(id: ObjectIdentifier(image)) {
            let source = image
            thumbnail = await Task.detached(priority: .utility) {
                PetMedicalStore.downsampledImageForStorage(source, maxDimension: 240)
            }.value
        }
    }
}

enum ReportScanSourceMode: String, Identifiable {
    case documentCamera
    case photoLibrary
    case pdfFile

    var id: String { rawValue }
}

struct ReportScannerTarget: Identifiable {
    let id = UUID()
    let petID: UUID?
    let visitID: UUID?
    let autoStart: ReportScanSourceMode?
    let initialPDFURL: URL?
    let editingReport: MedicalReport?

    init(
        petID: UUID? = nil,
        visitID: UUID? = nil,
        autoStart: ReportScanSourceMode? = nil,
        initialPDFURL: URL? = nil,
        editingReport: MedicalReport? = nil
    ) {
        self.petID = petID
        self.visitID = visitID
        self.autoStart = autoStart
        self.initialPDFURL = initialPDFURL
        self.editingReport = editingReport
    }
}

/// 扫描录入报告三步进度：采集 → 核对表头与指标 → 保存
private enum ReportScanStepState {
    case done
    case current
    case pending
}

/// 拍照 / 相册 / PDF 检测报告扫描识别与校对保存工作台
struct ReportScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let target: ReportScannerTarget

    @State private var selectedPetID: UUID = UUID()
    @State private var title: String = ""
    @State private var category: MedicalReportCategory = .other
    @State private var hospitalName: String = ""
    @State private var doctorName: String = ""
    @State private var reportNumber: String = ""
    @State private var sampleType: String = ""
    @State private var reportDate: Date = Date()
    @State private var detectedPetName: String = ""
    @State private var detectedPetInfo: String = ""
    @State private var detectedSpeciesHint: PetSpecies? = nil
    @State private var detectedAgeHint: String = ""
    @State private var detectedSexHint: PetSex? = nil

    @State private var labItems: [LabIndicatorItem] = []
    @State private var findings: [ReportFindingItem] = []
    @State private var impressions: [String] = []
    @State private var clinicalHints: [String] = []
    @State private var note: String = ""
    @State private var rawOCRText: String = ""

    @State private var capturedImages: [UIImage] = []
    /// 已识别页的结果缓存：加拍或删页时，已有的页不再整页重新识别
    @State private var pageCache = MedicalReportOCR.PageCache()
    @State private var importedPDFURL: URL? = nil
    @State private var importedPDFPageCount: Int = 0
    @State private var existingAttachments: [MedicalAttachment] = []

    @State private var autoMergeSameDayHospital: Bool = true
    @State private var mergeIntoExistingReport: Bool = true
    @State private var labFilterAbnormalOnly: Bool = false

    private enum CameraCoverKind: String, Identifiable {
        case document
        case fallback

        var id: String { rawValue }
    }

    @State private var activeCameraCover: CameraCoverKind? = nil
    @State private var showingPhotoPicker = false
    @State private var showingPDFImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []

    @State private var isRecognizing = false
    @State private var statusMessage: String? = nil
    @State private var statusIsError = false
    @State private var didAutoStart = false

    @State private var showingRawTextSheet = false
    @State private var showingPreviewGallery = false
    @State private var editingLabItem: LabIndicatorItem? = nil
    @State private var showingAddLabItem = false
    @State private var newImpressionText: String = ""
    @State private var newFindingText: String = ""

    private var isEditingExisting: Bool {
        target.editingReport != nil
    }

    private var selectedPet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == selectedPetID }) ?? feedingStore.activePet
    }

    private var draftForMergeMatching: MedicalReport? {
        guard !isEditingExisting, let petID = selectedPet?.id else { return nil }
        return MedicalReport(
            petID: petID,
            visitID: target.visitID,
            category: category,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? category.label : title,
            reportNumber: reportNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            hospitalName: hospitalName.trimmingCharacters(in: .whitespacesAndNewlines),
            doctorName: doctorName.trimmingCharacters(in: .whitespacesAndNewlines),
            sampleType: sampleType.trimmingCharacters(in: .whitespacesAndNewlines),
            reportDate: reportDate,
            detectedPetName: detectedPetName,
            detectedPetInfo: detectedPetInfo,
            labItems: labItems,
            findings: findings,
            impressions: impressions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            clinicalHints: clinicalHints.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            rawOCRText: rawOCRText,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var candidateMergeReport: PetMedicalStore.ReportMergeCandidate? {
        guard let candidate = draftForMergeMatching else { return nil }
        return medicalStore.matchingReportForAutoMerge(for: candidate, preferredVisitID: target.visitID)
    }

    private var candidateMergeVisit: MedicalVisit? {
        guard !isEditingExisting, autoMergeSameDayHospital else { return nil }
        if let explicitVisitID = target.visitID {
            return medicalStore.visits.first(where: { $0.id == explicitVisitID })
        }
        guard let petID = selectedPet?.id else { return nil }
        return medicalStore.matchingVisitForAutoMerge(
            petID: petID,
            date: reportDate,
            hospitalName: hospitalName
        )
    }

    private var displayedLabItems: [LabIndicatorItem] {
        if labFilterAbnormalOnly {
            let filtered = labItems.filter { $0.flag.isAbnormal || $0.flag == .needsReview }
            return filtered.isEmpty ? labItems : filtered
        }
        return labItems
    }

    private var canSave: Bool {
        guard !feedingStore.pets.isEmpty else { return false }
        let hasTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasTitle || !labItems.isEmpty || !findings.isEmpty || !impressions.isEmpty || !capturedImages.isEmpty || importedPDFURL != nil || !existingAttachments.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                scanStepSection

                if !isEditingExisting {
                    scanAcquisitionSection
                }

                if !capturedImages.isEmpty {
                    thumbnailStripSection
                }

                if let statusMessage {
                    statusBannerSection(message: statusMessage, isError: statusIsError)
                }

                petAndMergeSection
                headerMetadataSection

                if !labItems.isEmpty || !category.isImagingCategory {
                    labItemsReviewSection
                }

                if !impressions.isEmpty || !findings.isEmpty || category.isImagingCategory || !clinicalHints.isEmpty {
                    narrativeReviewSection
                }

                noteSection
                saveSection
            }
            .appFormSurface()
            .navigationTitle(isEditingExisting ? "编辑检测报告" : "扫描录入检测报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saveButtonTitle) {
                        saveReport()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave || isRecognizing)
                }
            }
            .onAppear {
                loadInitialState()
            }
            .fullScreenCover(item: $activeCameraCover) { kind in
                switch kind {
                case .document:
                    DocumentScannerPicker(
                        onPagesScanned: { pages in
                            Task { await appendAndRecognizeImages(pages) }
                        },
                        onError: { errMsg in
                            statusMessage = "文档扫描失败：\(errMsg)"
                            statusIsError = true
                        }
                    )
                    .ignoresSafeArea()
                case .fallback:
                    CameraImagePicker { image in
                        Task { await appendAndRecognizeImages([image]) }
                    }
                    .ignoresSafeArea()
                }
            }
            .photosPicker(
                isPresented: $showingPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: 10,
                matching: .images
            )
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    var loaded: [UIImage] = []
                    for item in newItems {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let image = UIImage(data: data) {
                            loaded.append(image)
                        }
                    }
                    selectedPhotoItems = []
                    if loaded.isEmpty {
                        statusMessage = "读取相册图片失败，请重新选择"
                        statusIsError = true
                    } else {
                        await appendAndRecognizeImages(loaded)
                    }
                }
            }
            .fileImporter(
                isPresented: $showingPDFImporter,
                allowedContentTypes: [.pdf],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .failure(let error):
                    statusMessage = "选择 PDF 失败：\(error.localizedDescription)"
                    statusIsError = true
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task { await recognizePDF(at: url) }
                }
            }
            .sheet(isPresented: $showingRawTextSheet) {
                rawTextSheet
            }
            .sheet(isPresented: $showingPreviewGallery) {
                AttachmentPreviewGallerySheet(
                    title: title.isEmpty ? "报告原件预览" : title,
                    images: capturedImages,
                    pdfURL: importedPDFURL
                )
            }
            .sheet(item: $editingLabItem) { item in
                LabIndicatorEditorSheet(item: item) { updated in
                    if let idx = labItems.firstIndex(where: { $0.id == updated.id }) {
                        labItems[idx] = updated
                    }
                }
            }
            .sheet(isPresented: $showingAddLabItem) {
                LabIndicatorEditorSheet(item: nil) { created in
                    labItems.append(created)
                }
            }
        }
    }

    // MARK: - Sections

    /// 采集 → 核对 → 保存 三步进度条：已采集内容后第 1 步打勾、第 2 步高亮
    private var hasAcquiredContent: Bool {
        !capturedImages.isEmpty
            || importedPDFURL != nil
            || !existingAttachments.isEmpty
            || !rawOCRText.isEmpty
            || !labItems.isEmpty
            || !findings.isEmpty
            || !impressions.isEmpty
    }

    private var saveButtonTitle: String {
        mergeIntoExistingReport && candidateMergeReport != nil ? "合并保存" : "保存报告"
    }

    private var scanStepSection: some View {
        Section {
            HStack(spacing: 6) {
                scanStepBadge(index: 1, title: "采集", state: hasAcquiredContent ? .done : .current)
                scanStepConnector(active: hasAcquiredContent)
                scanStepBadge(index: 2, title: "核对表头与指标", state: hasAcquiredContent ? .current : .pending)
                scanStepConnector(active: false)
                scanStepBadge(index: 3, title: "保存", state: .pending)
            }
            .padding(.vertical, 2)
        } header: {
            Text("录入进度")
        } footer: {
            Text(isEditingExisting ? "正在编辑已有报告：核对表头与指标后保存。" : "按「采集 → 核对 → 保存」三步完成录入，识别结果可逐项修改。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private func scanStepBadge(index: Int, title: String, state: ReportScanStepState) -> some View {
        let tint: Color
        switch state {
        case .done: tint = AppTheme.success
        case .current: tint = AppTheme.brand
        case .pending: tint = Color(uiColor: .tertiaryLabel)
        }
        return HStack(spacing: 5) {
            ZStack {
                Circle()
                    .fill(state == .pending ? AppTheme.innerFill : AppTheme.soft(tint, opacity: 0.16))
                if state == .done {
                    Image(systemName: "checkmark")
                        .appFont(.system(size: 9, weight: .heavy))
                        .foregroundStyle(tint)
                } else {
                    Text("\(index)")
                        .appFont(.system(size: 10, weight: .bold))
                        .foregroundStyle(tint)
                }
            }
            .frame(width: 20, height: 20)
            Text(title)
                .appFont(.caption2.weight(state == .current ? .bold : .semibold))
                .foregroundStyle(state == .pending ? Color.secondary : Color.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func scanStepConnector(active: Bool) -> some View {
        Rectangle()
            .fill(active ? AppTheme.success.opacity(0.5) : Color(uiColor: .separator).opacity(0.4))
            .frame(height: 1.5)
            .frame(maxWidth: .infinity)
    }

    private var saveSection: some View {
        Section {
            Button {
                saveReport()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                    Text(saveButtonTitle)
                }
                .appFont(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    (canSave && !isRecognizing) ? AppTheme.brand : AppTheme.neutralData,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSave || isRecognizing)
        } header: {
            Text("③ 保存")
        } footer: {
            Text(isRecognizing ? "正在识别中，完成后即可保存。" : "保存后可在报告详情中继续编辑、校对或追加扫描页。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var scanAcquisitionSection: some View {
        Section {
            HStack(spacing: 8) {
                Button {
                    launchCameraScanner()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "doc.viewfinder")
                            .appFont(.title3)
                        Text(capturedImages.isEmpty ? "拍照扫描" : "加拍一页")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 66)
                    .background(
                        AppTheme.brand.opacity(isRecognizing ? 0.5 : 1),
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isRecognizing)

                Button {
                    showingPhotoPicker = true
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .appFont(.title3)
                        Text("相册多选")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                    .frame(height: 66)
                    .background(
                        AppTheme.soft(AppTheme.brand, opacity: 0.10),
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isRecognizing)
                .opacity(isRecognizing ? 0.5 : 1)

                Button {
                    showingPDFImporter = true
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "doc.richtext")
                            .appFont(.title3)
                        Text("导入 PDF")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(AppTheme.brand)
                    .frame(maxWidth: .infinity)
                    .frame(height: 66)
                    .background(
                        AppTheme.soft(AppTheme.brand, opacity: 0.10),
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isRecognizing)
                .opacity(isRecognizing ? 0.5 : 1)
            }

            if isRecognizing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在纯本地离线识别报告表头、指标与诊断印象…")
                        .appFont(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("① 采集报告（拍照 / 相册 / PDF）")
        } footer: {
            Text("支持拍照、相册多图或导入 PDF 报告；在微信里打开 PDF 点右上角「用其他应用打开」→「随手备忘」也可直接转发导入识别。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var thumbnailStripSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(capturedImages.enumerated()), id: \.offset) { index, img in
                        ZStack(alignment: .topTrailing) {
                            Button {
                                showingPreviewGallery = true
                            } label: {
                                ScannedPageThumbnail(image: img)
                                    .frame(width: 72, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(
                                        Text("P\(index + 1)")
                                            .appFont(.caption2.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.6), in: Capsule())
                                            .padding(4),
                                        alignment: .bottomLeading
                                    )
                            }
                            .buttonStyle(.plain)

                            if !isEditingExisting && importedPDFURL == nil {
                                Button {
                                    capturedImages.remove(at: index)
                                    rebuildDraftFromCache()
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .appFont(.caption)
                                        .foregroundStyle(.white, Color.black.opacity(0.65))
                                }
                                .offset(x: 4, y: -4)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            HStack {
                Button("查看大图 / PDF") {
                    showingPreviewGallery = true
                }
                .appFont(.caption.weight(.semibold))

                Spacer()

                if !rawOCRText.isEmpty {
                    Button("查看 OCR 原文") {
                        showingRawTextSheet = true
                    }
                    .appFont(.caption.weight(.semibold))
                }
            }
        } header: {
            Text(importedPDFURL != nil ? "PDF 页面预览（共 \(importedPDFPageCount) 页）" : "已采集页面（\(capturedImages.count) 页）")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private func statusBannerSection(message: String, isError: Bool) -> some View {
        Section {
            Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .appFont(.footnote)
                .foregroundStyle(isError ? AppTheme.danger : AppTheme.success)

            if !rawOCRText.isEmpty && capturedImages.isEmpty {
                Button("查看 OCR 原文") {
                    showingRawTextSheet = true
                }
                .appFont(.caption.weight(.semibold))
            }
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var petAndMergeSection: some View {
        Section("② 核对：归属宠物与就诊归并") {
            if feedingStore.pets.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("尚未建立宠物档案，请先按识别信息一键创建宠物。")
                        .appFont(.footnote)
                        .foregroundStyle(.secondary)
                    Button("按报告信息创建宠物\(detectedPetName.isEmpty ? "" : "「\(detectedPetName)」")") {
                        createPetFromDetectedInfo()
                    }
                    .buttonStyle(AppPrimaryPillButtonStyle(compact: true))
                }
            } else {
                Picker("目标宠物", selection: $selectedPetID) {
                    ForEach(feedingStore.pets) { pet in
                        Text("\(pet.species.emoji) \(pet.name)").tag(pet.id)
                    }
                }

                if !detectedPetName.isEmpty || !detectedPetInfo.isEmpty {
                    Text("报告表头识别：\(detectedPetName.isEmpty ? "未标昵称" : detectedPetName) \(detectedPetInfo.isEmpty ? "" : "· \(detectedPetInfo)")")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }

                if !isEditingExisting {
                    if let mergeCandidate = candidateMergeReport {
                        Toggle("重复报告合并（保留已填，只补空缺）", isOn: $mergeIntoExistingReport)
                        if mergeIntoExistingReport {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(
                                    "匹配《\(mergeCandidate.report.title)》· \(PetMedicalStore.formatDateTime(mergeCandidate.report.reportDate))",
                                    systemImage: "doc.on.doc.fill"
                                )
                                .appFont(.caption.weight(.medium))
                                .foregroundStyle(AppTheme.brand)

                                Text("命中规则：\(mergeCandidate.matchReason) · \(Self.mergePreviewDetailText(mergeCandidate.stats))")
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if target.visitID == nil && (!mergeIntoExistingReport || candidateMergeReport == nil) {
                        Toggle("同日同医院自动归并到同一就诊卡片", isOn: $autoMergeSameDayHospital)
                        if let mergeTarget = candidateMergeVisit {
                            Label(
                                "将归并入：\(PetMedicalStore.formatDate(mergeTarget.visitDate)) · \(mergeTarget.hospitalName.isEmpty ? mergeTarget.title : mergeTarget.hospitalName)",
                                systemImage: "arrow.triangle.merge"
                            )
                            .appFont(.caption)
                            .foregroundStyle(AppTheme.brand)
                        }
                    }
                }
            }
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var headerMetadataSection: some View {
        Section("② 核对：报告表头信息（可点开修改）") {
            HStack {
                Text("检查名称")
                Spacer()
                TextField("自动识别表头，如：荧光免疫分析报告", text: $title)
                    .multilineTextAlignment(.trailing)
            }

            Picker("报告大类", selection: $category) {
                ForEach(MedicalReportCategory.allCases) { item in
                    Text(item.label).tag(item)
                }
            }

            DatePicker("检测/报告时间", selection: $reportDate)

            HStack {
                Text("就诊医院")
                Spacer()
                TextField("如：海之大宠物医院世贸总院", text: $hospitalName)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("报告医生")
                Spacer()
                TextField("可选", text: $doctorName)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("报告编号")
                Spacer()
                TextField("可选", text: $reportNumber)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("样本类型")
                Spacer()
                TextField("如：全血 / 血液(1x)", text: $sampleType)
                    .multilineTextAlignment(.trailing)
            }
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var labItemsReviewSection: some View {
        let abnormalCount = labItems.filter { $0.flag.isAbnormal }.count
        let reviewCount = labItems.filter { $0.flag == .needsReview }.count

        return Section {
            if !labItems.isEmpty {
                Picker("展示过滤", selection: $labFilterAbnormalOnly) {
                    Text("全部 (\(labItems.count))").tag(false)
                    Text("异常/待核对 (\(abnormalCount + reviewCount))").tag(true)
                }
                .pickerStyle(.segmented)

                ForEach(displayedLabItems) { item in
                    Button {
                        editingLabItem = item
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayTitle)
                                    .appFont(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    if !item.referenceText.isEmpty {
                                        Text("参考 \(item.referenceText)")
                                    }
                                    if !item.conclusion.isEmpty {
                                        Text("· \(item.conclusion)")
                                    }
                                }
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(item.unit.isEmpty ? item.valueText : "\(item.valueText) \(item.unit)")
                                    .appFont(.subheadline.weight(.bold).monospacedDigit())
                                    .foregroundStyle(item.flag.isAbnormal ? item.flag.color : .primary)
                                Text(item.flag.shortBadge)
                                    .appFont(.caption2.weight(.semibold))
                                    .foregroundStyle(item.flag.color)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(item.flag.color.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button("删除", role: .destructive) {
                            labItems.removeAll { $0.id == item.id }
                        }
                    }
                }
            } else {
                Text("暂未识别出表格指标，若为化验单可手动补录或重新清晰拍摄。")
                    .appFont(.footnote)
                    .foregroundStyle(.secondary)
            }

            Button {
                showingAddLabItem = true
            } label: {
                Label("手动补充一条指标", systemImage: "plus.circle")
            }
        } header: {
            Text("② 核对：检验指标（点击行可修改数值）")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var narrativeReviewSection: some View {
        Section("② 核对：检查印象、所见与临床提示") {
            ForEach(Array(impressions.enumerated()), id: \.offset) { idx, _ in
                HStack(alignment: .top, spacing: 8) {
                    Text("印象 \(idx + 1)")
                        .appFont(.caption.weight(.bold))
                        .foregroundStyle(AppTheme.warning)
                        .padding(.top, 4)
                    TextField("诊断印象", text: Binding(
                        get: { impressions[idx] },
                        set: { impressions[idx] = $0 }
                    ), axis: .vertical)
                    .appFont(.subheadline)
                    Button {
                        impressions.remove(at: idx)
                    } label: {
                        Image(systemName: "trash")
                            .appFont(.caption)
                            .foregroundStyle(AppTheme.danger)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }

            HStack {
                TextField("补充一条检查印象…", text: $newImpressionText)
                Button("添加") {
                    let clean = newImpressionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    impressions.append(clean)
                    newImpressionText = ""
                }
                .disabled(newImpressionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            ForEach(Array(findings.enumerated()), id: \.element.id) { idx, finding in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(finding.organOrRegion.isEmpty ? "所见 \(idx + 1)" : finding.organOrRegion)
                            .appFont(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Toggle("标为异常", isOn: Binding(
                            get: { findings[idx].isAbnormal },
                            set: { findings[idx].isAbnormal = $0 }
                        ))
                        .labelsHidden()
                        .scaleEffect(0.8)
                    }
                    TextField("检查所见描述", text: Binding(
                        get: { findings[idx].content },
                        set: { findings[idx].content = $0 }
                    ), axis: .vertical)
                    .appFont(.footnote)
                }
                .swipeActions(edge: .trailing) {
                    Button("删除", role: .destructive) {
                        findings.remove(at: idx)
                    }
                }
            }

            HStack {
                TextField("补充一条检查所见…", text: $newFindingText)
                Button("添加") {
                    let clean = newFindingText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    findings.append(ReportFindingItem(indexNumber: "\(findings.count + 1)", content: clean))
                    newFindingText = ""
                }
                .disabled(newFindingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !clinicalHints.isEmpty {
                DisclosureGroup("临床意义 / 诊断提示（\(clinicalHints.count) 条）") {
                    ForEach(Array(clinicalHints.enumerated()), id: \.offset) { idx, _ in
                        TextField("提示内容", text: Binding(
                            get: { clinicalHints[idx] },
                            set: { clinicalHints[idx] = $0 }
                        ), axis: .vertical)
                        .appFont(.caption)
                    }
                }
            }
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var noteSection: some View {
        Section("② 补充备注（可选）") {
            TextField("例如：医生口头交代、复查安排等", text: $note, axis: .vertical)
                .lineLimit(2...5)
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    private var rawTextSheet: some View {
        NavigationStack {
            ScrollView {
                Text(rawOCRText.isEmpty ? "暂无识别文本" : rawOCRText)
                    .appFont(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding()
            }
            .navigationTitle("OCR / PDF 识别原文")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showingRawTextSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Actions & OCR

    private func loadInitialState() {
        if let existing = target.editingReport {
            selectedPetID = existing.petID
            title = existing.title
            category = existing.category
            hospitalName = existing.hospitalName
            doctorName = existing.doctorName
            reportNumber = existing.reportNumber
            sampleType = existing.sampleType
            reportDate = existing.reportDate
            detectedPetName = existing.detectedPetName
            detectedPetInfo = existing.detectedPetInfo
            labItems = existing.labItems
            findings = existing.findings
            impressions = existing.impressions
            clinicalHints = existing.clinicalHints
            note = existing.note
            rawOCRText = existing.rawOCRText
            existingAttachments = existing.attachments
            capturedImages = existing.attachments.compactMap {
                medicalStore.loadAttachmentImage($0, ownerID: existing.id)
            }
            return
        }

        if let initialPetID = target.petID ?? feedingStore.activePet?.id {
            selectedPetID = initialPetID
        }

        if let initialPDFURL = target.initialPDFURL, !didAutoStart {
            didAutoStart = true
            Task { @MainActor in
                await recognizePDF(at: initialPDFURL)
            }
        } else if let autoStart = target.autoStart, !didAutoStart {
            didAutoStart = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                switch autoStart {
                case .documentCamera: launchCameraScanner()
                case .photoLibrary: showingPhotoPicker = true
                case .pdfFile: showingPDFImporter = true
                }
            }
        }
    }

    private func launchCameraScanner() {
        if DocumentScannerPicker.isSupported {
            activeCameraCover = .document
        } else if UIImagePickerController.isSourceTypeAvailable(.camera) {
            activeCameraCover = .fallback
        } else {
            statusMessage = "当前设备不支持相机，请使用「相册多选」或「导入 PDF」"
            statusIsError = true
        }
    }

    @MainActor
    private func appendAndRecognizeImages(_ newImages: [UIImage]) async {
        importedPDFURL = nil
        importedPDFPageCount = 0
        // 拍照、文档扫描、相册三个入口都经过这里：统一按识别需要的尺寸降采样后再入列。
        // 整张原图解码后每页几十 MB，十来页就是几百 MB；3200px 与 PDF 导入路径的识别分辨率相同
        let preparedImages = await Task.detached(priority: .userInitiated) {
            newImages.map { PetMedicalStore.downsampledImageForStorage($0, maxDimension: 3200) }
        }.value
        capturedImages.append(contentsOf: preparedImages)
        isRecognizing = true
        statusMessage = nil
        statusIsError = false
        defer { isRecognizing = false }

        do {
            let draft = try await MedicalReportOCR.recognize(images: capturedImages, cache: pageCache)
            applyDraft(draft)
        } catch {
            statusMessage = "图片识别失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    /// 删页后用缓存重建识别结果：已有的页不重新识别，被删那一页的指标不再残留在草稿里。
    /// 和加拍一页一样，会按识别结果把表单重新填一遍
    @MainActor
    private func rebuildDraftFromCache() {
        pageCache.retainOnly(capturedImages)
        let images = capturedImages
        guard !images.isEmpty else { return }
        Task {
            isRecognizing = true
            defer { isRecognizing = false }
            do {
                let draft = try await MedicalReportOCR.recognize(images: images, cache: pageCache)
                applyDraft(draft)
            } catch {
                statusMessage = "更新识别结果失败：\(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    @MainActor
    private func recognizePDF(at url: URL) async {
        isRecognizing = true
        statusMessage = nil
        statusIsError = false
        defer { isRecognizing = false }

        do {
            let draft = try await MedicalReportOCR.recognize(pdfURL: url)
            importedPDFURL = url
            importedPDFPageCount = draft.pdfPageCount
            capturedImages = draft.sourceImages
            applyDraft(draft)
        } catch {
            statusMessage = "PDF 解析失败：\(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func applyDraft(_ draft: ScannedMedicalReportDraft) {
        if !draft.title.isEmpty { title = draft.title }
        category = draft.category
        if !draft.hospitalName.isEmpty { hospitalName = draft.hospitalName }
        if !draft.doctorName.isEmpty { doctorName = draft.doctorName }
        if !draft.reportNumber.isEmpty { reportNumber = draft.reportNumber }
        if !draft.sampleType.isEmpty { sampleType = draft.sampleType }
        if let parsedDate = draft.reportDate { reportDate = parsedDate }

        detectedPetName = draft.detectedPetName
        detectedPetInfo = draft.detectedPetInfoSummary
        detectedSpeciesHint = draft.detectedPetSpecies
        detectedAgeHint = draft.detectedPetAge
        detectedSexHint = draft.detectedPetSex

        if !draft.detectedPetName.isEmpty {
            let detectedLower = draft.detectedPetName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            if let matchedPet = feedingStore.pets.first(where: { pet in
                pet.name.localizedCaseInsensitiveCompare(draft.detectedPetName) == .orderedSame
                    || draft.detectedPetName.localizedCaseInsensitiveContains(pet.name)
                    || (!detectedLower.isEmpty && Self.asciiPinyinKey(for: pet.name) == detectedLower)
            }) {
                selectedPetID = matchedPet.id
            }
        }

        labItems = draft.labItems
        findings = draft.findings
        impressions = draft.impressions
        clinicalHints = draft.clinicalHints
        rawOCRText = draft.rawText

        var summaryParts: [String] = []
        if !labItems.isEmpty {
            let abn = labItems.filter { $0.flag.isAbnormal }.count
            summaryParts.append("\(labItems.count) 项指标（\(abn) 项异常）")
        }
        if !findings.isEmpty {
            summaryParts.append("\(findings.count) 条检查所见")
        }
        if !impressions.isEmpty {
            summaryParts.append("\(impressions.count) 条检查印象")
        }
        if !clinicalHints.isEmpty {
            summaryParts.append("\(clinicalHints.count) 条临床提示")
        }

        if summaryParts.isEmpty {
            statusMessage = "已完成文字扫描，但未提取出结构化表格或所见条目，可点「查看 OCR 原文」或手动补充。"
            statusIsError = false
        } else if let mergeCandidate = candidateMergeReport, mergeIntoExistingReport {
            statusMessage = "已识别「\(title)」：\(summaryParts.joined(separator: "、"))；检测到已有同项/同时间报告（\(mergeCandidate.matchReason)），\(Self.mergePreviewDetailText(mergeCandidate.stats))。"
            statusIsError = false
        } else {
            statusMessage = "已识别「\(title)」：\(summaryParts.joined(separator: "、"))，请核对后保存。"
            statusIsError = false
        }
    }

    private static func mergePreviewDetailText(_ stats: PetMedicalStore.ReportMergeStats) -> String {
        var parts: [String] = []
        if stats.preservedItemCount > 0 {
            parts.append("保留原有 \(stats.preservedItemCount) 项结果")
        }
        if stats.filledFieldCount > 0 {
            parts.append("补全 \(stats.filledFieldCount) 处空缺字段")
        }
        if stats.addedItemCount > 0 {
            parts.append("新增 \(stats.addedItemCount) 项缺失指标")
        }
        if stats.addedFindingCount > 0 {
            parts.append("补充 \(stats.addedFindingCount) 条检查所见")
        }
        if parts.isEmpty {
            return "原报告已包含本次识别的全部项目，保存仅补充缺失表头或新扫描页"
        }
        return parts.joined(separator: "，")
    }

    private static func asciiPinyinKey(for text: String) -> String {
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        return (mutable as String)
            .lowercased()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
    }

    private func createPetFromDetectedInfo() {
        let species = detectedSpeciesHint ?? .dog
        let name = detectedPetName.isEmpty ? "新宠物" : detectedPetName
        let defaultWeight = species == .cat ? 4.0 : 10.0
        let newPet = PetProfile(
            name: name,
            species: species,
            weightKg: defaultWeight,
            sex: detectedSexHint ?? .unknown,
            ageText: detectedAgeHint
        )
        feedingStore.savePet(newPet)
        selectedPetID = newPet.id
    }

    private func saveReport() {
        guard let pet = selectedPet else { return }
        let mergeTargetReport = (!isEditingExisting && mergeIntoExistingReport) ? candidateMergeReport?.report : nil
        let reportID = target.editingReport?.id ?? mergeTargetReport?.id ?? UUID()

        var finalAttachments = existingAttachments
        var newlyCapturedAttachments: [MedicalAttachment] = []
        if !isEditingExisting {
            let existingTargetAttachments = mergeTargetReport?.attachments ?? []
            if let pdfURL = importedPDFURL {
                if let mergeTargetReport,
                   medicalStore.containsIdenticalPDF(pdfURL, in: existingTargetAttachments, ownerID: mergeTargetReport.id) {
                    newlyCapturedAttachments = []
                } else if let pdfAtt = medicalStore.savePDFAttachment(from: pdfURL, ownerID: reportID, pageCount: Swift.max(1, importedPDFPageCount)) {
                    newlyCapturedAttachments = [pdfAtt]
                } else if mergeTargetReport == nil {
                    newlyCapturedAttachments = medicalStore.saveImageAttachments(capturedImages, ownerID: reportID)
                }
            } else if !capturedImages.isEmpty {
                newlyCapturedAttachments = medicalStore.saveImageAttachments(
                    capturedImages,
                    ownerID: reportID,
                    existingAttachments: existingTargetAttachments
                )
            }
            if mergeTargetReport == nil {
                finalAttachments = newlyCapturedAttachments
            }
        }

        let incomingReport = MedicalReport(
            id: reportID,
            petID: pet.id,
            visitID: target.editingReport?.visitID ?? mergeTargetReport?.visitID ?? target.visitID,
            category: category,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? category.label : title,
            reportNumber: reportNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            hospitalName: hospitalName.trimmingCharacters(in: .whitespacesAndNewlines),
            doctorName: doctorName.trimmingCharacters(in: .whitespacesAndNewlines),
            sampleType: sampleType.trimmingCharacters(in: .whitespacesAndNewlines),
            reportDate: reportDate,
            detectedPetName: detectedPetName,
            detectedPetInfo: detectedPetInfo,
            labItems: labItems,
            findings: findings,
            impressions: impressions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            clinicalHints: clinicalHints.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            attachments: finalAttachments,
            rawOCRText: rawOCRText,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            createdAt: target.editingReport?.createdAt ?? mergeTargetReport?.createdAt ?? Date()
        )

        let savedReport: MedicalReport
        if let mergeTargetReport {
            savedReport = PetMedicalStore.mergedReport(
                existing: mergeTargetReport,
                incoming: incomingReport,
                appendedAttachments: newlyCapturedAttachments
            ).report
        } else {
            savedReport = incomingReport
        }

        medicalStore.saveReport(
            savedReport,
            mergeIntoVisitID: target.visitID,
            autoMergeSameDayHospital: autoMergeSameDayHospital
        )
        dismiss()
    }
}

/// 单项检验指标校对 / 手动添加弹窗
struct LabIndicatorEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let existingItem: LabIndicatorItem?
    let onSave: (LabIndicatorItem) -> Void

    @State private var name: String = ""
    @State private var code: String = ""
    @State private var valueText: String = ""
    @State private var unit: String = ""
    @State private var referenceText: String = ""
    @State private var conclusion: String = ""
    @State private var useAutoFlag: Bool = true
    @State private var manualFlag: IndicatorFlag = .normal

    init(item: LabIndicatorItem?, onSave: @escaping (LabIndicatorItem) -> Void) {
        self.existingItem = item
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("指标名称") {
                    HStack {
                        Text("项目全称")
                        Spacer()
                        TextField("如：犬C反应蛋白", text: $name)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("英文缩写")
                        Spacer()
                        TextField("如：cCRP / WBC", text: $code)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("检测数值与参考") {
                    HStack {
                        Text("检测结果")
                        Spacer()
                        TextField("如：23.7 或 阴性", text: $valueText)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("单位")
                        Spacer()
                        TextField("如：mg/L 或 10^9/L", text: $unit)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Text("参考范围")
                        Spacer()
                        TextField("如：<10 或 4.3-16.5", text: $referenceText)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                    }
                    HStack {
                        Text("结论备注")
                        Spacer()
                        TextField("如：轻度炎症（可选）", text: $conclusion)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("异常状态") {
                    Toggle("按参考范围自动判定", isOn: $useAutoFlag)
                    if !useAutoFlag {
                        Picker("手动指定状态", selection: $manualFlag) {
                            ForEach([IndicatorFlag.normal, .high, .low, .abnormal]) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .navigationTitle(existingItem == nil ? "添加指标" : "校对指标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确定") {
                        let resolved = LabIndicatorItem(
                            id: existingItem?.id ?? UUID(),
                            indexPrefix: existingItem?.indexPrefix ?? "",
                            code: code,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? code : name,
                            sectionName: existingItem?.sectionName ?? "",
                            valueText: valueText,
                            unit: unit,
                            referenceText: referenceText,
                            flag: useAutoFlag ? nil : manualFlag,
                            conclusion: conclusion
                        )
                        onSave(resolved)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let item = existingItem {
                    name = item.name
                    code = item.code
                    valueText = item.valueText
                    unit = item.unit
                    referenceText = item.referenceText
                    conclusion = item.conclusion
                    manualFlag = item.flag == .needsReview || item.flag == .unknown ? .normal : item.flag
                }
            }
        }
    }
}

/// 全屏画廊单张附件展示项
struct GalleryAttachmentItem: Identifiable {
    let id: UUID
    let image: UIImage
    let caption: String
    let createdAt: Date?

    init(
        id: UUID = UUID(),
        image: UIImage,
        caption: String = "",
        createdAt: Date? = nil
    ) {
        self.id = id
        self.image = image
        self.caption = caption
        self.createdAt = createdAt
    }
}

/// 原图 / PDF 全屏缩放浏览画廊
struct AttachmentPreviewGallerySheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let items: [GalleryAttachmentItem]
    let pdfURL: URL?

    @State private var selectedIndex: Int

    init(title: String, images: [UIImage], pdfURL: URL?) {
        self.title = title
        self.items = images.map { GalleryAttachmentItem(image: $0) }
        self.pdfURL = pdfURL
        self._selectedIndex = State(initialValue: 0)
    }

    init(
        title: String,
        items: [GalleryAttachmentItem],
        initialIndex: Int = 0,
        pdfURL: URL? = nil
    ) {
        self.title = title
        self.items = items
        self.pdfURL = pdfURL
        let clamped = items.isEmpty ? 0 : Swift.max(0, Swift.min(items.count - 1, initialIndex))
        self._selectedIndex = State(initialValue: clamped)
    }

    private var currentItem: GalleryAttachmentItem? {
        guard items.indices.contains(selectedIndex) else { return nil }
        return items[selectedIndex]
    }

    var body: some View {
        NavigationStack {
            Group {
                if let pdfURL {
                    PDFKitRepresentableView(url: pdfURL)
                        .ignoresSafeArea(edges: .bottom)
                } else if !items.isEmpty {
                    ZStack(alignment: .bottom) {
                        TabView(selection: $selectedIndex) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                ZoomableImageCanvas(image: item.image)
                                    .tag(idx)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                        .background(Color.black)

                        if let item = currentItem {
                            let cleanCaption = item.caption.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleanCaption.isEmpty || items.count > 1 {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        if items.count > 1 {
                                            Text("\(selectedIndex + 1) / \(items.count)")
                                                .appFont(.caption.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.9))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Color.white.opacity(0.16), in: Capsule())
                                        }
                                        if let createdAt = item.createdAt {
                                            Text(PetMedicalStore.formatDateTime(createdAt))
                                                .appFont(.caption2.monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.75))
                                        }
                                        Spacer()
                                    }

                                    if !cleanCaption.isEmpty {
                                        Text(cleanCaption)
                                            .appFont(.subheadline)
                                            .foregroundStyle(.white)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
                                .environment(\.colorScheme, .dark)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 16)
                                .allowsHitTesting(false)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView("暂无原件", systemImage: "photo")
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

struct PDFKitRepresentableView: UIViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 15 / 255, green: 20 / 255, blue: 28 / 255, alpha: 1)
                : UIColor(red: 242 / 255, green: 245 / 255, blue: 249 / 255, alpha: 1)
        }
        loadDocument(from: url, into: pdfView)
        context.coordinator.lastURL = url
        return pdfView
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if context.coordinator.lastURL != url {
            loadDocument(from: url, into: uiView)
            context.coordinator.lastURL = url
        }
    }

    private func loadDocument(from url: URL, into pdfView: PDFView) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        if let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data) {
            pdfView.document = doc
        } else {
            pdfView.document = PDFDocument(url: url)
        }
    }

    final class Coordinator {
        var lastURL: URL?
    }
}

struct ZoomableImageCanvas: View {
    let image: UIImage
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(
                        width: Swift.max(1, geo.size.width * scale),
                        height: Swift.max(1, geo.size.height * scale)
                    )
            }
            .background(Color.black)
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = Swift.min(4.0, Swift.max(1.0, lastScale * value))
                    }
                    .onEnded { _ in
                        lastScale = scale
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scale = scale > 1.2 ? 1.0 : 2.2
                    lastScale = scale
                }
            }
        }
    }
}
