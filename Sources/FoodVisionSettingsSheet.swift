import SwiftUI

/// 食物拍照识图视觉大模型设置弹窗
struct FoodVisionSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settingsStore = FoodVisionSettingsStore.shared

    var onSaved: (() -> Void)? = nil

    @State private var draftSettings = FoodVisionSettings()
    @State private var draftAPIKey: String = ""
    @State private var showAPIKey = false
    @State private var isTesting = false
    @State private var testResultMessage: String?
    @State private var testSucceeded = false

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
                                .fill(previewIsReady ? Color(hex: "#10B981") : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(previewStatusText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(previewIsReady ? Color(hex: "#10B981") : .secondary)
                        }
                    }
                } header: {
                    Text("识别策略")
                } footer: {
                    Text("开启并配置视觉模型后，拍照可直接看图识别多类食物、估算克重并计算大卡；未配置、关闭或无网时自动降级为纯本地离线识别。")
                }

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
                                || draftSettings.modelName == FoodVisionProviderPreset.openai.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.siliconflow.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.zhipu.defaultModelName
                                || draftSettings.modelName == FoodVisionProviderPreset.gemini.defaultModelName {
                                draftSettings.modelName = ""
                            }
                        }
                        testResultMessage = nil
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("接口 Base URL（OpenAI 兼容格式）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("https://dashscope.aliyuncs.com/compatible-mode/v1", text: $draftSettings.baseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())
                            .focused($isKeyboardActive)
                        if let resolved = draftSettings.normalizedChatCompletionsURL() {
                            Text("实际请求：\(resolved.absoluteString)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("视觉模型名称")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(draftSettings.preset.modelPlaceholder, text: $draftSettings.modelName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.subheadline.monospaced())
                            .focused($isKeyboardActive)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("API Key")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !draftAPIKey.isEmpty {
                                Button("清空") {
                                    draftAPIKey = ""
                                    testResultMessage = nil
                                }
                                .font(.caption)
                            }
                            Button(showAPIKey ? "隐藏" : "显示") {
                                showAPIKey.toggle()
                            }
                            .font(.caption)
                        }

                        Group {
                            if showAPIKey {
                                TextField("输入你的 API Key（无鉴权可填 local）", text: $draftAPIKey)
                                    .font(.subheadline.monospaced())
                            } else {
                                SecureField("输入你的 API Key（无鉴权可填 local）", text: $draftAPIKey)
                                    .font(.subheadline)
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
                        .font(.footnote)
                        .foregroundStyle(testSucceeded ? Color(hex: "#10B981") : Color.red)
                    }
                } header: {
                    Text("视觉大模型接口参数")
                } footer: {
                    Text("支持任意兼容 OpenAI `/chat/completions` 图像输入（`image_url`）的视觉模型，例如千问 VL、GPT-4o、Gemini、GLM-4V、豆包或本地部署的 Ollama/vLLM。")
                }

                Section("隐私与存储说明") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("API Key 仅保存在本机，不会上传到第三方同步服务器。", systemImage: "lock.shield")
                        Label("仅在你主动使用「拍照识图记单次」并开启在线识别时，才向你填写的地址发送压缩照片。", systemImage: "photo.badge.checkmark")
                        Label("语音备忘、病历识别与包装成分表识别仍严格纯本地离线运行。", systemImage: "iphone.gen3")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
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
            && draftSettings.normalizedChatCompletionsURL() != nil
            && !draftSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var previewStatusText: String {
        if !draftSettings.isOnlineEnabled {
            return "仅本地离线识别"
        }
        if draftAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "未填 Key · 自动走本地识别"
        }
        if draftSettings.normalizedChatCompletionsURL() == nil || draftSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "参数不完整 · 自动走本地识别"
        }
        return "在线大模型优先"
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
