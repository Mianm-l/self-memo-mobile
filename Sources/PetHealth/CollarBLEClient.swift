import Foundation
import CoreBluetooth

struct DiscoveredCollar: Identifiable, Equatable {
    var id: UUID { peripheralID }
    var peripheralID: UUID
    var name: String
    var rssi: Int
}

/// 项圈 BLE 配网客户端。
///
/// 协议约定（固件侧对应实现）：
/// - Service  `FFE0`
/// - Config   `FFE1`  写入，UTF-8 JSON，分包 ≤ 180 字节
/// - Status   `FFE2`  通知，返回 `OK` / `ERR:<code>`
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
        case sending
        case finished(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .scanning, .connecting, .discovering, .sending: return true
            default: return false
            }
        }

        var text: String {
            switch self {
            case .idle: return "未开始扫描"
            case .unsupported: return "当前环境不支持蓝牙（模拟器无法配网）"
            case .unauthorized: return "未获得蓝牙权限，请到系统设置中开启"
            case .poweredOff: return "蓝牙已关闭，请先打开系统蓝牙"
            case .scanning: return "正在搜索附近的项圈…"
            case .connecting(let name): return "正在连接 \(name)…"
            case .discovering: return "正在读取配网通道…"
            case .ready(let name): return "已连接 \(name)，可下发 Wi-Fi"
            case .sending: return "正在写入配网信息…"
            case .finished(let text): return text
            case .failed(let text): return text
            }
        }
    }

    static let serviceUUID = CBUUID(string: "FFE0")
    static let configUUID = CBUUID(string: "FFE1")
    static let statusUUID = CBUUID(string: "FFE2")

    /// 项圈 BLE 广播名前缀，与固件 `PetCollar-XXXX` 对应
    static let namePrefix = "PetCollar"

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var discovered: [DiscoveredCollar] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var statusMessage: String?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var configCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var pendingChunks: [Data] = []
    private var pendingChunkIndex = 0
    private var pendingCompletionMessage: String = ""
    private var shouldScanOnPowerOn = false

    // MARK: - 扫描

    func startScan() {
        discovered.removeAll()
        statusMessage = nil

        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)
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
        central?.stopScan()
        if let peripheral, peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        configCharacteristic = nil
        statusCharacteristic = nil
        connectedName = nil
        pendingChunks = []
        pendingChunkIndex = 0
        phase = .idle
    }

    private func beginScanIfPossible() {
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            phase = .scanning
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .poweredOff:
            phase = .poweredOff
        case .unauthorized:
            phase = .unauthorized
        case .unsupported:
            phase = .unsupported
        default:
            phase = .idle
        }
    }

    // MARK: - 连接

    func connect(_ collar: DiscoveredCollar) {
        guard let central else { return }
        guard let target = central.retrievePeripherals(withIdentifiers: [collar.peripheralID]).first else {
            phase = .failed("无法获取该设备句柄，请重新扫描")
            return
        }
        central.stopScan()
        peripheral = target
        target.delegate = self
        phase = .connecting(collar.name)
        central.connect(target, options: nil)
    }

    // MARK: - 下发配网

    func sendProvisioning(_ request: CollarProvisioningRequest) {
        guard let peripheral, let characteristic = configCharacteristic else {
            phase = .failed("尚未建立配网通道")
            return
        }

        let payload: Data
        do {
            payload = try request.encoded()
        } catch {
            phase = .failed("配网数据编码失败")
            return
        }

        guard !payload.isEmpty else {
            phase = .failed("配网数据为空")
            return
        }

        pendingChunks = Self.chunk(payload, size: 180)
        pendingChunkIndex = 0
        pendingCompletionMessage = "配网信息已写入，项圈将在 5 秒内重启并尝试联网"
        phase = .sending

        let first = pendingChunks[0]
        peripheral.writeValue(first, for: characteristic, type: .withResponse)
    }

    private static func chunk(_ data: Data, size: Int) -> [Data] {
        guard size > 0 else { return [data] }
        var chunks: [Data] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + size, data.count)
            chunks.append(data.subdata(in: offset..<end))
            offset = end
        }
        return chunks
    }

    private func advanceChunkQueue() {
        guard let peripheral, let characteristic = configCharacteristic else { return }
        pendingChunkIndex += 1
        if pendingChunkIndex < pendingChunks.count {
            peripheral.writeValue(pendingChunks[pendingChunkIndex], for: characteristic, type: .withResponse)
        } else {
            pendingChunks = []
            pendingChunkIndex = 0
            phase = .finished(pendingCompletionMessage)
        }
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
        case .unauthorized:
            phase = .unauthorized
        case .unsupported:
            phase = .unsupported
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
        if let index = discovered.firstIndex(where: { $0.peripheralID == item.peripheralID }) {
            discovered[index] = item
        } else {
            discovered.append(item)
            discovered.sort { $0.rssi > $1.rssi }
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
        phase = .failed("连接失败：\(error?.localizedDescription ?? "未知原因")")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        configCharacteristic = nil
        statusCharacteristic = nil
        if case .finished = phase { return }
        phase = .failed("连接已断开，请重新配对")
    }
}

// MARK: - CBPeripheralDelegate

extension CollarBLEClient: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            phase = .failed("读取服务失败：\(error.localizedDescription)")
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            phase = .failed("该设备不是宠物项圈（缺少 FFE0 服务）")
            return
        }
        peripheral.discoverCharacteristics([Self.configUUID, Self.statusUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            phase = .failed("读取特征值失败：\(error.localizedDescription)")
            return
        }
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Self.configUUID:
                configCharacteristic = characteristic
            case Self.statusUUID:
                statusCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            default:
                break
            }
        }

        if configCharacteristic != nil {
            phase = .ready(connectedName ?? "项圈")
        } else {
            phase = .failed("缺少配网特征值 FFE1，固件版本可能不匹配")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            phase = .failed("写入失败：\(error.localizedDescription)")
            pendingChunks = []
            pendingChunkIndex = 0
            return
        }
        advanceChunkQueue()
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == Self.statusUUID,
              let data = characteristic.value,
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        statusMessage = text
    }
}
