import AVFoundation
import Speech
import SwiftUI
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 「语音备忘」全局拾音参数、热词纠错词典与端侧离线模型检查页
struct VoiceMemoSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore

    @State private var draftSettings = VoiceMemoSettings()
    @State private var newHotword = ""
    @State private var newWrongWord = ""
    @State private var newRightWord = ""

    @State private var micStatus = AVAudioApplication.shared.recordPermission
    @State private var speechStatus = VoiceOfflineTranscriber.authorizationStatus
    @State private var capability = VoiceEngineCapability(
        modernModelSupported: false,
        modernModelInstalled: false,
        legacyOfflineReady: VoiceOfflineTranscriber.isOnDeviceChineseReady,
        speechAuthorized: VoiceOfflineTranscriber.authorizationStatus == .authorized
    )
    @State private var isDownloadingModel = false
    @State private var downloadMessage: String? = nil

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
                    Text("「手持 · 弱声增强」会用 Measurement 无门限拾音搭配 110Hz 高通去手握摩擦噪和 2.4kHz 辅音提亮；识别阶段采用抗混叠低失真音轨做全篇连续转写，兼顾人耳回听与识别准确率。")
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
                        Text("暂无自定义热词，加入常提专有名词可同时触发端侧联想与同音自动拉回")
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
                    Text("端侧识别提示词表（支持同音自动纠偏）")
                }

                Section {
                    HStack(spacing: 6) {
                        TextField("常错词（如：玉算）", text: $newWrongWord)
                            .textInputAutocapitalization(.never)
                        Image(systemName: "arrow.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("正确词（如：预算）", text: $newRightWord)
                            .textInputAutocapitalization(.never)
                        Button("添加") {
                            addCorrectionRule()
                        }
                        .disabled(
                            newWrongWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            newRightWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }

                    if draftSettings.wordCorrections.isEmpty {
                        Text("暂无错词纠偏规则；在详情页修改错字后也可一键记住到此处。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(draftSettings.wordCorrections) { rule in
                            HStack(spacing: 6) {
                                Text(rule.wrong)
                                    .foregroundStyle(.secondary)
                                    .strikethrough()
                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(rule.right)
                                    .fontWeight(.medium)
                                Spacer()
                                Button(role: .destructive) {
                                    draftSettings.wordCorrections.removeAll { $0.id == rule.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } header: {
                    Text("「错词 → 正词」自动替换词典")
                } footer: {
                    Text("专门修复高频同音错别字。录音结束及点「按词典重新校准」时自动生效，100% 本机离线运行。")
                }

                Section {
                    Toggle("端侧大模型辅助纠错与重点提炼", isOn: $draftSettings.enableOnDeviceLLMPostProcess)
                    statusRow(
                        title: "Apple Intelligence 端侧模型",
                        value: localLLMStatusText,
                        ok: isLocalLLMAvailable
                    )
                } header: {
                    Text("端侧语义增强（可用时自动启用）")
                } footer: {
                    Text("当设备开启端侧智能模型时，会在本地二次核对同音错别字与核心决策句；未开启或不支持的机型会自动走本地规则 + 关键词中心度引擎。")
                }

                Section {
                    statusRow(
                        title: "网络外发策略",
                        value: "严格纯本地（0 音频外传）",
                        ok: true
                    )
                    statusRow(
                        title: "新一代端侧全文模型 (SpeechTranscriber)",
                        value: modernModelStatusText,
                        ok: capability.modernModelInstalled
                    )
                    if capability.modernModelSupported && !capability.modernModelInstalled {
                        Button {
                            Task { await downloadModernModel() }
                        } label: {
                            HStack {
                                if isDownloadingModel {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在下载高精度离线中文包...")
                                } else {
                                    Label("下载新一代端侧高精度中文包", systemImage: "arrow.down.circle.fill")
                                }
                            }
                        }
                        .disabled(isDownloadingModel)
                    }
                    if let downloadMessage {
                        Text(downloadMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    statusRow(
                        title: "基础端侧听写模型 (SFSpeech)",
                        value: capability.legacyOfflineReady ? "已就绪" : "未就绪（需开启听写）",
                        ok: capability.legacyOfflineReady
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

                    if !capability.anyEngineReady || micStatus != .granted || speechStatus != .authorized {
                        Button("打开系统设置 / 刷新检查") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("纯本地合规与离线引擎状态")
                } footer: {
                    Text("若「新一代端侧全文模型」尚未安装，强烈建议点击下载（仅下载苹果官方端侧语音包，录音永不上传）；未下载前也会自动使用长上下文窗口听写。")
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
                Task { await refreshStatuses() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await refreshStatuses() }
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

    private func addCorrectionRule() {
        let w = newWrongWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = newRightWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !r.isEmpty, w != r else { return }
        if let idx = draftSettings.wordCorrections.firstIndex(where: { $0.wrong == w }) {
            draftSettings.wordCorrections[idx].right = r
        } else {
            draftSettings.wordCorrections.append(VoiceWordCorrectionRule(wrong: w, right: r))
        }
        newWrongWord = ""
        newRightWord = ""
    }

    private func downloadModernModel() async {
        isDownloadingModel = true
        downloadMessage = nil
        defer { isDownloadingModel = false }
        do {
            let ok = try await VoiceOfflineTranscriber.downloadModernChineseModelIfNeeded()
            await refreshStatuses()
            downloadMessage = ok
                ? "高精度离线模型已就绪，可前往备忘详情点「全篇重新转写」体验。"
                : "系统暂未完成安装，请保持 Wi-Fi 连接并稍后重试。"
        } catch {
            downloadMessage = "下载失败：\(error.localizedDescription)"
        }
    }

    private func refreshStatuses() async {
        micStatus = AVAudioApplication.shared.recordPermission
        speechStatus = VoiceOfflineTranscriber.authorizationStatus
        let cap = await VoiceOfflineTranscriber.checkCapability()
        capability = cap
        store.engineCapability = cap
    }

    private var modernModelStatusText: String {
        if capability.modernModelInstalled { return "已安装就绪" }
        if capability.modernModelSupported { return "可下载离线包（强烈推荐）" }
        return "当前系统暂不支持，自动降级长窗听写"
    }

    private var isLocalLLMAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            return SystemLanguageModel.default.availability == .available
        }
        #endif
        return false
    }

    private var localLLMStatusText: String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return "已就绪"
            case .unavailable(let reason):
                switch reason {
                case .appleIntelligenceNotEnabled:
                    return "未开启（自动用规则+中心度引擎）"
                case .modelNotReady:
                    return "模型准备中"
                case .deviceNotEligible:
                    return "机型不支持（自动用规则+中心度引擎）"
                @unknown default:
                    return "暂不可用"
                }
            }
        }
        #endif
        return "需 iOS 26+（自动用规则+中心度引擎）"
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
                .multilineTextAlignment(.trailing)
                .foregroundStyle(ok ? Color(hex: "#10B981") : Color(hex: "#F59E0B"))
        }
    }
}
