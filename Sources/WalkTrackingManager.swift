import Foundation
import CoreLocation

/// 结束手机定位时的去向：只有确认到位移才存定位记录；全程没拿到合格定位、或合格定位始终没有位移，
/// 都删掉占位会话转手动补录（时长已填好），不再落一条 0 米的空记录
enum WalkTrackingFinishOutcome: Equatable {
    case save
    case handoff(notice: String)

    static let noLocationNotice = "这次没有拿到合格定位，已转手动补录，时长已填好。"
    static let noMovementNotice = "这次没有检测到位移（可能一直在原地，或定位没有更新），已转手动补录，时长已填好。"

    init(summary: WalkTrackSummary) {
        guard let startedAt = summary.startedAt,
              let lastSampleAt = summary.lastSampleAt,
              lastSampleAt > startedAt else {
            self = .handoff(notice: Self.noLocationNotice)
            return
        }
        let movedMeters = summary.distanceM + summary.excludedDistanceM
        if summary.lastMovementAt == nil || movedMeters < WalkTrackConstants.tailMinMeters {
            self = .handoff(notice: Self.noMovementNotice)
        } else {
            self = .save
        }
    }
}

/// 用手机定位记一次遛狗（方案 §5.2、§5.3）。CLLocationManager 在主线程创建，回调就在主线程，
/// 和 store 的写法一致，所以不标 @MainActor
final class WalkTrackingManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum TrackingState: Equatable {
        case idle
        case locating     // 已经开始，还没拿到合格定位
        case tracking
    }

    /// 全程没有可用定位，转给手动补录表单（时长已填好）
    struct ManualHandoff: Equatable {
        var petID: UUID
        var startedAt: Date
        var durationSeconds: TimeInterval
        /// 转补录的原因说明，补录表单顶部展示
        var notice: String? = nil
    }

    @Published private(set) var state: TrackingState = .idle
    @Published private(set) var petID: UUID?
    @Published private(set) var liveStartedAt: Date?
    @Published private(set) var liveDistanceM: Double = 0
    @Published private(set) var liveSpeedMps: Double = 0
    /// 最近一个合格定位的水平精度（米）
    @Published private(set) var liveAccuracyM: Double?
    /// 连续定位坐标几乎不动达到阈值：可能信号弱，或系统给的是缓存定位
    @Published private(set) var locationStale = false
    /// 进行中的路线，抽稀后的点，实时画图用
    @Published private(set) var liveRoute: WalkRoute = WalkRoute(latitude: [], longitude: [], secondOffsets: [])
    @Published private(set) var authorizationDenied = false
    @Published private(set) var lastError: String?
    /// 结束之后要转入手动补录时的交接信息，页面处理完置 nil
    @Published var manualHandoff: ManualHandoff?
    /// 进行中记录的如厕标记
    @Published private(set) var liveEvents: [WalkEvent] = []
    /// 进行中记录的照片编号
    @Published private(set) var livePhotoIDs: [UUID] = []

    /// 20 分钟没有确认位移就自动结束；满 3 小时强制结束
    static let autoStopSeconds: TimeInterval = WalkImportRules.tailTrimSeconds
    static let maxDurationSeconds: TimeInterval = WalkImportRules.maxDuration
    static let checkpointSeconds: TimeInterval = 30
    /// 坐标连续这么久几乎不动就提示「位置未更新」（真实 GPS 静止时也会有几米抖动，几乎不动通常是缓存/粗定位）
    static let staleSeconds: TimeInterval = 45

    private let manager = CLLocationManager()
    private var aggregator = WalkTrackAggregator()
    private let store: PetFeedingStore
    private var sessionID: UUID?
    /// 点「开始」的时刻。拿不到定位时按它算时长，转补录用
    private var requestedAt: Date?
    private var pendingPetID: UUID?
    private var checkpointTimer: Timer?
    private var finishing = false
    private var lastRawFix: (latitude: Double, longitude: Double)?
    private var frozenSince: Date?
    /// 最近一个合格定位的坐标，标记如厕时附上
    private var lastCoordinate: CLLocationCoordinate2D?
    /// 锁屏实时活动上次推送的内容：没变化就不重复推
    private var lastSentLiveState: WalkActivityAttributes.ContentState?

    init(store: PetFeedingStore) {
        self.store = store
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .fitness
        manager.distanceFilter = kCLDistanceFilterNone
        // 否则 iOS 判定静止后会停掉定位，且不会自己恢复
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    private var isActive: Bool {
        state != .idle
    }

    // MARK: 开始与结束

    /// 点「开始遛狗」。没决定过权限时先弹系统授权，通过后才开始；被拒时 authorizationDenied 置 true
    func start(petID: UUID) {
        guard !isActive else { return }
        authorizationDenied = false
        lastError = nil
        self.petID = petID
        switch manager.authorizationStatus {
        case .notDetermined:
            pendingPetID = petID
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        default:
            self.petID = nil
            authorizationDenied = true
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        WalkLocationDiagnostics.recordEvent("authorization", detail: "status=\(manager.authorizationStatus.rawValue)")
        guard !isActive, let pendingPetID else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            self.pendingPetID = nil
            begin()
        case .denied, .restricted:
            self.pendingPetID = nil
            self.petID = nil
            authorizationDenied = true
        default:
            break
        }
    }

    /// 立即写入一条 endedAt 为空的会话并开启后台定位。拿到第一个合格定位之前，等待的时间不计入
    private func begin() {
        guard let petID else { return }
        let now = Date()
        requestedAt = now
        finishing = false
        liveAccuracyM = nil
        locationStale = false
        lastRawFix = nil
        frozenSince = nil
        lastCoordinate = nil
        lastSentLiveState = nil
        liveEvents = []
        livePhotoIDs = []
        aggregator = WalkTrackAggregator()
        let session = WalkSession(
            petID: petID,
            startedAt: now,
            dayKey: PetFeedingStore.dayKey(for: now),
            source: .tracked
        )
        sessionID = session.id
        store.saveWalkSession(session, reloadWidget: false)
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        WalkLocationDiagnostics.recordEvent(
            "begin",
            detail: "auth=\(manager.authorizationStatus.rawValue) background=\(manager.allowsBackgroundLocationUpdates) accuracy=\(manager.desiredAccuracy)"
        )
        let timer = Timer(timeInterval: Self.checkpointSeconds, repeats: true) { [weak self] _ in
            self?.checkpoint()
        }
        RunLoop.main.add(timer, forMode: .common)
        checkpointTimer = timer
        state = .locating
        startLiveActivity()
    }

    /// 用户点「结束」
    func stop() {
        finish(autoStopped: false, endTime: nil)
    }

    // MARK: 进行中标记与拍照

    /// 进行中标记一次如厕
    func markEvent(_ kind: WalkEventKind, consistency: WalkPoopConsistency? = nil) {
        guard isActive else { return }
        let event = WalkEvent(
            kind: kind,
            timestamp: Date(),
            latitude: lastCoordinate?.latitude,
            longitude: lastCoordinate?.longitude,
            consistency: kind == .poop ? consistency : nil
        )
        liveEvents.append(event)
        checkpointNow()
    }

    /// 修改进行中最近一次排便的性状；传 nil 可取消标记
    func updateLastPoopConsistency(_ consistency: WalkPoopConsistency?) {
        guard isActive, let index = liveEvents.lastIndex(where: { $0.kind == .poop }) else { return }
        liveEvents[index].consistency = consistency
        checkpointNow()
    }

    /// 撤销进行中的最后一个同类标记
    func removeLastEvent(_ kind: WalkEventKind) {
        guard isActive, let index = liveEvents.lastIndex(where: { $0.kind == kind }) else { return }
        liveEvents.remove(at: index)
        checkpointNow()
    }

    /// 给进行中的记录加一张照片（已压缩的 JPEG 数据）
    @discardableResult
    func addPhoto(data: Data) -> UUID? {
        guard isActive else { return nil }
        let photoID = UUID()
        guard store.writeWalkPhoto(data, for: photoID) else { return nil }
        livePhotoIDs.append(photoID)
        checkpointNow()
        return photoID
    }

    /// 立即把当前进行中的会话写入磁盘（事件/照片改动后调用）
    private func checkpointNow() {
        guard isActive, let sessionID else { return }
        store.reloadFromDiskIfNewer()
        store.saveWalkSession(currentSession(id: sessionID), reloadWidget: false)
    }

    /// 每 30 秒存一次，供崩溃恢复。先重载是为了不覆盖小组件在遛狗期间记的进食：
    /// 跟踪时 App 在后台，不会因为回到前台而自动重载。不走默认的 save() 是因为它每次都会让小组件刷新时间线
    private func checkpoint() {
        guard isActive, let sessionID else { return }
        store.reloadFromDiskIfNewer()
        store.saveWalkSession(currentSession(id: sessionID), reloadWidget: false)
        updateLiveActivity()
        let live = aggregator.live()
        let now = Date()
        // 从没确认过位移时以开始时间起算，否则一直原地不动会拖到 3 小时才结束
        if let reference = live.lastMovementAt ?? live.startedAt, now.timeIntervalSince(reference) >= Self.autoStopSeconds {
            // 回家后忘点结束：结束时间取最后一次确认位移的时间，在家的时间不算进去
            finish(autoStopped: true, endTime: live.lastMovementAt)
        } else if let first = live.lastSampleAt, now.timeIntervalSince(first) >= Self.maxDurationSeconds {
            finish(autoStopped: true, endTime: nil)
        }
    }

    // MARK: 锁屏实时活动（v3.5 §5.5）

    /// 卡片内容：名字/表情用开始时锁定的宠物，分区按这只宠物的强度档算（与记录页 livePanel 同口径）
    private var livePayload: WalkLiveActivityManager.Payload {
        let pet = store.pets.first { $0.id == petID }
        let profile = WalkIntensityProfile(pet: pet, now: Date())
        return WalkLiveActivityManager.Payload(
            petName: pet?.name ?? "狗狗",
            petEmoji: pet?.species.emoji ?? "🐾",
            startedAt: liveStartedAt,
            distanceM: liveDistanceM,
            speedMps: liveSpeedMps,
            zone: WalkLiveActivityManager.liveZone(speedMps: liveSpeedMps, profile: profile),
            isStale: locationStale,
            accentHex: WalkLiveAccent.storedHex)
    }

    /// ActivityKit 要求前台启动；begin 只会从界面交互路径进来（点开始 / 授权回调），满足
    private func startLiveActivity() {
        lastSentLiveState = nil
        guard WalkLiveActivityManager.areActivitiesEnabled else { return }
        let payload = livePayload
        lastSentLiveState = WalkLiveActivityManager.makeContentState(payload)
        Task { @MainActor in
            try? await WalkLiveActivityManager.startOrRefresh(payload: payload)
        }
    }

    /// 只有首合格定位、冻结翻转由事件驱动，其余统计每 30 秒随 checkpoint 推一次；内容没变化就不推
    private func updateLiveActivity() {
        guard WalkLiveActivityManager.areActivitiesEnabled, isActive else { return }
        let state = WalkLiveActivityManager.makeContentState(livePayload)
        guard state != lastSentLiveState else { return }
        lastSentLiveState = state
        Task { @MainActor in
            await WalkLiveActivityManager.push(state)
        }
    }

    /// save / 转补录 / 自动结束都从 finish 走，收卡片放 finish 里一处覆盖
    private func endLiveActivity() {
        lastSentLiveState = nil
        Task { @MainActor in
            await WalkLiveActivityManager.endAll()
        }
    }

    private func finish(autoStopped: Bool, endTime: Date?) {
        guard isActive, let sessionID, let petID else { return }
        finishing = true
        checkpointTimer?.invalidate()
        checkpointTimer = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false

        let summary = aggregator.finish(endTime: endTime)
        let outcome = WalkTrackingFinishOutcome(summary: summary)
        WalkLocationDiagnostics.recordEvent("finish", detail: diagnosticsDetail(summary: summary, outcome: outcome, autoStopped: autoStopped))
        endLiveActivity()
        switch outcome {
        case .save:
            guard let startedAt = summary.startedAt, let endedAt = summary.lastSampleAt else {
                reset()
                return
            }
            var flags: [WalkSessionFlag] = []
            if summary.hasVehicle { flags.append(.suspectedVehicle) }
            if summary.hasPoorAccuracy { flags.append(.poorAccuracy) }
            if autoStopped { flags.append(.autoStopped) }
            let session = WalkSession(
                id: sessionID,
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
                source: .tracked,
                flags: flags,
                events: liveEvents,
                photoIDs: livePhotoIDs
            )
            store.saveWalkSession(session, route: summary.route.pointCount >= 2 ? summary.route : nil)
        case .handoff(let notice):
            // 全程没有合格定位，或合格定位始终没有确认到位移：不保存定位记录，转入手动补录
            store.deleteWalkSession(id: sessionID)
            manualHandoff = ManualHandoff(
                petID: petID,
                startedAt: requestedAt ?? Date(),
                durationSeconds: Date().timeIntervalSince(requestedAt ?? Date()),
                notice: notice
            )
        }
        reset()
    }

    /// 结束时的汇总摘要，写进定位诊断文件，方便离线判断是原地没动还是定位被冻住
    private func diagnosticsDetail(summary: WalkTrackSummary, outcome: WalkTrackingFinishOutcome, autoStopped: Bool) -> String {
        let started = summary.startedAt.map { String(format: "%.0f", $0.timeIntervalSince1970) } ?? "nil"
        let lastSample = summary.lastSampleAt.map { String(format: "%.0f", $0.timeIntervalSince1970) } ?? "nil"
        let lastMovement = summary.lastMovementAt.map { String(format: "%.0f", $0.timeIntervalSince1970) } ?? "nil"
        let result: String
        switch outcome {
        case .save: result = "save"
        case .handoff: result = "handoff"
        }
        return String(
            format: "outcome=%@ distance=%.1f excluded=%.1f moving=%.0f stop=%.0f stops=%d routePoints=%d autoStopped=%@ start=%@ lastSample=%@ lastMovement=%@",
            result,
            summary.distanceM,
            summary.excludedDistanceM,
            summary.movingSeconds,
            summary.stopSeconds,
            summary.stopCount,
            summary.route.pointCount,
            autoStopped ? "true" : "false",
            started,
            lastSample,
            lastMovement
        )
    }

    private func reset() {
        aggregator = WalkTrackAggregator()
        sessionID = nil
        requestedAt = nil
        petID = nil
        liveStartedAt = nil
        liveDistanceM = 0
        liveSpeedMps = 0
        liveAccuracyM = nil
        locationStale = false
        lastRawFix = nil
        frozenSince = nil
        lastCoordinate = nil
        lastSentLiveState = nil
        liveEvents = []
        livePhotoIDs = []
        liveRoute = WalkRoute(latitude: [], longitude: [], secondOffsets: [])
        finishing = false
        state = .idle
    }

    private func currentSession(id: UUID) -> WalkSession {
        let live = aggregator.live()
        let startedAt = live.startedAt ?? requestedAt ?? Date()
        return WalkSession(
            id: id,
            petID: petID ?? UUID(),
            startedAt: startedAt,
            dayKey: PetFeedingStore.dayKey(for: startedAt),
            source: .tracked,
            events: liveEvents,
            photoIDs: livePhotoIDs
        )
    }

    // MARK: CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isActive, !finishing else { return }
        let staleBefore = locationStale
        var gotFirstFix = false
        var lastAcceptedAccuracy: Double?
        for location in locations {
            let accepted = aggregator.add(WalkTrackSample(
                time: location.timestamp,
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                accuracy: location.horizontalAccuracy
            ))
            WalkLocationDiagnostics.record(location: location, accepted: accepted)
            guard accepted else { continue }
            lastAcceptedAccuracy = location.horizontalAccuracy
            lastCoordinate = location.coordinate
            // 第一个合格定位记为开始时间
            if liveStartedAt == nil {
                liveStartedAt = location.timestamp
                gotFirstFix = true
            }
            updateStaleState(with: location)
        }
        if let lastAcceptedAccuracy {
            liveAccuracyM = lastAcceptedAccuracy
        }
        if gotFirstFix {
            state = .tracking
        }
        let live = aggregator.live()
        liveDistanceM = live.distanceM
        liveSpeedMps = live.speedMps
        liveRoute = aggregator.route()
        // 首个合格定位（开始计时）或定位冻结翻转才推送；普通样本等 30 秒 checkpoint
        if gotFirstFix || locationStale != staleBefore {
            updateLiveActivity()
        }
    }

    /// 连续合格定位的坐标几乎不动（1 米以内）超过阈值，提示位置可能没有更新
    private func updateStaleState(with location: CLLocation) {
        let latitude = location.coordinate.latitude
        let longitude = location.coordinate.longitude
        if let last = lastRawFix {
            let moved = distanceMeters(last.latitude, last.longitude, latitude, longitude)
            if moved < 1.0 {
                if frozenSince == nil { frozenSince = location.timestamp }
            } else {
                frozenSince = nil
            }
        } else {
            frozenSince = nil
        }
        lastRawFix = (latitude, longitude)
        if let frozenSince {
            locationStale = location.timestamp.timeIntervalSince(frozenSince) >= Self.staleSeconds
        } else {
            locationStale = false
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let code = (error as? CLError)?.code.rawValue ?? -1
        WalkLocationDiagnostics.recordEvent("error", detail: "code=\(code) \(error.localizedDescription)")
        // 暂时拿不到定位是常态，不算错
        guard (error as? CLError)?.code != .locationUnknown else { return }
        lastError = error.localizedDescription
    }
}
