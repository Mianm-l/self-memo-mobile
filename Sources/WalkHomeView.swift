import SwiftUI
import Charts
import UIKit

/// 遛狗页签（方案 §11.1）：狗狗切换条、日期切换条、自动导入提示、候选行、进行中面板、
/// 提示、当日记录。提示只在选中今天时显示
struct WalkHomeView: View {
    @ObservedObject var store: PetFeedingStore
    @ObservedObject var medicalStore: PetMedicalStore
    @ObservedObject var tracking: WalkTrackingManager
    @ObservedObject var importer: HealthWorkoutImporter

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")
    private static let coralRed = Color(hex: "#EF4444")

    @State private var showingDatePicker = false
    @State private var entryTarget: WalkEntryTarget?
    @State private var showingWatchSettings = false
    @State private var detailTarget: DetailTarget?
    @State private var showingRestMarkAlert = false
    @State private var restMarkNote = ""
    @State private var showingShareDialog = false
    @State private var routeCache: [UUID: WalkRoute] = [:]
    @State private var clockNow = Date()
    // 列表行左滑删除：展开的行整页共享一份，待删的记录先记 id，确认框动作时再取
    @State private var swipedRowID: UUID?
    @State private var pendingSwipeDeleteID: UUID?
    @State private var showingSwipeDeleteConfirm = false
    @State private var showingSwipeGroupDelete = false

    struct DetailTarget: Identifiable, Hashable {
        let id: UUID
    }

