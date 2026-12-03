import SwiftUI
import WidgetKit

enum MedicalTimelineFilter: String, CaseIterable, Identifiable {
    case all
    case abnormal
    case lab
    case imaging
    case care

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "全部"
        case .abnormal: return "有异常"
        case .lab: return "化验/快检"
        case .imaging: return "超声/影像"
        case .care: return "用药/驱虫"
        }
    }
}

/// 「宠物病史」主视图：共享宠物切换、健康摘要卡、报告扫描录入、病历时间线与复诊/驱虫系统提醒联动
struct PetMedicalView: View {
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore

    @State private var filter: MedicalTimelineFilter = .all
    @State private var searchText: String = ""

    @State private var scannerTarget: ReportScannerTarget? = nil
    @State private var visitEditorTarget: MedicalVisitEditorTarget? = nil
    @State private var directPetEditorTarget: PetEditorTarget? = nil
    @State private var editingHealthTagsPetID: UUID? = nil
    @State private var managingTrackedIndicatorsPetID: UUID? = nil
    @State private var trendDashboardPetID: UUID? = nil
    @State private var pdfExportPetID: UUID? = nil
    @State private var viewingVisitAttachments: VisitAttachmentPreviewTarget? = nil
    @State private var showingBackupSheet = false
    @State private var quickReminderContext: QuickReminderContext? = nil

    private struct VisitAttachmentPreviewTarget: Identifiable {
        let id = UUID()
        let visit: MedicalVisit
        let attachments: [MedicalAttachment]
        let initialIndex: Int
        let title: String
    }

    private struct QuickReminderContext: Identifiable {
        let id = UUID()
        let visit: MedicalVisit
        let kind: ReminderSyncDraft.SyncKind
        let title: String
        let notes: String
        let dueDate: Date
    }

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")
    private static let coralRed = Color(hex: "#EF4444")

