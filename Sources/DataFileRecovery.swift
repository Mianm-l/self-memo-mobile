import Foundation

/// 数据文件的保护措施：文件读不出时改名留档、保存失败时留下记录、覆盖导入前的快照目录。
/// 只依赖 Foundation，主 App 与小组件共用
enum DataFileRecovery {
    /// 快照目录的保留时长，超过后由各 store 启动时清理
    static let snapshotLifetime: TimeInterval = 7 * 24 * 60 * 60

    // MARK: - 读不出的数据文件

    /// 文件存在但读取或解码失败时调用：改名为「原文件名.corrupt-时间戳」留在原目录，并记下提示。
    /// 返回留档后的文件名；文件不存在或改名失败时返回 nil
    @discardableResult
    static func quarantineUnreadableFile(at url: URL, moduleName: String) -> String? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: url.path) else { return nil }

        let stamp = timestampString(from: Date())
        var targetURL = url.appendingPathExtension("corrupt-\(stamp)")
        if fileManager.fileExists(atPath: targetURL.path) {
            targetURL = url.appendingPathExtension("corrupt-\(stamp)-\(UUID().uuidString.prefix(8))")
        }
        do {
            try fileManager.moveItem(at: url, to: targetURL)
        } catch {
            return nil
        }

        var notices = unreadableNotices()
        notices[moduleName] = targetURL.lastPathComponent
        save(notices, forKey: unreadableNoticesKey)
        return targetURL.lastPathComponent
    }

    /// 已留档的读不出文件（模块名 → 留档后的文件名）
    static func unreadableNotices() -> [String: String] {
        dictionary(forKey: unreadableNoticesKey)
    }

    static func clearUnreadableNotice(forModule moduleName: String) {
        var notices = unreadableNotices()
        guard notices.removeValue(forKey: moduleName) != nil else { return }
        save(notices, forKey: unreadableNoticesKey)
    }

    // MARK: - 保存失败

    /// 某模块保存失败时记下原因；传 nil 表示该模块已恢复，清除记录
    static func setSaveFailure(_ message: String?, forModule moduleName: String) {
        var failures = saveFailures()
        // 绝大多数保存都成功，没有待清除的记录时不写磁盘
        guard let message else {
            if failures.removeValue(forKey: moduleName) != nil {
                save(failures, forKey: saveFailureKey)
            }
            return
        }
        failures[moduleName] = message
        save(failures, forKey: saveFailureKey)
    }

    /// 当前保存失败的模块（模块名 → 失败原因）
    static func saveFailures() -> [String: String] {
        dictionary(forKey: saveFailureKey)
    }

    // MARK: - 快照目录

    /// 新建快照目录的名字：前缀 + 时间戳 + 短随机串，按名字排序即按时间排序
    static func snapshotDirectoryName(prefix: String) -> String {
        "\(prefix)\(timestampString(from: Date()))-\(UUID().uuidString.prefix(4))"
    }

    /// 清理 parent 目录下以 prefix 开头的快照目录：
    /// keepingOnlyLatest 为 true 时只保留最新一份，否则只删除超过 snapshotLifetime 的
    static func purgeSnapshots(in parent: URL, prefix: String, keepingOnlyLatest: Bool) {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else {
            return
        }
        let snapshots = items
            .filter { $0.hasDirectoryPath && $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        for (index, dir) in snapshots.enumerated() {
            if keepingOnlyLatest && index != snapshots.count - 1 {
                try? fileManager.removeItem(at: dir)
                continue
            }
            if let created = creationDate(ofSnapshotDirectoryName: dir.lastPathComponent, prefix: prefix),
               Date().timeIntervalSince(created) > snapshotLifetime {
                try? fileManager.removeItem(at: dir)
            }
        }
    }

    // MARK: - Private

    private static let unreadableNoticesKey = "dataFileRecovery.unreadableNotices"
    private static let saveFailureKey = "dataFileRecovery.saveFailure"

    private static func dictionary(forKey key: String) -> [String: String] {
        UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    private static func save(_ dictionary: [String: String], forKey key: String) {
        UserDefaults.standard.set(dictionary, forKey: key)
    }

    /// 形如 20261215-093012，用日历拆分量而不是 DateFormatter，避免语言环境和线程问题
    private static func timestampString(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            Int32(parts.year ?? 0),
            Int32(parts.month ?? 0),
            Int32(parts.day ?? 0),
            Int32(parts.hour ?? 0),
            Int32(parts.minute ?? 0),
            Int32(parts.second ?? 0)
        )
    }

    /// 从「前缀 + 时间戳 + 短随机串」的目录名里取创建时间，解析不了时返回 nil（调用方保留不删）
    private static func creationDate(ofSnapshotDirectoryName name: String, prefix: String) -> Date? {
        guard name.hasPrefix(prefix) else { return nil }
        let fields = name.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count >= 2,
              fields[0].count == 8,
              fields[1].count >= 6,
              let year = Int(fields[0].prefix(4)),
              let month = Int(fields[0].dropFirst(4).prefix(2)),
              let day = Int(fields[0].dropFirst(6).prefix(2)),
              let hour = Int(fields[1].prefix(2)),
              let minute = Int(fields[1].dropFirst(2).prefix(2)),
              let second = Int(fields[1].dropFirst(4).prefix(2)) else {
            return nil
        }
        return Calendar.current.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        ))
    }
}
