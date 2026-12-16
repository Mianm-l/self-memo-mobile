import Foundation
import CoreLocation

/// 用手机定位记一次遛狗（方案 §5.2、§5.3）。CLLocationManager 在主线程创建，回调就在主线程，
/// 和 store 的写法一致，所以不标 @MainActor
final class WalkTrackingManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum TrackingState: Equatable {
        case idle
        case locating     // 已经开始，还没拿到合格定位
        case tracking
    }

    /// 全程没有合格定位，转给手动补录表单（时长已填好）
    struct ManualHandoff: Equatable {
        var petID: UUID
        var startedAt: Date
        var durationSeconds: TimeInterval
    }

    @Published private(set) var state: TrackingState = .idle
    @Published private(set) var petID: UUID?
    @Published private(set) var liveStartedAt: Date?
    @Published private(set) var liveDistanceM: Double = 0
    @Published private(set) var liveSpeedMps: Double = 0
    /// 进行中的路线，抽稀后的点，实时画图用
    @Published private(set) var liveRoute: WalkRoute = WalkRoute(latitude: [], longitude: [], secondOffsets: [])
    @Published private(set) var authorizationDenied = false
    @Published private(set) var lastError: String?
    /// 结束之后要转入手动补录时的交接信息，页面处理完置 nil
    @Published var manualHandoff: ManualHandoff?

    /// 20 分钟没有确认位移就自动结束；满 3 小时强制结束
    static let autoStopSeconds: TimeInterval = WalkImportRules.tailTrimSeconds
    static let maxDurationSeconds: TimeInterval = WalkImportRules.maxDuration
    static let checkpointSeconds: TimeInterval = 30

    private let manager = CLLocationManager()
    private var aggregator = WalkTrackAggregator()
    private let store: PetFeedingStore
    private var sessionID: UUID?
    /// 点「开始」的时刻。拿不到定位时按它算时长，转补录用
    private var requestedAt: Date?
    private var pendingPetID: UUID?
    private var checkpointTimer: Timer?
    private var finishing = false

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
        let timer = Timer(timeInterval: Self.checkpointSeconds, repeats: true) { [weak self] _ in
            self?.checkpoint()
        }
        RunLoop.main.add(timer, forMode: .common)
        checkpointTimer = timer
        state = .locating
    }

    /// 用户点「结束」
    func stop() {
        finish(autoStopped: false, endTime: nil)
    }

    /// 每 30 秒存一次，供崩溃恢复。先重载是为了不覆盖小组件在遛狗期间记的进食：
    /// 跟踪时 App 在后台，不会因为回到前台而自动重载。不走默认的 save() 是因为它每次都会让小组件刷新时间线
    private func checkpoint() {
        guard isActive, let sessionID else { return }
        store.reloadFromDiskIfNewer()
        store.saveWalkSession(currentSession(id: sessionID), reloadWidget: false)
        let live = aggregator.live()
        let now = Date()
        if let lastMovement = live.lastMovementAt, now.timeIntervalSince(lastMovement) >= Self.autoStopSeconds {
            // 回家后忘点结束：结束时间取最后一次确认位移的时间，在家的时间不算进去
            finish(autoStopped: true, endTime: lastMovement)
        } else if let first = live.lastSampleAt, now.timeIntervalSince(first) >= Self.maxDurationSeconds {
            finish(autoStopped: true, endTime: nil)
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
        if let startedAt = summary.startedAt, let endedAt = summary.lastSampleAt {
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
                flags: flags
            )
            store.saveWalkSession(session, route: summary.route.pointCount >= 2 ? summary.route : nil)
        } else {
            // 全程没有合格定位：不保存定位记录，转入手动补录
            store.deleteWalkSession(id: sessionID)
            manualHandoff = ManualHandoff(
                petID: petID,
                startedAt: requestedAt ?? Date(),
                durationSeconds: Date().timeIntervalSince(requestedAt ?? Date())
            )
        }
        reset()
    }

    private func reset() {
        aggregator = WalkTrackAggregator()
        sessionID = nil
        requestedAt = nil
        petID = nil
        liveStartedAt = nil
        liveDistanceM = 0
        liveSpeedMps = 0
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
            source: .tracked
        )
    }

    // MARK: CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isActive, !finishing else { return }
        var gotFirstFix = false
        for location in locations {
            let accepted = aggregator.add(WalkTrackSample(
                time: location.timestamp,
                latitude: location.coordinate.latitude,
                longitude: location.coordinate.longitude,
                accuracy: location.horizontalAccuracy
            ))
            // 第一个合格定位记为开始时间
            if accepted && liveStartedAt == nil {
                liveStartedAt = location.timestamp
                gotFirstFix = true
            }
        }
        if gotFirstFix {
            state = .tracking
        }
        let live = aggregator.live()
        liveDistanceM = live.distanceM
        liveSpeedMps = live.speedMps
        liveRoute = aggregator.route()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 暂时拿不到定位是常态，不算错
        guard (error as? CLError)?.code != .locationUnknown else { return }
        lastError = error.localizedDescription
    }
}
