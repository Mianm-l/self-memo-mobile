import Foundation
import CoreBluetooth

struct DiscoveredCollar: Identifiable, Equatable {
    var id: UUID { peripheralID }
    var peripheralID: UUID
    var name: String
    var rssi: Int
}

// MARK: - 线上数据格式

/// 固件 `CollarRecord` 的 Swift 镜像，12 字节小端打包，字段顺序必须与固件一致
struct CollarRecord: Equatable {
    var uptimeSec: UInt32
    var scratchSec: UInt16
    var shakeCount: UInt16
    var activityPct: UInt8
    var stateFlags: UInt8
    var stepsLow: UInt8
    var crc8: UInt8

    static let byteCount = 12

    /// bit0 = 该分钟以睡眠为主
    var isSleep: Bool { (stateFlags & 0x01) != 0 }
}

/// `INFO` 文本响应的结构化结果
struct CollarInfo: Equatable {
    var firmware: String
    var name: String
    var totalAppended: Int
    var unsynced: Int
    var uptimeSec: UInt32
    var unixTime: UInt32
    var batteryMilliVolt: Int

    /// 设备侧时钟是否已校准（未校时 unixTime 为 0）
    var hasValidClock: Bool { unixTime > 1_600_000_000 }
}

/// 一次同步会话的产出
struct CollarSyncResult {
    var deviceName: String
    var info: CollarInfo?
    var records: [CollarRecord]
    var droppedFrames: Int
    var corruptRecords: Int
    var syncedAt: Date

    var isEmpty: Bool { records.isEmpty }
}

enum CollarSyncError: LocalizedError {
    case bluetoothOff
    case unauthorized
    case unsupported
    case noDeviceFound
    case timeout
    case disconnected
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: return "蓝牙已关闭，请先打开系统蓝牙"
        case .unauthorized: return "未获得蓝牙权限，请到系统设置中开启"
        case .unsupported: return "当前环境不支持蓝牙（模拟器无法同步）"
        case .noDeviceFound: return "附近没有找到项圈，确认项圈已开机且在 5 米内"
        case .timeout: return "同步超时，项圈可能已休眠或距离过远"
        case .disconnected: return "连接被断开，请重试"
        case .protocolError(let text): return text
        }
    }
}

/// 项圈 BLE 客户端：扫描、校时、拉取分钟记录、清空设备缓冲。
///
/// 协议（与 `firmware/src/ble_sync.cpp` 对应）：
/// - Service `FFE0`
/// - CMD     `FFE1` 写入 UTF-8 文本命令：`INFO` / `SYNC` / `CLEAR` / `TIME <unix>`
/// - Status  `FFE2` 通知文本：`INFO ...` / `SYNC DONE n=..` / `OK ...` / `ERR ...`
/// - Data    `FFE3` 通知二进制：`[0xA5][seq:2][n:1][record × n]`
///
/// 设计约束：iOS 无法后台常驻连接，所以一律「前台按需连接、拉完即断」。
final class CollarBLEClient: NSObject, ObservableObject {

    enum Phase: Equatable {
        case idle
        case unsupported
        case unauthorized
        case poweredOff
        case scanning
        case connecting(String)
        case discovering
        case ready(String)
        case syncing
        case finished(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .scanning, .connecting, .discovering, .syncing: return true
            default: return false
            }
        }