    var body: some View {
        Group {
            if let pet = store.activePet {
                content(for: pet)
            } else {
                ContentUnavailableView {
                    Label("还没有添加宠物", systemImage: "pawprint.fill")
                } description: {
                    Text("遛狗记录按狗狗分开存放，先到「宠物进食」页签添加一只")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground))
            }
        }
        .navigationDestination(item: $detailTarget) { target in
            WalkSessionDetailView(
                store: store,
                sessionID: target.id,
                weightKg: effectiveWeightKg,
                walkCoefficient: WalkEnergyBalance.priorWalkCoefficient
            )
        }
    }

    private func content(for pet: PetProfile) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                petSwitcherStrip(activePet: pet)
                dateSwitcherBar

                if let notice = importer.notice {
                    importNoticeBanner(notice)
                }
                if !importer.candidates.isEmpty {
                    candidateCard
                }
                // 跟踪进行中时，那条 endedAt 为空的会话是正在记的这条，不是没正常结束的
                if tracking.state == .idle, let unfinished = unfinishedSession {
                    recoveryBanner(unfinished)
                }
                if tracking.state != .idle {
                    livePanel
                }
                if store.isTodaySelected {
                    if tracking.authorizationDenied {
                        permissionGuide
                    }
                    insightSection
                    energyCard(for: pet)
                }
                dayRecordsCard(for: pet)
                actionRow(for: pet)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink {
                    WalkStatsView(store: store, medicalStore: medicalStore)
                } label: {
                    Label("统计", systemImage: "chart.bar")
                }
                Menu {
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
                } label: {
                    Label("更多", systemImage: "ellipsis.circle")
                }
            }
        }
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
        // 左滑删除的确认框，语义和详情页一致：同一次遛狗的多条记录先问删全部还是删这一条
        .confirmationDialog("删除这条记录？", isPresented: $showingSwipeDeleteConfirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                deleteSwipeTargets(group: false)
            }
        }
        .confirmationDialog("删除同一次遛狗的全部记录？", isPresented: $showingSwipeGroupDelete, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) {
                deleteSwipeTargets(group: true)
            }
            Button("只删这一条", role: .destructive) {
                deleteSwipeTargets(group: false)
            }
        }
        .onChange(of: tracking.manualHandoff) { _, handoff in
            // 全程没有合格定位：转入手动补录，时长已经填好
            guard let handoff else { return }
            tracking.manualHandoff = nil
            let minutes = min(240, max(1, Int((handoff.durationSeconds / 60).rounded())))
            entryTarget = WalkEntryTarget(mode: .create(petID: handoff.petID, date: handoff.startedAt, prefillDurationMinutes: minutes))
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
    }

    // MARK: 切换条

    private func petSwitcherStrip(activePet: PetProfile) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.pets) { pet in
                    let isSelected = pet.id == activePet.id
                    Button {
                        store.selectPet(id: pet.id)
                    } label: {
                        Text("\(pet.species.emoji) \(pet.name)")
                            .font(.caption.weight(.semibold))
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
            }
        }
    }

    private var dateSwitcherBar: some View {
        HStack {
            Button {
                store.shiftSelectedDate(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                showingDatePicker = true
            } label: {
                HStack(spacing: 6) {
                    Text(PetFeedingStore.displayDateTitle(for: store.selectedDate))
                        .font(.subheadline.weight(.semibold))
                    if let badge = PetFeedingStore.dateBadgeText(for: store.selectedDate) {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                store.isTodaySelected ? Self.cobaltBlue.opacity(0.16) : Color(uiColor: .tertiarySystemFill),
                                in: Capsule()
                            )
                    }
                }
            }
            .buttonStyle(.plain)

            if !store.isTodaySelected {
                Button("回今天") {
                    store.selectToday()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Self.cobaltBlue)
            }

            Spacer()

            Button {
                store.shiftSelectedDate(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 28)
                    .foregroundStyle(store.isTodaySelected ? Color.secondary.opacity(0.35) : Color.primary)
            }
            .buttonStyle(.plain)
            .disabled(store.isTodaySelected)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("已自动导入 \(notice.startedAts.count) 条手表记录 · \(notice.startedAts.map(Self.noticeTime).joined(separator: "、"))")
                        .font(.subheadline.weight(.semibold))
                    if !notice.mergedSources.isEmpty {
                        Text("已合并同时段的\(notice.mergedSources.map(\.label).joined(separator: "、"))记录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("撤销") {
                    importer.undoLastImport()
                }
                .font(.caption.weight(.semibold))
                Button {
                    importer.dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Self.mintGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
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

    // MARK: 候选行

    private var candidateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手表 · 有 \(importer.candidates.count) 次遛狗需要确认")
                .font(.subheadline.weight(.bold))
            ForEach(importer.candidates) { candidate in
                candidateRow(candidate)
                if candidate.id != importer.candidates.last?.id {
                    Divider()
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private func candidateRow(_ candidate: HealthWorkoutImporter.Candidate) -> some View {
        let boundPet = store.pets.first { $0.id == (candidate.petID ?? importer.binding.petID) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(Self.noticeTime(candidate.startedAt)) · \(WalkFormat.duration(candidate.duration))")
                        .font(.subheadline.weight(.semibold))
                    Text("\(candidateReason(candidate)) · 来自「\(candidate.sourceName)」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(boundPet.map { "\($0.species.emoji) \($0.name)" } ?? "未选狗")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                if candidate.reason == .noRoute {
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
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    if candidate.reason == .noDevice {
                        Menu("选狗") {
                            ForEach(store.pets) { pet in
                                Button("\(pet.species.emoji) \(pet.name)") {
                                    importer.binding.petID = pet.id
                                }
                            }
                        }
                        .font(.caption)
                        .controlSize(.small)
                    }
                    Button {
                        importer.importCandidate(candidate)
                    } label: {
                        Text(candidate.reason == .overlapping ? "用手表这条" : "导入")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button("忽略", role: .destructive) {
                    importer.dismissCandidate(candidate)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func candidateReason(_ candidate: HealthWorkoutImporter.Candidate) -> String {
        switch candidate.reason {
        case .overlapping: return "和已有记录重叠"
        case .tooLong: return "时长超过 3 小时"
        case .noRoute: return "没有合格的路线点"
        case .noDevice: return "还没选这块表戴在谁身上"
        }
    }

    // MARK: 恢复与进行中

    /// 上次没有正常结束的会话（endedAt 为空）
    private var unfinishedSession: WalkSession? {
        guard let petID = store.activePet?.id else { return nil }
        return store.walkSessions.first { $0.petID == petID && $0.endedAt == nil }
    }

    private func recoveryBanner(_ session: WalkSession) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("上次遛狗没有正常结束")
                    .font(.subheadline.weight(.semibold))
                Text("\(Self.noticeTime(session.startedAt))开始的记录还在，补个结束时间，或者删掉它。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("补结束") {
                entryTarget = WalkEntryTarget(mode: .recover(session))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button(role: .destructive) {
                store.deleteWalkSession(id: session.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(14)
        .background(Self.amberOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    /// 手机定位进行中的面板
    private var livePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(tracking.state == .locating ? "正在等定位…" : "正在用手机记录遛狗")
                    .font(.subheadline.weight(.bold))
                Spacer()
                ProgressView()
            }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(tracking.liveStartedAt.map(WalkFormat.time) ?? "--:--")
                    .font(.title3.weight(.semibold))
                Text(WalkActivityAnalyzer.distanceText(tracking.liveDistanceM))
                    .font(.title3.weight(.semibold))
                let zone = WalkSpeedZone(speedMps: tracking.liveSpeedMps)
                Text(String(format: "%.1f m/s", tracking.liveSpeedMps) + (zone == .stationary ? "" : " \(zone.paceLabel)"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            WalkRouteShape(points: projectedLivePoints())
                .stroke(Self.cobaltBlue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .frame(height: 150)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            Button {
                tracking.stop()
            } label: {
                Text("结束")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(Self.coralRed)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    /// 进行中的路线也要等比装框：单独投影自己的包围盒
    private func projectedLivePoints() -> [CGPoint] {
        let route = tracking.liveRoute
        guard route.pointCount >= 2, let projection = WalkRouteProjection(route: route) else { return [] }
        return projection.screenPoints(into: CGRect(x: 0, y: 0, width: 300, height: 150), inset: 6)
    }

    private var permissionGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("需要定位权限才能在遛狗时用手机记录")
                .font(.subheadline.weight(.semibold))
            HStack {
                Button("去设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("改用手动补录") {
                    if let petID = store.activePet?.id {
                        entryTarget = WalkEntryTarget(mode: .create(petID: petID, date: Date()))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text("手表导入和手动补录不受影响。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Self.amberOrange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: 提示

    /// 提示列表的第一条（§11.5：页面上只显示优先级最高的一条）
    private var insightSection: some View {
        let insights = currentInsights
        return Group {
            if let insight = insights.first {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(insight.title)
                            .font(.subheadline.weight(.bold))
                        Spacer()
                        Text("更多在统计页")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(insight.body)
                        .font(.caption)
                }
                .padding(14)
                .background(insightColor(insight.level).opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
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
        let totalDistance = sessions.reduce(0) { $0 + $1.effectiveDistanceM }
        let totalDuration = sessions.reduce(0) { $0 + $1.durationSeconds() }
        let totalIntensity = sessions.reduce(0.0) { $0 + $1.moderatePlusSeconds }
        let mark = restDayMark
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("当日记录")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if mark != nil {
                    Text("已标记这天没遛")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if sessions.isEmpty {
                if mark != nil {
                    Text(mark?.note.isEmpty == false ? "没遛。\(mark!.note)" : "这天没遛。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(store.isTodaySelected ? "还没有记录。戴上手表遛一次，回来会自动导入；或者点下面开始。"
                        : "这天没有记录。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                if sessions.count > 1 {
                    Text("合计 \(WalkActivityAnalyzer.distanceText(totalDistance)) · \(WalkFormat.duration(totalDuration)) · 中高强度 \(WalkFormat.duration(totalIntensity))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(sessions) { session in
                    WalkSwipeableRow(rowID: session.id, openRowID: $swipedRowID, onDelete: { handleSwipeDelete(session) }) {
                        sessionRow(session)
                    }
                    if session.id != sessions.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func sessionRow(_ session: WalkSession) -> some View {
        Button {
            detailTarget = DetailTarget(id: session.id)
        } label: {
            HStack(spacing: 10) {
                routeThumbnail(for: session)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(WalkFormat.time(session.startedAt))
                            .font(.subheadline.weight(.semibold))
                        Text(session.source.label)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Self.amberOrange.opacity(0.16), in: Capsule())
                        if session.endedAt == nil {
                            Text("进行中")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Self.coralRed)
                        }
                    }
                    Text("\(WalkFormat.duration(session.durationSeconds())) · \(WalkActivityAnalyzer.distanceText(session.effectiveDistanceM))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    WalkIntensityPips(
                        moderatePlusSeconds: session.moderatePlusSeconds,
                        durationSeconds: session.durationSeconds()
                    )
                    Text("≈ \(Int(walkKcal(session).rounded())) kcal")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: 列表行左滑删除

    /// 有同组记录先问「全部删除/只删这一条」，否则直接出确认框，和详情页的删除同一套语义
    private func handleSwipeDelete(_ session: WalkSession) {
        pendingSwipeDeleteID = session.id
        if session.groupID != nil,
           store.walkSessions.contains(where: { $0.groupID == session.groupID && $0.id != session.id }) {
            showingSwipeGroupDelete = true
        } else {
            showingSwipeDeleteConfirm = true
        }
    }

    private func deleteSwipeTargets(group: Bool) {
        guard let id = pendingSwipeDeleteID, let session = store.walkSession(id: id) else { return }
        let targets: [WalkSession] = (group && session.groupID != nil)
            ? store.walkSessions.filter { $0.groupID == session.groupID }
            : [session]
        for target in targets {
            store.deleteWalkSession(id: target.id)
        }
        pendingSwipeDeleteID = nil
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
                    .stroke(Self.cobaltBlue, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .overlay {
                        Image(systemName: "figure.walk")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .frame(width: 44, height: 44)
    }

    /// 单条记录的粗估消耗：距离 × 遛狗系数 × 体重（§7.1），不计入热量环
    private func walkKcal(_ session: WalkSession) -> Double {
        session.effectiveDistanceM / 1000 * WalkEnergyBalance.priorWalkCoefficient * effectiveWeightKg
    }

    private var effectiveWeightKg: Double {
        guard let pet = store.activePet else { return 0 }
        return store.weightAnalysis(for: pet).effective.value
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

    /// 能量结余卡（方案 §7.3）：14 天柱状图 + 7 天均线，只对狗狗显示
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
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("能量结余（近 14 天）")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    Text(analysis.isCalibrated ? "已校准" : "遛狗系数 \(String(format: "%.2f", analysis.walkCoefficient))（数据不足）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Chart {
                    ForEach(analysis.days) { day in
                        if let balance = day.balanceKcal {
                            BarMark(
                                x: .value("日期", day.date, unit: .day),
                                y: .value("结余", balance)
                            )
                            .foregroundStyle(day.isValid
                                ? (balance >= 0 ? Self.mintGreen.opacity(0.75) : Self.amberOrange.opacity(0.75))
                                : Color(uiColor: .tertiarySystemFill))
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
                .frame(height: 130)
                if let total = analysis.recent7BalanceKcal, let estimated = analysis.estimatedWeightChangeKg {
                    HStack(spacing: 4) {
                        Text("近 7 天累计 \(signedKcal(total)) ≈ \(WeightFormat.signedKg(estimated))")
                        if let actual = analysis.actualWeightChangeKg {
                            Text("，实际 \(WeightFormat.signedKg(actual))")
                            if let agree = analysis.directionsAgree {
                                Text(agree ? "，方向一致" : "，方向不一致")
                                    .foregroundStyle(agree ? Self.mintGreen : Self.amberOrange)
                            }
                        }
                    }
                    .font(.caption)
                }
                if let maintenance = analysis.maintenanceIntakeKcal {
                    Text("维持摄入约 \(Int(maintenance.rounded())) kcal（按近 8 周记录）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text("这是估算，误差可能在 10% 以上，只看趋势不看单日。灰柱是摄入或遛狗未知的日子，不参与校准。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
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
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    if store.isTodaySelected {
                        Button {
                            tracking.start(petID: pet.id)
                        } label: {
                            Label("开始遛狗（用手机）", systemImage: "figure.walk")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .modifier(WalkProminentButtonStyle(isProminent: isPrimary))
                    }
                    Button {
                        entryTarget = WalkEntryTarget(mode: .create(petID: pet.id, date: store.selectedDate))
                    } label: {
                        Label("补录", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
                if store.isTodaySelected && hasWatchRecordToday {
                    Text("今天已有手表记录")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if isPrimary {
                    Text("狗戴着表时不用点，回来会自动导入")
                        .font(.caption2)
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

/// 主按钮和普通按钮的切换：buttonStyle 不能用三目表达式选（两个具体样式类型不同）
struct WalkProminentButtonStyle: ViewModifier {
    let isProminent: Bool

    func body(content: Content) -> some View {
        if isProminent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// 补录弹窗的目标，包一层才有稳定的身份给 .sheet(item:) 用
struct WalkEntryTarget: Identifiable {
    let id = UUID()
    let mode: WalkEntrySheet.Mode
}
