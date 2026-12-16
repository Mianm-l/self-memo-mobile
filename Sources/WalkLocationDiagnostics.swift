import Foundation
import CoreLocation

/// 遛狗定位诊断（方案 §6.6）：设置页开关打开后，把原始定位样本与跟踪事件逐行写进临时目录的 JSONL 文件，
/// 用于真机排查「定位不准 / 读不到数据」。默认关闭不写盘；文件只在临时目录，不进备份、全量导出和路线文件。
enum WalkLocationDiagnostics {
    static let enabledKey = "walk.locationDiagnostics.enabled"
    private static let fileName = "walk-location-samples.jsonl"
    private static let maxFileBytes = 4 * 1024 * 1024
    private static let lock = NSLock()
    private static var didPrepareLaunch = false

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// App 启动时清掉上一次的样本（样本文件只在临时目录：启动时和关掉开关时删除）
    static func prepareForLaunch() {
        guard !didPrepareLaunch else { return }
        didPrepareLaunch = true
        reset()
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// 可导出的样本文件；还没写过或开关关闭时为 nil
    static func exportFileURL() -> URL? {
        guard isEnabled else { return nil }
        let url = fileURL
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber, size.intValue > 0 else {
            return nil
        }
        return url
    }

    /// 已记录的原始定位样本条数
    static func sampleCount() -> Int {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").filter { $0.contains("\"type\":\"sample\"") }.count
    }

    /// 记录一条 CoreLocation 原始定位（accepted 表示是否通过聚合器的精度过滤）
    static func record(location: CLLocation, accepted: Bool) {
        guard isEnabled else { return }
        let payload: [String: Any] = [
            "type": "sample",
            "t": location.timestamp.timeIntervalSince1970,
            "lat": location.coordinate.latitude,
            "lon": location.coordinate.longitude,
            "acc": location.horizontalAccuracy,
            "vAcc": location.verticalAccuracy,
            "alt": location.altitude,
            "speed": location.speed,
            "speedAcc": location.speedAccuracy,
            "course": location.course,
            "accepted": accepted,
        ]
        append(payload)
    }

    static func recordEvent(_ name: String, detail: String? = nil) {
        guard isEnabled else { return }
        var payload: [String: Any] = [
            "type": "event",
            "t": Date().timeIntervalSince1970,
            "name": name,
        ]
        if let detail { payload["detail"] = detail }
        append(payload)
    }

    private static var fileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    }

    private static func append(_ payload: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        let url = fileURL
        let fileManager = FileManager.default
        if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber, size.intValue >= maxFileBytes {
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }
        var line = data
        line.append(0x0A)
        if !fileManager.fileExists(atPath: url.path) {
            _ = fileManager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: line)
    }
}
