import Foundation
import Security

enum VoiceCloudError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case unsupportedASRForSharedPreset(String)
    case httpError(Int, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured(let reason):
            return reason
        case .invalidURL:
            return "云端接口 Base URL 无效，请填写以 https:// 开头的地址。"
        case .unsupportedASRForSharedPreset(let name):
            return "当前共用的「\(name)」暂不提供标准语音转写接口，已自动为您切换本地模型转写并继续用「\(name)」提炼重点。"
        case .httpError(let code, let detail):
            let clean = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "云端接口返回 HTTP \(code)" : "云端接口报错 (\(code))：\(clean)"
        case .emptyResponse:
            return "云端接口未返回有效文本内容。"
        }
    }
}

enum VoiceCloudASRTransport: Equatable, Sendable {
    case none
    case multipartAudioTranscriptions
    case chatCompletionsInputAudio
}

struct VoiceResolvedCloudEndpoint: Equatable, Sendable {
    let sourceLabel: String
    let baseURL: String
    let apiKey: String
    let asrTransport: VoiceCloudASRTransport
    let asrModel: String
    let llmModel: String
    let isSiliconFlowStyle: Bool

    var hasValidKeyAndURL: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        chatCompletionsURL != nil
    }

    var chatCompletionsURL: URL? {
        Self.normalizeEndpoint(baseURL: baseURL, suffix: ["chat", "completions"])
    }

    var audioTranscriptionsURL: URL? {
        Self.normalizeEndpoint(baseURL: baseURL, suffix: ["audio", "transcriptions"])
    }

    private static func normalizeEndpoint(baseURL: String, suffix: [String]) -> URL? {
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

        let targetTail = "/" + suffix.joined(separator: "/")
        if parsed.path.hasSuffix(targetTail) {
            return parsed
        }
        if parsed.path.isEmpty || parsed.path == "/" {
            var u = parsed.appendingPathComponent("v1")
            for part in suffix { u = u.appendingPathComponent(part) }
            return u
        }
        var u = parsed
        for part in suffix { u = u.appendingPathComponent(part) }
        return u
    }
}

/// 语音云端配置解析、独立 Key 存储与 OpenAI 兼容语音转写 / 大模型提炼客户端
enum VoiceCloudTranscriber {

    private static let fallbackKeyDefaultsKey = "mousememo.voice_cloud.api_key_fallback.v1"
    private static let keychainService = "com.mouse.memo.MouseMemo.voice-cloud"
    private static let keychainAccount = "voice-cloud-api-key"

    // MARK: - Resolve Shared Pet Config or Custom Config

