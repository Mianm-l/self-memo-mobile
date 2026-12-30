import SwiftUI
import Charts
import UIKit
import PhotosUI

/// 遛狗页签（方案 §11.1）：轻量页头（标识 + 当前状态 + 统计/更多）→ 狗狗切换条 → 日期切换条 →
/// 动态状态区（按优先级：手机定位进行中 → 未正常结束恢复 → 手表候选确认 → 自动导入提示 → 定位权限引导）
/// → 日常浏览区（提示卡 → 能量结余 → 当日记录 → 动作行）。
/// 动态状态按需浮现、主次分明；提示与能量结余只在选中今天时显示。
struct WalkHomeView: View {
    @ObservedObject var store: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var tracking: WalkTrackingManager
    @ObservedObject var importer: HealthWorkoutImporter

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    @State private var showingDatePicker = false
    @State private var entryTarget: WalkEntryTarget?
    @State private var showingWatchSettings = false
    @State private var detailTarget: DetailTarget?
    @State private var showingRestMarkAlert = false
    @State private var restMarkNote = ""
    @State private var showingShareDialog = false
    @State private var routeCache: [UUID: WalkRoute] = [:]
    @State private var clockNow = Date()
    @State private var livePhotoItem: PhotosPickerItem?
    // 列表行左滑删除：展开的行整页共享一份；删除确认框由 WalkSwipeableRow 挂在删除按钮上
    @State private var swipedRowID: UUID?

    struct DetailTarget: Identifiable, Hashable {
        let id: UUID
    }

    /// 动态状态的显隐签名：只在状态区块进出时触发浮现动画，日期/宠物切换不参与
    private var dynamicStateKey: String {
        var parts: [String] = []
        parts.append("track-\(tracking.state)")
        if tracking.state == .idle, let unfinished = unfinishedSession {
            parts.append("recover-\(unfinished.id.uuidString)")
        }
        parts.append("cand-\(importer.candidates.map(\.id.uuidString).joined(separator: ","))")
        parts.append("notice-\(importer.notice?.startedAts.count ?? 0)")
        parts.append("undo-\(store.deletedWalksPendingUndo?.id.uuidString ?? "none")")
        parts.append("denied-\(tracking.authorizationDenied)")
        return parts.joined(separator: "|")
    }

