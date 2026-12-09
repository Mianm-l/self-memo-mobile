import SwiftUI

/// 健康监测设置：服务器地址、演示模式、通知权限、已绑定设备管理
struct PetHealthSettingsSheet: View {

    @ObservedObject var store: PetHealthStore
    var pets: [PetProfile]

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var pushBridge = PetHealthPushBridge.shared

    @State private var draftServerAddress: String = ""
    @State private var draftToken: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.1.10:8080", text: $draftServerAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)

                    TextField("设备令牌（可选）", text: $draftToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("服务端")
                } footer: {
                    Text("指向你的轻量服务端（NAS Docker 或云端单机）。局域网内可用明文 HTTP，外网访问建议走 Cloudflare Tunnel 或 Tailscale，避免自签证书在项圈侧校验失败。")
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
                    HStack {
                        Text("APNs Token")
                        Spacer()
                        Text(pushBridge.deviceTokenHex.isEmpty ? "未获取" : String(pushBridge.deviceTokenHex.prefix(12)) + "…")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("远程告警")
                } footer: {
                    Text("需要把设备 Token 上报给服务端，服务端才能通过 APNs 推送锁屏提醒。未拿到 Token 时，App 仍会在本机弹出本地通知。")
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
                    Text("左滑可解绑。解绑只清除本机记录，项圈需要长按 6 秒重新配对才会更换 Wi-Fi。")
                }

                Section {
                    infoRow("BLE 服务", "FFE0")
                    infoRow("配网特征", "FFE1（写入）")
                    infoRow("状态特征", "FFE2（通知）")
                    infoRow("上报接口", "POST /api/v1/collar/telemetry")
                    infoRow("查询接口", "GET /api/v1/pets/{petId}/health-summary")
                } header: {
                    Text("协议对照")
                }
            }
            .navigationTitle("健康监测设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        store.serverAddress = draftServerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.accessToken = draftToken.trimmingCharacters(in: .whitespacesAndNewlines)
                        store.persistSettings()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftServerAddress = store.serverAddress
                draftToken = store.accessToken
            }
        }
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
