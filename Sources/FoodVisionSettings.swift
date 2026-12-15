import Foundation
import Security
import SwiftUI

/// 支持的视觉大模型接口预设（Claude 走 Anthropic 原生 Messages API，其余走 OpenAI Chat Completions Vision 兼容协议）
enum FoodVisionProviderPreset: String, Codable, CaseIterable, Identifiable {
    case qwen
    case anthropic
    case openai
    case zhipu
    case deepseek
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .qwen: return "阿里千问 (百炼)"
        case .anthropic: return "Claude (Anthropic)"
        case .openai: return "OpenAI"
        case .zhipu: return "智谱 GLM-4V"
        case .deepseek: return "DeepSeek"
        case .custom: return "自定义兼容接口"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .anthropic: return ClaudeMessagesClient.defaultBaseURL
        case .openai: return "https://api.openai.com/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .custom: return ""
        }
    }

    var defaultModelName: String {
        switch self {
        case .qwen: return "qwen-vl-max-latest"
        case .anthropic: return ClaudeMessagesClient.defaultModel
        case .openai: return "gpt-4o-mini"
        case .zhipu: return "glm-4v-flash"
        case .deepseek: return "deepseek-chat"
        case .custom: return ""
        }
    }

    var modelPlaceholder: String {
        switch self {
        case .qwen: return "如 qwen-vl-max-latest / qwen-vl-plus"
        case .anthropic: return "如 claude-opus-5-5 / claude-sonnet-5-5 / claude-haiku-5-5"
        case .openai: return "如 gpt-4o-mini / gpt-4.1-mini"
        case .zhipu: return "如 glm-4v-flash / glm-4v-plus"
        case .deepseek: return "如 deepseek-chat / deepseek-reasoner"
        case .custom: return "如 qwen2.5-vl-7b-instruct"
        }
    }

    /// 是否走 Anthropic 原生 Messages API
    var usesClaudeMessagesAPI: Bool { self == .anthropic }
}

/// 食物拍照识图视觉大模型配置
struct FoodVisionSettings: Codable, Equatable {
    var isOnlineEnabled: Bool = true
    var preset: FoodVisionProviderPreset = .qwen
    var baseURL: String = FoodVisionProviderPreset.qwen.defaultBaseURL
    var modelName: String = FoodVisionProviderPreset.qwen.defaultModelName

    private enum CodingKeys: String, CodingKey {
        case isOnlineEnabled, preset, baseURL, modelName
    }

    init() {}

    // 旧版本预设被移除时回退默认选中项，保留已填写的地址与模型名
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isOnlineEnabled = try c.decodeIfPresent(Bool.self, forKey: .isOnlineEnabled) ?? true
        if let raw = try c.decodeIfPresent(String.self, forKey: .preset),
           let parsed = FoodVisionProviderPreset(rawValue: raw) {
            preset = parsed
        } else {
            preset = .qwen
        }
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? FoodVisionProviderPreset.qwen.defaultBaseURL
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? FoodVisionProviderPreset.qwen.defaultModelName
    }

    /// 实际发起推理请求的地址：Claude 预设为 `{base}/messages`，其余为 `{base}/chat/completions`
    func normalizedInferenceURL() -> URL? {
        if preset.usesClaudeMessagesAPI {
            return ClaudeMessagesClient.messagesURL(baseURL: baseURL)
        }
        return normalizedChatCompletionsURL()
    }

    func normalizedChatCompletionsURL() -> URL? {
        let trimmed = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = parsed.host,
              !host.isEmpty else {
            return nil
        }

        let path = parsed.path
        if path.hasSuffix("/chat/completions") {
            return parsed
        }
        if path.isEmpty || path == "/" {
            return parsed.appendingPathComponent("v1").appendingPathComponent("chat").appendingPathComponent("completions")
        }
        return parsed.appendingPathComponent("chat").appendingPathComponent("completions")
    }

    /// 推导模型列表接口地址（GET {base}/models）
    func normalizedModelsListURL() -> URL? {
        if preset.usesClaudeMessagesAPI {
            return ClaudeMessagesClient.modelsURL(baseURL: baseURL)
        }
        guard let completionsURL = normalizedChatCompletionsURL() else { return nil }
        let text = completionsURL.absoluteString
        let suffix = "/chat/completions"
        let base = text.hasSuffix(suffix) ? String(text.dropLast(suffix.count)) : text
        return URL(string: base + "/models")
    }
}

enum FoodVisionSettingsError: LocalizedError {
    case invalidEndpoint
    case missingAPIKey
    case missingModelName
    case invalidServerResponse(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "接口 Base URL 无效，请填写以 https:// 开头的接口地址"
        case .missingAPIKey:
            return "请先填写 API Key"
        case .missingModelName:
            return "请填写支持图像识别的模型名称"
        case .invalidServerResponse(let statusCode, let message):
            let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "接口返回 HTTP \(statusCode)" : "接口返回 HTTP \(statusCode)：\(clean)"
        }
    }
}

/// 视觉识图大模型配置存储（API Key 优先保存在系统 Keychain，侧载环境自动降级本机沙盒偏好）
@MainActor
final class FoodVisionSettingsStore: ObservableObject {
    static let shared = FoodVisionSettingsStore()

    @Published var settings: FoodVisionSettings
    @Published var apiKey: String

