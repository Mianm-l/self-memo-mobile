import Foundation
import HealthKit
import CoreLocation

/// 「设置手表」里的绑定：哪块表、戴在哪只狗身上、要不要自动导入。存 UserDefaults，不进备份
struct WatchBinding: Equatable {
    /// 健康里这块表的来源标识（来源的 bundleIdentifier）
    var sourceID: String?
    var sourceName: String = ""
    var petID: UUID?
    var autoImport = true

    /// 表和狗都选了才能自动导入
    var isComplete: Bool {
        sourceID != nil && petID != nil
    }

    private static let sourceIDKey = "walk.watch.sourceID"
    private static let sourceNameKey = "walk.watch.sourceName"
    private static let petIDKey = "walk.watch.petID"
    private static let autoImportKey = "walk.watch.autoImport"

    static func load(from defaults: UserDefaults = .standard) -> WatchBinding {
        var binding = WatchBinding()
        binding.sourceID = defaults.string(forKey: sourceIDKey)
        binding.sourceName = defaults.string(forKey: sourceNameKey) ?? ""
        if let text = defaults.string(forKey: petIDKey) {
            binding.petID = UUID(uuidString: text)
        }
        binding.autoImport = defaults.object(forKey: autoImportKey) as? Bool ?? true
        return binding
    }

    func save(to defaults: UserDefaults = .standard) {
        if let sourceID {
            defaults.set(sourceID, forKey: Self.sourceIDKey)
            defaults.set(sourceName, forKey: Self.sourceNameKey)
        } else {
            defaults.removeObject(forKey: Self.sourceIDKey)
            defaults.removeObject(forKey: Self.sourceNameKey)
        }
        defaults.set(petID?.uuidString, forKey: Self.petIDKey)
        defaults.set(autoImport, forKey: Self.autoImportKey)
    }
}

/// 健康里出现过的一块训练设备
struct HealthDevice: Identifiable, Equatable {
    /// 来源的 bundleIdentifier，绑定存的就是它
    let id: String
    let name: String
    let lastWorkoutAt: Date
    let workoutCount: Int
}

/// 已忽略的一条手表训练
struct IgnoredWorkout: Identifiable, Equatable {
    /// 健康里的训练编号
    let id: UUID
    let startedAt: Date
    let endedAt: Date
}

/// 导入规则里不依赖健康 App 的部分，方便测试
enum WalkImportRules {
    /// 结尾连续静止这么久就裁掉。和手机定位的「20 分钟无位移自动结束」是同一条规则，只是事后执行
    static let tailTrimSeconds: TimeInterval = 20 * 60
    /// 训练记录的距离（米）：统计合计优先，取不到（nil 或 <= 0）退回训练总距离。
    /// 实测有手表训练 `statistics(for: .distanceWalkingRunning)` 为 nil，但 `totalDistance` 有值（0.43 km），
    /// 阶段 0 验证页读的就是 `totalDistance`；只读统计会把这种训练当成「没记距离」逼人手动补录
    static func preferredDistanceMeters(statistics: Double?, total: Double?) -> Double? {
        if let statistics, statistics > 0 { return statistics }
        if let total, total > 0 { return total }
        return nil
    }

    /// 裁尾之后的时长上限，和手机定位一致
    static let maxDuration: TimeInterval = 3 * 3600

    /// 心率合理区间（次/分）：超出当无效值丢掉，免得传感器异常值进记录
    static let heartRateRange: ClosedRange<Double> = 25...250

    /// 把健康返回的心率统计规整成汇总：平均值缺失或越界算没有心率；
    /// 最高值越界或低于平均值时退回平均值，保证「最高 ≥ 平均」
    static func heartRateSummary(average: Double?, max: Double?) -> WalkHeartRateSummary? {
        guard let average, average.isFinite, heartRateRange.contains(average) else { return nil }
        let maxValue: Double
        if let max, max.isFinite, heartRateRange.contains(max), max >= average {
            maxValue = max
        } else {
            maxValue = average
        }
        return WalkHeartRateSummary(averageBPM: average, maxBPM: maxValue)
    }

    /// 分段配速的切段长度（米）：按总距离自适应——1 公里以内每 250 米，1–3 公里每 500 米，3 公里以上每公里
    static func splitLengthMeters(totalDistanceM: Double) -> Double {
        if totalDistanceM < 1000 { return 250 }
        if totalDistanceM < 3000 { return 500 }
        return 1000
    }

    /// 最后余下的距离不足这么多米就并进上一段，不单独成段
    static let minimumTailSplitMeters: Double = 25

    /// 当前分段配速算法版本。改了算法（比如时间口径）就加一：旧记录刷新时按新算法重算
    static let paceSplitsVersion = 2