    @MainActor
    static func resolveEndpoint(settings: VoiceMemoSettings) -> VoiceResolvedCloudEndpoint {
        if settings.cloudSharePetVisionConfig {
            let sharedStore = FoodVisionSettingsStore.shared
            let shared = sharedStore.settings
            let key = sharedStore.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let llmModel = shared.modelName.trimmingCharacters(in: .whitespacesAndNewlines)

            switch shared.preset {
            case .siliconflow:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · 硅基流动",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .multipartAudioTranscriptions,
                    asrModel: "FunAudioLLM/SenseVoiceSmall",
                    llmModel: llmModel.isEmpty ? "deepseek-ai/DeepSeek-V3" : llmModel,
                    isSiliconFlowStyle: true
                )
            case .openai:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · OpenAI",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .multipartAudioTranscriptions,
                    asrModel: "gpt-4o-mini-transcribe",
                    llmModel: llmModel.isEmpty ? "gpt-4o-mini" : llmModel,
                    isSiliconFlowStyle: false
                )
            case .gemini:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · Gemini",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .chatCompletionsInputAudio,
                    asrModel: llmModel.isEmpty ? "gemini-2.5-flash" : llmModel,
                    llmModel: llmModel.isEmpty ? "gemini-2.5-flash" : llmModel,
                    isSiliconFlowStyle: false
                )
            case .qwen:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · 阿里千问",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .chatCompletionsInputAudio,
                    asrModel: "qwen3-asr-flash",
                    llmModel: llmModel.isEmpty ? "qwen-plus" : llmModel,
                    isSiliconFlowStyle: false
                )
            case .zhipu:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · 智谱 GLM",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .none,
                    asrModel: "",
                    llmModel: llmModel.isEmpty ? "glm-4-flash" : llmModel,
                    isSiliconFlowStyle: false
                )
            case .volcengine:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · 火山豆包",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .none,
                    asrModel: "",
                    llmModel: llmModel,
                    isSiliconFlowStyle: false
                )
            case .custom:
                return VoiceResolvedCloudEndpoint(
                    sourceLabel: "共用宠物页 · 自定义兼容",
                    baseURL: shared.baseURL,
                    apiKey: key,
                    asrTransport: .multipartAudioTranscriptions,
                    asrModel: "whisper-1",
                    llmModel: llmModel,
                    isSiliconFlowStyle: false
                )
            }
        }

        let customKey = loadCustomAPIKey().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBase = settings.cloudCustomBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return VoiceResolvedCloudEndpoint(
            sourceLabel: "语音独立云端配置",
            baseURL: cleanBase,
            apiKey: customKey,
            asrTransport: .multipartAudioTranscriptions,
            asrModel: settings.cloudCustomASRModel.trimmingCharacters(in: .whitespacesAndNewlines),
            llmModel: settings.cloudCustomLLMModel.trimmingCharacters(in: .whitespacesAndNewlines),
            isSiliconFlowStyle: cleanBase.contains("siliconflow")
        )
    }

    // MARK: - Cloud Speech-to-Text

    /// 上传局部均衡后的 16kHz 无损 WAV 切片到云端语音模型，返回带时间戳词元
    static func transcribeAudio(
        asr16k: [Float],
        segments: [VoiceSpeechSegment],
        hotwords: [String],
        endpoint: VoiceResolvedCloudEndpoint,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> [VoiceTimedToken] {
        guard endpoint.hasValidKeyAndURL else {
            throw VoiceCloudError.notConfigured("尚未填写云端 API Key 或 Base URL")
        }
        guard endpoint.asrTransport != .none else {
            throw VoiceCloudError.unsupportedASRForSharedPreset(endpoint.sourceLabel)
        }
        guard !asr16k.isEmpty else { return [] }

        let totalDur = Double(asr16k.count) / 16000.0
        // chat/completions inline base64 控制在 <= 210s，multipart WAV 控制在 <= 360s（约 11MB，零压缩失真）
        let maxChunkSec: Double = endpoint.asrTransport == .chatCompletionsInputAudio ? 210.0 : 360.0
        let windows = splitIntoChunkWindows(totalDuration: totalDur, maxChunkSec: maxChunkSec, segments: segments)

        var allTokens: [VoiceTimedToken] = []
        let totalW = max(1, windows.count)

        for (wIdx, win) in windows.enumerated() {
            if Task.isCancelled { break }
            onProgress(
                0.36 + 0.44 * (Double(wIdx) / Double(totalW)),
                "正在云端高精度转写 (\(wIdx + 1)/\(totalW))..."
            )

            let sIdx = max(0, min(asr16k.count - 1, Int(win.startTime * 16000.0)))
            let eIdx = max(sIdx + 1, min(asr16k.count, Int(win.endTime * 16000.0)))
            let slice = Array(asr16k[sIdx..<eIdx])
            guard slice.count >= 3200 else { continue }

            let tempWAV = FileManager.default.temporaryDirectory
                .appendingPathComponent("voice-cloud-\(UUID().uuidString).wav")
            try VoiceAudioEnhancer.writeWAV16k(samples: slice, sampleRate: 16000.0, to: tempWAV)
            defer { try? FileManager.default.removeItem(at: tempWAV) }

            let wavData = try Data(contentsOf: tempWAV)
            let chunkSegs = segments.filter { $0.endTime > win.startTime && $0.startTime < win.endTime }

            switch endpoint.asrTransport {
            case .multipartAudioTranscriptions:
                let tokens = try await uploadMultipartTranscription(
                    wavData: wavData,
                    windowStart: win.startTime,
                    windowEnd: win.endTime,
                    windowSegments: chunkSegs,
                    hotwords: hotwords,
                    endpoint: endpoint
                )
                allTokens.append(contentsOf: tokens)

            case .chatCompletionsInputAudio:
                let tokens = try await transcribeViaChatInputAudio(
                    wavData: wavData,
                    windowStart: win.startTime,
                    windowEnd: win.endTime,
                    windowSegments: chunkSegs,
                    hotwords: hotwords,
                    endpoint: endpoint
                )
                allTokens.append(contentsOf: tokens)

            case .none:
                break
            }
        }

        return allTokens
    }

    private static func uploadMultipartTranscription(
        wavData: Data,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        windowSegments: [VoiceSpeechSegment],
        hotwords: [String],
        endpoint: VoiceResolvedCloudEndpoint
    ) async throws -> [VoiceTimedToken] {
        guard let url = endpoint.audioTranscriptionsURL else {
            throw VoiceCloudError.invalidURL
        }
        let model = endpoint.asrModel.isEmpty ? "whisper-1" : endpoint.asrModel

        // SiliconFlow SenseVoiceSmall 走纯 JSON；OpenAI / Groq 尝试 verbose_json 拿时间戳，若 400 自动退回 json
        let tryVerbose = !endpoint.isSiliconFlowStyle
        do {
            return try await performMultipartCall(
                url: url,
                apiKey: endpoint.apiKey,
                model: model,
                wavData: wavData,
                useVerboseJSON: tryVerbose,
                prompt: tryVerbose ? hotwords.prefix(30).joined(separator: "、") : nil,
                windowStart: windowStart,
                windowEnd: windowEnd,
                windowSegments: windowSegments
            )
        } catch let err as VoiceCloudError {
            if case .httpError(let code, _) = err, code == 400, tryVerbose {
                return try await performMultipartCall(
                    url: url,
                    apiKey: endpoint.apiKey,
                    model: model,
                    wavData: wavData,
                    useVerboseJSON: false,
                    prompt: nil,
                    windowStart: windowStart,
                    windowEnd: windowEnd,
                    windowSegments: windowSegments
                )
            }
            throw err
        }
    }

    private static func performMultipartCall(
        url: URL,
        apiKey: String,
        model: String,
        wavData: Data,
        useVerboseJSON: Bool,
        prompt: String?,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        windowSegments: [VoiceSpeechSegment]
    ) async throws -> [VoiceTimedToken] {
        let boundary = "MouseMemoBoundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }

        appendField("model", model)
        if useVerboseJSON {
            appendField("response_format", "verbose_json")
            appendField("language", "zh")
        }
        if let prompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }

        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw VoiceCloudError.httpError(0, "无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw VoiceCloudError.httpError(http.statusCode, FoodVisionSettingsStore.extractErrorMessage(from: data))
        }

        struct VerboseResp: Decodable {
            struct Seg: Decodable {
                let start: Double
                let end: Double
                let text: String
            }
            let text: String?
            let segments: [Seg]?
        }

        if let decoded = try? JSONDecoder().decode(VerboseResp.self, from: data) {
            if let segs = decoded.segments, !segs.isEmpty {
                let mapped = segs.compactMap { s -> VoiceTimedToken? in
                    let clean = VoiceSenseVoiceEngine.cleanSenseVoiceText(s.text)
                    guard !clean.isEmpty else { return nil }
                    return VoiceTimedToken(
                        text: clean,
                        startTime: windowStart + max(0.0, s.start),
                        endTime: windowStart + max(s.start + 0.1, s.end),
                        confidence: 0.96,
                        alternatives: []
                    )
                }
                if !mapped.isEmpty { return mapped }
            }
            if let rawText = decoded.text {
                let clean = VoiceSenseVoiceEngine.cleanSenseVoiceText(rawText)
                if !clean.isEmpty {
                    return alignPlainTranscriptToSegments(
                        text: clean,
                        windowStart: windowStart,
                        windowEnd: windowEnd,
                        segments: windowSegments
                    )
                }
            }
        }

        if let plain = String(data: data, encoding: .utf8) {
            let clean = VoiceSenseVoiceEngine.cleanSenseVoiceText(plain)
            if !clean.isEmpty && !clean.hasPrefix("{") {
                return alignPlainTranscriptToSegments(
                    text: clean,
                    windowStart: windowStart,
                    windowEnd: windowEnd,
                    segments: windowSegments
                )
            }
        }

        throw VoiceCloudError.emptyResponse
    }

    private static func transcribeViaChatInputAudio(
        wavData: Data,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        windowSegments: [VoiceSpeechSegment],
        hotwords: [String],
        endpoint: VoiceResolvedCloudEndpoint
    ) async throws -> [VoiceTimedToken] {
        guard let url = endpoint.chatCompletionsURL else {
            throw VoiceCloudError.invalidURL
        }
        let b64 = wavData.base64EncodedString()
        let hint = hotwords.isEmpty ? "" : "可能涉及的专有名词或人名：\(hotwords.prefix(25).joined(separator: "、"))。"
        let promptText = "请把这段语音完整、逐字逐句地转录为中文文本（保留出现的英文单词和数字，加上自然中文标点）。不要总结、不要改写、不要省略任何说话内容。\(hint)只输出转录正文。"

        let payload: [String: Any] = [
            "model": endpoint.asrModel,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        ["type": "text", "text": promptText],
                        ["type": "input_audio", "input_audio": ["data": b64, "format": "wav"]]
                    ]
                ]
            ],
            "temperature": 0.1
        ]

        let rawContent = try await postChatCompletion(url: url, apiKey: endpoint.apiKey, payload: payload, timeout: 180)
        let clean = VoiceSenseVoiceEngine.cleanSenseVoiceText(rawContent)
        guard !clean.isEmpty else { throw VoiceCloudError.emptyResponse }
        return alignPlainTranscriptToSegments(
            text: clean,
            windowStart: windowStart,
            windowEnd: windowEnd,
            segments: windowSegments
        )
    }

    // MARK: - Cloud LLM Proofreading & Key-Point Extraction

    static func proofreadTranscript(
        _ transcript: String,
        hotwords: [String],
        speakerNames: [String],
        endpoint: VoiceResolvedCloudEndpoint
    ) async -> String {
        let clean = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard endpoint.hasValidKeyAndURL, !endpoint.llmModel.isEmpty, clean.count >= 20 else {
            return clean
        }
        guard let url = endpoint.chatCompletionsURL else { return clean }

        let vocab = (hotwords + speakerNames.filter { !$0.hasPrefix("说话人") })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        let vocabHint = vocab.isEmpty ? "无" : Array(Set(vocab)).prefix(30).joined(separator: "、")

        // 分块校对（每块 <= 1800 字），避免超长会议漏段
        let paragraphs = clean.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        var chunks: [String] = []
        var buf = ""
        for p in paragraphs {
            if buf.isEmpty { buf = p }
            else if buf.count + p.count + 2 <= 1800 { buf += "\n\n" + p }
            else { chunks.append(buf); buf = p }
        }
        if !buf.isEmpty { chunks.append(buf) }

        var results: [String] = []
        for chunk in chunks {
            let sysPrompt = """
            你是中文会议语音转写校对专家。请修正这段口语转写中的同音错别字、常见专业词误差和明显缺失的标点断句。
            严格要求：
            1. 绝对不要总结、删减、改写原意或编造内容，必须保留所有原句和数字/人名/日期。
            2. 参考专有名词和人名：\(vocabHint)。
            3. 只输出校对后的正文文本，不要任何说明或前缀。
            """
            let payload: [String: Any] = [
                "model": endpoint.llmModel,
                "messages": [
                    ["role": "system", "content": sysPrompt],
                    ["role": "user", "content": chunk]
                ],
                "temperature": 0.1
            ]
            if let out = try? await postChatCompletion(url: url, apiKey: endpoint.apiKey, payload: payload, timeout: 60) {
                let candidate = out.trimmingCharacters(in: .whitespacesAndNewlines)
                let ratio = Double(candidate.count) / Double(max(1, chunk.count))
                if !candidate.isEmpty && ratio >= 0.72 && ratio <= 1.28 {
                    results.append(candidate)
                    continue
                }
            }
            results.append(chunk)
        }
        return results.joined(separator: "\n\n")
    }

    static func extractSummary(
        fullTranscript: String,
        utterances: [VoiceUtterance],
        speakers: [VoiceSpeakerProfile],
        manualBookmarks: [TimeInterval],
        manualKeySentences: [String],
        customHotwords: [String],
        createdAt: Date,
        existingTitle: String?,
        endpoint: VoiceResolvedCloudEndpoint
    ) async -> VoiceSummaryOutput? {
        let clean = fullTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard endpoint.hasValidKeyAndURL, !endpoint.llmModel.isEmpty, clean.count >= 30,
              let url = endpoint.chatCompletionsURL else {
            return nil
        }

        let baseline = VoiceSummaryExtractor.extract(
            fullTranscript: clean,
            from: utterances,
            speakers: speakers,
            manualBookmarks: manualBookmarks,
            manualKeySentences: manualKeySentences,
            customHotwords: customHotwords,
            createdAt: createdAt,
            existingTitle: existingTitle
        )

        let speakerMap = Dictionary(uniqueKeysWithValues: speakers.map { ($0.id, $0) })
        let clipped = clean.count > 9000 ? String(clean.prefix(9000)) : clean

        let sysPrompt = """
        你是专业会议纪要整理专家。请从用户的语音转写全文中，精准提取最有信息量的讲话重点、决策结论、行动待办与关键词。
        只输出严格合法的 JSON（不要 markdown 代码块，不要任何多余解释），格式如下：
        {"title":"8到16字精准主题","keywords":["词1","词2"],"keyPoints":[{"category":"decision或keyPoint","text":"完整简练的重点陈述句"}],"actionItems":[{"title":"具体待办","owner":"负责人或空字符串","due":"时间节点或空字符串"}]}
        规则：
        1. keyPoints 挑选 3~8 条真正有信息密度、包含决策口径/数据/结论/核心观点的句子，严禁挑选空洞废话。
        2. 严禁编造原文中不存在的数字、人名、日期或结论。
        """

        let payload: [String: Any] = [
            "model": endpoint.llmModel,
            "messages": [
                ["role": "system", "content": sysPrompt],
                ["role": "user", "content": clipped]
            ],
            "temperature": 0.15
        ]

        guard let raw = try? await postChatCompletion(url: url, apiKey: endpoint.apiKey, payload: payload, timeout: 60) else {
            return nil
        }

        struct CloudSummaryJSON: Decodable {
            struct P: Decodable { let category: String?; let text: String }
            struct A: Decodable { let title: String; let owner: String?; let due: String? }
            let title: String?
            let keywords: [String]?
            let keyPoints: [P]?
            let actionItems: [A]?
        }

        var jsonText = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let s = jsonText.firstIndex(of: "{"), let e = jsonText.lastIndex(of: "}"), s <= e {
            jsonText = String(jsonText[s...e])
        }
        guard let data = jsonText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(CloudSummaryJSON.self, from: data) else {
            return nil
        }

        var points: [VoiceSummaryPoint] = baseline.keyPoints.filter(\.isManualStar)
        for item in (parsed.keyPoints ?? []).prefix(8) {
            let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 6 else { continue }
            if points.contains(where: { VoiceSummaryExtractor.normalizeForComparison($0.text) == VoiceSummaryExtractor.normalizeForComparison(t) }) {
                continue
            }
            let matchedUtt = matchBestUtterance(for: t, in: utterances)
            let spName = matchedUtt.flatMap { speakerMap[$0.speakerID]?.name } ?? ""
            points.append(
                VoiceSummaryPoint(
                    category: item.category == "decision" ? .decision : .keyPoint,
                    text: t,
                    speakerID: matchedUtt?.speakerID,
                    speakerName: spName,
                    timestamp: matchedUtt?.startTime,
                    isManualStar: false
                )
            )
        }
        if points.isEmpty { points = baseline.keyPoints }
        points.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }

        var actions: [VoiceActionItem] = []
        for act in (parsed.actionItems ?? []).prefix(8) {
            let t = act.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count >= 4 else { continue }
            let matchedUtt = matchBestUtterance(for: t, in: utterances)
            actions.append(
                VoiceActionItem(
                    title: t,
                    ownerHint: (act.owner ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    dueHint: (act.due ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    timestamp: matchedUtt?.startTime,
                    isDone: false
                )
            )
        }
        if actions.isEmpty { actions = baseline.actionItems }

        let kws = (parsed.keywords ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let finalTitle: String
        if let existing = existingTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty,
           !existing.hasPrefix("语音备忘 ·"),
           !existing.hasPrefix("关于") {
            finalTitle = existing
        } else if let t = parsed.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            finalTitle = t
        } else {
            finalTitle = baseline.suggestedTitle
        }

        return VoiceSummaryOutput(
            suggestedTitle: finalTitle,
            keyPoints: points,
            actionItems: actions,
            keywords: kws.isEmpty ? baseline.keywords : Array(kws.prefix(6))
        )
    }

    static func testConnection(endpoint: VoiceResolvedCloudEndpoint) async throws -> String {
        guard let url = endpoint.chatCompletionsURL else {
            throw VoiceCloudError.invalidURL
        }
        guard !endpoint.apiKey.isEmpty else {
            throw VoiceCloudError.notConfigured("请先填写 API Key")
        }
        let model = endpoint.llmModel.isEmpty ? endpoint.asrModel : endpoint.llmModel
        guard !model.isEmpty else {
            throw VoiceCloudError.notConfigured("请填写模型名称")
        }
        let payload: [String: Any] = [
            "model": model,
            "messages": [["role": "user", "content": "请只回复 OK"]],
            "max_tokens": 10,
            "temperature": 0
        ]
        _ = try await postChatCompletion(url: url, apiKey: endpoint.apiKey, payload: payload, timeout: 20)
        return "连接成功（\(endpoint.sourceLabel) · \(model)）"
    }

    // MARK: - Helpers

    private static func postChatCompletion(
        url: URL,
        apiKey: String,
        payload: [String: Any],
        timeout: TimeInterval
    ) async throws -> String {
        let dataBody = try JSONSerialization.data(withJSONObject: payload)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = dataBody

        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw VoiceCloudError.httpError(0, "无效网络响应")
        }
        guard (200...299).contains(http.statusCode) else {
            throw VoiceCloudError.httpError(http.statusCode, FoodVisionSettingsStore.extractErrorMessage(from: data))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw VoiceCloudError.emptyResponse
        }
        if let content = message["content"] as? String {
            return content
        }
        if let parts = message["content"] as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            if !texts.isEmpty { return texts.joined() }
        }
        throw VoiceCloudError.emptyResponse
    }

    /// 将无时间戳的整段云端转写文本按句子长度与分段语音时长比例映射回说话人时间轴
    private static func alignPlainTranscriptToSegments(
        text: String,
        windowStart: TimeInterval,
        windowEnd: TimeInterval,
        segments: [VoiceSpeechSegment]
    ) -> [VoiceTimedToken] {
        let sentences = VoiceSummaryExtractor.splitChineseSentences(text)
        guard !sentences.isEmpty else { return [] }

        let targetSegs = segments.isEmpty
            ? [VoiceSpeechSegment(startTime: windowStart, endTime: windowEnd, rawRMSDB: -25, enhancedRMSDB: -16, appliedBoostDB: 9, isSoftVoice: false)]
            : segments

        let totalSpeechDur = max(0.2, targetSegs.reduce(0.0) { $0 + max(0.2, $1.endTime - $1.startTime) })
        let totalChars = max(1, sentences.reduce(0) { $0 + $1.count })

        var tokens: [VoiceTimedToken] = []
        var charCursor = 0

        for sent in sentences {
            let midFrac = (Double(charCursor) + Double(sent.count) * 0.5) / Double(totalChars)
            charCursor += sent.count

            var accumDur = 0.0
            var matchedSeg = targetSegs[targetSegs.count - 1]
            for seg in targetSegs {
                let d = max(0.2, seg.endTime - seg.startTime)
                accumDur += d
                if accumDur / totalSpeechDur >= midFrac {
                    matchedSeg = seg
                    break
                }
            }
            tokens.append(
                VoiceTimedToken(
                    text: sent,
                    startTime: matchedSeg.startTime,
                    endTime: matchedSeg.endTime,
                    confidence: 0.96,
                    alternatives: []
                )
            )
        }
        return tokens
    }

    private static func splitIntoChunkWindows(
        totalDuration: TimeInterval,
        maxChunkSec: TimeInterval,
        segments: [VoiceSpeechSegment]
    ) -> [VoiceTimeWindow] {
        guard totalDuration > maxChunkSec else {
            return [VoiceTimeWindow(startTime: 0, endTime: totalDuration)]
        }
        var windows: [VoiceTimeWindow] = []
        var cursor = 0.0
        while cursor < totalDuration - 0.2 {
            let targetEnd = cursor + maxChunkSec
            if targetEnd >= totalDuration {
                windows.append(VoiceTimeWindow(startTime: cursor, endTime: totalDuration))
                break
            }
            // 寻找 targetEnd 前面最近的说话段间隙，避免切在字中间
            let split = segments
                .map(\.endTime)
                .filter { $0 > cursor + maxChunkSec * 0.6 && $0 <= targetEnd }
                .max() ?? targetEnd
            windows.append(VoiceTimeWindow(startTime: cursor, endTime: split))
            cursor = split
        }
        return windows
    }

    private static func matchBestUtterance(for sentence: String, in utterances: [VoiceUtterance]) -> VoiceUtterance? {
        let cleanTarget = VoiceSummaryExtractor.normalizeForComparison(sentence)
        guard !cleanTarget.isEmpty else { return utterances.first }
        let targetChars = Array(cleanTarget)
        var targetBigrams = Set<String>()
        if targetChars.count >= 2 {
            for i in 0..<(targetChars.count - 1) {
                targetBigrams.insert(String(targetChars[i]) + String(targetChars[i + 1]))
            }
        }

        var best: VoiceUtterance? = nil
        var bestScore: Double = 0.0
        for utt in utterances {
            let u = VoiceSummaryExtractor.normalizeForComparison(utt.text)
            guard !u.isEmpty else { continue }
            if u.contains(cleanTarget) || cleanTarget.contains(u) { return utt }
            let uChars = Array(u)
            guard uChars.count >= 2, !targetBigrams.isEmpty else { continue }
            var uBigrams = Set<String>()
            for i in 0..<(uChars.count - 1) {
                uBigrams.insert(String(uChars[i]) + String(uChars[i + 1]))
            }
            let inter = targetBigrams.intersection(uBigrams).count
            let score = Double(inter) / Double(max(1, min(targetBigrams.count, uBigrams.count)))
            if score > bestScore {
                bestScore = score
                best = utt
            }
        }
        return bestScore >= 0.22 ? best : nil
    }

    // MARK: - Independent Custom API Key Storage (Keychain + Sideload Fallback)

    static func loadCustomAPIKey() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let key = String(data: data, encoding: .utf8),
           !key.isEmpty {
            return key
        }
        return UserDefaults.standard.string(forKey: fallbackKeyDefaultsKey) ?? ""
    }

    static func saveCustomAPIKey(_ key: String) {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        if clean.isEmpty {
            SecItemDelete(baseQuery as CFDictionary)
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
            return
        }
        guard let data = clean.data(using: .utf8) else { return }
        if SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
            return
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        if SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallbackKeyDefaultsKey)
        } else {
            UserDefaults.standard.set(clean, forKey: fallbackKeyDefaultsKey)
        }
    }
}
