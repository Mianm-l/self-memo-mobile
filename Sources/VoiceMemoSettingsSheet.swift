import AVFoundation
import Speech
import SwiftUI
import UIKit

/// 「语音备忘」全局拾音参数、热词与端侧离线模型检查页
struct VoiceMemoSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore

    @State private var draftSettings = VoiceMemoSettings()
    @State private var newHotword = ""
    @State private var micStatus = AVAudioApplication.shared.recordPermission
    @State private var speechStatus = VoiceOfflineTranscriber.authorizationStatus
    @State private var onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("默认拾音场景", selection: $draftSettings.defaultPreset) {
                        ForEach(VoiceCapturePreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    Text(draftSettings.defaultPreset.summaryDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Picker("弱声捞取灵敏度", selection: $draftSettings.defaultSensitivity) {
                        ForEach(VoiceSensitivityLevel.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("默认弱声增强策略")
                } footer: {
                    Text("「手持 · 弱声增强」会用 Measurement 无门限拾音搭配 110Hz 高通去手握摩擦噪和 2.4kHz 辅音提亮，避免领导轻声/气声被系统砍掉。")
                }

                Section {
                    Picker("说话人声纹区分灵敏度", selection: $draftSettings.diarizationSensitivity) {
                        ForEach(VoiceDiarizationSensitivity.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }

                    Toggle("优先使用手机内置麦克风", isOn: $draftSettings.preferBuiltInMicOverBluetooth)
                } header: {
                    Text("多人说话人识别与麦克风")
                } footer: {
                    Text("开启「优先手机内置麦克风」后，即便戴着蓝牙耳机也不会被切换到低带宽蓝牙通话麦，更能捞起对面小声发言。")
                }

                Section {
                    HStack(spacing: 8) {
                        TextField("输入领导称呼、人名或项目黑话（如：老王、二期预算）", text: $newHotword)
                            .textInputAutocapitalization(.never)
                        Button("添加") {
                            addHotword()
                        }
                        .disabled(newHotword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if draftSettings.customHotwords.isEmpty {
                        Text("暂无自定义词表，加入常提词可提升端侧中文识别命中率")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(draftSettings.customHotwords, id: \.self) { word in
                            HStack {
                                Text(word)
                                Spacer()
                                Button(role: .destructive) {
                                    draftSettings.customHotwords.removeAll { $0 == word }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } header: {
                    Text("端侧识别提示词表")
                }

                Section {
                    statusRow(
                        title: "网络外发策略",
                        value: "严格纯本地（0 请求）",
                        ok: true
                    )
                    statusRow(
                        title: "中文端侧离线听写模型",
                        value: onDeviceReady ? "已就绪" : "未就绪（需开启听写）",
                        ok: onDeviceReady
                    )
                    statusRow(
                        title: "麦克风权限",
                        value: micStatusText,
                        ok: micStatus == .granted
                    )
                    statusRow(
                        title: "语音识别权限",
                        value: speechStatusText,
                        ok: speechStatus == .authorized
                    )
                    statusRow(
                        title: "本地录音与纪要占用",
                        value: store.storageSizeDescription(),
                        ok: true
                    )

                    if !onDeviceReady || micStatus != .granted || speechStatus != .authorized {
                        Button("打开系统设置 / 刷新检查") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("纯本地合规与离线状态")
                } footer: {
                    Text("若「中文端侧离线听写模型」显示未就绪，请到 iPhone 设置 → 通用 → 键盘 中打开「启用听写」，连接 Wi-Fi 让系统下载中文离线听写包即可。")
                }
            }
            .navigationTitle("语音备忘设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        store.updateSettings(draftSettings)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftSettings = store.settings
                refreshStatuses()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                refreshStatuses()
            }
        }
    }

    private func addHotword() {
        let clean = newHotword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !draftSettings.customHotwords.contains(clean) {
            draftSettings.customHotwords.append(clean)
        }
        newHotword = ""
    }

    private func refreshStatuses() {
        micStatus = AVAudioApplication.shared.recordPermission
        speechStatus = VoiceOfflineTranscriber.authorizationStatus
        onDeviceReady = VoiceOfflineTranscriber.isOnDeviceChineseReady
    }

    private var micStatusText: String {
        switch micStatus {
        case .granted: return "已授权"
        case .denied: return "已拒绝"
        case .undetermined: return "未请求"
        @unknown default: return "未知"
        }
    }

    private var speechStatusText: String {
        switch speechStatus {
        case .authorized: return "已授权"
        case .denied: return "已拒绝"
        case .restricted: return "受限制"
        case .notDetermined: return "未请求"
        @unknown default: return "未知"
        }
    }

    private func statusRow(title: String, value: String, ok: Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(ok ? Color(hex: "#10B981") : Color(hex: "#F59E0B"))
        }
    }
}
