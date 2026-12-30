import SwiftUI

/// 补录 / 编辑一条遛狗记录，以及给上次没有正常结束的记录补结束时间（方案 §11.4）。
/// 编辑手表或手机记的记录时只能改开始时间、备注和距离，时长锁住
struct WalkEntrySheet: View {
    enum Mode {
        /// 补录。linkedHealthWorkoutUUID 用在候选行转补录：补录的记录带上训练编号，这条训练就不会再出现
        /// notice：从手机定位转补录时的原因说明，显示在表单顶部
        case create(petID: UUID, date: Date, prefillDurationMinutes: Int? = nil, linkedHealthWorkoutUUID: UUID? = nil, notice: String? = nil)
        case recover(WalkSession)
        case edit(WalkSession)
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: PetFeedingStore
    let mode: Mode
    /// 保存完之后的回调（候选行转补录时要收走候选行）
    var onSaved: (() -> Void)?

    @State private var petID: UUID?
    @State private var date = Date()
    @State private var minutes = 30
    @State private var distanceText = ""
    @State private var note = ""
    @State private var peeCount = 0
    @State private var poopHardCount = 0
    @State private var poopSoftCount = 0
    @State private var poopWateryCount = 0
    @State private var poopUnmarkedCount = 0
    @State private var endMinutes = 30
    @State private var linkedWorkoutUUID: UUID?
    @State private var showGroupPrompt = false
    @State private var showRestMarkNotice = false
    @State private var didLoad = false
    @FocusState private var focused: Field?

    private enum Field { case distance, note }

    /// 没有其他记录时，估算距离用的默认速度
    static let defaultSpeedMps = 1.2

    init(store: PetFeedingStore, mode: Mode, onSaved: (() -> Void)? = nil) {
        self.store = store
        self.mode = mode
        self.onSaved = onSaved
    }

    private var editing: WalkSession? {
        switch mode {
        case .edit(let session), .recover(let session): return session
        case .create: return nil
        }
    }

    /// 手表或手机记的记录：时长锁住，只能改开始时间、备注和距离
    private var isTrackedRecord: Bool {
        editing?.hasSpeedZones == true
    }

    private var isRecovery: Bool {
        if case .recover = mode { return true }
        return false
    }

    /// 从手机定位转补录时带过来的原因说明；其他入口为 nil
    private var createNotice: String? {
        if case .create(_, _, _, _, let notice) = mode { return notice }
        return nil
    }