    private static let settingsDefaultsKey = "mousememo.food_vision.settings.v1"
    private static let fallbackKeyDefaultsKey = "mousememo.food_vision.api_key_fallback.v1"
    private static let keychainService = "com.mouse.memo.MouseMemo.food-vision"
    private static let keychainAccount = "vision-api-key"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsDefaultsKey),
           let decoded = try? JSONDecoder().decode(FoodVisionSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = FoodVisionSettings()
        }
        self.apiKey = Self.loadAPIKey()
    }

    var hasAPIKey: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isConfiguredAndEnabled: Bool {
        settings.isOnlineEnabled
            && hasAPIKey
            && settings.normalizedInferenceURL() != nil
            && !settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var statusSummaryText: String {
        let model = settings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hasAPIKey {
            return "未配置视觉模型 · 当前纯本地离线识别"
        }
        if !settings.isOnlineEnabled {
            return "已暂停视觉模型 · 当前纯本地离线识别"
        }
        if settings.normalizedInferenceURL() == nil || model.isEmpty {
            return "模型配置不完整 · 当前纯本地离线识别"
        }
        return "视觉大模型就绪 (\(model))"
    }

    func save(settings newSettings: FoodVisionSettings, apiKey newKey: String) {
        var cleaned = newSettings
        cleaned.baseURL = newSettings.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.modelName = newSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)

        self.settings = cleaned
        self.apiKey = trimmedKey

        if let encoded = try? JSONEncoder().encode(cleaned) {
            UserDefaults.standard.set(encoded, forKey: Self.settingsDefaultsKey)
        }
        Self.saveAPIKey(trimmedKey)
    }

    func testConnection(settings testSettings: FoodVisionSettings, apiKey testKey: String) async throws -> String {
        guard let url = testSettings.normalizedInferenceURL() else {
            throw FoodVisionSettingsError.invalidEndpoint
        }
        let cleanedKey = testKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedKey.isEmpty else {
            throw FoodVisionSettingsError.missingAPIKey
        }
        let cleanedModel = testSettings.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedModel.isEmpty else {
            throw FoodVisionSettingsError.missingModelName
        }

        if testSettings.preset.usesClaudeMessagesAPI {
            let payload: [String: Any] = [
                "model": cleanedModel,
                "messages": [["role": "user", "content": "请只回复 OK"]]
            ]
            _ = try await ClaudeMessagesClient.send(url: url, apiKey: cleanedKey, openAIStylePayload: payload, timeout: 30)
            return "连接成功，模型「\(cleanedModel)」可正常响应"
        }

        let body: [String: Any] = [
            "model": cleanedModel,
            "messages": [
                ["role": "user", "content": "请只回复 OK"]
            ],
            "max_tokens": 12,
            "temperature": 0
        ]
        let payload = try JSONSerialization.data(withJSONObject: body)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(cleanedKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = payload

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: 0, message: "无效网络响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let errText = Self.extractErrorMessage(from: data)
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: http.statusCode, message: errText)
        }
        return "连接成功，模型「\(cleanedModel)」可正常响应"
    }

    /// 拉取 OpenAI 兼容的可用模型列表（GET {base}/models）
    func fetchAvailableModels(settings listSettings: FoodVisionSettings, apiKey listKey: String) async throws -> [String] {
        guard let url = listSettings.normalizedModelsListURL() else {
            throw FoodVisionSettingsError.invalidEndpoint
        }
        let cleanedKey = listKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedKey.isEmpty else {
            throw FoodVisionSettingsError.missingAPIKey
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        if listSettings.preset.usesClaudeMessagesAPI {
            ClaudeMessagesClient.applyHeaders(to: &request, apiKey: cleanedKey)
        } else {
            request.setValue("Bearer \(cleanedKey)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: 0, message: "无效网络响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: http.statusCode, message: Self.extractErrorMessage(from: data))
        }

        let modelIDs = Self.parseModelIDs(from: data)
        guard !modelIDs.isEmpty else {
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: http.statusCode, message: "接口未返回任何模型 ID")
        }
        return modelIDs
    }

    /// 兼容 OpenAI 标准 `{"data":[{"id":...}]}` 与部分本地服务直接返回的字符串数组
    nonisolated static func parseModelIDs(from data: Data) -> [String] {
        let rawIDs: [String]
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let rows = json["data"] as? [Any] {
            rawIDs = rows.compactMap { ($0 as? [String: Any])?["id"] as? String }
        } else if let rows = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            rawIDs = rows.compactMap { $0 as? String }
        } else {
            rawIDs = []
        }
        return Array(Set(
            rawIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )).sorted()
    }

    nonisolated static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorDict = json["error"] as? [String: Any],
               let message = errorDict["message"] as? String {
                return message
            }
            if let message = json["message"] as? String {
                return message
            }
        }
        if let raw = String(data: data, encoding: .utf8) {
            return String(raw.prefix(160))
        }
        return ""
    }

    // MARK: - Keychain + Sideload Fallback

    private static func loadAPIKey() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           let key = String(data: data, encoding: .utf8),
           !key.isEmpty {
            return key
        }

        return UserDefaults.standard.string(forKey: fallbackKeyDefaultsKey) ?? ""
    }

    private static func saveAPIKey(_ key: String) {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]

        if key.isEmpty {
            SecItemDelete(baseQuery as CFDictionary)
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
            return
        }

        guard let data = key.data(using: .utf8) else { return }

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
            return
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
        } else {
            // 部分未签名侧载容器可能限制 Keychain，降级至本地沙盒偏好以免丢失 Key
            UserDefaults.standard.set(key, forKey: fallbackKeyDefaultsKey)
        }
    }
}