        var text: String {
            switch self {
            case .idle: return "未开始搜索"
            case .unsupported: return "当前环境不支持蓝牙（模拟器无法同步）"
            case .unauthorized: return "未获得蓝牙权限，请到系统设置中开启"
            case .poweredOff: return "蓝牙已关闭，请先打开系统蓝牙"
            case .scanning: return "正在搜索附近的项圈…"
            case .connecting(let name): return "正在连接 \(name)…"
            case .discovering: return "正在读取同步通道…"
            case .ready(let name): return "已连接 \(name)"
            case .syncing: return "正在拉取记录…"
            case .finished(let text): return text
            case .failed(let text): return text
            }
        }
    }

    static let serviceUUID = CBUUID(string: "FFE0")
    static let cmdUUID = CBUUID(string: "FFE1")
    static let statusUUID = CBUUID(string: "FFE2")
    static let dataUUID = CBUUID(string: "FFE3")

    /// 项圈广播名前缀，与固件 `PetCollar-%04X` 对应
    static let namePrefix = "PetCollar"

    /// 单次同步最长等待，超过即放弃。正常拉 240 条约 3 秒
    private static let syncTimeout: TimeInterval = 25

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var discovered: [DiscoveredCollar] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var deviceInfo: CollarInfo?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var cmdCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var dataCharacteristic: CBCharacteristic?

    private var shouldScanOnPowerOn = false
    private var autoSync = false
    private var syncCompletion: ((Result<CollarSyncResult, Error>) -> Void)?

    /// 本次扫描到过的外设句柄。`retrievePeripherals` 对刚发现的设备并不可靠，优先用这个表
    private var foundPeripherals: [UUID: CBPeripheral] = [:]

    private var rxBuffer = Data()
    private var collected: [CollarRecord] = []
    private var expectedSeq: UInt16 = 0
    private var droppedFrames = 0
    private var corruptRecords = 0
    private var timeoutTimer: Timer?

    // MARK: - 生命周期

    func startScan() {
        autoSync = false
        discovered.removeAll()
        statusMessage = nil

        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
            shouldScanOnPowerOn = true
            return
        }
        beginScanIfPossible()
    }

    func stopScan() {
        central?.stopScan()
        if case .scanning = phase {
            phase = .idle
        }
    }

    func reset() {
        cancelTimeout()
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        cmdCharacteristic = nil
        statusCharacteristic = nil
        dataCharacteristic = nil
        connectedName = nil
        rxBuffer.removeAll()
        collected.removeAll()
        syncCompletion = nil
        autoSync = false
        phase = .idle
    }

    private func beginScanIfPossible() {
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            phase = .scanning
            central.scanForPeripherals(
                withServices: [Self.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        case .poweredOff: phase = .poweredOff
        case .unauthorized: phase = .unauthorized
        case .unsupported: phase = .unsupported
        default: phase = .idle
        }
    }

    // MARK: - 连接

    func connect(_ collar: DiscoveredCollar) {
        guard let central else { return }
        let target = foundPeripherals[collar.peripheralID]
            ?? central.retrievePeripherals(withIdentifiers: [collar.peripheralID]).first
        guard let target else {
            phase = .failed("无法获取该设备句柄，请重新扫描")
            return
        }
        central.stopScan()
        connectPeripheral(target, name: collar.name)
    }

    private func connectPeripheral(_ target: CBPeripheral, name: String) {
        guard let central else { return }
        peripheral = target
        target.delegate = self
        phase = .connecting(name)
        central.connect(target, options: nil)
    }

    // MARK: - 同步会话

    /// 全自动一次同步：扫描 → 连接 → 校时 → SYNC → CLEAR → 断开。
    /// 已经连上时直接在当前连接上跑，不重复扫描。
    func syncSession(completion: @escaping (Result<CollarSyncResult, Error>) -> Void) {
        syncCompletion = completion
        resetBuffers()

        if let peripheral, peripheral.state == .connected, cmdCharacteristic != nil {
            beginTransfer()
            return
        }

        autoSync = true
        startTimeout()
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
            shouldScanOnPowerOn = true
        } else {
            beginScanIfPossible()
        }
    }

    /// 在当前连接上手动重拉一次，用于「已连接但想刷新」
    func resync(completion: @escaping (Result<CollarSyncResult, Error>) -> Void) {
        syncCompletion = completion
        resetBuffers()
        beginTransfer()
    }

    private func resetBuffers() {
        rxBuffer.removeAll()
        collected.removeAll()
        expectedSeq = 0
        droppedFrames = 0
        corruptRecords = 0
    }

    private func beginTransfer() {
        phase = .syncing
        startTimeout()
        // 主动要一次 INFO：固件连上时虽然会推一次，但那时 Notify 可能还没订阅上。
        // 固件同一时刻只挂一个待办命令，所以 SYNC 要等 INFO 处理完再发。
        sendCommand("INFO")
        sendCommand("TIME \(UInt32(Date().timeIntervalSince1970))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.syncCompletion != nil else { return }
            self.sendCommand("SYNC")
        }
    }

    func sendCommand(_ text: String) {
        guard let peripheral, let characteristic = cmdCharacteristic else { return }
        let data = Data(text.utf8)
        guard !data.isEmpty else { return }
        peripheral.writeValue(data, for: characteristic, type: .withResponse)
    }

    private func startTimeout() {
        cancelTimeout()
        timeoutTimer = Timer.scheduledTimer(withTimeInterval: Self.syncTimeout, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.failSync(CollarSyncError.timeout)
        }
    }

    private func cancelTimeout() {
        timeoutTimer?.invalidate()
        timeoutTimer = nil
    }

    private func failSync(_ error: Error) {
        cancelTimeout()
        let completion = syncCompletion
        syncCompletion = nil
        autoSync = false
        phase = .failed(error.localizedDescription)
        disconnectAfterTransfer()
        completion?(.failure(error))
    }

    private func finishSync() {
        cancelTimeout()
        let result = CollarSyncResult(
            deviceName: connectedName ?? deviceInfo?.name ?? "项圈",
            info: deviceInfo,
            records: collected,
            droppedFrames: droppedFrames,
            corruptRecords: corruptRecords,
            syncedAt: Date()
        )
        let completion = syncCompletion
        syncCompletion = nil
        autoSync = false

        // 数据已经到手机，才允许清空设备缓冲。顺序反了就是永久丢数
        sendCommand("CLEAR")
        phase = .finished("已同步 \(result.records.count) 条记录")

        // 留一点时间让 CLEAR 和最后一条状态发出，再主动断开省电
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.disconnectAfterTransfer()
        }
        completion?(.success(result))
    }

    private func disconnectAfterTransfer() {
        guard let peripheral, let central else { return }
        if peripheral.state != .disconnected {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    // MARK: - 文本状态解析

    private func handleStatus(_ text: String) {
        statusMessage = text
        if text.hasPrefix("INFO ") {
            deviceInfo = Self.parseInfo(text)
            return
        }
        if text.hasPrefix("SYNC DONE") {
            finishSync()
            return
        }
        if text.hasPrefix("ERR ") {
            failSync(CollarSyncError.protocolError("项圈返回错误：\(text)"))
        }
    }

    static func parseInfo(_ text: String) -> CollarInfo {
        var fields: [String: String] = [:]
        for token in text.split(separator: " ") {
            let pair = token.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            fields[String(pair[0])] = String(pair[1])
        }
        return CollarInfo(
            firmware: fields["fw"] ?? "-",
            name: fields["name"] ?? "-",
            totalAppended: Int(fields["total"] ?? "") ?? 0,
            unsynced: Int(fields["unsynced"] ?? "") ?? 0,
            uptimeSec: UInt32(fields["uptime"] ?? "") ?? 0,
            unixTime: UInt32(fields["unix"] ?? "") ?? 0,
            batteryMilliVolt: Int(fields["batt"] ?? "") ?? 0
        )
    }

    // MARK: - 二进制帧解析

    private func handleData(_ data: Data) {
        rxBuffer.append(data)

        while rxBuffer.count >= 4 {
            guard rxBuffer[rxBuffer.startIndex] == 0xA5 else {
                // 丢一个字节重新对齐，防止半帧把后续全部带偏
                rxBuffer.removeFirst()
                continue
            }
            let count = Int(rxBuffer[rxBuffer.startIndex + 3])
            let need = 4 + count * CollarRecord.byteCount
            guard count > 0, rxBuffer.count >= need else { break }

            let frame = [UInt8](rxBuffer.prefix(need))
            rxBuffer.removeFirst(need)
            parseFrame(frame, count: count)
        }
    }

    private func parseFrame(_ frame: [UInt8], count: Int) {
        let seq = UInt16(frame[1]) | (UInt16(frame[2]) << 8)
        if seq != expectedSeq {
            // 允许回绕，只统计真实缺口
            if seq > expectedSeq {
                droppedFrames += Int(seq - expectedSeq)
            }
        }
        expectedSeq = seq &+ 1

        for index in 0..<count {
            let offset = 4 + index * CollarRecord.byteCount
            guard offset + CollarRecord.byteCount <= frame.count else { break }
            let slice = Array(frame[offset..<(offset + CollarRecord.byteCount)])

            let payload = slice[0..<11]
            guard Self.crc8(payload) == slice[11] else {
                corruptRecords += 1
                continue
            }

            let record = CollarRecord(
                uptimeSec: Self.readUInt32(slice, 0),
                scratchSec: Self.readUInt16(slice, 4),
                shakeCount: Self.readUInt16(slice, 6),
                activityPct: slice[8],
                stateFlags: slice[9],
                stepsLow: slice[10],
                crc8: slice[11]
            )
            collected.append(record)
        }
    }

    static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    /// CRC-8/ATM：多项式 0x07，初值 0x00，与固件 `crc8Atm` 一致
    static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 0x00
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : (crc << 1)
            }
        }
        return crc
    }
}

