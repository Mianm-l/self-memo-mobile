import Foundation
import Security
import SwiftUI

/// 支持的视觉大模型接口预设（均走 OpenAI Chat Completions Vision 兼容协议）
enum FoodVisionProviderPreset: String, Codable, CaseIterable, Identifiable {
    case qwen
    case openai
    case siliconflow
    case zhipu
    case volcengine
    case gemini
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .qwen: return "阿里千问 (百炼)"
        case .openai: return "OpenAI"
        case .siliconflow: return "硅基流动 (SiliconFlow)"
        case .zhipu: return "智谱 GLM-4V"
        case .volcengine: return "火山方舟 (豆包)"
        case .gemini: return "Google Gemini (兼容)"
        case .custom: return "自定义兼容接口"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .openai: return "https://api.openai.com/v1"
        case .siliconflow: return "https://api.siliconflow.cn/v1"
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .volcengine: return "https://ark.cn-beijing.volces.com/api/v3"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .custom: return ""
        }
    }

    var defaultModelName: String {
        switch self {
        case .qwen: return "qwen-vl-max-latest"
        case .openai: return "gpt-4o-mini"
        case .siliconflow: return "Qwen/Qwen2.5-VL-72B-Instruct"
        case .zhipu: return "glm-4v-flash"
        case .volcengine: return ""
        case .gemini: return "gemini-2.5-flash"
        case .custom: return ""
        }
    }

    var modelPlaceholder: String {
        switch self {
        case .qwen: return "如 qwen-vl-max-latest / qwen-vl-plus"
        case .openai: return "如 gpt-4o-mini / gpt-4.1-mini"
        case .siliconflow: return "如 Qwen/Qwen2.5-VL-72B-Instruct"
        case .zhipu: return "如 glm-4v-flash / glm-4v-plus"
        case .volcengine: return "填入推理接入点 ep-... 或 doubao-1.5-vision-pro"
        case .gemini: return "如 gemini-2.5-flash"
        case .custom: return "如 qwen2.5-vl-7b-instruct"
        }
    }
}

/// 食物拍照识图视觉大模型配置
struct FoodVisionSettings: Codable, Equatable {
    var isOnlineEnabled: Bool = true
    var preset: FoodVisionProviderPreset = .qwen
    var baseURL: String = FoodVisionProviderPreset.qwen.defaultBaseURL
    var modelName: String = FoodVisionProviderPreset.qwen.defaultModelName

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
}

enum FoodVisionSettingsError: LocalizedError {
    case invalidEndpoint
    case missingAPIKey
    case missingModelName
    case invalidServerResponse(statusCode: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "接口 Base URL 无效，请填写以 https:// 开头的兼容地址"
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
            && settings.normalizedChatCompletionsURL() != nil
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
        if settings.normalizedChatCompletionsURL() == nil || model.isEmpty {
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
        guard let url = testSettings.normalizedChatCompletionsURL() else {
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