    private var topReveal: AnyTransition {
        .asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let pet = store.activePet {
                    content(for: pet)
                } else {
                    VStack(spacing: 0) {
                        AppPageHeader(title: "遛狗")
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                        ContentUnavailableView {
                            Label("还没有添加宠物", systemImage: "pawprint.fill")
                        } description: {
                            Text("遛狗记录按狗狗分开存放，先到「进食」页签添加一只")
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .background(AppTheme.pageBackground)
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
            .navigationDestination(item: $detailTarget) { target in
                let pet = store.walkSessions.first { $0.id == target.id }.flatMap { session in
                    store.pets.first { $0.id == session.petID }
                }
                let factors = pet.map { calorieFactors(for: $0) }
                    ?? (coefficient: WalkEnergyBalance.priorWalkCoefficient, coefficientStd: WalkEnergyBalance.priorCStd)
                let weightKg = pet.map { store.weightAnalysis(for: $0).effective.value } ?? 0
                WalkSessionDetailView(
                    store: store,
                    sessionID: target.id,
                    weightKg: weightKg,
                    walkCoefficient: factors.coefficient,
                    walkCoefficientStd: factors.coefficientStd
                )
            }
        }
    }

    private func content(for pet: PetProfile) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.sectionSpacing) {
                pageHeader(for: pet)
                GlobalPetSwitcherStrip(
                    store: store,
                    tint: Self.cobaltBlue,
                    recordingPetID: tracking.state != .idle ? tracking.petID : nil,
                    badgeText: { item in
                        let sessions = store.walkSessions(for: item.id, on: store.selectedDate)
                        if !sessions.isEmpty {
                            let distance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
                            return WalkActivityAnalyzer.distanceText(distance)
                        }
                        if item.species == .cat { return "休息" }
                        return nil
                    },
                    hidesBadgeWhenSelected: true,
                    confirmMessage: { pet in
                        guard tracking.state != .idle, let recordingID = tracking.petID, recordingID != pet.id else { return nil }
                        let name = store.pets.first { $0.id == recordingID }?.name ?? "另一只宠物"
                        return "正在给「\(name)」记录遛狗，切换查看不会停止记录。"
                    }
                )
                dateSwitcherBar

                // 动态状态区：按优先级有序浮现
                if tracking.state != .idle {
                    livePanel
                        .transition(topReveal)
                }
                if tracking.state == .idle, let unfinished = unfinishedSession {
                    recoveryBanner(unfinished)
                        .transition(topReveal)
                }
                if !importer.candidates.isEmpty {
                    candidateCard
                        .transition(topReveal)
                }
                if let notice = importer.notice {
                    importNoticeBanner(notice)
                        .transition(topReveal)
                }
                if let batch = store.deletedWalksPendingUndo {
                    WalkUndoDeleteBanner(
                        count: batch.drafts.count,
                        onUndo: {
                            store.undoWalkDelete()
                            if let pet = store.activePet {
                                loadRoutes(for: pet)
                            }
                        },
                        onDismiss: { store.dismissWalkUndo() }
                    )
                    .transition(topReveal)
                }

                // 日常浏览区
                if store.isTodaySelected {
                    if tracking.authorizationDenied {
                        permissionGuide
                            .transition(topReveal)
                    }
                    insightSection
                    energyCard(for: pet)
                    recommendationCard(for: pet)
                }
                dayRecordsCard(for: pet)
                actionRow(for: pet)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .appTabBarBottomInset()
            .animation(.snappy(duration: 0.28), value: dynamicStateKey)
        }
        .background(AppTheme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(item: $entryTarget) { target in
            WalkEntrySheet(store: store, mode: target.mode)
        }
        .sheet(isPresented: $showingWatchSettings) {
            WatchSettingsSheet(store: store, importer: importer)
        }
        .alert("标记这天没遛", isPresented: $showingRestMarkAlert) {
            TextField("备注（可选），如：下雨", text: $restMarkNote)
            Button("标记") {
                store.saveRestDayMark(petID: pet.id, date: store.selectedDate, note: restMarkNote)
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("复制到哪只狗？", isPresented: $showingShareDialog, titleVisibility: .visible) {
            ForEach(store.pets.filter { $0.id != pet.id }) { other in
                Button("\(other.species.emoji) \(other.name)") {
                    shareDaySessions(from: pet, to: other)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: tracking.manualHandoff) { _, handoff in
            // 全程没有合格定位或没有确认到位移：转入手动补录，时长已经填好
            guard let handoff else { return }
            tracking.manualHandoff = nil
            let minutes = min(240, max(1, Int((handoff.durationSeconds / 60).rounded())))
            entryTarget = WalkEntryTarget(mode: .create(
                petID: handoff.petID,
                date: handoff.startedAt,
                prefillDurationMinutes: minutes,
                notice: handoff.notice
            ))
        }
        .onReceive(WalkHomeClock.timer) { now in
            clockNow = now
        }
        .onAppear {
            importer.refresh()
            loadRoutes(for: pet)
        }
        .onChange(of: store.selectedDate) { _, _ in
            if let pet = store.activePet {
                loadRoutes(for: pet)
            }
        }
        .onChange(of: store.selectedPetID) { _, _ in
            if let pet = store.activePet {
                loadRoutes(for: pet)
            }
        }
        .onChange(of: livePhotoItem) { _, item in
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                let jpeg = data.flatMap { UIImage(data: $0)?.jpegData(compressionQuality: 0.8) }
                await MainActor.run {
                    if let jpeg {
                        _ = tracking.addPhoto(data: jpeg)
                    }
                    livePhotoItem = nil
                }
            }
        }
    }

    // MARK: 页头

    /// 顶部节奏：全站统一紧凑玻璃页头（26pt 粗体 + 状态胶囊 + 统计/更多/设置）
    private func pageHeader(for pet: PetProfile) -> some View {
        let status = statusInfo(for: pet)
        return AppPageHeader(
            title: "遛狗",
            statusText: status.text,
            statusColor: status.color
        ) {
            NavigationLink {
                WalkStatsView(store: store, medicalStore: medicalStore)
            } label: {
                AppHeaderIcon(systemName: "chart.bar")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("遛狗统计")

            AppHeaderToolDivider()

            Menu {
                headerMenu(for: pet)
            } label: {
                AppHeaderIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多操作")
        }
    }

    @ViewBuilder
    private func headerMenu(for pet: PetProfile) -> some View {
        Button {
            showingWatchSettings = true
        } label: {
            Label("设置手表", systemImage: "applewatch")
        }
        if !store.isTodaySelected || store.walkSessions(for: pet.id, on: store.selectedDate).isEmpty {
            if restDayMark == nil {
                Button {
                    restMarkNote = ""
                    showingRestMarkAlert = true
                } label: {
                    Label("标记这天没遛", systemImage: "moon.zzz")
                }
            } else {
                Button(role: .destructive) {
                    if let mark = restDayMark {
                        store.deleteRestDayMark(id: mark.id)
                    }
                } label: {
                    Label("取消「没遛」标记", systemImage: "moon.zzz.fill")
                }
            }
        }
        if !store.walkSessions(for: pet.id, on: store.selectedDate).isEmpty, store.pets.count > 1 {
            Button {
                showingShareDialog = true
            } label: {
                Label("同时遛了另一只狗", systemImage: "square.stack.3d.up")
            }
        }
    }

    /// 页头状态胶囊：一进页面就知道有没有正在进行的活动 / 待确认 / 当天遛没遛
    private func statusInfo(for pet: PetProfile) -> (text: String, color: Color) {
        if tracking.state == .locating { return ("正在等定位", Self.cobaltBlue) }
        if tracking.state == .tracking { return ("正在记录", Self.coralRed) }
        if unfinishedSession != nil { return ("上次没有正常结束", Self.amberOrange) }
        if !importer.candidates.isEmpty { return ("\(importer.candidates.count) 条手表记录待确认", Self.amberOrange) }
        if let notice = importer.notice { return ("已自动导入 \(notice.startedAts.count) 条", Self.mintGreen) }
        let sessions = store.walkSessions(for: pet.id, on: store.selectedDate)
        if !sessions.isEmpty {
            let distance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
            return ("\(store.isTodaySelected ? "今天" : "这天")已遛 \(WalkActivityAnalyzer.distanceText(distance))", Self.mintGreen)
        }
        if restDayMark != nil { return ("这天没遛", AppTheme.neutralData) }
        return (store.isTodaySelected ? "今天还没遛" : "这天没有记录", AppTheme.neutralData)
    }

    // MARK: 切换条（无厚卡行内日期条）

    private var dateSwitcherBar: some View {
        AppInlineDateBar(
            title: PetFeedingStore.displayDateTitle(for: store.selectedDate),
            badge: PetFeedingStore.dateBadgeText(for: store.selectedDate),
            isToday: store.isTodaySelected,
            onPrevious: { store.shiftSelectedDate(by: -1) },
            onNext: { store.shiftSelectedDate(by: 1) },
            onTapDate: { showingDatePicker = true },
            onSelectToday: { store.selectToday() }
        )
        .sheet(isPresented: $showingDatePicker) {
            NavigationStack {
                DatePicker("", selection: Binding(
                    get: { store.selectedDate },
                    set: { store.selectedDate = min($0, Date()) }
                ), in: ...Date(), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding()
                    .navigationTitle("选日期")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("今天") { store.selectToday() }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showingDatePicker = false }
                        }
                    }
            }
            .presentationDetents([.medium])
        }
    }

    // MARK: 自动导入提示

    private func importNoticeBanner(_ notice: HealthWorkoutImporter.ImportNotice) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .appFont(.subheadline)
                .foregroundStyle(Self.mintGreen)
            VStack(alignment: .leading, spacing: 2) {
                Text("已自动导入 \(notice.startedAts.count) 条手表记录 · \(notice.startedAts.map(Self.noticeTime).joined(separator: "、"))")
                    .appFont(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if !notice.mergedSources.isEmpty {
                    Text("已合并同时段的\(notice.mergedSources.map(\.label).joined(separator: "、"))记录")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button("撤销") {
                importer.undoLastImport()
            }
            .buttonStyle(WalkSoftPillButtonStyle(tint: Self.mintGreen, font: .caption2.weight(.semibold), horizontalPadding: 9, verticalPadding: 5))
            Button {
                importer.dismissNotice()
            } label: {
                Image(systemName: "xmark")
                    .appFont(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            AppTheme.soft(Self.mintGreen, opacity: 0.10),
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }

    /// 提示里的时间：今天显示时刻，之前显示月日
    private static func noticeTime(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return WalkFormat.time(date)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日 HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        return formatter.string(from: date)
    }

    // MARK: 候选确认卡

    private var candidateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "applewatch")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(Self.amberOrange)
                Text("手表 · 有 \(importer.candidates.count) 次遛狗需要确认")
                    .appFont(.subheadline.weight(.bold))
            }
            ForEach(importer.candidates) { candidate in
                candidateRow(candidate)
            }
        }
        .appCard(leftStripe: Self.amberOrange)
    }

    @ViewBuilder
    private func candidateRow(_ candidate: HealthWorkoutImporter.Candidate) -> some View {
        let boundPet = store.pets.first { $0.id == (candidate.petID ?? importer.binding.petID) }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(Self.noticeTime(candidate.startedAt)) · \(WalkFormat.duration(candidate.duration))")
                    .appFont(.subheadline.weight(.semibold))
                Spacer(minLength: 6)
                HStack(spacing: 3) {
                    Text(boundPet.map { "\($0.species.emoji) \($0.name)" } ?? "未选狗")
                        .appFont(.caption2.weight(.semibold))
                }
                .foregroundStyle(boundPet == nil ? Self.amberOrange : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    boundPet == nil ? AppTheme.soft(Self.amberOrange, opacity: 0.14) : AppTheme.innerFill,
                    in: Capsule()
                )
            }
            HStack(spacing: 6) {
                Text(candidateReason(candidate))
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                AppBadge(text: "来自「\(candidate.sourceName)」", color: AppTheme.deviceBadge)
            }
            HStack(spacing: 8) {
                if candidate.reason == .noRoute, let distance = candidate.distanceM,
                   distance >= WalkTrackConstants.tailMinMeters {
                    // 表记了距离就直接导入成「无路线」记录，不用再对着候选行重填距离
                    Button("导入 \(WalkActivityAnalyzer.distanceText(distance))") {
                        importer.importCandidate(candidate, petID: candidate.petID ?? importer.binding.petID ?? store.activePet?.id)
                    }
                    .buttonStyle(WalkPrimaryPillButtonStyle(tint: Self.cobaltBlue))
                } else if candidate.reason == .noRoute {
                    Button("补录距离") {
                        let target = candidate.petID ?? importer.binding.petID ?? store.activePet?.id
                        guard let target else { return }
                        entryTarget = WalkEntryTarget(mode: .create(
                            petID: target,
                            date: candidate.startedAt,
                            prefillDurationMinutes: min(240, max(1, Int((candidate.duration / 60).rounded()))),
                            linkedHealthWorkoutUUID: candidate.id
                        ))
                        importer.candidateHandled(candidate)
                    }
                    .buttonStyle(WalkPrimaryPillButtonStyle(tint: Self.cobaltBlue))
                } else {
                    if candidate.reason == .noDevice {
                        Menu {
                            ForEach(store.pets) { pet in
                                Button("\(pet.species.emoji) \(pet.name)") {
                                    importer.binding.petID = pet.id
                                }
                            }
                        } label: {
                            Text("选狗")
                                .appFont(.caption.weight(.semibold))
                                .foregroundStyle(Self.cobaltBlue)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.12), in: Capsule())
                        }
                    }
                    Button {
                        importer.importCandidate(candidate)
                    } label: {
                        Text(candidate.reason == .overlapping ? "用手表这条" : "导入")
                    }
                    .buttonStyle(WalkPrimaryPillButtonStyle(tint: Self.cobaltBlue))
                }
                Spacer(minLength: 0)
                Button("忽略", role: .destructive) {
                    importer.dismissCandidate(candidate)
                }
                .buttonStyle(WalkSoftPillButtonStyle(tint: Self.coralRed))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AppTheme.innerFill,
            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
        )
    }

    private func candidateReason(_ candidate: HealthWorkoutImporter.Candidate) -> String {
        switch candidate.reason {
        case .overlapping: return "和已有记录重叠"
        case .tooLong: return "时长超过 3 小时"
        case .noRoute: return candidate.distanceM.map { $0 >= WalkTrackConstants.tailMinMeters }
            == true ? "没同步到路线，距离用手表记的值" : "没有合格的路线点"
        case .noDevice: return "还没选这块表戴在谁身上"
        }
    }

    // MARK: 恢复与进行中

    /// 上次没有正常结束的会话（endedAt 为空）
    private var unfinishedSession: WalkSession? {
        guard let petID = store.activePet?.id else { return nil }
        return store.walkSessions.first { $0.petID == petID && $0.endedAt == nil }
    }

    /// 未正常结束恢复横幅：聚焦「补结束」与清理，不堆说明
    private func recoveryBanner(_ session: WalkSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(Self.amberOrange)
                    .frame(width: 28, height: 28)
                    .background(AppTheme.soft(Self.amberOrange, opacity: 0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("上次遛狗没有正常结束")
                        .appFont(.subheadline.weight(.semibold))
                    Text("\(Self.noticeTime(session.startedAt)) 开始 · 还没有结束时间")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    store.deleteWalkSession(id: session.id)
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .buttonStyle(WalkSoftPillButtonStyle(tint: Self.coralRed))
                Button("补结束") {
                    entryTarget = WalkEntryTarget(mode: .recover(session))
                }
                .buttonStyle(WalkPrimaryPillButtonStyle(tint: Self.amberOrange))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AppTheme.soft(Self.amberOrange, opacity: 0.12),
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
    }

    /// 手机定位进行中的面板：实时距离/时长/速度 + 路线预览 + 珊瑚红结束按钮
    private var livePanel: some View {
        let isLocating = tracking.state == .locating
        let zone = WalkSpeedZone(
            speedMps: tracking.liveSpeedMps,
            profile: WalkIntensityProfile(pet: store.activePet, now: clockNow)
        )
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(Self.coralRed)
                    .frame(width: 8, height: 8)
                    .frame(width: 20, height: 20)
                    .background(AppTheme.soft(Self.coralRed, opacity: 0.16), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(isLocating ? "正在等定位…" : "正在用手机记录遛狗")
                        .appFont(.subheadline.weight(.bold))
                    Text(livePanelSubtitle)
                        .appFont(.caption2)
                        .foregroundStyle(tracking.locationStale ? Self.amberOrange : .secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                if isLocating {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    AppBadge(text: "进行中", color: Self.coralRed)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                liveMetric(title: "实时距离", value: WalkActivityAnalyzer.distanceText(tracking.liveDistanceM))
                Divider().frame(height: 40)
                liveMetric(title: "时长", liveTimeline: true)
                Divider().frame(height: 40)
                liveMetric(
                    title: "速度",
                    value: String(format: "%.1f", tracking.liveSpeedMps),
                    unit: "m/s · \(zone.label)"
                )
            }
            liveRoutePreview(isLocating: isLocating)
            liveMarkerRow
            Button {
                tracking.stop()
            } label: {
                Label("结束记录", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AppPrimaryPillButtonStyle(tint: Self.coralRed))
        }
        .appCard(heroWash: Self.coralRed, leftStripe: Self.coralRed)
    }

    /// 进行中快捷标记：尿 / 便 / 拍照；记过便后可在下方一键标性状
    private var liveMarkerRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                liveMarkButton(.pee)
                liveMarkButton(.poop)
                PhotosPicker(selection: $livePhotoItem, matching: .images) {
                    HStack(spacing: 4) {
                        Image(systemName: "camera")
                            .appFont(.caption.weight(.semibold))
                        Text(tracking.livePhotoIDs.isEmpty ? "拍照" : "拍照 \(tracking.livePhotoIDs.count)")
                            .appFont(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Self.cobaltBlue)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(AppTheme.soft(Self.cobaltBlue, opacity: 0.12), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            if let lastPoop = tracking.liveEvents.last(where: { $0.kind == .poop }) {
                HStack(spacing: 6) {
                    Text("上次便便")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(WalkPoopConsistency.allCases) { item in
                        let selected = lastPoop.consistency == item
                        let color = Self.poopColor(item)
                        Button {
                            tracking.updateLastPoopConsistency(selected ? nil : item)
                        } label: {
                            Text(item.label)
                                .appFont(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? Color.white : color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(selected ? color : AppTheme.soft(color, opacity: 0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private static func poopColor(_ consistency: WalkPoopConsistency) -> Color {
        switch consistency {
        case .hard: return AppTheme.success
        case .soft: return AppTheme.warning
        case .watery: return AppTheme.danger
        }
    }

    private func liveMarkButton(_ kind: WalkEventKind) -> some View {
        let count = tracking.liveEvents.filter { $0.kind == kind }.count
        return Button {
            tracking.markEvent(kind)
        } label: {
            HStack(spacing: 4) {
                Text(kind.emoji)
                    .appFont(.caption)
                Text(count > 0 ? "\(kind.label) \(count)" : kind.label)
                    .appFont(.caption.weight(.semibold))
            }
            .foregroundStyle(count > 0 ? Self.coralRed : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                count > 0 ? AppTheme.soft(Self.coralRed, opacity: 0.12) : AppTheme.innerFill,
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func liveMetric(title: String, value: String? = nil, unit: String? = nil, liveTimeline: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .appFont(.caption2)
                .foregroundStyle(.secondary)
            if liveTimeline {
                TimelineView(.periodic(from: Date(), by: 1)) { context in
                    Text(liveElapsedText(at: context.date))
                        .appFont(.title2.weight(.bold).design(.serif).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            } else if let value {
                Text(value)
                    .appFont(.title2.weight(.bold).design(.serif).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if let unit {
                Text(unit)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var livePanelSubtitle: String {
        var parts = ["开始于 \(tracking.liveStartedAt.map(WalkFormat.time) ?? "--:--")"]
        if tracking.locationStale {
            parts.append("位置未更新，可能信号弱")
        } else if let accuracy = tracking.liveAccuracyM {
            parts.append(String(format: "精度 ±%.0f m", accuracy))
        }
        return parts.joined(separator: " · ")
    }

    private func liveElapsedText(at now: Date) -> String {
        guard let start = tracking.liveStartedAt else { return "--:--" }
        let total = max(0, Int(now.timeIntervalSince(start)))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func liveRoutePreview(isLocating: Bool) -> some View {
        let points = projectedLivePoints()
        return ZStack {
            RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                .fill(AppTheme.innerFill)
            if points.count >= 2 {
                WalkRouteShape(points: points)
                    .stroke(Self.cobaltBlue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            } else {
                VStack(spacing: 5) {
                    Image(systemName: "location.viewfinder")
                        .appFont(.title3)
                        .foregroundStyle(.tertiary)
                    Text(isLocating ? "拿到定位后开始画路线" : "正在记录路线…")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
    }

    /// 进行中的路线也要等比装框：单独投影自己的包围盒
    private func projectedLivePoints() -> [CGPoint] {
        let route = tracking.liveRoute
        guard route.pointCount >= 2, let projection = WalkRouteProjection(route: route) else { return [] }
        return projection.screenPoints(into: CGRect(x: 0, y: 0, width: 300, height: 150), inset: 6)
    }

    private var permissionGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "location.slash.fill")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(Self.amberOrange)
                    .frame(width: 28, height: 28)
                    .background(AppTheme.soft(Self.amberOrange, opacity: 0.16), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("需要定位权限才能用手机记录")
                        .appFont(.subheadline.weight(.semibold))
                    Text("手表导入和手动补录不受影响。")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(WalkPrimaryPillButtonStyle(tint: Self.amberOrange))
                Button("改用手动补录") {
                    if let petID = store.activePet?.id {
                        entryTarget = WalkEntryTarget(mode: .create(petID: petID, date: Date()))
                    }
                }
                .buttonStyle(WalkSoftPillButtonStyle())
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            AppTheme.soft(Self.amberOrange, opacity: 0.12),
            in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
        )
    }

    // MARK: 提示

    /// 提示列表的第一条（§11.5：页面上只显示优先级最高的一条）
    private var insightSection: some View {
        let insights = currentInsights
        return Group {
            if let insight = insights.first {
                let color = insightColor(insight.level)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "lightbulb.fill")
                            .appFont(.caption2)
                            .foregroundStyle(color)
                        Text(insight.title)
                            .appFont(.subheadline.weight(.bold))
                        Spacer(minLength: 6)
                        Text("更多在统计页")
                            .appFont(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    Text(insight.body)
                        .appFont(.caption)
                        .foregroundStyle(Color.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    AppTheme.soft(color, opacity: 0.10),
                    in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous)
                )
            }
        }
    }

    private func insightColor(_ level: WalkInsight.Level) -> Color {
        switch level {
        case .blue: return Self.cobaltBlue
        case .orange: return Self.amberOrange
        case .red: return Self.coralRed
        }
    }

    // MARK: 当日记录

    private func dayRecordsCard(for pet: PetProfile) -> some View {
        let sessions = store.walkSessions(for: pet.id, on: store.selectedDate)
        let intensityProfile = WalkIntensityProfile(pet: pet, now: clockNow)
        let totalDistance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
        let totalDuration = sessions.reduce(0) { $0 + $1.durationSeconds() }
        let totalIntensity = sessions.reduce(0.0) { $0 + $1.moderatePlusSeconds(profile: intensityProfile) }
        let mark = restDayMark
        // 粗估消耗的口径（§7.1 v3.4）：这只狗的体重 + 遛狗系数区间
        let weightKg = store.weightAnalysis(for: pet).effective.value
        let factors = calorieFactors(for: pet)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("当日记录")
                    .appFont(.subheadline.weight(.bold))
                if !sessions.isEmpty {
                    Text("\(sessions.count) 条")
                        .appFont(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(AppTheme.innerFill, in: Capsule())
                }
                Spacer()
                if mark != nil {
                    AppBadge(text: "已标记没遛", color: AppTheme.neutralData)
                }
            }
            if sessions.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: mark != nil ? "moon.zzz" : "figure.walk")
                        .appFont(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 1)
                    if mark != nil {
                        Text(mark?.note.isEmpty == false ? "没遛。\(mark!.note)" : "这天没遛。")
                            .appFont(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.isTodaySelected ? "还没有记录。戴上手表遛一次，回来会自动导入；或者点下面开始。"
                            : "这天没有记录。")
                            .appFont(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            } else {
                if sessions.count > 1 {
                    Text("合计 \(WalkActivityAnalyzer.distanceText(totalDistance)) · \(WalkFormat.duration(totalDuration)) · 中高强度 \(WalkFormat.duration(totalIntensity))")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(sessions) { session in
                    WalkSwipeableRow(
                        rowID: session.id,
                        openRowID: $swipedRowID,
                        hasGroupPeers: hasGroupPeers(session),
                        onTap: { detailTarget = DetailTarget(id: session.id) },
                        onDelete: { applyToGroup in deleteSession(session, applyToGroup: applyToGroup) }
                    ) {
                        sessionRow(session, weightKg: weightKg, factors: factors, subject: pet.species.shortLabel, profile: intensityProfile)
                    }
                    if session.id != sessions.last?.id {
                        AppDashedDivider()
                    }
                }
            }
        }
        .appCard(leftStripe: AppTheme.walkTeal)
    }

    private func sessionRow(
        _ session: WalkSession,
        weightKg: Double,
        factors: (coefficient: Double, coefficientStd: Double),
        subject: String,
        profile: WalkIntensityProfile
    ) -> some View {
        HStack(spacing: 10) {
            routeThumbnail(for: session)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(WalkFormat.time(session.startedAt))
                        .appFont(.subheadline.weight(.semibold))
                    AppBadge(text: session.source.label, color: AppTheme.deviceBadge)
                    if session.endedAt == nil {
                        Text("进行中")
                            .appFont(.caption2.weight(.semibold))
                            .foregroundStyle(Self.coralRed)
                    }
                }
                HStack(spacing: 4) {
                    Text(WalkFormat.duration(session.durationSeconds()))
                    Text("·")
                    Text(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                WalkIntensityPips(
                    moderatePlusSeconds: session.moderatePlusSeconds(profile: profile),
                    durationSeconds: session.durationSeconds()
                )
                // 粗估带主语和区间（§7.1 v3.4）；体重拿不到就不出数字
                if let range = WalkEnergyBalance.walkKcalRange(
                    distanceM: session.effectiveDistanceM,
                    weightKg: weightKg,
                    coefficient: factors.coefficient,
                    coefficientStd: factors.coefficientStd
                ) {
                    Text("\(subject) ≈ \(WalkEnergyBalance.walkKcalText(range: range))")
                        .appFont(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("补上体重后可估算")
                        .appFont(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: 列表行左滑删除

    /// 这条记录有没有同组的其他记录：有就先问删全部还是只删这一条
    private func hasGroupPeers(_ session: WalkSession) -> Bool {
        guard let groupID = session.groupID else { return false }
        return store.walkSessions.contains { $0.groupID == groupID && $0.id != session.id }
    }

    private func deleteSession(_ session: WalkSession, applyToGroup: Bool) {
        let targets: [WalkSession] = (applyToGroup && session.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session.groupID }
            : [session]
        store.deleteWalkSessionsPendingUndo(ids: targets.map(\.id))
        swipedRowID = nil
        if let pet = store.activePet {
            loadRoutes(for: pet)
        }
    }

    /// 缩略路线：单色，不足两个点时占位
    private func routeThumbnail(for session: WalkSession) -> some View {
        Group {
            if let route = routeCache[session.id], route.pointCount >= 2,
               let projection = WalkRouteProjection(route: route) {
                WalkRouteShape(projection: projection, in: CGRect(x: 0, y: 0, width: 44, height: 44), inset: 3)
                    .stroke(AppTheme.walkTeal, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(AppTheme.innerFill)
                    .overlay {
                        Image(systemName: "figure.walk")
                            .appFont(.caption)
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .frame(width: 44, height: 44)
    }

    /// 粗估消耗用的遛狗系数区间（§7.1 v3.4）：狗且已校准用后验，其余用先验 1.1 ± 0.2
    private func calorieFactors(for pet: PetProfile) -> (coefficient: Double, coefficientStd: Double) {
        guard pet.species == .dog else {
            return (WalkEnergyBalance.priorWalkCoefficient, WalkEnergyBalance.priorCStd)
        }
        let weightAnalysis = store.weightAnalysis(for: pet)
        let factors = Dictionary(
            weightAnalysis.readings.map { ($0.entry.id, $0.factor) },
            uniquingKeysWith: { current, _ in current }
        )
        let analysis = WalkEnergyBalanceAnalyzer.analyze(
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
            feedingLogs: store.logs.filter { $0.petID == pet.id },
            weightEntries: weightAnalysis.readings.map(\.entry),
            weightFactors: factors,
            pet: pet,
            now: clockNow
        )
        return WalkEnergyBalance.displayFactors(analysis)
    }

    private var restDayMark: RestDayMark? {
        guard let pet = store.activePet else { return nil }
        return store.restDayMark(for: pet.id, on: store.selectedDate)
    }

    private var currentInsights: [WalkInsight] {
        guard let pet = store.activePet else { return [] }
        let analysis = WalkActivityAnalyzer.analyze(
            sessions: store.walkSessions(for: pet.id),
            restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
            profile: WalkIntensityProfile(pet: pet, now: clockNow),
            now: clockNow
        )
        let intake = WalkActivityAnalyzer.intakeComparison(
            feedingLogs: store.logs.filter { $0.petID == pet.id },
            now: clockNow
        )
        return WalkActivityAnalyzer.insights(
            walk: analysis,
            intake: intake,
            weightTrend: store.weightAnalysis(for: pet).trend,
            medications: medicalStore.walkMedicationPeriods(petID: pet.id, now: clockNow),
            now: clockNow
        )
    }

    // MARK: 能量结余

    /// 能量结余卡（方案 §7.3）：14 天柱状图 + 7 天均线，只对狗狗显示。
    /// 主文案精简为近 7 天累计结余与方向判断，算法口径与免责降级为底部小字
    @ViewBuilder
    private func energyCard(for pet: PetProfile) -> some View {
        if pet.species == .dog {
            let weightAnalysis = store.weightAnalysis(for: pet)
            let factors = Dictionary(
                weightAnalysis.readings.map { ($0.entry.id, $0.factor) },
                uniquingKeysWith: { current, _ in current }
            )
            let analysis = WalkEnergyBalanceAnalyzer.analyze(
                sessions: store.walkSessions(for: pet.id),
                restDayMarks: store.restDayMarks.filter { $0.petID == pet.id },
                feedingLogs: store.logs.filter { $0.petID == pet.id },
                weightEntries: weightAnalysis.readings.map(\.entry),
                weightFactors: factors,
                pet: pet,
                now: clockNow
            )
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("能量结余")
                            .appFont(.subheadline.weight(.bold))
                        Text("近 14 天 · 摄入与消耗的差值")
                            .appFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 8) {
                        if analysis.isCalibrated {
                            AppBadge(text: "已校准", color: Self.mintGreen)
                        } else {
                            AppBadge(text: "遛狗系数 \(String(format: "%.2f", analysis.walkCoefficient)) · 未校准", color: AppTheme.neutralData)
                        }
                        NavigationLink {
                            WalkEnergyWeeklyReportView(store: store)
                        } label: {
                            Text("周报 →")
                                .appFont(.caption.weight(.semibold))
                                .foregroundStyle(Self.cobaltBlue)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Chart {
                    ForEach(analysis.days) { day in
                        if let balance = day.balanceKcal {
                            BarMark(
                                x: .value("日期", day.date, unit: .day),
                                y: .value("结余", balance)
                            )
                            .foregroundStyle(day.isValid
                                ? (balance >= 0 ? Self.mintGreen.opacity(0.80) : AppTheme.terracotta.opacity(0.80))
                                : AppTheme.innerFill)
                            .cornerRadius(2)
                        }
                    }
                    if !analysis.days.isEmpty {
                        ForEach(Array(analysis.days.enumerated()), id: \.element.id) { index, day in
                            if let average = energyMovingAverage(analysis.days, upTo: index) {
                                LineMark(
                                    x: .value("日期", day.date, unit: .day),
                                    y: .value("均线", average)
                                )
                                .foregroundStyle(Self.cobaltBlue)
                                .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round))
                            }
                        }
                        RuleMark(y: .value("零线", 0))
                            .foregroundStyle(Color.secondary.opacity(0.35))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month().day())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading)
                }
                .frame(height: 104)
                if let total = analysis.recent7BalanceKcal {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("近 7 天累计")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                            Text(signedKcal(total))
                                .appFont(.title3.weight(.bold).design(.serif).monospacedDigit())
                                .foregroundStyle(total >= 0 ? Self.mintGreen : AppTheme.terracotta)
                            if let estimated = analysis.estimatedWeightChangeKg {
                                Text("≈ \(WeightFormat.signedKg(estimated))")
                                    .appFont(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let actual = analysis.actualWeightChangeKg {
                            HStack(spacing: 6) {
                                Text("实际体重 \(WeightFormat.signedKg(actual))")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                                if let agree = analysis.directionsAgree {
                                    AppBadge(text: agree ? "方向一致" : "方向不一致", color: agree ? Self.mintGreen : Self.amberOrange)
                                }
                            }
                        }
                    }
                }
                if let maintenance = analysis.maintenanceIntakeKcal {
                    Text("维持摄入约 \(Int(maintenance.rounded())) kcal（\(String(format: "%.2f", analysis.maintenanceFactor))×RER，\(analysis.isCalibrated ? "已校准" : "未校准")）")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("这是估算，误差可能在 10% 以上，只看趋势不看单日。灰柱是摄入未记录的日子，不参与校准。")
                    .appFont(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .appCard()
        }
    }

    // MARK: 今日遛狗建议 / 猫咪安心居家卡

    /// 今日遛狗建议卡：狗狗展示参考区间（不设强制目标），猫咪展示温柔的安心居家提示
    @ViewBuilder
    private func recommendationCard(for pet: PetProfile) -> some View {
        if pet.species == .cat {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    PetAvatarView(species: .cat, size: 42, cornerRadius: 13)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pet.name)
                            .appFont(.subheadline.weight(.bold))
                        Text("室内猫咪 · 无需日常遛弯")
                            .appFont(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    AppBadge(text: "猫咪居家日", color: AppTheme.neutralData)
                }

                Text("\(pet.name)今天好好在家休息即可；如需记录逗猫棒互动或外出牵引，可点下方「补录」。")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .appInnerCard(padding: 10, fill: AppTheme.innerFill.opacity(0.68))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .appCard(padding: 14, heroWash: Self.cobaltBlue)
        } else {
            let weightAnalysis = store.weightAnalysis(for: pet, now: clockNow)
            let factors = calorieFactors(for: pet)
            if let recommendation = WalkRecommendationAnalyzer.recommend(
                pet: pet,
                effectiveWeightKg: weightAnalysis.effective.value,
                walkCoefficient: factors.coefficient,
                walkCoefficientStd: factors.coefficientStd,
                sessions: store.walkSessions(for: pet.id),
                now: clockNow
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        PetAvatarView(species: .dog, size: 40, cornerRadius: 13)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("今日遛狗建议 · \(pet.name)")
                                .appFont(.subheadline.weight(.bold))
                            if let progress = recommendation.progressText {
                                Text(progress)
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 6)
                        AppBadge(text: "仅建议", color: AppTheme.neutralData)
                    }
                    Text(recommendation.headline)
                        .appFont(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(recommendation.basisText)
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .appCard(padding: 14, heroWash: Self.cobaltBlue)
            }
        }
    }

    /// 截止第 index 天（含）的近 7 天结余均值；没有已知结余时为 nil
    private func energyMovingAverage(_ days: [WalkEnergyDay], upTo index: Int) -> Double? {
        let window = days[max(0, index - 6)...index].compactMap(\.balanceKcal)
        guard !window.isEmpty else { return nil }
        return window.reduce(0, +) / Double(window.count)
    }

    private func signedKcal(_ value: Double) -> String {
        String(format: "%+.0f kcal", value)
    }

    // MARK: 动作行

    @ViewBuilder
    private func actionRow(for pet: PetProfile) -> some View {
        if tracking.state == .idle {
            let hasWatchRecordToday = store.isTodaySelected
                && store.walkSessions(for: pet.id, on: store.selectedDate).contains { $0.source == .appleWatch }
            let hasCandidates = !importer.candidates.isEmpty
            let isPrimary = store.isTodaySelected && !hasWatchRecordToday && !hasCandidates
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    if store.isTodaySelected {
                        Button {
                            tracking.start(petID: pet.id)
                        } label: {
                            Label("开始遛狗", systemImage: "figure.walk")
                        }
                        .buttonStyle(WalkActionButtonStyle(prominent: isPrimary, tint: Self.cobaltBlue))
                    }
                    Button {
                        entryTarget = WalkEntryTarget(mode: .create(petID: pet.id, date: store.selectedDate))
                    } label: {
                        Label("补录", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(WalkActionButtonStyle(prominent: false, tint: Self.cobaltBlue))
                }
                if store.isTodaySelected && hasWatchRecordToday {
                    Text("今天已有手表记录")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                } else if isPrimary {
                    Text("狗戴着表时不用点，回来会自动导入")
                        .appFont(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: 同时遛了另一只狗

    /// 给另一只狗复制这天的记录：共用一个 groupID；健康训练的编号和路线文件是第一条记录的，不复制
    private func shareDaySessions(from source: PetProfile, to target: PetProfile) {
        let sessions = store.walkSessions(for: source.id, on: store.selectedDate)
        guard !sessions.isEmpty else { return }
        let groupID = sessions.first?.groupID ?? UUID()
        var drafts: [WalkSessionDraft] = []
        var originals: [WalkSession] = []
        for session in sessions {
            var original = session
            original.groupID = groupID
            originals.append(original)
            var copy = session
            copy.id = UUID()
            copy.petID = target.id
            copy.groupID = groupID
            copy.healthWorkoutUUID = nil
            copy.note = session.note
            copy.createdAt = Date()
            drafts.append(WalkSessionDraft(session: copy, route: nil))
        }
        store.applyWalkImport(drafts, removing: [])
        for original in originals {
            store.saveWalkSession(original, reloadWidget: false)
        }
    }

    // MARK: 路线缓存

    private func loadRoutes(for pet: PetProfile) {
        let sessions = store.walkSessions(for: pet.id, on: store.selectedDate)
        var cache = routeCache.filter { sessionID in sessions.contains { $0.id == sessionID.key } }
        for session in sessions where cache[session.id] == nil {
            if session.endedAt != nil, let route = store.route(for: session.id) {
                cache[session.id] = route
            }
        }
        routeCache = cache
    }
}

// MARK: - 遛狗页胶囊按钮

/// 主操作胶囊：语义色填充 + 白字（手机录制结束用珊瑚红）
private struct WalkPrimaryPillButtonStyle: ButtonStyle {
    var tint: Color = AppTheme.brand
    var font: AppFont = .caption.weight(.semibold)
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(font)
            .foregroundStyle(.white)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(tint.opacity(configuration.isPressed ? 0.82 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

/// 次操作胶囊：tint 为空时是中性浅灰底；给了 tint 则是语义色浅底 + 语义色文字
private struct WalkSoftPillButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var font: AppFont = .caption.weight(.semibold)
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(font)
            .foregroundStyle(tint ?? Color.primary)
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(
                tint.map { AppTheme.soft($0, opacity: configuration.isPressed ? 0.24 : 0.12) }
                    ?? AppTheme.innerFill.opacity(configuration.isPressed ? 0.95 : 0.85),
                in: Capsule()
            )
            .contentShape(Capsule())
    }
}

/// 通栏动作按钮：主按钮填充品牌色，次按钮亚麻底；胶囊形与全页按钮统一
private struct WalkActionButtonStyle: ButtonStyle {
    let prominent: Bool
    var tint: Color = AppTheme.brand

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(
                prominent
                    ? tint.opacity(configuration.isPressed ? 0.82 : 1)
                    : AppTheme.innerFill.opacity(configuration.isPressed ? 0.95 : 0.85),
                in: Capsule()
            )
            .contentShape(Capsule())
    }
}

/// 补录弹窗的目标，包一层才有稳定的身份给 .sheet(item:) 用
struct WalkEntryTarget: Identifiable {
    let id = UUID()
    let mode: WalkEntrySheet.Mode
}