    /// 用训练期间的距离样本切分段配速。每段距离固定（最后一段是余下距离）；
    /// 时间按样本时间戳算：样本内距离随时间线性增加，样本之间的空档、第一条样本之前、最后一条样本之后都算停留
    /// （分别归入下一段 / 第一段 / 最后一段），和平均配速同口径（含停留）。
    /// 给了训练时长（不含自动暂停）就以它为准：样本比训练短，尾巴算停留；样本跨度比训练长（有自动暂停），按比例压缩。
    /// 传了心率样本时顺带算每段平均心率（窗口左闭右开，最后一段含右端点）。
    /// 样本不足 2 条、总距离或总时长非正、或总距离不足一段时返回空，界面只展示平均配速
    static func paceSplits(
        from samples: [WalkDistanceSample],
        heartSamples: [WalkHeartRateSample] = [],
        workoutDuration: TimeInterval? = nil
    ) -> [WalkPaceSplit] {
        let valid = samples
            .filter {
                $0.distanceM.isFinite && $0.distanceM > 0
                    && $0.startSeconds.isFinite && $0.endSeconds.isFinite
                    && $0.endSeconds >= $0.startSeconds
            }
            .sorted { $0.startSeconds < $1.startSeconds }
        guard valid.count >= 2 else { return [] }
        // 样本时间本来就是相对训练开始的；心率样本同样，比较时不用再平移
        var starts: [Double] = []
        var ends: [Double] = []
        var rawStartTimes: [Double] = []
        var rawEndTimes: [Double] = []
        var cumulative = 0.0
        for sample in valid {
            starts.append(cumulative)
            cumulative += sample.distanceM
            ends.append(cumulative)
            rawStartTimes.append(max(sample.startSeconds, 0))
            rawEndTimes.append(max(sample.endSeconds, 0))
        }
        let totalDistance = cumulative
        let rawEnd = rawEndTimes[valid.count - 1]
        let expected = workoutDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // 样本跨度超过训练时长（有自动暂停）时整体压缩到训练时长
        let scale = expected.map { rawEnd > $0 ? $0 / rawEnd : 1 } ?? 1
        let startTimes = rawStartTimes.map { $0 * scale }
        let endTimes = rawEndTimes.map { $0 * scale }
        let totalTime = expected ?? rawEnd
        let step = splitLengthMeters(totalDistanceM: totalDistance)
        guard totalDistance >= step, totalTime > 0 else { return [] }

        /// 累计距离第一次走到 meters 的时刻：落在哪条样本里就在那条样本的时间区间内按距离比例插值
        func time(atDistance meters: Double) -> Double {
            guard meters > 0 else { return 0 }
            if meters >= totalDistance - 0.001 { return totalTime }
            for index in valid.indices where meters <= ends[index] {
                let d0 = starts[index], d1 = ends[index]
                guard d1 > d0 else { return endTimes[index] }
                let ratio = min(max((meters - d0) / (d1 - d0), 0), 1)
                return startTimes[index] + (endTimes[index] - startTimes[index]) * ratio
            }
            return totalTime
        }

        /// 这段时间（相对训练开始）内的平均心率，越界值丢掉；没有样本时为 nil
        func averageHeartRate(from start: Double, to end: Double, isLast: Bool) -> Double? {
            guard !heartSamples.isEmpty else { return nil }
            var sum = 0.0
            var count = 0
            for sample in heartSamples {
                guard sample.bpm.isFinite, heartRateRange.contains(sample.bpm) else { continue }
                let time = sample.timeSeconds * scale
                let inWindow = time >= start && (isLast ? time <= end : time < end)
                if inWindow {
                    sum += sample.bpm
                    count += 1
                }
            }
            guard count > 0 else { return nil }
            return sum / Double(count)
        }

        var splits: [WalkPaceSplit] = []
        var start = 0.0
        var boundary = step
        var startTime = 0.0
        while boundary <= totalDistance + 0.001 {
            // 余下的零头不足 minimumTailSplitMeters 就并进这一段
            let end = totalDistance - boundary < minimumTailSplitMeters ? totalDistance : boundary
            let endTime = time(atDistance: end)
            let isLast = end >= totalDistance
            if end - start > 0, endTime - startTime > 0 {
                splits.append(WalkPaceSplit(
                    distanceM: end - start,
                    durationSeconds: endTime - startTime,
                    averageHeartRate: averageHeartRate(from: startTime, to: endTime, isLast: isLast)
                ))
            }
            start = end
            startTime = endTime
            if isLast { return splits }
            boundary += step
        }
        // 余下的尾段单独成段
        let tailDistance = totalDistance - start
        if tailDistance >= minimumTailSplitMeters {
            let endTime = time(atDistance: totalDistance)
            let duration = endTime - startTime
            if duration > 0 {
                splits.append(WalkPaceSplit(
                    distanceM: tailDistance,
                    durationSeconds: duration,
                    averageHeartRate: averageHeartRate(from: startTime, to: endTime, isLast: true)
                ))
            }
        }
        return splits
    }
    /// 重叠时长达到较短一条的这个比例就自动合并
    static let mergeOverlapRatio = 0.6

    /// 一条手表记录和已有记录的重叠
    struct Overlap {
        var session: WalkSession
        var ratio: Double
    }

    /// 两条记录的重叠时长 ÷ 较短一条的时长；不重叠为 0
    static func overlapRatio(_ a: DateInterval, _ b: DateInterval) -> Double {
        let start = max(a.start, b.start)
        let end = min(a.end, b.end)
        let overlap = end.timeIntervalSince(start)
        guard overlap > 0 else { return 0 }
        return overlap / min(a.duration, b.duration)
    }

    /// 结尾连续静止 20 分钟以上：最后一个样本比最后一次确认位移晚这么久
    static func needsTailTrim(_ summary: WalkTrackSummary) -> Bool {
        guard let lastMovement = summary.lastMovementAt, let lastSample = summary.lastSampleAt else { return false }
        return lastSample.timeIntervalSince(lastMovement) >= tailTrimSeconds
    }