    var body: some View {
        NavigationStack {
            Group {
                if feedingStore.pets.isEmpty {
                    emptyPetsView
                } else if let pet = feedingStore.activePet {
                    medicalScrollView(for: pet)
                }
            }
            .navigationTitle("宠物病史")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingBackupSheet = true
                    } label: {
                        Label("备份", systemImage: "arrow.up.arrow.down.circle")
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let petID = feedingStore.activePet?.id {
                        Button {
                            trendDashboardPetID = petID
                        } label: {
                            Label("趋势", systemImage: "chart.line.uptrend.xyaxis")
                        }
                    }

                    Button {
                        scannerTarget = ReportScannerTarget(
                            petID: feedingStore.activePet?.id,
                            autoStart: .documentCamera
                        )
                    } label: {
                        Label("扫报告", systemImage: "doc.viewfinder")
                    }

                    Menu {
                        Section("扫描 / 导入检测报告") {
                            Button {
                                scannerTarget = ReportScannerTarget(petID: feedingStore.activePet?.id, autoStart: .documentCamera)
                            } label: {
                                Label("拍照扫描报告（支持多页）", systemImage: "camera.viewfinder")
                            }
                            Button {
                                scannerTarget = ReportScannerTarget(petID: feedingStore.activePet?.id, autoStart: .photoLibrary)
                            } label: {
                                Label("从相册选择报告图", systemImage: "photo.on.rectangle.angled")
                            }
                            Button {
                                scannerTarget = ReportScannerTarget(petID: feedingStore.activePet?.id, autoStart: .pdfFile)
                            } label: {
                                Label("导入 PDF 报告（支持微信转发）", systemImage: "doc.richtext")
                            }
                        }

                        if let petID = feedingStore.activePet?.id {
                            Section("用药 / 驱虫（支持扫药盒或手填）") {
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .medication, autoScanBox: .camera)
                                } label: {
                                    Label("拍照扫药盒记用药", systemImage: "camera.fill")
                                }
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .medication)
                                } label: {
                                    Label("手动记用药（品牌/计量）", systemImage: "pills")
                                }
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .vaccineDeworm, autoScanBox: .camera)
                                } label: {
                                    Label("拍照扫驱虫/疫苗盒", systemImage: "viewfinder")
                                }
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .vaccineDeworm)
                                } label: {
                                    Label("手动记疫苗 / 驱虫", systemImage: "syringe")
                                }
                            }

                            Section("就诊与观察") {
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .visit)
                                } label: {
                                    Label("记门诊就诊", systemImage: "cross.case")
                                }
                                Button {
                                    visitEditorTarget = MedicalVisitEditorTarget(petID: petID, defaultEventType: .symptom)
                                } label: {
                                    Label("记症状观察", systemImage: "waveform.path.ecg")
                                }
                            }

                            Section("分析与导出") {
                                Button {
                                    trendDashboardPetID = petID
                                } label: {
                                    Label("检验指标变化趋势图", systemImage: "chart.line.uptrend.xyaxis")
                                }
                                Button {
                                    pdfExportPetID = petID
                                } label: {
                                    Label("一键生成 PDF 病历摘要", systemImage: "doc.text.fill")
                                }
                            }
                        }
                    } label: {
                        Label("新增", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $scannerTarget) { target in
                ReportScannerSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    target: target
                )
            }
            .sheet(item: $visitEditorTarget) { target in
                MedicalVisitEditorSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    target: target
                )
            }
            .sheet(item: $directPetEditorTarget) { target in
                PetEditorSheet(store: feedingStore, target: target)
            }
            .sheet(item: Binding(
                get: { editingHealthTagsPetID.map { IdentifiableUUID(id: $0) } },
                set: { editingHealthTagsPetID = $0?.id }
            )) { item in
                PetHealthTagsEditorSheet(feedingStore: feedingStore, petID: item.id)
            }
            .sheet(item: Binding(
                get: { managingTrackedIndicatorsPetID.map { IdentifiableUUID(id: $0) } },
                set: { managingTrackedIndicatorsPetID = $0?.id }
            )) { item in
                TrackedIndicatorsManagerSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    petID: item.id
                )
            }
            .sheet(item: Binding(
                get: { trendDashboardPetID.map { IdentifiableUUID(id: $0) } },
                set: { trendDashboardPetID = $0?.id }
            )) { item in
                LabTrendDashboardView(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    petID: item.id
                )
            }
            .sheet(item: Binding(
                get: { pdfExportPetID.map { IdentifiableUUID(id: $0) } },
                set: { pdfExportPetID = $0?.id }
            )) { item in
                MedicalSummaryExportSheet(
                    feedingStore: feedingStore,
                    medicalStore: medicalStore,
                    petID: item.id
                )
            }
            .sheet(item: $viewingVisitAttachments) { preview in
                let paired: [(attachment: MedicalAttachment, image: UIImage)] = preview.attachments.compactMap { att in
                    guard let img = medicalStore.loadAttachmentImage(att, ownerID: preview.visit.id) else {
                        return nil
                    }
                    return (att, img)
                }
                let tappedID = preview.attachments.indices.contains(preview.initialIndex)
                    ? preview.attachments[preview.initialIndex].id
                    : nil
                let resolvedIndex = tappedID.flatMap { id in paired.firstIndex(where: { $0.attachment.id == id }) } ?? 0
                let items = paired.map {
                    GalleryAttachmentItem(
                        id: $0.attachment.id,
                        image: $0.image,
                        caption: $0.attachment.caption,
                        createdAt: $0.attachment.createdAt
                    )
                }
                AttachmentPreviewGallerySheet(
                    title: preview.title,
                    items: items,
                    initialIndex: resolvedIndex
                )
            }
            .sheet(isPresented: $showingBackupSheet) {
                PetMedicalBackupSheet(feedingStore: feedingStore, medicalStore: medicalStore)
            }
            .sheet(item: $quickReminderContext) { ctx in
                CreateSystemReminderSheet(
                    initialTitle: ctx.title,
                    initialNotes: ctx.notes,
                    initialDueDate: ctx.dueDate
                ) { itemID, listName in
                    var updated = ctx.visit
                    switch ctx.kind {
                    case .followUp:
                        updated.followUpReminderID = itemID
                        updated.followUpReminderListName = listName
                    case .preventive:
                        updated.preventive?.linkedReminderID = itemID
                        updated.preventive?.linkedReminderListName = listName
                    }
                    medicalStore.saveVisit(updated)
                }
            }
            .onAppear {
                consumePendingIncomingPDF()
            }
            .onChange(of: medicalStore.pendingIncomingPDF) { _, _ in
                consumePendingIncomingPDF()
            }
            .alert("PDF 导入失败", isPresented: Binding(
                get: { medicalStore.incomingPDFError != nil },
                set: { if !$0 { medicalStore.incomingPDFError = nil } }
            )) {
                Button("确定", role: .cancel) {
                    medicalStore.incomingPDFError = nil
                }
            } message: {
                Text(medicalStore.incomingPDFError ?? "")
            }
        }
    }

    private func consumePendingIncomingPDF() {
        guard let incoming = medicalStore.pendingIncomingPDF else { return }
        medicalStore.pendingIncomingPDF = nil
        let petID = feedingStore.activePet?.id
        if scannerTarget != nil {
            scannerTarget = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                scannerTarget = ReportScannerTarget(petID: petID, initialPDFURL: incoming.url)
            }
        } else {
            scannerTarget = ReportScannerTarget(petID: petID, initialPDFURL: incoming.url)
        }
    }

    // MARK: - Empty State

    private var emptyPetsView: some View {
        ContentUnavailableView {
            Label("还没有添加宠物", systemImage: "cross.case.fill")
        } description: {
            Text("可直接拍照或导入 PDF 检测报告自动建档，也可以先手动添加宠物档案")
        } actions: {
            Button("扫报告自动建档") {
                scannerTarget = ReportScannerTarget(autoStart: nil)
            }
            .buttonStyle(.borderedProminent)

            Button("添加第一只宠物") {
                directPetEditorTarget = .create
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Main Content

    private func medicalScrollView(for pet: PetProfile) -> some View {
        let visits = filteredVisits(for: pet.id)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                petSwitcherStrip(activePet: pet)
                healthHeroCard(for: pet)
                searchAndFilterSection

                if visits.isEmpty {
                    emptyRecordsCard(for: pet)
                } else {
                    ForEach(visits) { visit in
                        visitCard(visit, pet: pet)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: - Pet Switcher

    private func petSwitcherStrip(activePet: PetProfile) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(feedingStore.pets) { pet in
                    let isSelected = pet.id == activePet.id
                    let reportCount = medicalStore.reports(for: pet.id).count
                    let visitCount = medicalStore.visits(for: pet.id).count

                    Button {
                        feedingStore.selectedPetID = pet.id
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(pet.species.emoji) \(pet.name)")
                                .font(.caption.weight(.semibold))
                            if reportCount > 0 || visitCount > 0 {
                                Text("\(visitCount)诊·\(reportCount)单")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? Self.cobaltBlue : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    directPetEditorTarget = .create
                } label: {
                    Label("添加", systemImage: "plus")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Health Hero Card

    private func healthHeroCard(for pet: PetProfile) -> some View {
        let trackedSnapshots = medicalStore.trackedIndicatorSnapshots(for: pet)
        let abnormalHighlights = medicalStore.recentHighlightedIndicators(for: pet.id, limit: 6)
        let activeMeds = medicalStore.activeMedications(for: pet.id)
        let upcomingReminders = medicalStore.upcomingRemindersSummary(for: pet.id)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(pet.species.emoji) \(pet.name)")
                            .font(.headline)
                        Text(petProfileMetaText(pet))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if !pet.breed.isEmpty {
                        Text(pet.breed)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button("健康标签") {
                    editingHealthTagsPetID = pet.id
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("档案") {
                    directPetEditorTarget = .edit(pet)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if !pet.chronicConditions.isEmpty || !pet.allergies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(pet.allergies, id: \.self) { allergy in
                            tagCapsule(text: "过敏：\(allergy)", color: Self.coralRed)
                        }
                        ForEach(pet.chronicConditions, id: \.self) { condition in
                            tagCapsule(text: condition, color: Self.amberOrange)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Self.amberOrange)
                        Text("我的关注指标")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        managingTrackedIndicatorsPetID = pet.id
                    } label: {
                        Text(trackedSnapshots.isEmpty ? "+ 添加关注" : "管理 (\(trackedSnapshots.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    .buttonStyle(.plain)
                }

                if trackedSnapshots.isEmpty {
                    Button {
                        managingTrackedIndicatorsPetID = pet.id
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle.fill")
                                .font(.caption)
                                .foregroundStyle(Self.cobaltBlue)
                            Text("添加常驻关注指标（如 TT4、CREA、ALT 等，正常或异常都持续追踪）")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(trackedSnapshots) { snapshot in
                                if let series = snapshot.series {
                                    NavigationLink {
                                        LabTrendSeriesDetailView(
                                            feedingStore: feedingStore,
                                            medicalStore: medicalStore,
                                            petID: pet.id,
                                            series: series
                                        )
                                    } label: {
                                        trackedIndicatorCard(snapshot)
                                    }
                                    .buttonStyle(.plain)
                                } else if let reportID = snapshot.latestReportID {
                                    NavigationLink {
                                        MedicalReportDetailView(
                                            feedingStore: feedingStore,
                                            medicalStore: medicalStore,
                                            reportID: reportID
                                        )
                                    } label: {
                                        trackedIndicatorCard(snapshot)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Button {
                                        managingTrackedIndicatorsPetID = pet.id
                                    } label: {
                                        trackedIndicatorCard(snapshot)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }

            if !abnormalHighlights.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("近期异常关注指标")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(abnormalHighlights, id: \.item.id) { entry in
                                let spec = PetMedicalStore.normalizedSpecimen(for: entry.report)
                                NavigationLink {
                                    MedicalReportDetailView(
                                        feedingStore: feedingStore,
                                        medicalStore: medicalStore,
                                        reportID: entry.report.id
                                    )
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(entry.item.shortKey)
                                            .font(.caption2.weight(.bold))
                                        if spec.key != "unspecified" {
                                            Text(spec.label)
                                                .font(.system(size: 9, weight: .medium))
                                                .opacity(0.8)
                                        }
                                        Text(entry.item.valueText)
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                        Text(entry.item.flag == .low ? "↓" : "↑")
                                            .font(.caption2.weight(.bold))
                                    }
                                    .foregroundStyle(entry.item.flag.color)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(entry.item.flag.color.opacity(0.13), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            if !activeMeds.isEmpty || !upcomingReminders.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if !activeMeds.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "pills.fill")
                                .font(.caption)
                                .foregroundStyle(Color(hex: "#8B5CF6"))
                            Text("当前用药：\(activeMeds.map(\.displayNameWithBrand).joined(separator: "、"))")
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }

                    ForEach(Array(upcomingReminders.prefix(2).enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 6) {
                            Image(systemName: item.linkedReminderID == nil ? "bell.badge" : "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(item.linkedReminderID == nil ? Self.amberOrange : Self.mintGreen)
                            Text("\(PetMedicalStore.formatShortDate(item.date)) · \(item.title)")
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            if item.linkedReminderID != nil {
                                Text("已同步提醒")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Self.mintGreen)
                            }
                        }
                    }
                }
            }

            Divider()

            HStack(spacing: 8) {
                if filter == .care {
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(
                            petID: pet.id,
                            defaultEventType: .medication,
                            autoScanBox: .camera
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "camera.fill")
                            Text("扫药盒 / 驱虫")
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.cobaltBlue)
                    .font(.caption.weight(.semibold))
                    .controlSize(.small)
                } else {
                    Button {
                        scannerTarget = ReportScannerTarget(petID: pet.id, autoStart: nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.viewfinder")
                            Text("扫描 / 导入报告")
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.cobaltBlue)
                    .font(.caption.weight(.semibold))
                    .controlSize(.small)
                }

                Menu {
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .medication, autoScanBox: .camera)
                    } label: {
                        Label("拍照扫药盒记用药", systemImage: "camera.fill")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .vaccineDeworm, autoScanBox: .camera)
                    } label: {
                        Label("拍照扫驱虫/疫苗盒", systemImage: "viewfinder")
                    }
                    Divider()
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .visit)
                    } label: {
                        Label("门诊就诊", systemImage: "cross.case")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .medication)
                    } label: {
                        Label("手动记用药", systemImage: "pills")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .vaccineDeworm)
                    } label: {
                        Label("手动记疫苗 / 驱虫", systemImage: "syringe")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, defaultEventType: .symptom)
                    } label: {
                        Label("症状观察", systemImage: "waveform.path.ecg")
                    }
                } label: {
                    Label(filter == .care ? "扫驱虫/手记" : "记病历/驱虫", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .font(.caption.weight(.semibold))
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                Button {
                    trendDashboardPetID = pet.id
                } label: {
                    Label("指标变化趋势", systemImage: "chart.line.uptrend.xyaxis")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .font(.caption.weight(.medium))
                .controlSize(.small)

                Button {
                    pdfExportPetID = pet.id
                } label: {
                    Label("生成 PDF 病历摘要", systemImage: "doc.text")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .font(.caption.weight(.medium))
                .controlSize(.small)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func tagCapsule(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.13), in: Capsule())
    }

    // MARK: - Search & Filter

    private var searchAndFilterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索医院、诊断、指标(如 cCRP)、药物…", text: $searchText)
                    .font(.subheadline)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MedicalTimelineFilter.allCases) { option in
                        let isSelected = filter == option
                        Button {
                            filter = option
                        } label: {
                            Text(option.label)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(isSelected ? Self.cobaltBlue : Color(uiColor: .separator).opacity(0.3), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Timeline Cards

    private func visitCard(_ visit: MedicalVisit, pet: PetProfile) -> some View {
        let attachedReports = medicalStore.reports(forVisit: visit.id)

        return VStack(alignment: .leading, spacing: 10) {
            // 卡片头部：日期 + 类型 + 医院 + 操作
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Label(visit.eventType.label, systemImage: visit.eventType.systemImage)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(visit.eventType.color)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(visit.eventType.color.opacity(0.14), in: Capsule())

                        Text(PetMedicalStore.formatDate(visit.visitDate))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(visit.title)
                        .font(.subheadline.weight(.bold))

                    let cleanDoctor = PetMedicalStore.sanitizedDoctorName(visit.doctorName)
                    if !visit.hospitalName.isEmpty || !cleanDoctor.isEmpty {
                        Text([visit.hospitalName, cleanDoctor.isEmpty ? "" : "医生：\(cleanDoctor)"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        scannerTarget = ReportScannerTarget(petID: pet.id, visitID: visit.id, autoStart: nil)
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .font(.subheadline)
                            .padding(6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, editingVisit: visit)
                    } label: {
                        Image(systemName: "pencil")
                            .font(.subheadline)
                            .padding(6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            // 症状 / 诊断 / 处置摘要
            if !visit.symptoms.isEmpty {
                detailSnippet(label: "症状", text: visit.symptoms)
            }
            if !visit.diagnosis.isEmpty {
                detailSnippet(label: "诊断", text: visit.diagnosis)
            }
            if !visit.treatmentPlan.isEmpty {
                detailSnippet(label: "处置", text: visit.treatmentPlan)
            }

            // 用药胶囊
            if !visit.medications.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visit.medications) { med in
                        HStack(spacing: 6) {
                            Image(systemName: "pills")
                                .font(.caption2)
                                .foregroundStyle(Color(hex: "#8B5CF6"))
                            Text(med.displayNameWithBrand)
                                .font(.caption.weight(.semibold))
                            if !med.summaryLine.isEmpty {
                                Text("· \(med.summaryLine)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if med.isOngoing {
                                Text("用药中")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(Color(hex: "#8B5CF6"))
                            }
                        }
                    }
                }
                .padding(8)
                .background(Color(hex: "#8B5CF6").opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            // 疫苗 / 驱虫下次提醒联动条
            if let prev = visit.preventive {
                preventiveBanner(prev, visit: visit, pet: pet)
            }

            // 复诊提醒联动条
            if let followUp = visit.followUpDate {
                followUpBanner(followUp, visit: visit, pet: pet)
            }

            let symptomAttachments = visit.symptomAttachments
            if !symptomAttachments.isEmpty {
                symptomAttachmentsStrip(symptomAttachments, visit: visit)
            }

            let otherAttachments = visit.nonSymptomAttachments
            if !otherAttachments.isEmpty {
                Button {
                    viewingVisitAttachments = VisitAttachmentPreviewTarget(
                        visit: visit,
                        attachments: otherAttachments,
                        initialIndex: 0,
                        title: "\(visit.title) · 药盒/原图"
                    )
                } label: {
                    Label("查看药盒 / 扫描原图（\(otherAttachments.count) 张）", systemImage: "photo.on.rectangle")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            // 归并在此就诊下的所有检测报告（如 血常规 + cCRP + 腹超）
            if !attachedReports.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("关联检测报告（\(attachedReports.count) 份）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)

                    ForEach(attachedReports) { report in
                        NavigationLink {
                            MedicalReportDetailView(
                                feedingStore: feedingStore,
                                medicalStore: medicalStore,
                                reportID: report.id
                            )
                        } label: {
                            reportRowCard(report)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func symptomAttachmentsStrip(_ attachments: [MedicalAttachment], visit: MedicalVisit) -> some View {
        let existingPairs: [(index: Int, attachment: MedicalAttachment, image: UIImage)] = attachments.enumerated().compactMap { idx, att in
            guard let thumb = medicalStore.loadAttachmentThumbnail(att, ownerID: visit.id, maxDimension: 260) else {
                return nil
            }
            return (idx, att, thumb)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("症状图片（\(attachments.count) 张）")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            if existingPairs.isEmpty {
                let captionsSummary = attachments.map(\.caption).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                VStack(alignment: .leading, spacing: 2) {
                    Text("已记录 \(attachments.count) 张症状图片（原图未在当前设备）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !captionsSummary.isEmpty {
                        Text("图片备注：\(captionsSummary.joined(separator: "；"))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(existingPairs, id: \.attachment.id) { item in
                            let cleanCaption = item.attachment.caption.trimmingCharacters(in: .whitespacesAndNewlines)
                            Button {
                                viewingVisitAttachments = VisitAttachmentPreviewTarget(
                                    visit: visit,
                                    attachments: attachments,
                                    initialIndex: item.index,
                                    title: "\(visit.title) · 症状图片"
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Image(uiImage: item.image)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 78, height: 78)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .strokeBorder(Color(uiColor: .separator).opacity(0.25), lineWidth: 0.5)
                                        )

                                    if !cleanCaption.isEmpty {
                                        Text(cleanCaption)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                            .frame(width: 78, alignment: .leading)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    private func detailSnippet(label: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
        }
    }

    private func preventiveBanner(_ prev: PreventiveDetail, visit: MedicalVisit, pet: PetProfile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "syringe.fill")
                .font(.caption)
                .foregroundStyle(Self.mintGreen)
            VStack(alignment: .leading, spacing: 2) {
                Text(prev.displayHeadline)
                    .font(.caption.weight(.semibold))
                if !prev.detailMetaSummary.isEmpty {
                    Text(prev.detailMetaSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if let next = prev.nextDueDate {
                    Text("下次计划：\(PetMedicalStore.formatDate(next))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let next = prev.nextDueDate {
                if let listName = prev.linkedReminderListName {
                    Label("已提醒·\(listName)", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.mintGreen)
                } else {
                    Button("写入提醒") {
                        let namePart = [prev.brand, prev.productName].filter { !$0.isEmpty }.joined(separator: " ")
                        let dosePart = prev.dosageText
                        let title = namePart.isEmpty
                            ? "[\(pet.name)] \(prev.category.label)"
                            : "[\(pet.name)] \(prev.category.label)（\(namePart)\(dosePart.isEmpty ? "" : " · \(dosePart)")）"
                        quickReminderContext = QuickReminderContext(
                            visit: visit,
                            kind: .preventive,
                            title: title,
                            notes: "来自宠物病史 · 上次记录 \(PetMedicalStore.formatDate(visit.visitDate))",
                            dueDate: next
                        )
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            }
        }
        .padding(8)
        .background(Self.mintGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private func followUpBanner(_ followUpDate: Date, visit: MedicalVisit, pet: PetProfile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar.badge.clock")
                .font(.caption)
                .foregroundStyle(Self.amberOrange)
            VStack(alignment: .leading, spacing: 1) {
                Text("复诊预约：\(PetMedicalStore.formatDate(followUpDate))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                if !visit.followUpNote.isEmpty {
                    Text(visit.followUpNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let listName = visit.followUpReminderListName {
                Label("已提醒·\(listName)", systemImage: "checkmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Self.mintGreen)
            } else {
                Button("写入提醒") {
                    let detail = visit.followUpNote.isEmpty ? "\(visit.title)复诊" : visit.followUpNote
                    let remTitle = visit.hospitalName.isEmpty
                        ? "[\(pet.name)复诊] \(detail)"
                        : "[\(pet.name)复诊] \(detail)（\(visit.hospitalName)）"
                    quickReminderContext = QuickReminderContext(
                        visit: visit,
                        kind: .followUp,
                        title: remTitle,
                        notes: visit.diagnosis.isEmpty ? "来自宠物病史复诊提醒" : "诊断参考：\(visit.diagnosis)",
                        dueDate: followUpDate
                    )
                }
                .font(.caption2.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
            }
        }
        .padding(8)
        .background(Self.amberOrange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }

    private func reportRowCard(_ report: MedicalReport) -> some View {
        let previewTags: [String] = {
            if !report.abnormalLabItems.isEmpty {
                return report.abnormalLabItems.prefix(3).map { item in
                    "\(item.shortKey) \(item.valueText)\(item.flag == .low ? "↓" : "↑")"
                }
            }
            if !report.impressions.isEmpty {
                return Array(report.impressions.prefix(2))
            }
            return []
        }()

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: report.category.systemImage)
                .font(.subheadline)
                .foregroundStyle(report.category.color)
                .frame(width: 28, height: 28)
                .background(report.category.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(report.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(report.summaryBadgeText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(report.hasAnyAbnormality ? Self.coralRed : Self.mintGreen)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (report.hasAnyAbnormality ? Self.coralRed : Self.mintGreen).opacity(0.12),
                            in: Capsule()
                        )
                }

                if !previewTags.isEmpty {
                    Text(previewTags.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.top, 6)
        }
        .padding(10)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func emptyRecordsCard(for pet: PetProfile) -> some View {
        let iconName: String
        let titleText: String
        let descText: String

        if !searchText.isEmpty {
            iconName = "magnifyingglass"
            titleText = "未找到匹配的病史记录"
            descText = "请换一个关键词或清空搜索条件查看"
        } else {
            switch filter {
            case .care:
                iconName = "pills.fill"
                titleText = "「\(pet.name)」暂无用药或驱虫记录"
                descText = "支持拍照或相册扫描药盒与驱虫盒，自动识别品牌、规格、计量与适用体重，也可手动录入"
            case .imaging:
                iconName = "waveform.circle"
                titleText = "「\(pet.name)」暂无超声或影像报告"
                descText = "拍照扫描影像报告单或导入医院 PDF，自动提取检查所见与诊断印象"
            case .lab:
                iconName = "testtube.2"
                titleText = "「\(pet.name)」暂无化验报告"
                descText = "拍照扫描血常规、免疫快检、生化单或导入 PDF，自动识别指标与异常项"
            case .abnormal:
                iconName = "checkmark.shield"
                titleText = "「\(pet.name)」暂无含异常项的记录"
                descText = "目前筛查范围内未见标注异常的报告"
            case .all:
                iconName = "doc.text.viewfinder"
                titleText = "「\(pet.name)」暂无病史记录"
                descText = "拍照扫描化验单、导入医院 PDF 报告，或手动记录就诊、用药、驱虫和复诊提醒"
            }
        }

        return VStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(titleText)
                .font(.subheadline.weight(.semibold))
            Text(descText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if searchText.isEmpty {
                if filter == .care {
                    HStack(spacing: 8) {
                        Button {
                            visitEditorTarget = MedicalVisitEditorTarget(
                                petID: pet.id,
                                defaultEventType: .medication,
                                autoScanBox: .camera
                            )
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "camera.fill")
                                Text("拍照扫药盒")
                            }
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Self.cobaltBlue)

                        Button {
                            visitEditorTarget = MedicalVisitEditorTarget(
                                petID: pet.id,
                                defaultEventType: .vaccineDeworm,
                                autoScanBox: .camera
                            )
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "viewfinder")
                                Text("扫驱虫盒")
                            }
                        }
                        .buttonStyle(.bordered)

                        Button {
                            visitEditorTarget = MedicalVisitEditorTarget(
                                petID: pet.id,
                                defaultEventType: .medication
                            )
                        } label: {
                            Text("手动录入")
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.caption.weight(.semibold))
                    .controlSize(.small)
                } else if filter != .abnormal {
                    Button {
                        scannerTarget = ReportScannerTarget(petID: pet.id, autoStart: nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.viewfinder")
                            Text(filter == .imaging ? "立即扫描影像报告" : "立即扫描首份检测报告")
                        }
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.cobaltBlue)
                    .font(.caption.weight(.semibold))
                    .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Helpers

    private func petProfileMetaText(_ pet: PetProfile) -> String {
        var parts: [String] = [pet.species.shortLabel]
        if pet.sex != .unknown {
            parts.append(pet.sex.shortLabel)
        }
        if let age = pet.displayAgeText {
            parts.append(age)
        }
        parts.append("\(PetFeedingStore.formatDecimal(pet.weightKg))kg")
        return parts.joined(separator: " · ")
    }

    private func filteredVisits(for petID: UUID) -> [MedicalVisit] {
        let all = medicalStore.visits(for: petID)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return all.filter { visit in
            let attached = medicalStore.reports(forVisit: visit.id)

            let passesFilter: Bool
            switch filter {
            case .all:
                passesFilter = true
            case .abnormal:
                passesFilter = attached.contains(where: \.hasAnyAbnormality)
            case .lab:
                passesFilter = attached.contains { !$0.labItems.isEmpty || $0.category == .bloodMorphology || $0.category == .immunoassay || $0.category == .biochemistry || $0.category == .urinalysis }
            case .imaging:
                passesFilter = attached.contains { $0.category.isImagingCategory || !$0.findings.isEmpty }
            case .care:
                passesFilter = visit.eventType == .medication || visit.eventType == .vaccineDeworm || !visit.medications.isEmpty || visit.preventive != nil || visit.followUpDate != nil
            }
            guard passesFilter else { return false }

            guard !query.isEmpty else { return true }
            let visitBlob = [
                visit.title,
                visit.hospitalName,
                visit.doctorName,
                visit.symptoms,
                visit.diagnosis,
                visit.treatmentPlan,
                visit.followUpNote,
                visit.attachments.map(\.caption).joined(separator: " "),
                visit.medications.map { "\($0.brand) \($0.name) \($0.specification) \($0.dosage) \($0.activeIngredient)" }.joined(separator: " "),
                visit.preventive.map { "\($0.brand) \($0.productName) \($0.dosageText) \($0.targetWeightRange)" } ?? ""
            ].joined(separator: " ").lowercased()

            if visitBlob.contains(query) { return true }

            return attached.contains { report in
                if report.title.lowercased().contains(query) || report.hospitalName.lowercased().contains(query) {
                    return true
                }
                if report.impressions.joined(separator: " ").lowercased().contains(query) {
                    return true
                }
                if report.findings.map(\.content).joined(separator: " ").lowercased().contains(query) {
                    return true
                }
                return report.labItems.contains {
                    $0.name.lowercased().contains(query)
                        || $0.code.lowercased().contains(query)
                        || $0.canonicalCode.lowercased().contains(query)
                        || $0.conclusion.lowercased().contains(query)
                }
            }
        }
    }
}

private struct IdentifiableUUID: Identifiable {
    let id: UUID
}

extension PetMedicalView {
    private func trackedIndicatorCard(_ snapshot: PetMedicalStore.TrackedIndicatorSnapshot) -> some View {
        let accent = snapshot.flag?.color ?? Self.cobaltBlue
        let valText = snapshot.latestValueText ?? "待录入"
        let hasValue = snapshot.latestValueText != nil

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(snapshot.shortCode)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let spec = snapshot.specimenLabel, !spec.isEmpty {
                    Text(spec)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0EA5E9"))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color(hex: "#0EA5E9").opacity(0.12), in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let flag = snapshot.flag {
                    Text(flag.shortBadge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(flag.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(flag.color.opacity(0.14), in: Capsule())
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(valText)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(hasValue ? (snapshot.flag?.isAbnormal == true ? accent : .primary) : .secondary)
                    .lineLimit(1)
                if hasValue && !snapshot.unit.isEmpty {
                    Text(snapshot.unit)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 4) {
                if let date = snapshot.latestDate {
                    Text(PetMedicalStore.formatShortDate(date))
                } else {
                    Text("尚无报告")
                }
                if let delta = snapshot.deltaText {
                    Text("· \(delta)")
                        .foregroundStyle(Self.cobaltBlue)
                        .lineLimit(1)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minWidth: 112, alignment: .leading)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(accent.opacity(0.22), lineWidth: 1)
        )
    }
}

/// 宠物「关注指标」管理弹窗：支持按历史报告勾选、常用指标一键添加及自定义录入
struct TrackedIndicatorsManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var feedingStore: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    let petID: UUID

    @State private var queryText: String = ""

    private static let commonPresets: [String] = [
        "TT4", "cCRP", "fSAA", "CREA", "BUN", "SDMA",
        "ALT", "AST", "ALP", "TBIL", "ALB", "TP",
        "GLU", "WBC", "HCT", "PLT#", "C/B", "UPC"
    ]

    private var pet: PetProfile? {
        feedingStore.pets.first(where: { $0.id == petID })
    }

    private var trackedSnapshots: [PetMedicalStore.TrackedIndicatorSnapshot] {
        guard let pet else { return [] }
        return medicalStore.trackedIndicatorSnapshots(for: pet)
    }

    private var availableOptions: [PetMedicalStore.IndicatorCatalogOption] {
        let all = medicalStore.availableIndicatorOptions(for: petID)
        let q = queryText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.displayTitle.lowercased().contains(q)
                || $0.canonicalKey.lowercased().contains(q)
                || $0.shortCode.lowercased().contains(q)
                || $0.specimenLabel.lowercased().contains(q)
        }
    }

    private var filteredPresets: [(key: String, shortCode: String, title: String)] {
        let q = queryText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let mapped = Self.commonPresets.map { key -> (key: String, shortCode: String, title: String) in
            let info = PetMedicalStore.trackedDisplayTitle(forKey: key)
            return (key: key, shortCode: info.shortCode, title: info.title)
        }
        guard !q.isEmpty else { return mapped }
        return mapped.filter {
            $0.key.lowercased().contains(q)
                || $0.shortCode.lowercased().contains(q)
                || $0.title.lowercased().contains(q)
        }
    }

    private var normalizedCustomCandidate: String {
        PetFeedingStore.normalizedTrackedIndicatorKey(queryText)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜索或输入指标代号/中文名，如 TT4 / 肌酐", text: $queryText)
                        if !queryText.isEmpty {
                            Button {
                                queryText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !normalizedCustomCandidate.isEmpty {
                        let candidateInfo = PetMedicalStore.trackedDisplayTitle(forKey: normalizedCustomCandidate)
                        let alreadyTracked = feedingStore.isTrackingIndicator(normalizedCustomCandidate, for: petID)
                        Button {
                            feedingStore.addTrackedIndicator(normalizedCustomCandidate, for: petID)
                            queryText = ""
                        } label: {
                            Label(
                                alreadyTracked
                                    ? "「\(candidateInfo.title)」已在关注列表中"
                                    : "添加关注「\(candidateInfo.title)」",
                                systemImage: alreadyTracked ? "checkmark.circle.fill" : "plus.circle.fill"
                            )
                            .foregroundStyle(alreadyTracked ? Color.secondary : Color(hex: "#2563EB"))
                        }
                        .disabled(alreadyTracked)
                    }
                } header: {
                    Text("搜索或手动添加")
                } footer: {
                    Text("支持直接输入缩写（如 TT4、CREA、AST/ALT）或中文名（如 谷丙转氨酶、总胆汁酸），即使暂无报告也可预先关注。")
                }

                Section("已关注指标（\(trackedSnapshots.count)）") {
                    if trackedSnapshots.isEmpty {
                        Text("暂未关注任何指标，可在下方一键添加")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(trackedSnapshots) { snapshot in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(snapshot.displayTitle)
                                            .font(.subheadline.weight(.medium))
                                        if let spec = snapshot.specimenLabel, !spec.isEmpty {
                                            Text(spec)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color(hex: "#0EA5E9"))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color(hex: "#0EA5E9").opacity(0.12), in: Capsule())
                                        }
                                    }
                                    if let val = snapshot.latestValueText {
                                        let unitPart = snapshot.unit.isEmpty ? "" : " \(snapshot.unit)"
                                        let datePart = snapshot.latestDate.map { " · \(PetMedicalStore.formatShortDate($0))" } ?? ""
                                        let valColor: Color = (snapshot.flag?.isAbnormal == true ? snapshot.flag?.color : nil) ?? .secondary
                                        Text("最新：\(val)\(unitPart)\(datePart)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(valColor)
                                    } else {
                                        Text("尚无化验数据，后续扫入报告后自动同步")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    feedingStore.removeTrackedIndicator(
                                        snapshot.canonicalKey,
                                        specimenLabel: snapshot.specimenLabel,
                                        for: petID
                                    )
                                } label: {
                                    Image(systemName: "star.fill")
                                        .foregroundStyle(Color(hex: "#F59E0B"))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                let snap = trackedSnapshots[idx]
                                feedingStore.removeTrackedIndicator(
                                    snap.canonicalKey,
                                    specimenLabel: snap.specimenLabel,
                                    for: petID
                                )
                            }
                        }
                    }
                }

                if !availableOptions.isEmpty {
                    Section("本宠历史报告指标（按标本区分，共 \(availableOptions.count)）") {
                        ForEach(availableOptions) { option in
                            let tracked = feedingStore.isTrackingIndicator(
                                option.canonicalKey,
                                specimenLabel: option.specimenLabel,
                                for: petID
                            )
                            Button {
                                feedingStore.toggleTrackedIndicator(
                                    option.canonicalKey,
                                    specimenLabel: option.specimenLabel,
                                    for: petID
                                )
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(option.displayTitle)
                                                .font(.subheadline)
                                                .foregroundStyle(.primary)
                                            Text(option.specimenLabel)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color(hex: "#0EA5E9"))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color(hex: "#0EA5E9").opacity(0.12), in: Capsule())
                                        }
                                        HStack(spacing: 6) {
                                            if let val = option.latestValueText {
                                                Text(option.unit.isEmpty ? val : "\(val) \(option.unit)")
                                                    .foregroundStyle(option.flag?.isAbnormal == true ? option.flag!.color : .secondary)
                                            }
                                            Text("· \(option.recordCount) 次记录")
                                                .foregroundStyle(.secondary)
                                        }
                                        .font(.caption.monospacedDigit())
                                    }
                                    Spacer()
                                    Image(systemName: tracked ? "star.fill" : "star")
                                        .foregroundStyle(tracked ? Color(hex: "#F59E0B") : Color.secondary.opacity(0.55))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("常见重点关注推荐") {
                    ForEach(filteredPresets, id: \.key) { preset in
                        let tracked = feedingStore.isTrackingIndicator(preset.key, for: petID)
                        Button {
                            feedingStore.toggleTrackedIndicator(preset.key, for: petID)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                    Text(preset.shortCode)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: tracked ? "star.fill" : "star")
                                    .foregroundStyle(tracked ? Color(hex: "#F59E0B") : Color.secondary.opacity(0.55))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle("\(pet?.name ?? "宠物") · 关注指标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}
