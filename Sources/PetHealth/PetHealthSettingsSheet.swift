import SwiftUI

/// 健康监测设置：同步状态、演示模式、通知权限、已绑定设备管理
struct PetHealthSettingsSheet: View {

    @ObservedObject var store: PetHealthStore
    var pets: [PetProfile]

    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var pushBridge = PetHealthPushBridge.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("蓝牙状态")
                        Spacer()
                        Text(store.syncStatusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    if case .success(let date) = store.syncState {
                        HStack {
                            Text("上次同步")
                            Spacer()
                            Text(Self.timeFormatter.string(from: date))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if case .failed(let message) = store.syncState {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(Color(hex: "#EF4444"))
                    }
                } header: {
                    Text("同步")
                } footer: {
                    Text("项圈不联网。打开健康页时 App 会主动连一次，把设备里攒的分钟记录拉到手机上；拉完立刻断开，不维持连接。")
                }

                Section {
                    Toggle("演示数据", isOn: Binding(
                        get: { store.demoMode },
                        set: { newValue in
                            store.demoMode = newValue
                            store.persistSettings()
                        }
                    ))
                } header: {
                    Text("数据来源")
                } footer: {
                    Text("开启后使用本地生成的示例曲线，仅用于预览界面。绑定真实项圈会自动关闭。")
                }

                Section {
                    HStack {
                        Text("通知权限")
                        Spacer()
                        Text(pushBridge.authorizationGranted ? "已授权" : "未授权")
                            .foregroundStyle(pushBridge.authorizationGranted ? Color(hex: "#10B981") : .secondary)
                    }
                    if !pushBridge.authorizationGranted {
                        Button("请求通知权限") {
                            pushBridge.requestAuthorization()
                        }
                    }
                } header: {
                    Text("异常提醒")
                } footer: {
                    Text("没有服务端，所以提醒只能在本机弹：App 在前台或刚同步完时会立即提示，App 完全退出时收不到推送。")
                }

                Section {
                    if store.devices.isEmpty {
                        Text("尚未绑定任何项圈")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.devices) { device in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(petName(for: device.petID))
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(device.connectionState().label)
                                        .font(.caption2)
                                        .foregroundStyle(Color(hex: device.connectionState().colorHex))
                                }
                                Text("\(device.id) · 固件 \(device.firmwareVersion) · \(device.batteryText)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if let petID = device.petID {
                                    Text("本机缓存 \(store.minuteRecordCount(for: petID)) 分钟记录（约 \(store.minuteRecordCount(for: petID) / 60) 小时）")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                if let petID = store.devices[index].petID {
                                    store.unbind(petID: petID)
                                }
                            }
                        }
                    }
                } header: {
                    Text("已绑定设备")
                } footer: {
                    Text("左滑可解绑。解绑只清除本机记录，项圈里的数据不受影响，重新绑定后能再拉回来。")
                }

                Section {
                    infoRow("BLE 服务", "FFE0")
                    infoRow("命令特征", "FFE1（写入文本）")
                    infoRow("状态特征", "FFE2（通知文本）")
                    infoRow("数据特征", "FFE3（通知二进制）")
                    infoRow("帧格式", "[0xA5][seq:2][n:1][rec×n]")
                    infoRow("记录长度", "12 字节 / 分钟")
                } header: {
                    Text("协议对照")
                }

                Section {
                    infoRow("版本", Self.appVersion)
                    infoRow("构建号", Self.buildNumber)
                    infoRow("编译时间", Self.buildTimeText)
                } header: {
                    Text("构建信息")
                } footer: {
                    Text("构建号与刚下载的包不一致，说明手机上跑的还是旧包：删掉 App 重装，或在侧载工具里选「覆盖安装」后再看。")
                }
            }
            .navigationTitle("健康监测设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    /// 侧载升级最常见的坑：装上去的还是旧包。把构建信息摊在设置里，一眼能对账
    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }

    private static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }

    private static var buildTimeText: String {
        guard let url = Bundle.main.executableURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let date = attributes[.modificationDate] as? Date else {
            return "-"
        }
        return timeFormatter.string(from: date)
    }

    private func petName(for petID: UUID?) -> String {
        guard let petID, let pet = pets.first(where: { $0.id == petID }) else {
            return "未关联宠物"
        }
        return "\(pet.species.emoji) \(pet.name)"
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
    }
}
