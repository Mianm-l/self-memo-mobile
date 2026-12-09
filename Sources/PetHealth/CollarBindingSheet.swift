import SwiftUI

/// 项圈绑定 / 重新配对引导页：先让用户把项圈按进配网模式，再通过 BLE 下发 Wi-Fi 与服务器配置
struct CollarBindingSheet: View {

    @ObservedObject var store: PetHealthStore
    var pet: PetProfile
    var allPets: [PetProfile]

    @Environment(\.dismiss) private var dismiss
    @StateObject private var ble = CollarBLEClient()

    @State private var ssid: String = ""
    @State private var password: String = ""
    @State private var serverAddress: String = ""
    @State private var targetPetID: UUID?
    @State private var showingPassword = false
    @State private var didComplete = false

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")

    private var canSend: Bool {
        !ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && targetPetID != nil
            && isReady
    }

    private var isReady: Bool {
        if case .ready = ble.phase { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    stepGuideCard
                    scanCard
                    if isReady || ble.phase == .sending || didComplete {
                        wifiFormCard
                    }
                    if didComplete {
                        successCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("绑定项圈")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("下发配置") { sendProvisioning() }
                        .fontWeight(.semibold)
                        .disabled(!canSend)
                }
            }
            .onAppear {
                serverAddress = store.serverAddress
                targetPetID = pet.id
            }
            .onDisappear {
                ble.reset()
            }
            .onChange(of: ble.phase) { _, newPhase in
                if case .finished = newPhase {
                    finishBinding()
                }
            }
        }
    }

    // MARK: - 步骤引导

    private var stepGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("让项圈进入配网模式")
                .font(.subheadline.weight(.bold))

            VStack(alignment: .leading, spacing: 8) {
                guideRow(index: 1, text: "长按项圈按键满 6 秒，不要松手等指示灯变化")
                guideRow(index: 2, text: "指示灯开始 1Hz 闪烁，表示已清除旧 Wi-Fi 并进入广播")
                guideRow(index: 3, text: "点击下方「开始搜索」，选择 PetCollar-XXXX 完成连接")
            }

            Divider()

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(hex: "#F59E0B"))
                Text("项圈只支持 2.4GHz Wi-Fi。若路由器开了双频合一，建议单独开一个 2.4G SSID，否则会连不上。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func guideRow(index: Int, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Self.cobaltBlue, in: Circle())
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 扫描与连接

    private var scanCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("附近的项圈")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button {
                    if ble.phase.isBusy {
                        ble.stopScan()
                    } else {
                        ble.startScan()
                    }
                } label: {
                    Label(ble.phase.isBusy ? "停止" : "开始搜索", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Text(ble.phase.text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !ble.discovered.isEmpty {
                ForEach(ble.discovered) { collar in
                    Button {
                        ble.connect(collar)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "badge.plus.radiowaves.right")
                                .foregroundStyle(Self.cobaltBlue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(collar.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("信号 \(collar.rssi) dBm")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if ble.connectedName == collar.name {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Self.mintGreen)
                            } else {
                                Text("连接")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Self.cobaltBlue)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Wi-Fi 表单

    private var wifiFormCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("写入家庭网络")
                .font(.subheadline.weight(.bold))

            VStack(spacing: 10) {
                labeledField(title: "Wi-Fi 名称") {
                    TextField("2.4G SSID", text: $ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                }

                labeledField(title: "Wi-Fi 密码") {
                    HStack(spacing: 8) {
                        Group {
                            if showingPassword {
                                TextField("密码", text: $password)
                            } else {
                                SecureField("密码", text: $password)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)

                        Button {
                            showingPassword.toggle()
                        } label: {
                            Image(systemName: showingPassword ? "eye.slash" : "eye")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }

                labeledField(title: "服务器地址") {
                    TextField("http://192.168.1.10:8080", text: $serverAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .multilineTextAlignment(.trailing)
                }

                HStack {
                    Text("绑定宠物")
                    Spacer()
                    Picker("", selection: Binding(
                        get: { targetPetID ?? pet.id },
                        set: { targetPetID = $0 }
                    )) {
                        ForEach(allPets) { item in
                            Text("\(item.species.emoji) \(item.name)").tag(item.id)
                        }
                    }
                    .labelsHidden()
                }
                .font(.subheadline)
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func labeledField<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .frame(width: 88, alignment: .leading)
            content()
        }
    }

    private var successCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(Self.mintGreen)
            VStack(alignment: .leading, spacing: 3) {
                Text("绑定完成")
                    .font(.subheadline.weight(.semibold))
                Text("项圈正在重启并尝试联网，首次上报通常在 2 分钟内到达。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("完成") { dismiss() }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(14)
        .background(Self.mintGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 动作

    private func sendProvisioning() {
        guard let targetPetID else { return }
        let deviceID = ble.connectedName ?? "PetCollar-UNKNOWN"

        store.serverAddress = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)

        let request = CollarProvisioningRequest(
            deviceID: deviceID,
            petID: targetPetID,
            ssid: ssid.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            serverURL: serverAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            token: store.accessToken
        )
        ble.sendProvisioning(request)
    }

    private func finishBinding() {
        guard let targetPetID else { return }
        let deviceID = ble.connectedName ?? "PetCollar-UNKNOWN"
        store.bind(deviceID: deviceID, to: targetPetID, displayName: deviceID)
        store.persistSettings()
        didComplete = true
        // 绑定成功是请求通知权限的自然时机，用户此刻对「异常提醒」有明确预期
        PetHealthPushBridge.shared.requestAuthorization()
        store.refresh(petID: targetPetID)
    }
}
