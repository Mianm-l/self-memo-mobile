import AVFoundation
import Speech
import SwiftUI
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

/// 「语音备忘」引擎选择、SenseVoice 本地大模型下载、共用云端接口与词典设置页
/// 分组：核心引擎 / 模型 → 拾音与识别 → 词典与热词 → 系统与权限
struct VoiceMemoSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: VoiceMemoStore
    @ObservedObject private var petVisionStore = FoodVisionSettingsStore.shared

    @State private var draftSettings = VoiceMemoSettings()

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

    private static let cobaltBlue = AppTheme.brand
    private static let mintGreen = AppTheme.success
    private static let amberOrange = AppTheme.warning
    private static let coralRed = AppTheme.danger

    private var previewCloudEndpoint: VoiceResolvedCloudEndpoint {
        VoiceCloudTranscriber.resolveEndpoint()
    }

    var body: some View {
        NavigationStack {
            Form {
                engineModelSection
                captureRecognitionSection
                dictionaryHotwordsSection
                systemPermissionSection
            }
            .appFormSurface()
            .tint(Self.cobaltBlue)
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

    // MARK: - 1. 核心引擎 / 模型

    private var engineModelSection: some View {
        Section {
            Picker("识别引擎策略", selection: $draftSettings.preferredEngineMode) {
                ForEach(VoicePreferredEngineMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text(draftSettings.preferredEngineMode.descriptionText)
                .appFont(.caption)
                .foregroundStyle(.secondary)

            statusRow(
                title: "SenseVoice 开源语音大模型",
                value: capability.senseVoiceModelInstalled
                    ? VoiceSenseVoiceEngine.modelSizeDescription()
                    : "未下载（约 226 MB）",
                ok: capability.senseVoiceModelInstalled
            )

            if let prog = store.senseVoiceDownloadProgress {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(prog.status)
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Text("\(Int((prog.fraction * 100).rounded()))%")
                            .appFont(.caption.monospacedDigit())
                            .foregroundStyle(Self.cobaltBlue)
                    }
                    ProgressView(value: min(max(prog.fraction, 0), 1))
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
                    .appFont(.caption)
                    .foregroundStyle(Self.coralRed)
                }
            }

            if let senseVoiceError {
                Text(senseVoiceError)
                    .appFont(.caption)
                    .foregroundStyle(Self.coralRed)
            }

            Toggle("启用云端接口辅助", isOn: $draftSettings.cloudEnabled)

            if draftSettings.cloudEnabled || draftSettings.preferredEngineMode == .cloudAPI {
                sharedCloudStatusCard

                Toggle("云端识别语音转文字", isOn: $draftSettings.cloudUseForASR)
                Toggle("云端校对错词并提炼重点语句", isOn: $draftSettings.cloudUseForSummary)

                Button {
                    Task { await testCloud() }
                } label: {
                    HStack(spacing: 8) {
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
                        .appFont(.caption)
                        .foregroundStyle(cloudTestOK ? Self.mintGreen : Self.coralRed)
                }
            }
        } header: {
            Text("核心引擎 / 模型")
        } footer: {
            Text("SenseVoiceSmall (int8) 在本机 CPU 运行，7 分钟录音约十几秒转完，下载后 100% 离线可用。云端接口默认关闭并保持 0 网络请求，与「宠物进食 → 食物拍照识图 → 模型设置」共用同一份服务商、地址与 API Key；若共用服务商不提供语音转写接口，会自动用本地 SenseVoice 转字再由大模型提炼重点。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - 2. 拾音与识别

    private var captureRecognitionSection: some View {
        Section {
            Picker("默认拾音场景", selection: $draftSettings.defaultPreset) {
                ForEach(VoiceCapturePreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
            Text(draftSettings.defaultPreset.summaryDescription)
                .appFont(.caption)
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
            Text("拾音与识别")
        } footer: {
            Text("拾音场景与弱声灵敏度决定录音时的高通滤波和动态增益；声纹区分灵敏度控制多人对话中同一人被拆成多个说话人的倾向。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - 3. 词典与热词

    private var dictionaryHotwordsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("热词表 · 同音自动拉回")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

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
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(draftSettings.customHotwords, id: \.self) { word in
                        HStack(spacing: 8) {
                            Text(word)
                                .appFont(.subheadline)
                            Spacer(minLength: 6)
                            Button(role: .destructive) {
                                draftSettings.customHotwords.removeAll { $0 == word }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Self.coralRed)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除热词 \(word)")
                        }
                    }
                }
            }
            .padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 10) {
                Text("「错词 → 正词」自动替换")
                    .appFont(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    TextField("常错词（如：玉算）", text: $newWrongWord)
                        .textInputAutocapitalization(.never)
                    Image(systemName: "arrow.right")
                        .appFont(.caption)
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
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(draftSettings.wordCorrections) { rule in
                        HStack(spacing: 6) {
                            Text(rule.wrong)
                                .foregroundStyle(.secondary)
                                .strikethrough()
                            Image(systemName: "arrow.right")
                                .appFont(.caption2)
                                .foregroundStyle(.secondary)
                            Text(rule.right)
                                .fontWeight(.medium)
                            Spacer(minLength: 6)
                            Button(role: .destructive) {
                                draftSettings.wordCorrections.removeAll { $0.id == rule.id }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Self.coralRed)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除纠错规则 \(rule.wrong) 到 \(rule.right)")
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("词典与热词")
        } footer: {
            Text("热词在识别阶段把同音词拉回专有名词；错词词典在转写完成后自动替换，详情页改错字时也可一键记住到此处。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - 4. 系统与权限

    private var systemPermissionSection: some View {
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
                    HStack(spacing: 8) {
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
                    .appFont(.caption)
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
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("打开系统设置 / 刷新检查", systemImage: "gearshape")
                }
            }
        } header: {
            Text("系统与权限")
        } footer: {
            Text("苹果系统引擎作为未下载离线模型时的兜底；录音、纪要、词典均保存在本机，可在设置页全量导出。")
        }
        .listRowBackground(AppTheme.cardBackground)
    }

    // MARK: - Subviews

    private var sharedCloudStatusCard: some View {
        let ep = previewCloudEndpoint
        let preset = petVisionStore.settings.preset
        let asrSupportText: String = {
            switch ep.asrTransport {
            case .multipartAudioTranscriptions:
                return "语音转写直接复用（\(ep.asrModel)）"
            case .chatCompletionsInputAudio:
                return "语音支持多模态转写（\(ep.asrModel)），失败时自动回退本地模型"
            case .none:
                return "\(preset.label)暂不提供语音转写接口，语音走本地 SenseVoice，重点提炼直接复用该 Key"
            }
        }()
        let keyReady = petVisionStore.hasAPIKey
        let statusTint: Color = keyReady ? Self.mintGreen : Self.amberOrange

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("共用识图模型配置：\(preset.label)")
                    .appFont(.caption.weight(.semibold))
                Spacer(minLength: 6)
                Text(keyReady ? "Key 已就绪" : "未填 Key")
                    .appFont(.caption2.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(AppTheme.soft(statusTint, opacity: 0.12), in: Capsule())
            }
            if keyReady {
                Text("地址：\(ep.baseURL)")
                    .appFont(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("文本模型：\(ep.llmModel.isEmpty ? "默认" : ep.llmModel)")
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
                Text(asrSupportText)
                    .appFont(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("尚未在「宠物进食 → 食物拍照识图 → 模型设置」填写 API Key，去那边填一次即可两边共用。")
                    .appFont(.caption2)
                    .foregroundStyle(Self.amberOrange)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.innerFill.opacity(0.65), in: RoundedRectangle(cornerRadius: AppTheme.innerRadius, style: .continuous))
        .padding(.vertical, 2)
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
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .appFont(.subheadline)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(ok ? Self.mintGreen : Self.amberOrange)
        }
    }
}
