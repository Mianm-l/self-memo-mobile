import Foundation

/// Claude（Anthropic）原生 Messages API 客户端。
///
/// 应用里其余云端调用都按 OpenAI `/chat/completions` 的格式拼请求体，这里把同一份请求体
/// 转成 Messages API 格式发出（`POST {base}/messages`，`x-api-key` + `anthropic-version` 头），
/// 再把回复里的文本块拼成字符串返回，调用方无需关心两种协议的差异。
enum ClaudeMessagesClient {
    static let apiVersion = "2026-10-21"
    static let defaultBaseURL = "https://api.anthropic.com/v1"
    static let defaultModel = "claude-opus-5-5"

    /// 思考深度：识图与语音提炼都属于单次短任务，默认 low，兼顾速度与费用
    enum Effort: String {
        case low, medium, high
    }

    enum ClientError: LocalizedError {
        case unsupportedContent(String)
        case refused(String)
        case truncated
        case emptyResponse

        var errorDescription: String? {
            switch self {
            case .unsupportedContent(let kind):
                return "Claude 接口不支持「\(kind)」类型的输入"
            case .refused(let detail):
                let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? "Claude 拒绝了本次请求" : "Claude 拒绝了本次请求：\(clean)"
            case .truncated:
                return "Claude 回复超出长度上限被截断"
            case .emptyResponse:
                return "Claude 未返回文本内容"
            }
        }
    }

    // MARK: - URL

    /// 由 Base URL 推导 `/v1/messages` 地址；已填完整地址时原样使用
    static func messagesURL(baseURL: String) -> URL? {
        endpoint(baseURL: baseURL, tail: "messages")
    }

    /// 由 Base URL 推导 `/v1/models` 地址
    static func modelsURL(baseURL: String) -> URL? {
        guard let url = endpoint(baseURL: baseURL, tail: "models"),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        return comps.url
    }

    private static func endpoint(baseURL: String, tail: String) -> URL? {
        let trimmed = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        var path = parsed.path
        for known in ["/messages", "/models"] where path.hasSuffix(known) {
            path = String(path.dropLast(known.count))
        }
        var comps = URLComponents()
        comps.scheme = parsed.scheme
        comps.host = host
        comps.port = parsed.port
        comps.path = (path.isEmpty || path == "/" ? "/v1" : path) + "/" + tail
        return comps.url
    }

    // MARK: - Requests

    static func applyHeaders(to request: inout URLRequest, apiKey: String) {
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
    }

