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

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    var body: some View {
        NavigationStack {
            Group {
                if feedingStore.pets.isEmpty {
                    emptyPetsView
                } else if let pet = feedingStore.activePet {
                    medicalScrollView(for: pet)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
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
        VStack(spacing: 0) {
            medicalHeader(for: nil)
                .padding(.horizontal, 16)
                .padding(.top, 8)

            ContentUnavailableView {
                Label("还没有添加宠物", systemImage: "cross.case.fill")
            } description: {
                Text("可直接拍照或导入 PDF 检测报告自动建档，也可以先手动添加宠物档案")
            } actions: {
                Button("扫报告自动建档") {
                    scannerTarget = ReportScannerTarget(autoStart: nil)
                }
                .buttonStyle(AppPrimaryPillButtonStyle(tint: Self.cobaltBlue))

                Button("添加第一只宠物") {
                    directPetEditorTarget = .create
                }
                .buttonStyle(AppSecondaryPillButtonStyle(tint: Self.cobaltBlue))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.pageBackground)
    }

    // MARK: - Unified Compact Header

    private var medicalHeaderStatus: (text: String?, color: Color, showDot: Bool) {
        guard let pet = feedingStore.activePet else {
            return (nil, AppTheme.neutralData, false)
        }
        let visitCount = medicalStore.visits(for: pet.id).count
        let reportCount = medicalStore.reports(for: pet.id).count
        if visitCount == 0 && reportCount == 0 {
            return ("暂无记录", AppTheme.neutralData, true)
        }
        return ("\(visitCount) 诊 · \(reportCount) 单", AppTheme.medical, false)
    }

    /// 全站统一紧凑玻璃页头：左侧标题 + 就诊/报告计数胶囊，右侧扫报告、新增菜单与设置
    private func medicalHeader(for pet: PetProfile?) -> some View {
        let info = medicalHeaderStatus
        let petID = pet?.id ?? feedingStore.activePet?.id
        return AppPageHeader(
            title: "宠物病史",
            statusText: info.text,
            statusColor: info.color,
            showStatusDot: info.showDot
        ) {
            Button {
                scannerTarget = ReportScannerTarget(petID: petID, autoStart: .documentCamera)
            } label: {
                AppHeaderIcon(systemName: "doc.viewfinder")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("扫报告")

            if let petID {
                AppHeaderToolDivider()

                Menu {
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
                } label: {
                    AppHeaderIcon(systemName: "plus")
                }
                .accessibilityLabel("新增")
            }
        }
    }

    // MARK: - Main Content

    private func medicalScrollView(for pet: PetProfile) -> some View {
        let visits = filteredVisits(for: pet.id)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                medicalHeader(for: pet)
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
            .appTabBarBottomInset()
        }
        .background(AppTheme.pageBackground)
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
                                .appFont(.caption.weight(.semibold))
                            if reportCount > 0 || visitCount > 0 {
                                Text("\(visitCount)诊·\(reportCount)单")
                                    .appFont(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? Self.cobaltBlue.opacity(0.16) : AppTheme.cardBackground,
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
                        .appFont(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.cardBackground, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Color(uiColor: .separator).opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Health Hero Card

    /// 健康摘要卡按「状态与风险 → 核心指标 → 操作入口」三层排布：
    /// 1) 基础档案 + 过敏/慢性病风险标签 + 此刻最需要处理的用药与到期提醒；
    /// 2) 我的关注指标（横向卡片）与近期异常关注指标分开呈现；
    /// 3) 扫描/导入报告为唯一主按钮，其余录入与导出收拢为次按钮和菜单。
    private func healthHeroCard(for pet: PetProfile) -> some View {
        let trackedSnapshots = medicalStore.trackedIndicatorSnapshots(for: pet)
        let abnormalHighlights = medicalStore.recentHighlightedIndicators(for: pet, limit: 6)
        let activeMeds = medicalStore.activeMedications(for: pet.id)
        let upcomingReminders = medicalStore.upcomingRemindersSummary(for: pet.id)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                heroIdentityRow(pet: pet)
                riskTagsRow(pet: pet)
                attentionBlock(activeMeds: activeMeds, reminders: upcomingReminders)
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 10) {
                trackedIndicatorsSection(pet: pet, snapshots: trackedSnapshots)
                if !abnormalHighlights.isEmpty {
                    abnormalIndicatorsBlock(abnormalHighlights)
                }
            }

            Divider().opacity(0.5)

            heroActionsRow(pet: pet)
        }
        .appCard(heroWash: AppTheme.medical)
    }

    private func heroIdentityRow(pet: PetProfile) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("\(pet.species.emoji) \(pet.name)")
                        .appFont(.headline)
                    Text(petProfileMetaText(pet))
                        .appFont(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !pet.breed.isEmpty {
                    Text(pet.breed)
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            Button("健康标签") {
                editingHealthTagsPetID = pet.id
            }
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: Self.cobaltBlue))

            Button("档案") {
                directPetEditorTarget = .edit(pet)
            }
            .buttonStyle(AppTintedCapsuleButtonStyle(tint: Color(uiColor: .secondaryLabel)))
        }
    }

    @ViewBuilder
    private func riskTagsRow(pet: PetProfile) -> some View {
        if pet.allergies.isEmpty && pet.chronicConditions.isEmpty {
            Button {
                editingHealthTagsPetID = pet.id
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus.circle")
                        .appFont(.caption2)
                    Text("未记录过敏史 / 慢性病，点此补充")
                        .appFont(.caption2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(AppTheme.innerFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(pet.allergies, id: \.self) { allergy in
                        riskTagCapsule(text: "过敏：\(allergy)", icon: "exclamationmark.triangle.fill", color: Self.coralRed)
                    }
                    ForEach(pet.chronicConditions, id: \.self) { condition in
                        riskTagCapsule(text: condition, icon: "heart.text.square.fill", color: Self.amberOrange)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func riskTagCapsule(text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .appFont(.system(size: 9, weight: .bold))
            Text(text)
                .appFont(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(AppTheme.soft(color, opacity: 0.12), in: Capsule())
    }

    /// 顶层提醒块：正在用药 + 即将到期的疫苗/驱虫/复诊（7 天内用琥珀标出「临近」）
    @ViewBuilder
    private func attentionBlock(
        activeMeds: [MedicationEntry],
        reminders: [(visitID: UUID, title: String, date: Date, linkedReminderID: String?)]
    ) -> some View {
        if !activeMeds.isEmpty || !reminders.isEmpty {
            let soonCount = reminders.filter { reminderDaysUntil($0.date) <= 7 }.count

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "bell.badge.fill")
                        .appFont(.caption2)
                        .foregroundStyle(soonCount > 0 ? Self.amberOrange : .secondary)
                    Text("此刻需要关注")
                        .appFont(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if soonCount > 0 {
                        AppBadge(text: "\(soonCount) 项临近", color: Self.amberOrange)
                    }
                }

                if !activeMeds.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "pills.fill")
                            .appFont(.caption)
                            .foregroundStyle(AppTheme.medical)
                            .frame(width: 26, height: 26)
                            .background(
                                AppTheme.soft(AppTheme.medical, opacity: 0.12),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在用药 · \(activeMeds.count) 种")
                                .appFont(.caption.weight(.semibold))
                            Text(activeMeds.map(\.displayNameWithBrand).joined(separator: "、"))
                                .appFont(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        AppBadge(text: "用药中", color: AppTheme.medical)
                    }
                }

                if !reminders.isEmpty {
                    if !activeMeds.isEmpty {
                        Divider().opacity(0.5)
                    }
                    ForEach(Array(reminders.prefix(3).enumerated()), id: \.offset) { _, item in
                        reminderSummaryRow(item)
                    }
                }
            }
            .appInnerCard(padding: 12, fill: AppTheme.innerFill)
        }
    }

    private func reminderSummaryRow(
        _ item: (visitID: UUID, title: String, date: Date, linkedReminderID: String?)
    ) -> some View {
        let days = reminderDaysUntil(item.date)
        let isSoon = days <= 7
        let hasReminder = item.linkedReminderID != nil
        let tint: Color = hasReminder ? Self.mintGreen : (isSoon ? Self.amberOrange : AppTheme.medical)

        return HStack(spacing: 8) {
            Image(systemName: hasReminder ? "checkmark.circle.fill" : (isSoon ? "bell.badge.fill" : "calendar.badge.clock"))
                .appFont(.caption)
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(
                    AppTheme.soft(tint, opacity: 0.12),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .appFont(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("\(PetMedicalStore.formatShortDate(item.date)) · \(reminderRelativeDayText(days))")
                    .appFont(.caption2.monospacedDigit())
                    .foregroundStyle(isSoon ? Self.amberOrange : .secondary)
            }
            Spacer(minLength: 4)
            if hasReminder {
                Text("已同步提醒")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Self.mintGreen)
            } else if isSoon {
                AppBadge(text: "待写入提醒", color: Self.amberOrange)
            }
        }
    }

    private func reminderDaysUntil(_ date: Date) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
    }

    private func reminderRelativeDayText(_ days: Int) -> String {
        switch days {
        case ..<0: return "已过 \(-days) 天"
        case 0: return "今天"
        case 1: return "明天"
        default: return "还有 \(days) 天"
        }
    }

    private func trackedIndicatorsSection(
        pet: PetProfile,
        snapshots: [PetMedicalStore.TrackedIndicatorSnapshot]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .appFont(.caption2)
                    .foregroundStyle(Self.amberOrange)
                Text("我的关注指标")
                    .appFont(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                if !snapshots.isEmpty {
                    Text("\(snapshots.count)")
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    managingTrackedIndicatorsPetID = pet.id
                } label: {
                    Text(snapshots.isEmpty ? "＋ 添加关注" : "管理")
                }
                .buttonStyle(AppTintedCapsuleButtonStyle(tint: Self.cobaltBlue))
            }

            if snapshots.isEmpty {
                Button {
                    managingTrackedIndicatorsPetID = pet.id
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .appFont(.caption)
                            .foregroundStyle(Self.cobaltBlue)
                        Text("添加本宠常驻关注指标（如 TT4、CREA、ALT 等）")
                            .appFont(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(
                        AppTheme.innerFill,
                        in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(snapshots) { snapshot in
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
                    .padding(.vertical, 1)
                }
            }
        }
    }

    private func abnormalIndicatorsBlock(
        _ entries: [(report: MedicalReport, item: LabIndicatorItem)]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .appFont(.system(size: 9, weight: .bold))
                    .foregroundStyle(Self.coralRed)
                Text("近期异常关注指标")
                    .appFont(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(entries.count) 项")
                    .appFont(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(entries, id: \.item.id) { entry in
                        NavigationLink {
                            MedicalReportDetailView(
                                feedingStore: feedingStore,
                                medicalStore: medicalStore,
                                reportID: entry.report.id
                            )
                        } label: {
                            abnormalIndicatorChip(entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .padding(10)
        .background(
            AppTheme.soft(Self.coralRed, opacity: 0.06),
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }

    private func abnormalIndicatorChip(
        _ entry: (report: MedicalReport, item: LabIndicatorItem)
    ) -> some View {
        let spec = PetMedicalStore.normalizedSpecimen(for: entry.report)
        let color = entry.item.flag.color
        return HStack(spacing: 4) {
            Text(entry.item.shortKey)
                .appFont(.caption2.weight(.bold))
            if spec.key != "unspecified" {
                Text(spec.label)
                    .appFont(.system(size: 9, weight: .medium))
                    .opacity(0.75)
            }
            Text(entry.item.valueText)
                .appFont(.caption2.weight(.semibold).monospacedDigit())
            Text(entry.item.flag == .low ? "↓" : "↑")
                .appFont(.caption2.weight(.bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(AppTheme.cardBackground, in: Capsule())
        .overlay(
            Capsule().strokeBorder(AppTheme.soft(color, opacity: 0.28), lineWidth: 1)
        )
    }

    /// 高频动作：扫报告/导入为唯一主按钮；记病历/驱虫、指标趋势为次按钮；PDF 导出等收进 ⋯ 菜单
    private func heroActionsRow(pet: PetProfile) -> some View {
        VStack(spacing: 8) {
            Button {
                scannerTarget = ReportScannerTarget(petID: pet.id, autoStart: nil)
            } label: {
                Label("扫描 / 导入报告", systemImage: "doc.viewfinder")
            }
            .buttonStyle(MedicalPrimaryPillButtonStyle(tint: Self.cobaltBlue))

            HStack(spacing: 8) {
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
                    MedicalActionPillLabel(title: "记病历 / 驱虫", systemImage: "square.and.pencil", trailingChevron: true)
                }

                Button {
                    trendDashboardPetID = pet.id
                } label: {
                    MedicalActionPillLabel(title: "指标趋势", systemImage: "chart.line.uptrend.xyaxis")
                }
                .buttonStyle(.plain)

                Menu {
                    Button {
                        pdfExportPetID = pet.id
                    } label: {
                        Label("生成 PDF 病历摘要", systemImage: "doc.text.fill")
                    }
                    Button {
                        editingHealthTagsPetID = pet.id
                    } label: {
                        Label("编辑健康标签", systemImage: "tag.fill")
                    }
                    Button {
                        directPetEditorTarget = .edit(pet)
                    } label: {
                        Label("编辑宠物档案", systemImage: "pawprint.fill")
                    }
                } label: {
                    MedicalIconPillLabel(systemImage: "ellipsis")
                }
                .accessibilityLabel("更多操作")
            }
        }
    }

    // MARK: - Search & Filter

    private var searchAndFilterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            AppSearchBar(text: $searchText, placeholder: "搜索医院、诊断、指标(如 cCRP)、药物…")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MedicalTimelineFilter.allCases) { option in
                        let isSelected = filter == option
                        Button {
                            filter = option
                        } label: {
                            Text(option.label)
                                .appFont(.caption.weight(.semibold))
                                .foregroundStyle(isSelected ? Self.cobaltBlue : .primary)
                                .padding(.horizontal, 13)
                                .frame(height: medicalSearchControlHeight)
                                .background(
                                    isSelected ? Self.cobaltBlue.opacity(0.16) : AppTheme.cardBackground,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        isSelected ? Self.cobaltBlue : Color(uiColor: .separator).opacity(0.28),
                                        lineWidth: isSelected ? 1.2 : 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    // MARK: - Timeline Cards

    private func visitCard(_ visit: MedicalVisit, pet: PetProfile) -> some View {
        let attachedReports = medicalStore.reports(forVisit: visit.id)
        let cleanDoctor = PetMedicalStore.sanitizedDoctorName(visit.doctorName)

        return VStack(alignment: .leading, spacing: 10) {
            // 头部：类型徽标 + 日期 / 标题 / 医院·医生 + 轻量操作
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Label(visit.eventType.label, systemImage: visit.eventType.systemImage)
                            .appFont(.caption2.weight(.semibold))
                            .foregroundStyle(visit.eventType.color)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppTheme.soft(visit.eventType.color), in: Capsule())

                        Text(PetMedicalStore.formatDate(visit.visitDate))
                            .appFont(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text(visit.title)
                        .appFont(.headline)
                        .fixedSize(horizontal: false, vertical: true)

                    if !visit.hospitalName.isEmpty || !cleanDoctor.isEmpty {
                        Label(
                            [visit.hospitalName, cleanDoctor.isEmpty ? "" : "医生：\(cleanDoctor)"]
                                .filter { !$0.isEmpty }
                                .joined(separator: " · "),
                            systemImage: "building.2"
                        )
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button {
                        scannerTarget = ReportScannerTarget(petID: pet.id, visitID: visit.id, autoStart: nil)
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .appFont(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(AppTheme.innerFill, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("为该次记录添加报告")

                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(petID: pet.id, editingVisit: visit)
                    } label: {
                        Image(systemName: "pencil")
                            .appFont(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(AppTheme.innerFill, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("编辑该次记录")
                }
            }

            // 摘要：症状 / 诊断 / 处置（长内容留给编辑页与详情）
            if !visit.symptoms.isEmpty || !visit.diagnosis.isEmpty || !visit.treatmentPlan.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if !visit.symptoms.isEmpty {
                        detailSnippet(label: "症状", text: visit.symptoms)
                    }
                    if !visit.diagnosis.isEmpty {
                        detailSnippet(label: "诊断", text: visit.diagnosis)
                    }
                    if !visit.treatmentPlan.isEmpty {
                        detailSnippet(label: "处置", text: visit.treatmentPlan)
                    }
                }
            }

            // 用药块（柔和紫语义）
            if !visit.medications.isEmpty {
                medicationBlock(visit.medications)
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
                        .appFont(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(AppTheme.innerFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            // 归并在此就诊下的所有检测报告（如 血常规 + cCRP + 腹超）
            if !attachedReports.isEmpty {
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("关联检测报告")
                            .appFont(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        AppBadge(text: "\(attachedReports.count) 份", color: AppTheme.deviceBadge)
                    }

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
        .appCard()
    }

    private func medicationBlock(_ medications: [MedicationEntry]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(medications.enumerated()), id: \.element.id) { idx, med in
                if idx > 0 {
                    Divider().opacity(0.45)
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "pills.fill")
                        .appFont(.caption2)
                        .foregroundStyle(AppTheme.medical)
                        .frame(width: 24, height: 24)
                        .background(
                            AppTheme.soft(AppTheme.medical, opacity: 0.14),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(med.displayNameWithBrand)
                            .appFont(.caption.weight(.semibold))
                            .lineLimit(1)
                        if !med.summaryLine.isEmpty {
                            Text(med.summaryLine)
                                .appFont(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    if med.isOngoing {
                        AppBadge(text: "用药中", color: AppTheme.medical)
                    } else {
                        AppBadge(text: "已停药", color: AppTheme.deviceBadge)
                    }
                }
            }
        }
        .appInnerCard(padding: 10, fill: AppTheme.soft(AppTheme.medical, opacity: 0.08))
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
                .appFont(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            if existingPairs.isEmpty {
                let captionsSummary = attachments.map(\.caption).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                VStack(alignment: .leading, spacing: 2) {
                    Text("已记录 \(attachments.count) 张症状图片（原图未在当前设备）")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    if !captionsSummary.isEmpty {
                        Text("图片备注：\(captionsSummary.joined(separator: "；"))")
                            .appFont(.caption2)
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
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .strokeBorder(Color(uiColor: .separator).opacity(0.25), lineWidth: 0.5)
                                        )

                                    if !cleanCaption.isEmpty {
                                        Text(cleanCaption)
                                            .appFont(.caption2)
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
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .appFont(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 34)
                .padding(.vertical, 3)
                .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            Text(text)
                .appFont(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// 疫苗/驱虫与复诊提示条的统一容器：14pt 内嵌圆角 + 左侧语义图标块 + 右侧动作/状态对齐
    private func visitInfoStrip<Content: View, Trailing: View>(
        tint: Color,
        icon: String,
        @ViewBuilder content: () -> Content,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon)
                .appFont(.caption)
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(
                    AppTheme.soft(tint, opacity: 0.16),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
            content()
            Spacer(minLength: 4)
            trailing()
        }
        .appInnerCard(padding: 10, fill: AppTheme.soft(tint, opacity: 0.09))
    }

    private func preventiveBanner(_ prev: PreventiveDetail, visit: MedicalVisit, pet: PetProfile) -> some View {
        visitInfoStrip(tint: Self.mintGreen, icon: "syringe.fill") {
            VStack(alignment: .leading, spacing: 2) {
                Text(prev.displayHeadline)
                    .appFont(.caption.weight(.semibold))
                    .lineLimit(2)
                if !prev.detailMetaSummary.isEmpty {
                    Text(prev.detailMetaSummary)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let next = prev.nextDueDate {
                    Text("下次计划：\(PetMedicalStore.formatDate(next))")
                        .appFont(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        } trailing: {
            if prev.nextDueDate != nil {
                if let listName = prev.linkedReminderListName {
                    Label("已提醒·\(listName)", systemImage: "checkmark.circle.fill")
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(Self.mintGreen)
                        .lineLimit(1)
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
                            dueDate: prev.nextDueDate ?? visit.visitDate
                        )
                    }
                    .buttonStyle(AppTintedCapsuleButtonStyle(tint: Self.mintGreen))
                }
            }
        }
    }

    private func followUpBanner(_ followUpDate: Date, visit: MedicalVisit, pet: PetProfile) -> some View {
        visitInfoStrip(tint: Self.amberOrange, icon: "calendar.badge.clock") {
            VStack(alignment: .leading, spacing: 2) {
                Text("复诊预约：\(PetMedicalStore.formatDate(followUpDate))")
                    .appFont(.caption.weight(.semibold).monospacedDigit())
                if !visit.followUpNote.isEmpty {
                    Text(visit.followUpNote)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        } trailing: {
            if let listName = visit.followUpReminderListName {
                Label("已提醒·\(listName)", systemImage: "checkmark.circle.fill")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(Self.mintGreen)
                    .lineLimit(1)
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
                .buttonStyle(AppTintedCapsuleButtonStyle(tint: Self.amberOrange))
            }
        }
    }

    /// 关联报告行：左侧类别图标，中间标题 + 摘要，右侧突出「正常 / 异常」状态徽标，点进详情看参考范围条
    private func reportRowCard(_ report: MedicalReport) -> some View {
        let isAbnormal = report.hasAnyAbnormality
        let statusColor = isAbnormal ? Self.coralRed : Self.mintGreen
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
        let previewText = previewTags.isEmpty ? report.summaryBadgeText : previewTags.joined(separator: " · ")

        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: report.category.systemImage)
                .appFont(.footnote.weight(.semibold))
                .foregroundStyle(report.category.color)
                .frame(width: 32, height: 32)
                .background(
                    AppTheme.soft(report.category.color),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(report.title)
                    .appFont(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(previewText)
                    .appFont(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            AppBadge(text: isAbnormal ? "异常" : "正常", color: statusColor)

            Image(systemName: "chevron.right")
                .appFont(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(
            isAbnormal ? AppTheme.soft(statusColor, opacity: 0.06) : AppTheme.innerFill,
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .strokeBorder(isAbnormal ? AppTheme.soft(statusColor, opacity: 0.22) : Color.clear, lineWidth: 1)
        )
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

        let iconTint: Color = {
            if !searchText.isEmpty { return AppTheme.deviceBadge }
            switch filter {
            case .care: return AppTheme.medical
            case .abnormal: return Self.mintGreen
            default: return Self.cobaltBlue
            }
        }()

        return VStack(spacing: 12) {
            Image(systemName: iconName)
                .appFont(.title2.weight(.semibold))
                .foregroundStyle(iconTint)
                .frame(width: 60, height: 60)
                .background(AppTheme.soft(iconTint, opacity: 0.12), in: Circle())

            VStack(spacing: 5) {
                Text(titleText)
                    .appFont(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(descText)
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if searchText.isEmpty {
                emptyRecordsActions(for: pet)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.vertical, 24)
        .background(
            AppTheme.cardBackground,
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
    }

    @ViewBuilder
    private func emptyRecordsActions(for pet: PetProfile) -> some View {
        switch filter {
        case .care:
            VStack(spacing: 8) {
                Button {
                    visitEditorTarget = MedicalVisitEditorTarget(
                        petID: pet.id,
                        defaultEventType: .medication,
                        autoScanBox: .camera
                    )
                } label: {
                    Label("拍照扫药盒", systemImage: "camera.fill")
                }
                .buttonStyle(MedicalPrimaryPillButtonStyle(tint: Self.cobaltBlue, expand: false, height: 40))

                Menu {
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(
                            petID: pet.id,
                            defaultEventType: .vaccineDeworm,
                            autoScanBox: .camera
                        )
                    } label: {
                        Label("扫驱虫 / 疫苗盒", systemImage: "viewfinder")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(
                            petID: pet.id,
                            defaultEventType: .medication
                        )
                    } label: {
                        Label("手动记用药", systemImage: "pills")
                    }
                    Button {
                        visitEditorTarget = MedicalVisitEditorTarget(
                            petID: pet.id,
                            defaultEventType: .vaccineDeworm
                        )
                    } label: {
                        Label("手动记疫苗 / 驱虫", systemImage: "syringe")
                    }
                } label: {
                    MedicalActionPillLabel(title: "其他录入方式", systemImage: "ellipsis.circle", trailingChevron: true)
                        .frame(width: 176)
                }
            }
        case .abnormal:
            EmptyView()
        case .all, .lab, .imaging:
            Button {
                scannerTarget = ReportScannerTarget(petID: pet.id, autoStart: nil)
            } label: {
                Label(filter == .imaging ? "立即扫描影像报告" : "立即扫描检测报告", systemImage: "doc.viewfinder")
            }
            .buttonStyle(MedicalPrimaryPillButtonStyle(tint: Self.cobaltBlue, expand: false, height: 40))
        }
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
        let isAbnormal = snapshot.flag?.isAbnormal == true

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(snapshot.shortCode)
                    .appFont(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let spec = snapshot.specimenLabel, !spec.isEmpty {
                    Text(spec)
                        .appFont(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color(hex: "#0EA5E9"))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color(hex: "#0EA5E9").opacity(0.12), in: Capsule())
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let flag = snapshot.flag {
                    Text(flag.shortBadge)
                        .appFont(.caption2.weight(.semibold))
                        .foregroundStyle(flag.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.soft(flag.color, opacity: 0.14), in: Capsule())
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(valText)
                    .appFont(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(hasValue ? (isAbnormal ? accent : .primary) : .secondary)
                    .lineLimit(1)
                if hasValue && !snapshot.unit.isEmpty {
                    Text(snapshot.unit)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let series = snapshot.series, series.points.count >= 2 {
                MedicalSparkline(values: series.points.map(\.value), tint: accent)
                    .frame(width: 84, height: 22)
            }

            HStack(spacing: 4) {
                if let date = snapshot.latestDate {
                    Text(PetMedicalStore.formatShortDate(date))
                } else {
                    Text("尚无报告")
                }
                if let delta = snapshot.deltaText {
                    Text("· \(delta)")
                        .foregroundStyle(isAbnormal ? accent : Self.cobaltBlue)
                        .lineLimit(1)
                }
            }
            .appFont(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minWidth: 128, alignment: .leading)
        .background(
            isAbnormal ? AppTheme.soft(accent, opacity: 0.08) : AppTheme.innerFill,
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .strokeBorder(AppTheme.soft(accent, opacity: isAbnormal ? 0.30 : 0.16), lineWidth: 1)
        )
    }
}

/// 搜索框与筛选胶囊共用的高度
private let medicalSearchControlHeight: CGFloat = 36

/// 摘要卡主操作：通栏胶囊填充按钮
private struct MedicalPrimaryPillButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    var expand: Bool = true
    var height: CGFloat = 46

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, expand ? 0 : 18)
            .frame(maxWidth: expand ? CGFloat.infinity : nil)
            .frame(height: height)
            .background(tint.opacity(configuration.isPressed ? 0.82 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 摘要卡次操作胶囊：中性浅灰底；仅作视觉呈现，点击由外层 Button / Menu 处理
private struct MedicalActionPillLabel: View {
    let title: String
    let systemImage: String
    var trailingChevron: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .appFont(.caption)
            Text(title)
                .appFont(.caption.weight(.semibold))
                .lineLimit(1)
            if trailingChevron {
                Image(systemName: "chevron.down")
                    .appFont(.system(size: 8, weight: .bold))
                    .opacity(0.55)
            }
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
        .frame(height: medicalSearchControlHeight)
        .background(Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Capsule())
        .contentShape(Capsule())
    }
}

/// 摘要卡 ⋯ 菜单的紧凑图标胶囊
private struct MedicalIconPillLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .appFont(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(width: 48, height: medicalSearchControlHeight)
            .background(Color(uiColor: .tertiarySystemFill).opacity(0.75), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 关注指标卡片里的迷你趋势线：折线 + 末点圆点
private struct MedicalSparkline: View {
    let values: [Double]
    var tint: Color = AppTheme.brand

    var body: some View {
        GeometryReader { geo in
            let pts = normalizedPoints(in: geo.size)
            ZStack {
                if pts.count >= 2 {
                    Path { path in
                        path.move(to: pts[0])
                        for p in pts.dropFirst() {
                            path.addLine(to: p)
                        }
                    }
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
                if let last = pts.last {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .position(last)
                }
            }
        }
    }

    private func normalizedPoints(in size: CGSize) -> [CGPoint] {
        guard !values.isEmpty else { return [] }
        if values.count == 1 {
            return [CGPoint(x: size.width / 2, y: size.height / 2)]
        }
        guard let minV = values.min(), let maxV = values.max() else { return [] }
        let span = max(maxV - minV, 1e-6)
        let inset: CGFloat = 3
        let w = max(size.width - inset * 2, 1)
        let h = max(size.height - inset * 2, 1)
        return values.enumerated().map { idx, value in
            let x = inset + w * CGFloat(idx) / CGFloat(values.count - 1)
            let y = inset + h * CGFloat(1 - (value - minV) / span)
            return CGPoint(x: x, y: y)
        }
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
                            .foregroundStyle(alreadyTracked ? Color.secondary : AppTheme.brand)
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
                            .appFont(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(trackedSnapshots) { snapshot in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(snapshot.displayTitle)
                                            .appFont(.subheadline.weight(.medium))
                                        if let spec = snapshot.specimenLabel, !spec.isEmpty {
                                            Text(spec)
                                                .appFont(.caption2.weight(.semibold))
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
                                            .appFont(.caption.monospacedDigit())
                                            .foregroundStyle(valColor)
                                    } else {
                                        Text("尚无化验数据，后续扫入报告后自动同步")
                                            .appFont(.caption)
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
                                        .foregroundStyle(AppTheme.warning)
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
                                                .appFont(.subheadline)
                                                .foregroundStyle(.primary)
                                            Text(option.specimenLabel)
                                                .appFont(.caption2.weight(.semibold))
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
                                        .appFont(.caption.monospacedDigit())
                                    }
                                    Spacer()
                                    Image(systemName: tracked ? "star.fill" : "star")
                                        .foregroundStyle(tracked ? AppTheme.warning : Color.secondary.opacity(0.55))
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
                                        .appFont(.subheadline)
                                        .foregroundStyle(.primary)
                                    Text(preset.shortCode)
                                        .appFont(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: tracked ? "star.fill" : "star")
                                    .foregroundStyle(tracked ? AppTheme.warning : Color.secondary.opacity(0.55))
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
