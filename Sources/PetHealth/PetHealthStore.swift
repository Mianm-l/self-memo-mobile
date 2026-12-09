import Foundation
import SwiftUI
import Combine
import WidgetKit

/// 项圈健康数据仓库：BLE 直连拉取 → 本地分钟记录 → 派生统计与告警。
///
/// 设计要点：
/// - 数据源只有一个：BLE 拉到的 12 字节分钟记录。分段、日聚合、基线、当日 KPI 全部本地推导，
///   不依赖服务端，也就不存在「服务端算法与本地算法不一致」的漂移。
/// - 告警按「同宠同类型 24h 冷却 + 迟滞回退」去重，避免阈值附近反复推送。
/// - 首次启动无设备时进入演示模式，界面不空转；顶部常驻「演示数据」标识，接入真机后自动关闭。
final class PetHealthStore: ObservableObject {

    // MARK: - 持久化结构

    private struct StoragePayload: Codable {
        var devices: [CollarDevice]
        var summaries: [HealthSummary]
        var alerts: [HealthAlert]
        var demoMode: Bool
        /// 按 petID 分桶的分钟记录。旧缓存没有这个字段，解码为 nil
        var minuteRecords: [String: [CollarMinuteRecord]]?
    }

    enum SyncState: Equatable {
        case idle
        case loading
        case success(Date)
        case failed(String)

        var isBusy: Bool { self == .loading }
    }

    // MARK: - Published

    @Published private(set) var devices: [CollarDevice] = []
    @Published private(set) var summaries: [HealthSummary] = []
    @Published private(set) var alerts: [HealthAlert] = []
    @Published var demoMode: Bool = false
    @Published private(set) var syncState: SyncState = .idle
    @Published var lastErrorMessage: String?

    /// BLE 同步客户端。前台按需连接，拉完即断
    let syncClient = CollarBLEClient()

    private var minuteRecords: [String: [CollarMinuteRecord]] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var lastLoadedFileModDate: Date?