    /// 发送一份 OpenAI 风格请求体（model / messages / max_tokens），返回 Claude 回复正文
    static func send(
        url: URL,
        apiKey: String,
        openAIStylePayload payload: [String: Any],
        effort: Effort = .low,
        timeout: TimeInterval
    ) async throws -> String {
        let body = try makeRequestBody(from: payload, effort: effort, url: url)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyHeaders(to: &request, apiKey: apiKey)
        if usesFirstPartyAPI(url) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FoodVisionSettingsError.invalidServerResponse(statusCode: 0, message: "无效网络响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw FoodVisionSettingsError.invalidServerResponse(
                statusCode: http.statusCode,
                message: FoodVisionSettingsStore.extractErrorMessage(from: data)
            )
        }
        return try parseResponseText(from: data)
    }

    /// 只对官方地址开启服务端拒答回退（被安全分类器拒绝时自动换模型重试）；代理地址可能不认这个 beta
    private static func usesFirstPartyAPI(_ url: URL) -> Bool {
        url.host?.lowercased() == "api.anthropic.com"
    }

    // MARK: - Conversion (internal for unit tests)

    /// OpenAI 风格请求体 → Messages API 请求体：
    /// system 消息移到顶层 `system`；`image_url` 的 data URI 转为 base64 图片块；
    /// 不再发送 temperature / top_p（新版 API 会直接 400）
    static func makeRequestBody(from payload: [String: Any], effort: Effort, url: URL? = nil) throws -> [String: Any] {
        let rawMessages = payload["messages"] as? [[String: Any]] ?? []
        var systemTexts: [String] = []
        var messages: [[String: Any]] = []

        for message in rawMessages {
            let role = message["role"] as? String ?? "user"
            if role == "system" {
                if let text = message["content"] as? String {
                    systemTexts.append(text)
                } else if let parts = message["content"] as? [[String: Any]] {
                    systemTexts.append(contentsOf: parts.compactMap { $0["text"] as? String })
                }
                continue
            }
            let content: Any
            if let text = message["content"] as? String {
                content = text
            } else if let parts = message["content"] as? [[String: Any]] {
                content = try parts.map(convertContentPart)
            } else {
                continue
            }
            messages.append(["role": role == "assistant" ? "assistant" : "user", "content": content])
        }

        // 思考会占用 max_tokens 预算，调用方给的很小（如连通测试的 12）时抬到下限，避免正文被挤空
        let requested = payload["max_tokens"] as? Int ?? 0
        var body: [String: Any] = [
            "model": payload["model"] as? String ?? defaultModel,
            "max_tokens": max(requested, 8192),
            "messages": messages
        ]
        if supportsEffort(body["model"] as? String ?? "") {
            body["output_config"] = ["effort": effort.rawValue]
        }
        let system = systemTexts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !system.isEmpty {
            body["system"] = system
        }
        if let url, usesFirstPartyAPI(url) {
            body["fallbacks"] = "default"
        }
        return body
    }

    /// Sonnet 4.5 / Haiku 4.5 及 Claude 3 系列不接受 effort 参数，传了会 400
    static func supportsEffort(_ model: String) -> Bool {
        let id = model.lowercased()
        let legacy = ["claude-3", "claude-sonnet-4-5", "claude-haiku-4-5", "claude-sonnet-4-2", "claude-opus-4-1", "claude-opus-4-2", "claude-sonnet-4-0", "claude-opus-4-0"]
        return !legacy.contains { id.hasPrefix($0) }
    }

    private static func convertContentPart(_ part: [String: Any]) throws -> [String: Any] {
        let type = part["type"] as? String ?? ""
        switch type {
        case "text":
            return ["type": "text", "text": part["text"] as? String ?? ""]
        case "image_url":
            let urlString = (part["image_url"] as? [String: Any])?["url"] as? String ?? ""
            if let (mediaType, data) = splitDataURI(urlString) {
                return ["type": "image", "source": ["type": "base64", "media_type": mediaType, "data": data]]
            }
            return ["type": "image", "source": ["type": "url", "url": urlString]]
        default:
            throw ClientError.unsupportedContent(type)
        }
    }

    /// `data:image/jpeg;base64,XXXX` → ("image/jpeg", "XXXX")
    static func splitDataURI(_ uri: String) -> (String, String)? {
        guard uri.hasPrefix("data:"),
              let comma = uri.firstIndex(of: ",") else { return nil }
        let header = uri[uri.index(uri.startIndex, offsetBy: 5)..<comma]
        guard header.hasSuffix(";base64") else { return nil }
        let mediaType = String(header.dropLast(";base64".count))
        return (mediaType.isEmpty ? "image/jpeg" : mediaType, String(uri[uri.index(after: comma)...]))
    }

    /// 读取回复：先看 stop_reason，再拼接所有 text 块（thinking 块忽略）
    static func parseResponseText(from data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.emptyResponse
        }
        let stopReason = root["stop_reason"] as? String
        if stopReason == "refusal" {
            let details = root["stop_details"] as? [String: Any]
            throw ClientError.refused(details?["explanation"] as? String ?? "")
        }
        let blocks = root["content"] as? [[String: Any]] ?? []
        let text = blocks
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw stopReason == "max_tokens" ? ClientError.truncated : ClientError.emptyResponse
        }
        return text
    }
}