    /// 重叠的记录能不能自动合并。进行中的手机记录、另一条手表记录、重叠不到 60% 的，都要交给用户决定用哪条
    static func needsDecision(_ overlaps: [Overlap]) -> Bool {
        overlaps.contains {
            $0.session.endedAt == nil || $0.session.source == .appleWatch || $0.ratio < mergeOverlapRatio
        }
    }

    /// 并进手表这条时，记下最长一条的来源、距离和备注
    static func longest(_ sessions: [WalkSession], now: Date) -> WalkSession? {
        sessions.max { $0.durationSeconds(now: now) < $1.durationSeconds(now: now) }
    }
}

/// 从 Apple 健康读手表训练。满足条件的自动收进遛狗记录，其余留成候选行等人点（方案 §5.4）。
/// 健康的回调在后台队列，这里统一切回主线程再动 store
final class HealthWorkoutImporter: ObservableObject {
    /// 候选行：没有自动导入的一条训练
    struct Candidate: Identifiable, Equatable {
        enum Reason: Equatable {
            case overlapping     // 和已有记录重叠不到 60%，或和另一条手表记录、进行中的手机记录重叠
            case tooLong         // 裁尾之后仍超过 3 小时
            case noRoute         // 没有合格的路线点，或几乎没有位移
            case noDevice        // 还没选设备，行内要先选导入到哪只狗
        }

        /// 健康里的训练编号
        let id: UUID
        let startedAt: Date
        let endedAt: Date
        /// 健康里记的总距离，没有就为 nil
        let distanceM: Double?
        /// 训练时长（秒）。用 `workout.duration`，不取结束减开始：自动暂停的时间不算在内
        let duration: TimeInterval
        let validPointCount: Int
        let sourceName: String
        let reason: Reason
        /// 行内选的「导入到哪只狗」
        var petID: UUID?
    }

    /// 最近一批自动导入，顶部提示用
    struct ImportNotice: Equatable {
        var startedAts: [Date]
        /// 被合并掉的记录的来源
        var mergedSources: [WalkSource]
    }

    /// 被合并掉的记录，撤销时原样放回
    private struct Batch {
        var importedIDs: [UUID]
        var merged: [WalkSessionDraft]
    }

    private enum Outcome {
        case autoImport(WalkSessionDraft, merged: [WalkSessionDraft])
        case candidate(Candidate)
    }

    /// 一条训练除训练本身外还要读的：路线点 + 训练期间心率 + 分段配速
    private struct WorkoutSamples {
        var route: [WalkTrackSample]
        var heartRate: WalkHeartRateSummary?
        var paceSplits: [WalkPaceSplit]
    }

    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var devices: [HealthDevice] = []
    @Published private(set) var ignored: [IgnoredWorkout] = []
    /// 最近一批自动导入的提示；撤销或关掉之后为 nil
    @Published private(set) var notice: ImportNotice?
    /// 「测试读取」的结果：最近 7 天这块表的训练条数
    @Published private(set) var recentTestCount: Int?
    /// 申请读取权限失败且是侧载签名缺 HealthKit entitlement 时的解释；设置了它，「还没有检测到手表」的常规提示就换成这句
    @Published private(set) var missingEntitlementDiagnosis: String?
    @Published var binding: WatchBinding {
        didSet { binding.save() }
    }

    private let healthStore = HKHealthStore()
    private let store: PetFeedingStore
    private var lastRefreshAt: Date?
    private var lastBatch: Batch?
    /// 这次查到的训练，候选行的操作按编号回来找
    private var workoutsByID: [UUID: HKWorkout] = [:]

    /// 多久以来的训练会被拿来自动导入：和基线的窗口一样长（§8.2），历史记录顺便成了基线
    private static let importLookback: TimeInterval = 35 * 24 * 3600
    /// 设备列表和忽略列表看多久以来的
    private static let deviceLookback: TimeInterval = 90 * 24 * 3600
    private static let refreshInterval: TimeInterval = 60
    private static let maxPendingPerRefresh = 30
    /// 每轮最多给多少条已导入但缺心率或分段配速的旧手表记录回填
    private static let maxWatchBackfillPerRefresh = 20

    private static let readTypes: Set<HKObjectType> = [
        HKObjectType.workoutType(),
        HKSeriesType.workoutRoute(),
        HKQuantityType(.heartRate),
        HKQuantityType(.distanceWalkingRunning),
    ]

    init(store: PetFeedingStore) {
        self.store = store
        binding = WatchBinding.load()
    }

    // MARK: 查健康

    /// 回到前台和打开遛狗页签时调用。两次之间不到 60 秒不重复；force 用于「重新同步」
    func refresh(force: Bool = false) {
        guard HKHealthStore.isHealthDataAvailable(), binding.autoImport else { return }
        if !force, let last = lastRefreshAt, Date().timeIntervalSince(last) < Self.refreshInterval { return }
        lastRefreshAt = Date()
        isRefreshing = true
        healthStore.requestAuthorization(toShare: nil, read: Self.readTypes) { [weak self] _, error in
            DispatchQueue.main.async {
                self?.missingEntitlementDiagnosis = error.flatMap(Self.missingEntitlementDiagnosis)
                self?.queryWorkouts()
            }
        }
    }