    init() {
        load()
        // 把 BLE 客户端的状态变化转发给界面，同步进度才能实时刷新
        syncClient.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    // MARK: - 查询

    func device(for petID: UUID) -> CollarDevice? {
        devices.first(where: { $0.petID == petID })
    }

    func summary(for petID: UUID) -> HealthSummary? {
        summaries.first(where: { $0.petID == petID })
    }

    func alerts(for petID: UUID) -> [HealthAlert] {
        alerts
            .filter { $0.petID == petID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    var unreadAlertCount: Int {
        alerts.filter { !$0.isRead }.count
    }

    /// 没有绑定任何设备时才允许自动进入演示模式
    var shouldOfferDemo: Bool {
        devices.isEmpty
    }

    // MARK: - 绑定 / 解绑

    func bind(deviceID: String, to petID: UUID, displayName: String) {
        // 接入真机后清掉演示设备，避免列表里出现幽灵项圈
        devices.removeAll { $0.id.hasPrefix("DEMO-") }
        if let index = devices.firstIndex(where: { $0.id == deviceID }) {
            devices[index].petID = petID
            if !displayName.isEmpty { devices[index].displayName = displayName }
        } else {
            devices.append(
                CollarDevice(
                    id: deviceID,
                    petID: petID,
                    displayName: displayName,
                    lastSeen: Date(),
                    powerState: .on
                )
            )
        }
        demoMode = false
        save()
    }

    func unbind(petID: UUID) {
        devices.removeAll { $0.petID == petID }
        summaries.removeAll { $0.petID == petID }
        minuteRecords.removeValue(forKey: petID.uuidString)
        save()
    }

    func markAlertsRead(for petID: UUID) {
        var changed = false
        for index in alerts.indices where alerts[index].petID == petID && !alerts[index].isRead {
            alerts[index].isRead = true
            changed = true
        }
        if changed { save() }
    }

    // MARK: - 同步（BLE）

    /// 同步指定宠物的项圈数据。演示模式直接生成本地数据，不碰蓝牙。
    ///
    /// 流程：扫描 `PetCollar-XXXX` → 连接 → 校时 → `SYNC` → 收二进制帧 → `CLEAR` → 断开。
    /// 失败不清空已有缓存，界面继续展示上次的数据，只把错误挂在 syncState 上。
    func refresh(petID: UUID) {
        if demoMode {
            applyDemo(petID: petID)
            return
        }

        guard device(for: petID) != nil else {
            syncState = .failed("尚未绑定项圈")
            return
        }

        guard !syncState.isBusy else { return }
        syncState = .loading

        syncClient.syncSession { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let payload):
                self.applySync(payload, petID: petID)
                self.syncState = .success(Date())
                self.lastErrorMessage = nil
            case .failure(let error):
                let message = error.localizedDescription
                self.syncState = .failed(message)
                self.lastErrorMessage = message
            }
        }
    }

    /// 界面用的同步进度文案，来自 BLE 客户端当前阶段
    var syncStatusText: String { syncClient.phase.text }

    var connectedCollarName: String? { syncClient.connectedName }

    private func applySync(_ result: CollarSyncResult, petID: UUID) {
        let key = petID.uuidString
        let incoming = PetHealthSummaryBuilder.minutes(from: result)

        let merged = PetHealthSummaryBuilder.merge(
            existing: minuteRecords[key] ?? [],
            incoming: incoming
        )

        // 项圈刚开机还没攒满一分钟：只更新设备状态，不拿空摘要覆盖已有曲线
        guard !merged.isEmpty else {
            if let index = devices.firstIndex(where: { $0.petID == petID }) {
                devices[index].lastSeen = Date()
                if let info = result.info, info.batteryMilliVolt > 0 {
                    devices[index].batteryMilliVolt = info.batteryMilliVolt
                }
                if let info = result.info, !info.firmware.isEmpty {
                    devices[index].firmwareVersion = info.firmware
                }
                if devices[index].powerState == .unknown {
                    devices[index].powerState = .on
                }
            }
            save()
            return
        }

        minuteRecords[key] = merged

        var battery: Int?
        if let info = result.info, info.batteryMilliVolt > 0 {
            battery = info.batteryMilliVolt
        }

        let summary = PetHealthSummaryBuilder.summary(
            petID: petID,
            minutes: merged,
            batteryMilliVolt: battery
        )
        apply(summary)

        if let info = result.info, let index = devices.firstIndex(where: { $0.petID == petID }) {
            if !info.firmware.isEmpty { devices[index].firmwareVersion = info.firmware }
        }
        save()
    }

    /// 已缓存的分钟记录，供设置页展示「本机存了多少」
    func minuteRecordCount(for petID: UUID) -> Int {
        minuteRecords[petID.uuidString]?.count ?? 0
    }

    private func apply(_ summary: HealthSummary) {
        var resolved = summary
        if resolved.baseline == nil {
            resolved.baseline = Self.makeBaseline(from: resolved.daily)
        }
        Self.backfillDailyTotals(&resolved)
        if let index = summaries.firstIndex(where: { $0.petID == resolved.petID }) {
            summaries[index] = resolved
        } else {
            summaries.append(resolved)
        }

        if let index = devices.firstIndex(where: { $0.petID == resolved.petID }) {
            if let millivolt = resolved.batteryMilliVolt {
                devices[index].batteryMilliVolt = millivolt
            }
            devices[index].lastSeen = Date()
            devices[index].lastScratchSeconds = resolved.scratchSecondsToday
            if devices[index].powerState == .unknown {
                devices[index].powerState = .on
            }
        }

        evaluateAlerts(for: resolved)
        save()
    }

    // MARK: - 基线（本地兜底复算）

    /// 当天分段有数据、但日聚合桶里睡眠/活动为 0 时，用分段补齐，
    /// 避免「今日有分段、14 天趋势却缺这一天」的视觉断层
    private static func backfillDailyTotals(_ summary: inout HealthSummary) {
        guard !summary.daily.isEmpty, !summary.segments.isEmpty else { return }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: summary.generatedAt)
        guard let index = summary.daily.firstIndex(where: { calendar.isDate($0.day, inSameDayAs: today) }) else {
            return
        }
        if summary.daily[index].sleepMinutes == 0 {
            summary.daily[index].sleepMinutes = summary.sleepMinutesToday
        }
        if summary.daily[index].activityMinutes == 0 {
            summary.daily[index].activityMinutes = summary.activeMinutesToday
        }
    }

