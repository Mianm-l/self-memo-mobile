import SwiftUI

/// 食物拍照识图视觉大模型设置弹窗
struct FoodVisionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settingsStore = FoodVisionSettingsStore.shared

    var onSaved: (() -> Void)? = nil

    // 初始值直接取已存配置，避免 onAppear 载入时触发预设 onChange，把已保存的模型名重置回预设默认值
    @State private var draftSettings = FoodVisionSettingsStore.shared.settings
    @State private var draftAPIKey: String = ""
    @State private var showAPIKey = false
    @State private var isTesting = false
    @State private var testResultMessage: String?
    @State private var testSucceeded = false
    @State private var availableModels: [String] = []
    @State private var isFetchingModels = false
    @State private var modelsFetchMessage: String?
    @State private var modelsFetchSucceeded = false

    @FocusState private var isKeyboardActive: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("优先使用视觉大模型识图", isOn: $draftSettings.isOnlineEnabled)

                    HStack {
                        Text("当前识图策略")
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(previewIsReady ? AppTheme.success : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(previewStatusText)
                                .appFont(.caption.weight(.medium))
                                .foregroundStyle(previewIsReady ? AppTheme.success : .secondary)
                        }
                    }
                } header: {
                    Text("识别策略")
                } footer: {
                    Text("开启并配置视觉模型后，拍照可直接看图识别多类食物、估算克重并计算大卡；未配置、关闭或无网时自动降级为纯本地离线识别。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section {
                    Picker("模型服务商预设", selection: $draftSettings.preset) {
                        ForEach(FoodVisionProviderPreset.allCases) { preset in
                            Text(preset.label).tag(preset)
                        }
                    }
                    .onChange(of: draftSettings.preset) { _, newPreset in
                        if newPreset != .custom {
                            draftSettings.baseURL = newPreset.defaultBaseURL
                            if !newPreset.defaultModelName.isEmpty {
                                draftSettings.modelName = newPreset.defaultModelName
                            } else if draftSettings.modelName == FoodVisionProviderPreset.qwen.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.anthropic.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.openai.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.zhipu.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.deepseek.defaultModelName {
                                draftSettings.modelName = ""
                            }
                        }
                        testResultMessage = nil
                        availableModels = []
                        modelsFetchMessage = nil
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(draftSettings.preset.usesClaudeMessagesAPI ? "接口 Base URL（Anthropic Messages API）" : "接口 Base URL（OpenAI 兼容格式）")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        TextField(draftSettings.preset.usesClaudeMessagesAPI ? ClaudeMessagesClient.defaultBaseURL : "https://dashscope.aliyuncs.com/compatible-mode/v1", text: $draftSettings.baseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .appFont(.subheadline.monospaced())
                            .focused($isKeyboardActive)
                            .onChange(of: draftSettings.baseURL) {
                                availableModels = []
                                modelsFetchMessage = nil
                            }
                        if let resolved = draftSettings.normalizedInferenceURL() {
                            Text("实际请求：\(resolved.absoluteString)")
                                .appFont(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("视觉模型名称")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                        TextField(draftSettings.preset.modelPlaceholder, text: $draftSettings.modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .appFont(.subheadline.monospaced())
                            .focused($isKeyboardActive)
                        HStack(spacing: 8) {
                            Button {
                                isKeyboardActive = false
                                Task { await fetchAvailableModels() }
                            } label: {
                                HStack(spacing: 6) {
                                    if isFetchingModels {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("正在拉取模型列表…")
                                    } else {
                                        Label(availableModels.isEmpty ? "拉取可用模型列表" : "刷新模型列表", systemImage: "list.bullet")
                                    }
                                }
                            }
                            .appFont(.footnote)
                            .disabled(
                                isFetchingModels
                                    || draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || draftSettings.normalizedInferenceURL() == nil
                            )
                            if !availableModels.isEmpty {
                                Text("共 \(availableModels.count) 个")
                                    .appFont(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let modelsFetchMessage {
                            Text(modelsFetchMessage)
                                .appFont(.caption2)
                                .foregroundStyle(modelsFetchSucceeded ? AppTheme.success : AppTheme.danger)
                        }
                    }

                    if !availableModels.isEmpty {
                        modelListBox
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("API Key")
                                .appFont(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !draftAPIKey.isEmpty {
                                Button("清空") {
                                    draftAPIKey = ""
                                    testResultMessage = nil
                                }
                                .appFont(.caption)
                            }
                            Button(showAPIKey ? "隐藏" : "显示") {
                                showAPIKey.toggle()
                            }
                            .appFont(.caption)
                        }

                        Group {
                            if showAPIKey {
                                TextField("输入你的 API Key（无鉴权可填 local）", text: $draftAPIKey)
                                    .appFont(.subheadline.monospaced())
                            } else {
                                SecureField("输入你的 API Key（无鉴权可填 local）", text: $draftAPIKey)
                                    .appFont(.subheadline)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isKeyboardActive)
                    }

                    Button {
                        Task { await runConnectionTest() }
                    } label: {
                        HStack(spacing: 8) {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在测试模型连通性…")
                            } else {
                                Label("测试接口连通性", systemImage: "antenna.radiowaves.left.and.right")
                            }
                        }
                    }
                    .disabled(isTesting || draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let testResultMessage {
                        Label(
                            testResultMessage,
                            systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .appFont(.footnote)
                        .foregroundStyle(testSucceeded ? AppTheme.success : AppTheme.danger)
                    }
                } header: {
                    Text("视觉大模型接口参数")
                } footer: {
                    Text("Claude 预设走 Anthropic 原生 Messages API（`/v1/messages`），API Key 在 platform.claude.com 创建；其余预设支持任意兼容 OpenAI `/chat/completions` 图像输入（`image_url`）的视觉模型，例如千问 VL、GPT-4o、GLM-4V 或本地部署的 Ollama/vLLM；列表接口返回的模型需自行确认支持图像输入。")
                }
                .listRowBackground(AppTheme.cardBackground)

                Section("隐私与存储说明") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("API Key 仅保存在本机，不会上传到第三方同步服务器。", systemImage: "lock.shield")
                        Label("仅在你主动使用「拍照识图记单次」并开启在线识别时，才向你填写的地址发送压缩照片。", systemImage: "photo.badge.checkmark")
                        Label("病历识别与包装成分表识别严格纯本地离线运行；语音备忘默认离线，仅在你主动开启云端辅助时才复用上方配置。", systemImage: "iphone.gen3")
                    }
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                }
                .listRowBackground(AppTheme.cardBackground)
            }
            .appFormSurface()
            .contentMargins(.bottom, 24, for: .scrollContent)
            .navigationTitle("视觉识图模型设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        settingsStore.save(settings: draftSettings, apiKey: draftAPIKey)
                        onSaved?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { isKeyboardActive = false }
                }
            }
            .onAppear {
                draftSettings = settingsStore.settings
                draftAPIKey = settingsStore.apiKey
            }
        }
    }

    private var previewIsReady: Bool {
        draftSettings.isOnlineEnabled
            && !draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && draftSettings.normalizedInferenceURL() != nil
            && !draftSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var previewStatusText: String {
        if !draftSettings.isOnlineEnabled {
            return "仅本地离线识别"
        }
        if draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "未填 Key · 自动走本地识别"
        }
        if draftSettings.normalizedInferenceURL() == nil || draftSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "参数不完整 · 自动走本地识别"
        }
        return "在线大模型优先"
    }

    /// 可用模型点选列表（行高约 32，最多展示 220pt 后滚动）
    private var modelListBox: some View {
        let listHeight = min(CGFloat(availableModels.count) * 32 + 8, 220)
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(availableModels, id: \.self) { modelID in
                    Button {
                        draftSettings.modelName = modelID
                    } label: {
                        HStack(spacing: 6) {
                            Text(modelID)
                                .appFont(.footnote.monospaced())
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if draftSettings.modelName == modelID {
                                Image(systemName: "checkmark")
                                    .appFont(.footnote.weight(.semibold))
                                    .foregroundStyle(AppTheme.success)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(height: listHeight)
        .frame(maxWidth: .infinity)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    @MainActor
    private func fetchAvailableModels() async {
        isKeyboardActive = false
        isFetchingModels = true
        modelsFetchMessage = nil
        defer { isFetchingModels = false }

        do {
            let models = try await settingsStore.fetchAvailableModels(settings: draftSettings, apiKey: draftAPIKey)
            availableModels = models
            modelsFetchSucceeded = true
            modelsFetchMessage = "已拉取 \(models.count) 个模型，请在下方点选支持图像输入的型号"
        } catch {
            availableModels = []
            modelsFetchSucceeded = false
            modelsFetchMessage = error.localizedDescription
        }
    }

    @MainActor
    private func runConnectionTest() async {
        isKeyboardActive = false
        isTesting = true
        testResultMessage = nil
        defer { isTesting = false }

        do {
            let okText = try await settingsStore.testConnection(settings: draftSettings, apiKey: draftAPIKey)
            testSucceeded = true
            testResultMessage = okText
        } catch {
            testSucceeded = false
            testResultMessage = error.localizedDescription
        }
    }
}