    /// 侧载重签没带上 HealthKit entitlement 时，requestAuthorization 的报错就长这样
    /// （AltServer 这类免费重签按 profile 的权限覆盖，注册 App ID 时只开 App Group）。
    /// 识别它，给一句用户能懂的解释，免得照着「权限开关没开」的旧提示瞎折腾
    static func missingEntitlementDiagnosis(for error: Error) -> String? {
        guard error.localizedDescription.localizedCaseInsensitiveContains("entitlement") else { return nil }
        return "这是侧载签名的限制，不是权限开关没开：AltStore 这类免费重签只保留 App Group，不会带上 HealthKit，所以读不了 Apple 健康。要用手表数据得换安装方式（例如付费开发者账号直接签名）；现在先用手机定位记录遛狗。"
    }

    /// 「测试读取」：刷新之后看最近 7 天这块表的训练条数
    func runTestRead() {
        recentTestCount = nil
        refresh(force: true)
    }

    private func queryWorkouts() {
        let predicate = HKQuery.predicateForSamples(
            withStart: Date().addingTimeInterval(-Self.deviceLookback),
            end: nil,
            options: []
        )
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
        let query = HKSampleQuery(sampleType: HKObjectType.workoutType(), predicate: predicate, limit: 500, sortDescriptors: sort) { [weak self] _, samples, _ in
            let workouts = (samples as? [HKWorkout]) ?? []
            DispatchQueue.main.async {
                self?.handle(workouts)
            }
        }
        healthStore.execute(query)
    }

    private func handle(_ samples: [HKWorkout]) {
        let workouts = samples.filter(Self.isOutdoorWalk)
        workoutsByID = [:]
        for workout in workouts {
            workoutsByID[workout.uuid] = workout
        }

        var devicesByID: [String: HealthDevice] = [:]
        for workout in workouts {
            let id = Self.sourceID(of: workout)
            if let existing = devicesByID[id] {
                devicesByID[id] = HealthDevice(
                    id: id,
                    name: existing.name,
                    lastWorkoutAt: max(existing.lastWorkoutAt, workout.startDate),
                    workoutCount: existing.workoutCount + 1
                )
            } else {
                devicesByID[id] = HealthDevice(id: id, name: Self.sourceName(of: workout), lastWorkoutAt: workout.startDate, workoutCount: 1)
            }
        }
        devices = devicesByID.values.sorted { $0.lastWorkoutAt > $1.lastWorkoutAt }

        let dismissed = Set(store.dismissedHealthWorkoutIDs)
        ignored = workouts
            .filter { dismissed.contains($0.uuid) }
            .map { IgnoredWorkout(id: $0.uuid, startedAt: $0.startDate, endedAt: $0.endDate) }

        if let sourceID = binding.sourceID {
            let weekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
            recentTestCount = workouts.filter { Self.sourceID(of: $0) == sourceID && $0.endDate >= weekAgo }.count
        }

        let imported = Set(store.walkSessions.compactMap(\.healthWorkoutUUID))
        let cutoff = Date().addingTimeInterval(-Self.importLookback)
        let pending = workouts.filter { workout in
            workout.endDate >= cutoff
                && !imported.contains(workout.uuid)
                && !dismissed.contains(workout.uuid)
                && (binding.sourceID == nil || Self.sourceID(of: workout) == binding.sourceID)
        }
        processPending(Array(pending.prefix(Self.maxPendingPerRefresh)), index: 0, imported: [], merged: [], candidates: [])

        // 旧版本导入的手表记录没读心率，或分段配速还是旧算法算的：这次查到的训练顺手重算
        let needingBackfill = store.walkSessions.filter { session in
            session.source == .appleWatch
                && (session.averageHeartRate == nil
                    || session.paceSplitsVersion < WalkImportRules.paceSplitsVersion)
                && session.startedAt >= cutoff
                && session.healthWorkoutUUID.flatMap { workoutsByID[$0] } != nil
        }
        if !needingBackfill.isEmpty {
            backfillWatchDetails(
                Array(needingBackfill.prefix(Self.maxWatchBackfillPerRefresh)),
                index: 0,
                heartRates: [:],
                paceSplits: [:],
                splitVersions: [:]
            )
        }
    }

    /// 逐条读路线、判定。读路线是异步的，一条处理完再处理下一条
    private func processPending(
        _ pending: [HKWorkout],
        index: Int,
        imported: [WalkSessionDraft],
        merged: [WalkSessionDraft],
        candidates: [Candidate]
    ) {
        guard index < pending.count else {
            finishRefresh(imported: imported, merged: merged, candidates: candidates)
            return
        }
        let workout = pending[index]
        let staged = imported.map(\.session)
        readSamples(for: workout) { [weak self] samples in
            DispatchQueue.main.async {
                guard let self else { return }
                switch self.classify(
                    workout,
                    samples: samples.route,
                    heartRate: samples.heartRate,
                    paceSplits: samples.paceSplits,
                    staged: staged
                ) {
                case .autoImport(let draft, let mergedAway):
                    self.processPending(
                        pending, index: index + 1,
                        imported: imported + [draft], merged: merged + mergedAway, candidates: candidates
                    )
                case .candidate(let candidate):
                    self.processPending(pending, index: index + 1, imported: imported, merged: merged, candidates: candidates + [candidate])
                }
            }
        }
    }