    /// median + 1.4826×MAD，σ 设下限避免样本过于一致时阈值塌到中位数上
    static func makeBaseline(from daily: [DailyBehaviorPoint]) -> HealthBaseline? {
        guard daily.count >= 3 else { return nil }
        let scratches = daily.map { Double($0.scratchSeconds) }
        let shakes = daily.map { Double($0.shakeCount) }

        let scratchMedian = median(scratches)
        let scratchSigma = max(robustSigma(scratches, center: scratchMedian), max(5, scratchMedian * 0.12))

        let shakeMedian = median(shakes)
        let shakeSigma = max(robustSigma(shakes, center: shakeMedian), max(1, shakeMedian * 0.15))

        return HealthBaseline(
            scratchMedian: scratchMedian,
            scratchSigma: scratchSigma,
            shakeMedian: shakeMedian,
            shakeSigma: shakeSigma,
            sampleDays: daily.count,
            updatedAt: Date()
        )
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    static func robustSigma(_ values: [Double], center: Double) -> Double {
        guard values.count >= 2 else { return 0 }
        let deviations = values.map { abs($0 - center) }
        return median(deviations) * 1.4826
    }

    // MARK: - 告警评估

    private func evaluateAlerts(for summary: HealthSummary) {
        let petID = summary.petID

        if let baseline = summary.baseline, baseline.sampleDays >= 3 {
            if Double(summary.scratchSecondsToday) > baseline.scratchUpperBound {
                enqueueAlert(
                    petID: petID,
                    kind: .scratchSurge,
                    message: "今日累计抓挠 \(summary.scratchSecondsToday) 秒，高于 14 天基线上限 \(Int(baseline.scratchUpperBound)) 秒。留意耳道、皮肤或跳蚤。"
                )
            }
            if Double(summary.shakeCountToday) > baseline.shakeUpperBound, summary.shakeCountToday >= 8 {
                enqueueAlert(
                    petID: petID,
                    kind: .shakeSurge,
                    message: "今日甩头 \(summary.shakeCountToday) 次，明显高于基线。耳道不适的常见信号。"
                )
            }
            if summary.nightWakeCountLastNight >= 4 {
                enqueueAlert(
                    petID: petID,
                    kind: .nightWake,
                    message: "昨夜睡眠被打断 \(summary.nightWakeCountLastNight) 次，建议观察是否有疼痛或排尿异常。"
                )
            }
        }

        if let collar = device(for: petID) {
            let state = collar.connectionState()
            if state == .offline {
                enqueueAlert(
                    petID: petID,
                    kind: .deviceOffline,
                    message: "项圈超过 8 小时没有同步，且未收到关机包。请把手机靠近项圈同步一次，或检查佩戴与电量。"
                )
            }
            if state == .lowBattery {
                enqueueAlert(
                    petID: petID,
                    kind: .lowBattery,
                    message: "项圈电压 \(collar.batteryText)，请尽快充电。"
                )
            }
        }
    }

    /// 冷却判定：同宠同类型在冷却窗口内只保留一条
    private func enqueueAlert(petID: UUID, kind: HealthAlertKind, message: String) {
        let now = Date()
        let hasRecent = alerts.contains { alert in
            alert.petID == petID
                && alert.kind == kind
                && now.timeIntervalSince(alert.createdAt) < kind.cooldown
        }
        guard !hasRecent else { return }

        let alert = HealthAlert(petID: petID, kind: kind, message: message, createdAt: now)
        alerts.insert(alert, at: 0)
        if alerts.count > 120 {
            alerts = Array(alerts.prefix(120))
        }
        PetHealthPushBridge.shared.scheduleLocalNotification(for: alert)
    }

    // MARK: - 演示数据

    private func applyDemo(petID: UUID) {
        if device(for: petID) == nil {
            devices.append(PetHealthDemoData.device(petID: petID))
        }
        let summary = PetHealthDemoData.summary(for: petID)
        apply(summary)
        syncState = .success(Date())
    }

    // MARK: - 持久化

    func reloadFromDiskIfNewer() {
        guard let url = Self.storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let modDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else {
            return
        }
        if let lastLoadedFileModDate, modDate <= lastLoadedFileModDate { return }
        load()
    }

    private static func storageFileURL() -> URL? {
        let fileManager = FileManager.default
        let baseDir: URL?
        if let groupContainer = TransparentBackgroundStore.appGroupContainerURL {
            baseDir = groupContainer.appendingPathComponent("health", isDirectory: true)
        } else {
            baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("MouseMemoHealth", isDirectory: true)
        }
        guard let dir = baseDir else { return nil }
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pet-health-v1.json")
    }

    private func load() {
        guard let url = Self.storageFileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(StoragePayload.self, from: data) else {
            // 首次启动：无设备、无缓存，默认演示模式，保证界面有内容可看
            self.demoMode = true
            return
        }
        self.devices = payload.devices
        self.summaries = payload.summaries
        self.alerts = payload.alerts
        self.demoMode = payload.demoMode
        self.minuteRecords = payload.minuteRecords ?? [:]
        self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func save() {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(
            devices: devices,
            summaries: summaries,
            alerts: alerts,
            demoMode: demoMode,
            minuteRecords: minuteRecords
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
        self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func persistSettings() {
        save()
    }
}
