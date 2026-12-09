import Foundation
import SwiftUI
import WidgetKit

/// 项圈健康数据本地缓存与服务端中转层客户端。
///
/// 设计要点：
/// - 服务端算基线、App 端只做展示与兜底复算；断网时用本地缓存的 14 天序列自算基线，保证图表可用。
/// - 告警按「同宠同类型 24h 冷却 + 迟滞回退」去重，避免阈值附近反复推送。
/// - 首次启动无设备时进入演示模式，界面不空转；顶部常驻「演示数据」标识，接入真机后自动关闭。
final class PetHealthStore: ObservableObject {

    // MARK: - 持久化结构

    private struct StoragePayload: Codable {
        var devices: [CollarDevice]
        var summaries: [HealthSummary]
        var alerts: [HealthAlert]
        var serverAddress: String
        var accessToken: String
        var demoMode: Bool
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
    @Published var serverAddress: String = ""
    @Published var accessToken: String = ""
    @Published var demoMode: Bool = false
    @Published private(set) var syncState: SyncState = .idle
    @Published var lastErrorMessage: String?

    private var lastLoadedFileModDate: Date?

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601Plain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    init() {
        load()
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

    // MARK: - 拉取数据

    /// 拉取指定宠物的聚合数据。演示模式直接生成本地数据，不访问网络。
    func refresh(petID: UUID) {
        if demoMode {
            applyDemo(petID: petID)
            return
        }

        guard device(for: petID) != nil else {
            syncState = .failed("尚未绑定项圈")
            return
        }

        guard let url = summaryURL(petID: petID) else {
            syncState = .failed("服务器地址无效，请在设置中填写完整地址")
            return
        }

        syncState = .loading
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        if !accessToken.isEmpty {
            request.setValue(accessToken, forHTTPHeaderField: "X-Device-Token")
        }

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }

            if let error {
                DispatchQueue.main.async {
                    self.syncState = .failed(error.localizedDescription)
                    self.lastErrorMessage = error.localizedDescription
                }
                return
            }

            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                DispatchQueue.main.async {
                    self.syncState = .failed("服务端返回 \(http.statusCode)")
                }
                return
            }

            guard let data else {
                DispatchQueue.main.async { self.syncState = .failed("响应为空") }
                return
            }

            guard let summary = Self.decodeSummary(data, petID: petID) else {
                DispatchQueue.main.async { self.syncState = .failed("响应格式无法解析") }
                return
            }

            DispatchQueue.main.async {
                self.apply(summary)
                self.syncState = .success(Date())
            }
        }.resume()
    }

    private func summaryURL(petID: UUID) -> URL? {
        let trimmed = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var base = trimmed
        if !base.lowercased().hasPrefix("http") {
            base = "http://" + base
        }
        while base.hasSuffix("/") { base.removeLast() }
        return URL(string: "\(base)/api/v1/pets/\(petID.uuidString)/health-summary?days=14")
    }

    private static func decodeSummary(_ data: Data, petID: UUID) -> HealthSummary? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = iso8601.date(from: text) { return date }
            if let date = iso8601Plain.date(from: text) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析时间：\(text)"
            )
        }
        if let summary = try? decoder.decode(HealthSummary.self, from: data) {
            return summary
        }
        // 兼容服务端只返回 { "summary": {...} } 包一层的写法
        struct Envelope: Codable { var summary: HealthSummary }
        if let envelope = try? decoder.decode(Envelope.self, from: data) {
            return envelope.summary
        }
        return nil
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

    /// 服务端老版本不返回 daily.sleepMinutes / activityMinutes 时，用当天分段补齐「今天」，
    /// 历史天没有原始数据就留空，不拿随机值或均值伪造趋势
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
                    message: "项圈超过 8 小时没有上报，且未收到关机包。请检查佩戴与电量。"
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
        self.serverAddress = payload.serverAddress
        self.accessToken = payload.accessToken
        self.demoMode = payload.demoMode
        self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func save() {
        guard let url = Self.storageFileURL() else { return }
        let payload = StoragePayload(
            devices: devices,
            summaries: summaries,
            alerts: alerts,
            serverAddress: serverAddress,
            accessToken: accessToken,
            demoMode: demoMode
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: url, options: .atomic)
        self.lastLoadedFileModDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func persistSettings() {
        save()
    }
}