    private func finishRefresh(imported: [WalkSessionDraft], merged: [WalkSessionDraft], candidates: [Candidate]) {
        isRefreshing = false
        self.candidates = candidates
        guard !imported.isEmpty else { return }
        store.applyWalkImport(imported, removing: merged.map(\.session.id))
        lastBatch = Batch(importedIDs: imported.map(\.session.id), merged: merged)
        notice = ImportNotice(
            startedAts: imported.map(\.session.startedAt).sorted(),
            mergedSources: merged.map(\.session.source)
        )
    }

    // MARK: 判定

    /// 户外步行或徒步。室内步行不算
    private static func isOutdoorWalk(_ workout: HKWorkout) -> Bool {
        switch workout.workoutActivityType {
        case .hiking:
            return true
        case .walking:
            let indoor = workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool ?? false
            return !indoor
        default:
            return false
        }
    }

    /// 训练来自哪块表：来源的 bundleIdentifier 当标识
    private static func sourceID(of workout: HKWorkout) -> String {
        workout.sourceRevision.source.bundleIdentifier
    }

    /// 显示名：设备名优先（在手表 App 里改的名字在这里），没有就用来源的名字
    private static func sourceName(of workout: HKWorkout) -> String {
        workout.device?.name ?? workout.sourceRevision.source.name
    }

    /// 和聚合器的取舍一致：精度合格、数值有限的点才算
    private static func validSamples(in samples: [WalkTrackSample]) -> [WalkTrackSample] {
        samples.filter {
            $0.accuracy >= 0 && $0.accuracy <= WalkTrackConstants.maxAccuracyM
                && $0.latitude.isFinite && $0.longitude.isFinite
        }
    }

    /// 训练记录的距离（米）。见 `WalkImportRules.preferredDistanceMeters`
    static func distanceMeters(of workout: HKWorkout) -> Double? {
        let statistics = workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
            .sumQuantity()?
            .doubleValue(for: HKUnit.meter())
        let total = workout.totalDistance?.doubleValue(for: HKUnit.meter())
        return WalkImportRules.preferredDistanceMeters(statistics: statistics, total: total)
    }

    /// 训练时长（秒）。自动暂停的时段不算在内，和健康 App 显示一致
    private static func duration(of workout: HKWorkout) -> TimeInterval {
        let recorded = workout.duration
        return recorded > 0 ? recorded : workout.endDate.timeIntervalSince(workout.startDate)
    }

    private func makeCandidate(_ workout: HKWorkout, validCount: Int, reason: Candidate.Reason) -> Candidate {
        Candidate(
            id: workout.uuid,
            startedAt: workout.startDate,
            endedAt: workout.endDate,
            distanceM: Self.distanceMeters(of: workout),
            duration: Self.duration(of: workout),
            validPointCount: validCount,
            sourceName: Self.sourceName(of: workout),
            reason: reason,
            petID: binding.petID
        )
    }

    private func classify(
        _ workout: HKWorkout,
        samples: [WalkTrackSample],
        heartRate: WalkHeartRateSummary?,
        paceSplits: [WalkPaceSplit],
        staged: [WalkSession]
    ) -> Outcome {
        let valid = Self.validSamples(in: samples)
        guard binding.isComplete, binding.sourceID == Self.sourceID(of: workout), let petID = binding.petID else {
            return .candidate(makeCandidate(workout, validCount: valid.count, reason: valid.count >= 2 ? .noDevice : .noRoute))
        }
        // 有合格路线点就按路线拼会话；没同步到路线（多半没定位上）也照记，距离用表记的值
        let draft: WalkSessionDraft
        if valid.count >= 2, let routeDraft = makeDraft(workout, petID: petID, valid: valid, heartRate: heartRate, paceSplits: paceSplits) {
            draft = routeDraft
        } else if let distanceOnly = makeDistanceOnlyDraft(workout, petID: petID, heartRate: heartRate, paceSplits: paceSplits) {
            draft = distanceOnly
        } else {
            return .candidate(makeCandidate(workout, validCount: valid.count, reason: .noRoute))
        }
        guard let endedAt = draft.session.endedAt,
              endedAt.timeIntervalSince(draft.session.startedAt) <= WalkImportRules.maxDuration else {
            return .candidate(makeCandidate(workout, validCount: valid.count, reason: .tooLong))
        }

        let interval = DateInterval(start: draft.session.startedAt, end: endedAt)
        let existing = store.walkSessions(for: petID) + staged.filter { $0.petID == petID }
        let overlaps = existing.compactMap { other -> WalkImportRules.Overlap? in
            let ratio = WalkImportRules.overlapRatio(interval, DateInterval(start: other.startedAt, end: other.endedAt ?? endedAt))
            return ratio > 0 ? WalkImportRules.Overlap(session: other, ratio: ratio) : nil
        }
        if WalkImportRules.needsDecision(overlaps) {
            return .candidate(makeCandidate(workout, validCount: valid.count, reason: .overlapping))
        }

        var session = draft.session
        let mergedSessions = overlaps.map(\.session)
        // 重叠达到 60% 的手机或补录记录并进手表这条：记下最长一条的来源、距离和备注
        if let longest = WalkImportRules.longest(mergedSessions, now: endedAt) {
            session.flags.append(.mergedDuplicate)
            session.mergedSource = longest.source
            session.mergedDistanceM = longest.effectiveDistanceM
            session.note = longest.note
        }
        let merged = mergedSessions.map { WalkSessionDraft(session: $0, route: store.route(for: $0.id)) }
        return .autoImport(WalkSessionDraft(session: session, route: draft.route), merged: merged)
    }

