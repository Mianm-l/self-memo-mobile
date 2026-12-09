import SwiftUI

/// 项圈绑定页：搜索 → 连接 → 选宠物 → 完成绑定。
///
/// 没有 Wi-Fi 表单了：数据走 BLE 直连，项圈不需要联网，
/// 所以「配网」这一步整个消失，用户只要确认是哪一个项圈即可。
struct CollarBindingSheet: View {

    @ObservedObject var store: PetHealthStore
    var pet: PetProfile
    var allPets: [PetProfile]

    @Environment(\.dismiss) private var dismiss
    @StateObject private var ble = CollarBLEClient()

    @State private var targetPetID: UUID?
    @State private var didComplete = false

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")

    private var isReady: Bool {
        if case .ready = ble.phase { return true }
        return false
    }

    private var canBind: Bool {
        isReady && targetPetID != nil && !didComplete
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    stepGuideCard
                    scanCard
                    if isReady || didComplete {
                        bindFormCard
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
                    Button("完成绑定") { bindNow() }
                        .fontWeight(.semibold)
                        .disabled(!canBind)
                }
            }
            .onAppear {
                targetPetID = pet.id
            }
            .onDisappear {
                ble.reset()
            }
        }
    }

    // MARK: - 步骤引导

    private var stepGuideCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("把项圈连上手机")
                .font(.subheadline.weight(.bold))

            VStack(alignment: .leading, spacing: 8) {
                guideRow(index: 1, text: "短按项圈按键开机，指示灯慢闪表示正在广播")
                guideRow(index: 2, text: "点击下方「开始搜索」，选择 PetCollar-XXXX")
                guideRow(index: 3, text: "连上后自动校时，然后选宠物点「完成绑定」")
            }

            Divider()

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Self.cobaltBlue)
                Text("项圈不联网，数据只在手机靠近时通过蓝牙传过来。距离保持在 5 米内，中间不要隔墙。")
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

            if let info = ble.deviceInfo {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("固件 \(info.firmware) · 电量 \(batteryText(info.batteryMilliVolt))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("设备缓冲 \(info.unsynced) 条待同步")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func batteryText(_ millivolt: Int) -> String {
        guard millivolt > 0 else { return "--" }
        return String(format: "%.2fV", Double(millivolt) / 1000.0)
    }

    // MARK: - 绑定表单

    private var bindFormCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("这只项圈戴在谁身上")
                .font(.subheadline.weight(.bold))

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

            Text("绑定后每次打开健康页会自动同步一次，也可以随时点右上角刷新手动拉取。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var successCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(Self.mintGreen)
            VStack(alignment: .leading, spacing: 3) {
                Text("绑定完成")
                    .font(.subheadline.weight(.semibold))
                Text("项圈已连上，之后每次靠近手机都会自动同步。")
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

    private func bindNow() {
        guard let targetPetID else { return }
        let deviceID = ble.connectedName ?? ble.deviceInfo?.name ?? "PetCollar-UNKNOWN"
        store.bind(deviceID: deviceID, to: targetPetID, displayName: deviceID)
        store.persistSettings()
        didComplete = true
        // 绑定成功是请求通知权限的自然时机，用户此刻对「异常提醒」有明确预期
        PetHealthPushBridge.shared.requestAuthorization()
    }
}