    private var pet: PetProfile? {
        store.pets.first { $0.id == petID }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let pet {
                        HStack(spacing: 6) {
                            Text("\(pet.species.emoji) \(pet.name)")
                                .appFont(.subheadline.weight(.semibold))
                            Text(isRecovery ? "上次没有正常结束" : (editing == nil ? "补录" : "编辑"))
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let createNotice {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "location.slash")
                                .appFont(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.warning)
                            Text(createNotice)
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(
                            AppTheme.soft(AppTheme.warning, opacity: 0.12),
                            in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous)
                        )
                    }
                    timeSection
                    if isRecovery {
                        recoveryDurationSection
                    } else {
                        durationSection
                    }
                    distanceSection
                    litterSection
                    noteSection
                    overlapNotice
                    if isTrackedRecord {
                        Text("速度分区、路线和逐分钟曲线都是按录到的时长算的，时长改不了；时长错了就删掉重新补录。距离填了就用填的，原始距离不动。")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    saveButton
                }
                .padding()
            }
            .background(AppTheme.pageBackground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { focused = nil }
                }
            }
            .confirmationDialog("应用到同一次遛狗的全部记录？", isPresented: $showGroupPrompt, titleVisibility: .visible) {
                Button("全部记录") { save(applyToGroup: true) }
                Button("只改这一条") { save(applyToGroup: false) }
                Button("取消", role: .cancel) {}
            }
            .alert("这天的「没遛」标记已去掉", isPresented: $showRestMarkNotice) {
                Button("好", role: .cancel) { dismiss() }
            } message: {
                Text("这天有了遛狗记录，就不再算没遛。")
            }
            .onAppear {
                if !didLoad {
                    didLoad = true
                    loadInitialState()
                }
            }
            .presentationDragIndicator(.visible)
        }
    }

    private var title: String {
        switch mode {
        case .create: return "补录遛狗"
        case .recover: return "补结束时间"
        case .edit: return "编辑遛狗"
        }
    }

    // MARK: 输入区

    private var timeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("开始")
            DatePicker("日期", selection: $date, in: ...Date(), displayedComponents: .date)
            DatePicker("时间", selection: $date, in: ...Date(), displayedComponents: .hourAndMinute)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var durationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("时长（分钟，必填）")
            Stepper(value: $minutes, in: 1...240) {
                Text(minutesText(minutes))
                    .appFont(.body.weight(.semibold).monospacedDigit())
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var recoveryDurationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("多久之后结束（分钟）")
            Stepper(value: $endMinutes, in: 1...240) {
                Text(minutesText(endMinutes))
                    .appFont(.body.weight(.semibold).monospacedDigit())
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var distanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle(isTrackedRecord ? "距离（km，可选）：填了就用填的" : "距离（km，可选）")
            TextField(isTrackedRecord ? "留空用原始距离" : "不填就按时长估算", text: $distanceText)
                .keyboardType(.decimalPad)
                .focused($focused, equals: .distance)
                .textFieldStyle(.roundedBorder)
            Text(distanceHint)
                .appFont(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var litterSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("如厕（可选）")
            Stepper(value: $peeCount, in: 0...20) {
                HStack(spacing: 6) {
                    Text("💧 尿")
                        .appFont(.subheadline)
                    Spacer()
                    Text("\(peeCount) 次")
                        .appFont(.body.weight(.semibold).monospacedDigit())
                }
            }
            Stepper(value: poopTotalBinding, in: 0...20) {
                HStack(spacing: 6) {
                    Text("💩 便")
                        .appFont(.subheadline)
                    Spacer()
                    Text("\(poopTotalCount) 次")
                        .appFont(.body.weight(.semibold).monospacedDigit())
                }
            }
            poopConsistencyRow(.hard, count: $poopHardCount, color: AppTheme.success)
            poopConsistencyRow(.soft, count: $poopSoftCount, color: AppTheme.warning)
            poopConsistencyRow(.watery, count: $poopWateryCount, color: AppTheme.danger)
            if poopUnmarkedCount > 0 {
                Text("另有 \(poopUnmarkedCount) 次未标性状（可在上面直接调整总数，或减掉后重标）")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    private var poopTotalCount: Int {
        poopHardCount + poopSoftCount + poopWateryCount + poopUnmarkedCount
    }

    /// 改总便次时：增加记为未标；减少优先删未标，其次按 稀→软→硬 扣减
    private var poopTotalBinding: Binding<Int> {
        Binding(
            get: { poopTotalCount },
            set: { newValue in
                let target = max(0, min(20, newValue))
                let delta = target - poopTotalCount
                if delta > 0 {
                    poopUnmarkedCount += delta
                } else if delta < 0 {
                    var remove = -delta
                    let takeUnmarked = min(remove, poopUnmarkedCount)
                    poopUnmarkedCount -= takeUnmarked
                    remove -= takeUnmarked
                    let takeWatery = min(remove, poopWateryCount)
                    poopWateryCount -= takeWatery
                    remove -= takeWatery
                    let takeSoft = min(remove, poopSoftCount)
                    poopSoftCount -= takeSoft
                    remove -= takeSoft
                    let takeHard = min(remove, poopHardCount)
                    poopHardCount -= takeHard
                }
            }
        )
    }

    private func poopConsistencyRow(_ consistency: WalkPoopConsistency, count: Binding<Int>, color: Color) -> some View {
        let maxAllowed = max(count.wrappedValue, 20 - (poopTotalCount - count.wrappedValue))
        return Stepper(value: count, in: 0...maxAllowed) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text("  \(consistency.label)")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(count.wrappedValue) 次")
                    .appFont(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(count.wrappedValue > 0 ? color : .secondary)
            }
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("备注")
            TextField("去了公园", text: $note)
                .focused($focused, equals: .note)
                .textFieldStyle(.roundedBorder)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
    }

    /// 时间段和这只狗已有的记录重叠时提醒一句，仍然可以保存
    @ViewBuilder
    private var overlapNotice: some View {
        if let petID, overlapsExisting(petID: petID) {
            Text("这段时间和这只狗已有的记录重叠。")
                .appFont(.caption)
                .foregroundStyle(AppTheme.warning)
        }
    }

    private var saveButton: some View {
        Button {
            save(applyToGroup: nil)
        } label: {
            Text("保存")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AppPrimaryPillButtonStyle())
        .disabled(!isValid)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .appFont(.subheadline.weight(.bold))
    }

    // MARK: 状态

    private var distanceKm: Double? {
        let cleaned = distanceText.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : Double(cleaned)
    }

    private var isValid: Bool {
        guard petID != nil else { return false }
        if let distanceKm, !(distanceKm >= 0 && distanceKm <= 50) { return false }
        return isRecovery ? endMinutes >= 1 : minutes >= 1
    }

    private var durationSeconds: TimeInterval {
        Double(isRecovery ? endMinutes : minutes) * 60
    }

    private var distanceHint: String {
        if isTrackedRecord { return "" }
        guard distanceKm == nil, let petID else { return "" }
        let speed = medianSpeed(petID: petID)
        let basis = speed == Self.defaultSpeedMps ? "没有其他记录，按 1.2 m/s" : "按这只狗平时的速度"
        return "不填预计 \(WalkActivityAnalyzer.distanceText(speed * durationSeconds))（\(basis)），并标「估」。"
    }

    /// 这只狗自己其他记录的中位速度；没有记录时按 1.2 m/s
    private func medianSpeed(petID: UUID) -> Double {
        let speeds = store.walkSessions(for: petID)
            .filter { $0.id != editing?.id && $0.durationSeconds() > 0 }
            .map { $0.effectiveDistanceM / $0.durationSeconds() }
            .filter { $0 > 0 }
        return WalkActivityAnalyzer.median(speeds) ?? Self.defaultSpeedMps
    }

    private func loadInitialState() {
        switch mode {
        case .create(let id, let date, let prefill, let linked, _):
            petID = id
            // 传进来的是整天（选中日期的零点）时默认 08:00；带具体时刻的（定位转补录、候选训练）保留原时刻
            let calendar = Calendar.current
            if date.timeIntervalSince(calendar.startOfDay(for: date)) < 1 {
                self.date = calendar.startOfDay(for: date).addingTimeInterval(8 * 3600)
            } else {
                self.date = date
            }
            minutes = prefill ?? 30
            linkedWorkoutUUID = linked
        case .edit(let session):
            petID = session.petID
            date = session.startedAt
            minutes = Int((session.durationSeconds() / 60).rounded())
            if session.source == .manual {
                distanceText = session.distanceM > 0 ? Self.trimmed(session.distanceM / 1000) : ""
            } else {
                distanceText = session.manualDistanceM.map { Self.trimmed($0 / 1000) } ?? ""
            }
            note = session.note
            peeCount = session.peeCount
            poopHardCount = session.poopCount(of: .hard)
            poopSoftCount = session.poopCount(of: .soft)
            poopWateryCount = session.poopCount(of: .watery)
            poopUnmarkedCount = session.poopUnmarkedCount
        case .recover(let session):
            petID = session.petID
            date = session.startedAt
            endMinutes = 30
            note = session.note
            peeCount = session.peeCount
            poopHardCount = session.poopCount(of: .hard)
            poopSoftCount = session.poopCount(of: .soft)
            poopWateryCount = session.poopCount(of: .watery)
            poopUnmarkedCount = session.poopUnmarkedCount
        }
    }

    /// 按次数调整事件：尿按原逻辑保留/均匀补齐；便按性状分别保留已有事件，多出的均匀补在末尾，少了的从后往前删
    private func reconciledEvents(existing: [WalkEvent], anchor: Date, end: Date?) -> [WalkEvent] {
        let finish = max(anchor, end ?? anchor.addingTimeInterval(durationSeconds))
        let span = finish.timeIntervalSince(anchor)

        func adjustPee(target: Int) -> [WalkEvent] {
            var items = existing.filter { $0.kind == .pee }.sorted { $0.timestamp < $1.timestamp }
            if items.count > target {
                items = Array(items.prefix(target))
            } else if items.count < target {
                for offset in items.count..<target {
                    let fraction = target > 1 ? Double(offset) / Double(target - 1) : 0
                    items.append(WalkEvent(kind: .pee, timestamp: anchor.addingTimeInterval(span * fraction)))
                }
            }
            return items
        }

        func adjustPoop(consistency: WalkPoopConsistency?, target: Int) -> [WalkEvent] {
            var items = existing.filter { $0.kind == .poop && $0.consistency == consistency }
                .sorted { $0.timestamp < $1.timestamp }
            if items.count > target {
                items = Array(items.prefix(target))
            } else if items.count < target {
                for offset in items.count..<target {
                    let fraction = target > 1 ? Double(offset) / Double(target - 1) : 0
                    items.append(WalkEvent(
                        kind: .poop,
                        timestamp: anchor.addingTimeInterval(span * fraction),
                        consistency: consistency
                    ))
                }
            }
            return items
        }

        let poops = adjustPoop(consistency: .hard, target: poopHardCount)
            + adjustPoop(consistency: .soft, target: poopSoftCount)
            + adjustPoop(consistency: .watery, target: poopWateryCount)
            + adjustPoop(consistency: nil, target: poopUnmarkedCount)
        return (adjustPee(target: peeCount) + poops)
            .sorted { $0.timestamp < $1.timestamp }
    }

    private static func trimmed(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private func overlapsExisting(petID: UUID) -> Bool {
        let interval = DateInterval(start: date, duration: durationSeconds)
        return store.walkSessions(for: petID).contains { other in
            guard other.id != editing?.id, let otherEnd = other.endedAt else { return false }
            return WalkImportRules.overlapRatio(interval, DateInterval(start: other.startedAt, end: otherEnd)) > 0
        }
    }

    // MARK: 保存

    private func save(applyToGroup: Bool?) {
        guard isValid, let petID else { return }
        // 「同时遛了另一只狗」的一组记录：问一句要不要都改
        if let editing, editing.groupID != nil, applyToGroup == nil,
           store.walkSessions.contains(where: { $0.groupID == editing.groupID && $0.id != editing.id }) {
            showGroupPrompt = true
            return
        }

        var removedRestMark = false
        if isRecovery, let editing {
            // 上次没有正常结束：补上结束时间和距离
            var recovered = editing
            recovered.endedAt = recovered.startedAt.addingTimeInterval(durationSeconds)
            recovered.distanceM = resolvedDistance(petID: petID)
            if !recovered.flags.contains(.recovered) { recovered.flags.append(.recovered) }
            if distanceKm == nil { recovered.flags.append(.estimatedDistance) }
            recovered.note = note
            recovered.events = reconciledEvents(existing: editing.events, anchor: recovered.startedAt, end: recovered.endedAt)
            store.saveWalkSession(recovered)
            removedRestMark = removeRestMarkIfNeeded(petID: petID, dayKey: recovered.dayKey)
        } else if let editing {
            // 同一次遛狗的一组记录一起改时，各自按同一个偏移量挪，不是都改成同一个时间
            let startShift = date.timeIntervalSince(editing.startedAt)
            let targets: [WalkSession] = (applyToGroup == true && editing.groupID != nil)
                ? store.walkSessions.filter { $0.groupID == editing.groupID }
                : [editing]
            for original in targets {
                var session = original
                session.startedAt = original.startedAt.addingTimeInterval(startShift)
                session.dayKey = PetFeedingStore.dayKey(for: session.startedAt)
                if session.source == .manual {
                    session.endedAt = session.startedAt.addingTimeInterval(durationSeconds)
                    session.distanceM = resolvedDistance(petID: petID)
                    session.flags.removeAll { $0 == .estimatedDistance }
                    if distanceKm == nil { session.flags.append(.estimatedDistance) }
                } else {
                    // 时长锁住：结束时间跟着开始时间挪
                    session.endedAt = session.startedAt.addingTimeInterval(original.durationSeconds())
                    session.manualDistanceM = distanceKm
                    if !session.flags.contains(.manuallyEdited) { session.flags.append(.manuallyEdited) }
                }
                session.note = note
                session.events = reconciledEvents(existing: original.events, anchor: session.startedAt, end: session.endedAt)
                store.saveWalkSession(session, reloadWidget: false)
                if removeRestMarkIfNeeded(petID: session.petID, dayKey: session.dayKey) { removedRestMark = true }
            }
            store.saveWalkData()
        } else {
            var flags: [WalkSessionFlag] = []
            if distanceKm == nil { flags.append(.estimatedDistance) }
            let session = WalkSession(
                petID: petID,
                startedAt: date,
                dayKey: PetFeedingStore.dayKey(for: date),
                endedAt: date.addingTimeInterval(durationSeconds),
                distanceM: resolvedDistance(petID: petID),
                source: .manual,
                healthWorkoutUUID: linkedWorkoutUUID,
                flags: flags,
                note: note,
                events: reconciledEvents(existing: [], anchor: date, end: date.addingTimeInterval(durationSeconds))
            )
            store.saveWalkSession(session)
            removedRestMark = removeRestMarkIfNeeded(petID: petID, dayKey: session.dayKey)
        }
        onSaved?()
        if removedRestMark {
            showRestMarkNotice = true
        } else {
            dismiss()
        }
    }

    private func resolvedDistance(petID: UUID) -> Double {
        if let distanceKm { return distanceKm * 1000 }
        return medianSpeed(petID: petID) * durationSeconds
    }

    /// 这天有「没遛」标记时去掉，不让两种说法并存。去掉过返回 true
    private func removeRestMarkIfNeeded(petID: UUID, dayKey: String) -> Bool {
        if let mark = store.restDayMarks.first(where: { $0.petID == petID && $0.dayKey == dayKey }) {
            store.deleteRestDayMark(id: mark.id)
            return true
        }
        return false
    }

    private func minutesText(_ value: Int) -> String {
        if value >= 60 {
            let hours = value / 60
            let rest = value % 60
            return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分钟"
        }
        return "\(value) 分钟"
    }
}