    /// 路线点喂给聚合器，裁掉结尾的静止，拼成一条会话。没有有效位移时返回 nil
    private func makeDraft(
        _ workout: HKWorkout,
        petID: UUID,
        valid: [WalkTrackSample],
        heartRate: WalkHeartRateSummary?,
        paceSplits: [WalkPaceSplit]
    ) -> WalkSessionDraft? {
        let aggregator = WalkTrackAggregator()
        valid.forEach { aggregator.add($0) }
        var summary = aggregator.finish()
        var flags: [WalkSessionFlag] = []
        // 结尾连续静止 20 分钟以上：结束时间取最后一次确认位移的时间
        if WalkImportRules.needsTailTrim(summary), let lastMovement = summary.lastMovementAt {
            summary = aggregator.finish(endTime: lastMovement)
            flags.append(.autoStopped)
        }
        if summary.hasVehicle { flags.append(.suspectedVehicle) }
        if summary.hasPoorAccuracy { flags.append(.poorAccuracy) }
        guard let startedAt = summary.startedAt, let endedAt = summary.lastSampleAt,
              summary.distanceM >= WalkTrackConstants.tailMinMeters else {
            return nil
        }
        var session = WalkSession(
            petID: petID,
            startedAt: startedAt,
            dayKey: PetFeedingStore.dayKey(for: startedAt),
            endedAt: endedAt,
            distanceM: summary.distanceM,
            movingSeconds: summary.movingSeconds,
            stopSeconds: summary.stopSeconds,
            stopCount: summary.stopCount,
            speedHistogram: summary.speedHistogram,
            speedByMinute: summary.speedByMinute,
            vehicleMinutes: summary.vehicleMinutes,
            excludedDistanceM: summary.excludedDistanceM,
            source: .appleWatch,
            healthWorkoutUUID: workout.uuid,
            averageHeartRate: heartRate?.averageBPM,
            maxHeartRate: heartRate?.maxBPM,
            paceSplits: paceSplits,
            paceSplitsVersion: WalkImportRules.paceSplitsVersion
        )
        session.flags = flags
        let route = summary.route.pointCount >= 2 ? summary.route : nil
        return WalkSessionDraft(session: session, route: route)
    }

    /// 没同步到路线的训练：距离、起止时间和心率直接用表记的值。夜里、室内或出发太急没锁上定位时，
    /// 手表照样记距离、时长和心率，只是没路线。这种记录没有速度分区、停留统计，时间账本拼不出来，
    /// 挂「无路线」标记，界面按补录样式展示距离、时长、配速和心率。位移太小或没记距离的返回 nil，留给候选行
    private func makeDistanceOnlyDraft(
        _ workout: HKWorkout,
        petID: UUID,
        heartRate: WalkHeartRateSummary?,
        paceSplits: [WalkPaceSplit]
    ) -> WalkSessionDraft? {
        guard let meters = Self.distanceMeters(of: workout), meters >= WalkTrackConstants.tailMinMeters else { return nil }
        var session = WalkSession(
            petID: petID,
            startedAt: workout.startDate,
            dayKey: PetFeedingStore.dayKey(for: workout.startDate),
            endedAt: workout.startDate.addingTimeInterval(Self.duration(of: workout)),
            distanceM: meters,
            source: .appleWatch,
            healthWorkoutUUID: workout.uuid,
            averageHeartRate: heartRate?.averageBPM,
            maxHeartRate: heartRate?.maxBPM,
            paceSplits: paceSplits,
            paceSplitsVersion: WalkImportRules.paceSplitsVersion
        )
        session.flags = [.noRoute]
        return WalkSessionDraft(session: session, route: nil)
    }

    // MARK: 读路线、心率与距离样本

    /// 一条训练的全部路线点 + 训练期间心率 + 分段配速。心率或距离样本读不到不影响路线导入
    private func readSamples(for workout: HKWorkout, completion: @escaping (WorkoutSamples) -> Void) {
        readRouteSamples(for: workout) { [weak self] samples in
            guard let self else {
                completion(WorkoutSamples(route: samples, heartRate: nil, paceSplits: []))
                return
            }
            self.readHeartRate(for: workout) { heartRate in
                self.readPaceSplits(for: workout) { paceSplits in
                    completion(
                        WorkoutSamples(
                            route: samples,
                            heartRate: heartRate,
                            paceSplits: paceSplits
                        )
                    )
                }
            }
        }
    }