// MARK: - CBCentralManagerDelegate

extension CollarBLEClient: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if shouldScanOnPowerOn {
                shouldScanOnPowerOn = false
                beginScanIfPossible()
            }
        case .poweredOff:
            phase = .poweredOff
            if syncCompletion != nil { failSync(CollarSyncError.bluetoothOff) }
        case .unauthorized:
            phase = .unauthorized
            if syncCompletion != nil { failSync(CollarSyncError.unauthorized) }
        case .unsupported:
            phase = .unsupported
            if syncCompletion != nil { failSync(CollarSyncError.unsupported) }
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = advName ?? peripheral.name ?? ""
        guard name.hasPrefix(Self.namePrefix) else { return }

        let item = DiscoveredCollar(
            peripheralID: peripheral.identifier,
            name: name,
            rssi: RSSI.intValue
        )
        foundPeripherals[peripheral.identifier] = peripheral

        if let index = discovered.firstIndex(where: { $0.peripheralID == item.peripheralID }) {
            discovered[index] = item
        } else {
            discovered.append(item)
            discovered.sort { $0.rssi > $1.rssi }
        }

        // 自动同步只连信号最好的那一台，避免在列表里来回切
        if autoSync, self.peripheral == nil, let best = discovered.first,
           let target = foundPeripherals[best.peripheralID] {
            central.stopScan()
            connectPeripheral(target, name: best.name)
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedName = peripheral.name
        phase = .discovering
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        if syncCompletion != nil {
            failSync(CollarSyncError.protocolError("连接失败：\(error?.localizedDescription ?? "未知原因")"))
            return
        }
        phase = .failed("连接失败：\(error?.localizedDescription ?? "未知原因")")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        cmdCharacteristic = nil
        statusCharacteristic = nil
        dataCharacteristic = nil
        self.peripheral = nil

        // 拉取途中掉线：只有还没拿到完成回调才算失败
        if syncCompletion != nil {
            failSync(CollarSyncError.disconnected)
            return
        }
        if case .finished = phase { return }
        if case .failed = phase { return }
        phase = .idle
    }
}

