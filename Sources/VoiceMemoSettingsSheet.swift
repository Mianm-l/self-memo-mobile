import AVFoundation
import Speech
import SwiftUI
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 「语音备忘」引擎选择、SenseVoice 本地大模型下载、共用云端接口与词典设置页
struct VoiceMemoSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    @ObservedObject private var petVisionStore = FoodVisionSettingsStore.shared

    @State private var draftSettings = VoiceMemoSettings()
    @State private var draftCustomAPIKey = ""
    @State private var showCustomKey = false

    @State private var newHotword = ""
    @State private var newWrongWord = ""
    @State private var newRightWord = ""

    @State private var micStatus = AVAudioApplication.shared.recordPermission
    @State private var speechStatus = VoiceOfflineTranscriber.authorizationStatus
    @State private var capability = VoiceEngineCapability(
        senseVoiceSDKReady: VoiceSenseVoiceEngine.isSDKIntegrated,
        senseVoiceModelInstalled: VoiceSenseVoiceEngine.isModelInstalled,
        modernModelSupported: false,
        modernModelInstalled: false,
        legacyOfflineReady: VoiceOfflineTranscriber.isOnDeviceChineseReady,
        speechAuthorized: VoiceOfflineTranscriber.authorizationStatus == .authorized
    )

    @State private var senseVoiceError: String? = nil
    @State private var isDownloadingAppleModel = false
    @State private var appleDownloadMessage: String? = nil
    @State private var isTestingCloud = false
    @State private var cloudTestMessage: String? = nil
    @State private var cloudTestOK = false

    private static let cobaltBlue = Color(hex: "#2563EB")
    private static let mintGreen = Color(hex: "#10B981")
    private static let amberOrange = Color(hex: "#F59E0B")

    private var previewCloudEndpoint: VoiceResolvedCloudEndpoint {
        if draftSettings.cloudSharePetVisionConfig {
            return VoiceCloudTranscriber.resolveEndpoint(settings: draftSettings)
        }
        return VoiceResolvedCloudEndpoint(
            sourceLabel: "语音独立云端配置",
            baseURL: draftSettings.cloudCustomBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: draftCustomAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
            asrTransport: .multipartAudioTranscriptions,
            asrModel: draftSettings.cloudCustomASRModel.trimmingCharacters(in: .whitespacesAndNewlines),
            llmModel: draftSettings.cloudCustomLLMModel.trimmingCharacters(in: .whitespacesAndNewlines),
            isSiliconFlowStyle: draftSettings.cloudCustomBaseURL.contains("siliconflow")
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("识别引擎策略", selection: $draftSettings.preferredEngineMode) {
                        ForEach(VoicePreferredEngineMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(draftSettings.preferredEngineMode.descriptionText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("语音转文字核心引擎")
                }

                Section {
                    statusRow(
                        title: "SenseVoice 开源语音大模型",
                        value: capability.senseVoiceModelInstalled
                            ? VoiceSenseVoiceEngine.modelSizeDescription()
                            : "未下载（约 226 MB）",
                        ok: capability.senseVoiceModelInstalled
                    )

                    if let prog = store.senseVoiceDownloadProgress {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(prog.status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int((prog.fraction * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                            }
                            ProgressView(value: prog.fraction)
                                .tint(Self.cobaltBlue)
                        }
                        .padding(.vertical, 4)
                    } else if capability.senseVoiceSDKReady {
                        if !capability.senseVoiceModelInstalled {
                            Button {
                                Task { await downloadSenseVoice() }
                            } label: {
                                Label("一键下载 SenseVoice 本地大模型（推荐）", systemImage: "arrow.down.circle.fill")
                                    .foregroundStyle(Self.cobaltBlue)
                            }
                        } else {
                            Picker("SenseVoice 语言偏置", selection: $draftSettings.senseVoiceLanguage) {
                                Text("中英混说自动识别（推荐）").tag("auto")
                                Text("纯普通话强化").tag("zh")
                            }
                            Button("删除本地 SenseVoice 模型以释放空间", role: .destructive) {
                                VoiceSenseVoiceEngine.deleteModel()
                                Task { await refreshStatuses() }
                            }
                            .font(.caption)
                        }
                    }

                    if let senseVoiceError {
                        Text(senseVoiceError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("纯本地开源大模型（不传录音、准确率远超苹果原生）")
                } footer: {
                    Text("阿里开源 SenseVoiceSmall (int8) 运行在本机 CPU，7 分钟录音约十几秒转完，中英混说、自动标点与连续长语音均不丢字。通过国内镜像直连下载，下载后 100% 离线可用。")
                }

                Section {
                    Toggle("启用云端接口辅助", isOn: $draftSettings.cloudEnabled)

                    if draftSettings.cloudEnabled || draftSettings.preferredEngineMode == .cloudAPI {
                        Toggle("共用宠物页已配置的大模型接口与 Key", isOn: $draftSettings.cloudSharePetVisionConfig)

                        if draftSettings.cloudSharePetVisionConfig {
                            sharedPetStatusCard
                        } else {
                            customCloudFields
                        }

                        Toggle("云端识别语音转文字", isOn: $draftSettings.cloudUseForASR)
                        Toggle("云端校对错词并提炼重点语句", isOn: $draftSettings.cloudUseForSummary)

                        Button {
                            Task { await testCloud() }
                        } label: {
                            HStack {
                                if isTestingCloud {
                                    ProgressView().controlSize(.small)
                                    Text("正在测试连接...")
                                } else {
                                    Label("测试云端连接", systemImage: "antenna.radiowaves.left.and.right")
                                }
                            }
                        }
                        .disabled(isTestingCloud || !previewCloudEndpoint.hasValidKeyAndURL)

                        if let cloudTestMessage {
                            Text(cloudTestMessage)
                                .font(.caption)
                                .foregroundStyle(cloudTestOK ? Self.mintGreen : .red)
                        }
                    }
                } header: {
                    Text("云端大模型增强（可选 · 填 Key 才请求）")
                } footer: {
                    Text("默认关闭并保持 0 网络请求。开启后可直接复用你在「宠物进食 → 食物拍照识图」里填好的 API Key；若共用千问/智谱/豆包等文本模型而未开启云端语音接口，会自动用本地 SenseVoice 转字再交由大模型提炼重点。")
                }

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

                    Picker("说话人声纹区分灵敏度", selection: $draftSettings.diarizationSensitivity) {
                        ForEach(VoiceDiarizationSensitivity.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }

                    Toggle("优先使用手机内置麦克风", isOn: $draftSettings.preferBuiltInMicOverBluetooth)
                } header: {
                    Text("拾音增强与多人区分")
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
                        Text("暂无自定义热词，加入常提专有名词可触发同音自动拉回")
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
                    Text("热词表（支持同音自动纠偏）")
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
                        Text("暂无错词纠偏规则；在详情页改错字后也可一键记住到此处。")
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
                }

                Section {
                    Toggle("端侧 Apple Intelligence 辅助（支持时开启）", isOn: $draftSettings.enableOnDeviceLLMPostProcess)
                    statusRow(
                        title: "苹果端侧全文模型 (SpeechTranscriber)",
                        value: modernModelStatusText,
                        ok: capability.modernModelInstalled
                    )
                    if capability.modernModelSupported && !capability.modernModelInstalled {
                        Button {
                            Task { await downloadAppleModernModel() }
                        } label: {
                            HStack {
                                if isDownloadingAppleModel {
                                    ProgressView().controlSize(.small)
                                    Text("正在下载苹果端侧中文包...")
                                } else {
                                    Label("下载苹果端侧中文包", systemImage: "arrow.down.circle")
                                }
                            }
                        }
                        .disabled(isDownloadingAppleModel)
                    }
                    if let appleDownloadMessage {
                        Text(appleDownloadMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    statusRow(
                        title: "苹果基础离线听写 (SFSpeech)",
                        value: capability.legacyOfflineReady ? "已就绪" : "未就绪（需开启听写）",
                        ok: capability.legacyOfflineReady
                    )
                    statusRow(
                        title: "麦克风权限",
                        value: micStatusText,
                        ok: micStatus == .granted
                    )
                    statusRow(
                        title: "系统语音识别权限",
                        value: speechStatusText,
                        ok: speechStatus == .authorized
                    )
                    statusRow(
                        title: "本地录音与纪要占用",
                        value: store.storageSizeDescription(),
                        ok: true
                    )

                    if micStatus != .granted || speechStatus != .authorized {
                        Button("打开系统设置 / 刷新检查") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("苹果系统引擎与本机权限状态")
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
                        if !draftSettings.cloudSharePetVisionConfig {
                            VoiceCloudTranscriber.saveCustomAPIKey(draftCustomAPIKey)
                        }
                        store.updateSettings(draftSettings)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                draftSettings = store.settings
                draftCustomAPIKey = VoiceCloudTranscriber.loadCustomAPIKey()
                Task { await refreshStatuses() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task { await refreshStatuses() }
            }
        }
    }

    // MARK: - Subviews

    private var sharedPetStatusCard: some View {
        let ep = previewCloudEndpoint
        let petPreset = petVisionStore.settings.preset
        let asrSupportText: String = {
            switch ep.asrTransport {
            case .multipartAudioTranscriptions:
                return "语音转写直接复用（\(ep.asrModel)）"
            case .chatCompletionsInputAudio:
                return "语音支持多模态转写（\(ep.asrModel)），失败时自动回退本地模型"
            case .none:
                return "\(petPreset.label)暂不提供语音转写接口，语音走本地 SenseVoice，重点提炼直接复用该 Key"
            }
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("当前复用：\(petPreset.label)")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(petVisionStore.hasAPIKey ? "Key 已就绪" : "未填 Key")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(petVisionStore.hasAPIKey ? Self.mintGreen : Self.amberOrange)
            }
            if petVisionStore.hasAPIKey {
                Text("文本模型：\(ep.llmModel.isEmpty ? "默认" : ep.llmModel)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(asrSupportText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("尚未在「宠物进食 → 食物拍照 → 模型设置」填写 API Key，请去那边填一次即可两边共用，或关闭上方开关单独填。")
                    .font(.caption2)
                    .foregroundStyle(Self.amberOrange)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var customCloudFields: some View {
        HStack(spacing: 8) {
            Button("填入硅基流动推荐") {
                draftSettings.cloudCustomBaseURL = "https://api.siliconflow.cn/v1"
                draftSettings.cloudCustomASRModel = "FunAudioLLM/SenseVoiceSmall"
                draftSettings.cloudCustomLLMModel = "deepseek-ai/DeepSeek-V3"
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)

            Button("填入 OpenAI") {
                draftSettings.cloudCustomBaseURL = "https://api.openai.com/v1"
                draftSettings.cloudCustomASRModel = "gpt-4o-mini-transcribe"
                draftSettings.cloudCustomLLMModel = "gpt-4o-mini"
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }

        TextField("Base URL（如 https://api.siliconflow.cn/v1）", text: $draftSettings.cloudCustomBaseURL)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
        TextField("语音模型（如 FunAudioLLM/SenseVoiceSmall）", text: $draftSettings.cloudCustomASRModel)
            .textInputAutocapitalization(.never)
        TextField("文本大模型（如 deepseek-ai/DeepSeek-V3）", text: $draftSettings.cloudCustomLLMModel)
            .textInputAutocapitalization(.never)

        HStack {
            if showCustomKey {
                TextField("输入独立 API Key", text: $draftCustomAPIKey)
                    .textInputAutocapitalization(.never)
            } else {
                SecureField("输入独立 API Key", text: $draftCustomAPIKey)
                    .textInputAutocapitalization(.never)
            }
            Button(showCustomKey ? "隐藏" : "显示") {
                showCustomKey.toggle()
            }
            .font(.caption)
        }
    }

    // MARK: - Actions

    private func downloadSenseVoice() async {
        senseVoiceError = nil
        do {
            try await store.downloadSenseVoiceModel()
            await refreshStatuses()
        } catch {
            senseVoiceError = error.localizedDescription
        }
    }

    private func downloadAppleModernModel() async {
        isDownloadingAppleModel = true
        appleDownloadMessage = nil
        defer { isDownloadingAppleModel = false }
        do {
            let ok = try await VoiceOfflineTranscriber.downloadModernChineseModelIfNeeded()
            await refreshStatuses()
            appleDownloadMessage = ok ? "苹果端侧中文包已安装就绪。" : "系统暂未完成安装，请连 Wi-Fi 后重试。"
        } catch {
            appleDownloadMessage = "下载失败：\(error.localizedDescription)"
        }
    }

    private func testCloud() async {
        isTestingCloud = true
        cloudTestMessage = nil
        defer { isTestingCloud = false }
        do {
            let msg = try await VoiceCloudTranscriber.testConnection(endpoint: previewCloudEndpoint)
            cloudTestOK = true
            cloudTestMessage = msg
        } catch {
            cloudTestOK = false
            cloudTestMessage = error.localizedDescription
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

    private func refreshStatuses() async {
        micStatus = AVAudioApplication.shared.recordPermission
        speechStatus = VoiceOfflineTranscriber.authorizationStatus
        let cap = await VoiceOfflineTranscriber.checkCapability()
        capability = cap
        store.engineCapability = cap
    }

    private var modernModelStatusText: String {
        if capability.modernModelInstalled { return "已安装就绪" }
        if capability.modernModelSupported { return "系统支持下载" }
        return "当前系统/区域暂未开放"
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
                .foregroundStyle(ok ? Self.mintGreen : Self.amberOrange)
        }
    }
}