    /// 训练期间的距离样本（手表定期记的 distanceWalkingRunning，和训练关联），按开始时间排序，起止时间相对训练开始。
    /// 没同步到路线的训练也能靠它切分段配速；健康里没有样本时返回空，界面退回只显示平均配速
    private func readDistanceSamples(for workout: HKWorkout, completion: @escaping ([WalkDistanceSample]) -> Void) {
        let type = HKQuantityType(.distanceWalkingRunning)
        let predicate = HKQuery.predicateForObjects(from: workout)
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
        let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: sort) { _, samples, _ in
            let origin = workout.startDate
            let mapped = ((samples as? [HKQuantitySample]) ?? []).map { sample in
                WalkDistanceSample(
                    startSeconds: sample.startDate.timeIntervalSince(origin),
                    endSeconds: sample.endDate.timeIntervalSince(origin),
                    distanceM: sample.quantity.doubleValue(for: HKUnit.meter())
                )
            }
            completion(mapped)
        }
        healthStore.execute(query)
    }

    /// 训练期间逐条心率样本，时间相对训练开始，给分段配速算每段平均心率
    private func readHeartRateSamples(for workout: HKWorkout, completion: @escaping ([WalkHeartRateSample]) -> Void) {
        let type = HKQuantityType(.heartRate)
        let predicate = HKQuery.predicateForSamples(
            withStart: workout.startDate,
            end: workout.endDate,
            options: [.strictStartDate, .strictEndDate]
        )
        let sort = [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
        let query = HKSampleQuery(sampleType: type, predicate: predicate, limit: HKObjectQueryNoLimit, sortDescriptors: sort) { _, samples, _ in
            let unit = HKUnit.count().unitDivided(by: .minute())
            let origin = workout.startDate
            let mapped = ((samples as? [HKQuantitySample]) ?? []).map { sample in
                WalkHeartRateSample(
                    timeSeconds: sample.startDate.timeIntervalSince(origin),
                    bpm: sample.quantity.doubleValue(for: unit)
                )
            }
            completion(mapped)
        }
        healthStore.execute(query)
    }

    /// 一条训练的分段配速：距离样本切段，再用训练期间的心率样本补每段平均心率
    private func readPaceSplits(for workout: HKWorkout, completion: @escaping ([WalkPaceSplit]) -> Void) {
        readDistanceSamples(for: workout) { [weak self] distanceSamples in
            guard let self, !distanceSamples.isEmpty else {
                completion([])
                return
            }
            self.readHeartRateSamples(for: workout) { heartSamples in
                completion(WalkImportRules.paceSplits(
                    from: distanceSamples,
                    heartSamples: heartSamples,
                    workoutDuration: Self.duration(of: workout)
                ))
            }
        }
    }

    /// 一条训练的全部路线点，按时间排序。一次训练可能有好几条路线（中途暂停再继续）
    private func readRouteSamples(for workout: HKWorkout, completion: @escaping ([WalkTrackSample]) -> Void) {
        let predicate = HKQuery.predicateForObjects(from: workout)
        let routeQuery = HKAnchoredObjectQuery(
            type: HKSeriesType.workoutRoute(),
            predicate: predicate,
            anchor: nil,
            limit: HKObjectQueryNoLimit
        ) { [weak self] _, samples, _, _, _ in
            let routes = (samples as? [HKWorkoutRoute]) ?? []
            self?.readRoutes(routes, accumulated: [], completion: completion)
        }
        healthStore.execute(routeQuery)
    }

    /// 训练起止时间内的平均 / 最高心率。健康统计一次给出两个值，不用自己攒样本
    private func readHeartRate(for workout: HKWorkout, completion: @escaping (WalkHeartRateSummary?) -> Void) {
        let type = HKQuantityType(.heartRate)
        let predicate = HKQuery.predicateForSamples(
            withStart: workout.startDate,
            end: workout.endDate,
            options: [.strictStartDate, .strictEndDate]
        )
        let query = HKStatisticsQuery(
            quantityType: type,
            quantitySamplePredicate: predicate,
            options: [.discreteAverage, .discreteMax]
        ) { _, statistics, _ in
            let unit = HKUnit.count().unitDivided(by: .minute())
            let average = statistics?.averageQuantity()?.doubleValue(for: unit)
            let maximum = statistics?.maximumQuantity()?.doubleValue(for: unit)
            completion(WalkImportRules.heartRateSummary(average: average, max: maximum))
        }
        healthStore.execute(query)
    }

    /// 给已导入但缺心率或分段配速是旧算法的手表记录回填，全部查完再一次性写入
    private func backfillWatchDetails(
        _ sessions: [WalkSession],
        index: Int,
        heartRates: [UUID: WalkHeartRateSummary],
        paceSplits: [UUID: [WalkPaceSplit]],
        splitVersions: [UUID: Int]
    ) {
        guard index < sessions.count else {
            if !heartRates.isEmpty || !paceSplits.isEmpty || !splitVersions.isEmpty {
                store.applyWalkWatchBackfill(
                    heartRates: heartRates,
                    paceSplits: paceSplits,
                    splitVersions: splitVersions
                )
            }
            return
        }
        let session = sessions[index]
        guard let workoutUUID = session.healthWorkoutUUID, let workout = workoutsByID[workoutUUID] else {
            backfillWatchDetails(sessions, index: index + 1, heartRates: heartRates, paceSplits: paceSplits, splitVersions: splitVersions)
            return
        }
        readHeartRate(for: workout) { [weak self] summary in
            DispatchQueue.main.async {
                guard let self else { return }
                self.readPaceSplits(for: workout) { splits in
                    DispatchQueue.main.async {
                        var nextHeartRates = heartRates
                        if let summary, session.averageHeartRate == nil {
                            nextHeartRates[session.id] = summary
                        }
                        var nextSplits = paceSplits
                        if !splits.isEmpty {
                            nextSplits[session.id] = splits
                        }
                        var nextVersions = splitVersions
                        nextVersions[session.id] = WalkImportRules.paceSplitsVersion
                        self.backfillWatchDetails(
                            sessions,
                            index: index + 1,
                            heartRates: nextHeartRates,
                            paceSplits: nextSplits,
                            splitVersions: nextVersions
                        )
                    }
                }
            }
        }
    }

    private func readRoutes(
        _ routes: [HKWorkoutRoute],
        accumulated: [WalkTrackSample],
        completion: @escaping ([WalkTrackSample]) -> Void
    ) {
        guard let route = routes.first else {
            completion(accumulated.sorted { $0.time < $1.time })
            return
        }
        var collected: [WalkTrackSample] = []
        let query = HKWorkoutRouteQuery(route: route) { [weak self] _, locations, done, _ in
            if let locations {
                collected += locations.map {
                    WalkTrackSample(
                        time: $0.timestamp,
                        latitude: $0.coordinate.latitude,
                        longitude: $0.coordinate.longitude,
                        accuracy: $0.horizontalAccuracy
                    )
                }
            }
            guard done else { return }
            self?.readRoutes(Array(routes.dropFirst()), accumulated: accumulated + collected, completion: completion)
        }
        healthStore.execute(query)
    }

    // MARK: 提示与撤销

    /// 撤销最近一批：删掉导入的记录（训练编号进忽略列表），被合并掉的记录和路线原样放回
    func undoLastImport() {
        guard let batch = lastBatch else { return }
        store.undoWalkImport(importedIDs: batch.importedIDs, restoring: batch.merged)
        lastBatch = nil
        notice = nil
    }

    /// 关掉提示。之后想反悔，在当日记录里删掉那一条，效果相同
    func dismissNotice() {
        lastBatch = nil
        notice = nil
    }

    // MARK: 候选行

    /// 候选行里选了「导入」/「用手表这条」：导入它，删掉和它重叠的旧记录（连同路线）。
    /// petID 由行内算好传入（候选行本身可能还没绑狗）
    func importCandidate(_ candidate: Candidate, petID overridePetID: UUID? = nil) {
        guard let workout = workoutsByID[candidate.id] else { return }
        guard let petID = overridePetID ?? candidate.petID ?? binding.petID else { return }
        readSamples(for: workout) { [weak self] samples in
            DispatchQueue.main.async {
                self?.finishCandidateImport(workout, petID: petID, samples: samples)
            }
        }
    }

    private func finishCandidateImport(_ workout: HKWorkout, petID: UUID, samples: WorkoutSamples) {
        let valid = Self.validSamples(in: samples.route)
        // 和 classify 同一套取舍：有路线按路线拼，没路线用表记的距离直接记
        let draft: WalkSessionDraft
        if valid.count >= 2, let routeDraft = makeDraft(
            workout, petID: petID, valid: valid, heartRate: samples.heartRate, paceSplits: samples.paceSplits
        ) {
            draft = routeDraft
        } else if let distanceOnly = makeDistanceOnlyDraft(
            workout, petID: petID, heartRate: samples.heartRate, paceSplits: samples.paceSplits
        ) {
            draft = distanceOnly
        } else {
            return
        }
        guard let endedAt = draft.session.endedAt else { return }
        let interval = DateInterval(start: draft.session.startedAt, end: endedAt)
        var session = draft.session
        let overlapping = store.walkSessions(for: petID).filter { other in
            guard let otherEnd = other.endedAt else { return false }
            return WalkImportRules.overlapRatio(interval, DateInterval(start: other.startedAt, end: otherEnd)) > 0
        }
        if let longest = WalkImportRules.longest(overlapping, now: endedAt) {
            session.flags.append(.mergedDuplicate)
            session.mergedSource = longest.source
            session.mergedDistanceM = longest.effectiveDistanceM
            session.note = longest.note
        }
        store.applyWalkImport([WalkSessionDraft(session: session, route: draft.route)], removing: overlapping.map(\.id))
        candidates.removeAll { $0.id == workout.uuid }
    }

    /// 候选行里选了「忽略」：训练编号进忽略列表，不再出现
    func dismissCandidate(_ candidate: Candidate) {
        store.dismissHealthWorkout(candidate.id)
        candidates.removeAll { $0.id == candidate.id }
        ignored.insert(IgnoredWorkout(id: candidate.id, startedAt: candidate.startedAt, endedAt: candidate.endedAt), at: 0)
    }

    /// 候选行转补录之后调用：补录的记录带着训练编号，这里只把候选行收走
    func candidateHandled(_ candidate: Candidate) {
        candidates.removeAll { $0.id == candidate.id }
    }

    func restoreIgnored(_ workout: IgnoredWorkout) {
        store.restoreHealthWorkout(workout.id)
        ignored.removeAll { $0.id == workout.id }
    }

    // MARK: 设置手表

    func selectDevice(_ device: HealthDevice) {
        binding.sourceID = device.id
        binding.sourceName = device.name
        refresh(force: true)
    }

    /// 解除绑定：保留已有记录，只停止后续自动导入
    func unbind() {
        binding.sourceID = nil
        binding.sourceName = ""
        candidates = []
    }
}