// MARK: - CBPeripheralDelegate

extension CollarBLEClient: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            if syncCompletion != nil { failSync(error); return }
            phase = .failed("读取服务失败：\(error.localizedDescription)")
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            let message = "该设备不是宠物项圈（缺少 FFE0 服务）"
            if syncCompletion != nil { failSync(CollarSyncError.protocolError(message)); return }
            phase = .failed(message)
            return
        }
        peripheral.discoverCharacteristics([Self.cmdUUID, Self.statusUUID, Self.dataUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            if syncCompletion != nil { failSync(error); return }
            phase = .failed("读取特征值失败：\(error.localizedDescription)")
            return
        }

        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Self.cmdUUID:
                cmdCharacteristic = characteristic
            case Self.statusUUID:
                statusCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            case Self.dataUUID:
                dataCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            default:
                break
            }
        }

        guard cmdCharacteristic != nil, dataCharacteristic != nil else {
            let message = "缺少同步特征值 FFE1/FFE3，固件版本不匹配"
            if syncCompletion != nil { failSync(CollarSyncError.protocolError(message)); return }
            phase = .failed(message)
            return
        }

        phase = .ready(connectedName ?? "项圈")
        if autoSync {
            beginTransfer()
        } else {
            // 手动连上时也校一次时，项圈无 RTC，深睡会漂
            sendCommand("TIME \(UInt32(Date().timeIntervalSince1970))")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error, syncCompletion != nil {
            failSync(CollarSyncError.protocolError("写入命令失败：\(error.localizedDescription)"))
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let data = characteristic.value else { return }

        switch characteristic.uuid {
        case Self.statusUUID:
            guard let text = String(data: data, encoding: .utf8) else { return }
            handleStatus(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case Self.dataUUID:
            handleData(data)
        default:
            break
        }
    }
}
