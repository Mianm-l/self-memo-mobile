import XCTest
@testable import MouseMemo

/// Claude Messages API 适配：地址推导、请求体转换、回复解析。全部离线，不发网络请求
final class ClaudeMessagesClientTests: XCTestCase {

    // MARK: 地址推导

    func testMessagesURLFromDefaultBase() {
        XCTAssertEqual(
            ClaudeMessagesClient.messagesURL(baseURL: "https://api.anthropic.com/v1")?.absoluteString,
            "https://api.anthropic.com/v1/messages"
        )
    }

    func testMessagesURLFromBareHostAndFullPath() {
        XCTAssertEqual(
            ClaudeMessagesClient.messagesURL(baseURL: "https://api.anthropic.com/")?.absoluteString,
            "https://api.anthropic.com/v1/messages"
        )
        XCTAssertEqual(
            ClaudeMessagesClient.messagesURL(baseURL: " https://proxy.example.com/claude/v1/messages ")?.absoluteString,
            "https://proxy.example.com/claude/v1/messages"
        )
    }

    func testModelsURLCarriesLimit() {
        XCTAssertEqual(
            ClaudeMessagesClient.modelsURL(baseURL: "https://api.anthropic.com/v1/messages")?.absoluteString,
            "https://api.anthropic.com/v1/models?limit=1000"
        )
    }

    func testInvalidBaseURL() {
        XCTAssertNil(ClaudeMessagesClient.messagesURL(baseURL: ""))
        XCTAssertNil(ClaudeMessagesClient.messagesURL(baseURL: "ftp://api.anthropic.com"))
    }

    func testSettingsRouteByPreset() {
        var settings = FoodVisionSettings()
        settings.preset = .anthropic
        settings.baseURL = FoodVisionProviderPreset.anthropic.defaultBaseURL
        XCTAssertEqual(settings.normalizedInferenceURL()?.absoluteString, "https://api.anthropic.com/v1/messages")

        settings.preset = .openai
        settings.baseURL = FoodVisionProviderPreset.openai.defaultBaseURL
        XCTAssertEqual(settings.normalizedInferenceURL()?.absoluteString, "https://api.openai.com/v1/chat/completions")
    }

    // MARK: 请求体转换

    func testSystemMovesToTopLevelAndSamplingDropped() throws {
        let payload: [String: Any] = [
            "model": "claude-opus-5-5",
            "messages": [
                ["role": "system", "content": "你是助手"],
                ["role": "user", "content": "你好"]
            ],
            "temperature": 0.2,
            "max_tokens": 12
        ]
        let body = try ClaudeMessagesClient.makeRequestBody(from: payload, effort: .low)

        XCTAssertEqual(body["system"] as? String, "你是助手")
        XCTAssertNil(body["temperature"])
        XCTAssertNil(body["fallbacks"])
        XCTAssertEqual(body["max_tokens"] as? Int, 8192)
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "low")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages[0]["role"] as? String, "user")
        XCTAssertEqual(messages[0]["content"] as? String, "你好")
    }

    func testImageDataURIBecomesBase64Block() throws {
        let payload: [String: Any] = [
            "model": "claude-opus-5-5",
            "messages": [[
                "role": "user",
                "content": [
                    ["type": "text", "text": "识别食物"],
                    ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,QUJD"]]
                ]
            ]]
        ]
        let body = try ClaudeMessagesClient.makeRequestBody(from: payload, effort: .low)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let parts = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])

        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual(parts[1]["type"] as? String, "image")
        let source = try XCTUnwrap(parts[1]["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "base64")
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, "QUJD")
    }

    func testAudioInputRejected() {
        let payload: [String: Any] = [
            "messages": [[
                "role": "user",
                "content": [["type": "input_audio", "input_audio": ["data": "AAA", "format": "wav"]]]
            ]]
        ]
        XCTAssertThrowsError(try ClaudeMessagesClient.makeRequestBody(from: payload, effort: .low))
    }

    func testFallbacksOnlyForFirstPartyHost() throws {
        let payload: [String: Any] = ["model": "claude-opus-5-5", "messages": [["role": "user", "content": "hi"]]]
        let official = try ClaudeMessagesClient.makeRequestBody(
            from: payload, effort: .low, url: URL(string: "https://api.anthropic.com/v1/messages")
        )
        XCTAssertEqual(official["fallbacks"] as? String, "default")

        let proxied = try ClaudeMessagesClient.makeRequestBody(
            from: payload, effort: .low, url: URL(string: "https://proxy.example.com/v1/messages")
        )
        XCTAssertNil(proxied["fallbacks"])
    }

    func testEffortOmittedForLegacyModels() throws {
        XCTAssertTrue(ClaudeMessagesClient.supportsEffort("claude-sonnet-5-5"))
        XCTAssertFalse(ClaudeMessagesClient.supportsEffort("claude-haiku-4-5"))
        let body = try ClaudeMessagesClient.makeRequestBody(
            from: ["model": "claude-haiku-4-5", "messages": [["role": "user", "content": "hi"]]],
            effort: .low
        )
        XCTAssertNil(body["output_config"])
    }

    // MARK: 回复解析

    func testParseJoinsTextBlocksAndSkipsThinking() throws {
        let json = """
        {"content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\\"items\\":"},{"type":"text","text":"[]}"}],"stop_reason":"end_turn"}
        """
        XCTAssertEqual(try ClaudeMessagesClient.parseResponseText(from: Data(json.utf8)), "{\"items\":[]}")
    }

    func testParseRefusal() {
        let json = """
        {"content":[],"stop_reason":"refusal","stop_details":{"type":"refusal","category":null,"explanation":"不便回答"}}
        """
        XCTAssertThrowsError(try ClaudeMessagesClient.parseResponseText(from: Data(json.utf8))) { error in
            guard case ClaudeMessagesClient.ClientError.refused(let detail) = error else {
                return XCTFail("应为 refused，实际 \(error)")
            }
            XCTAssertEqual(detail, "不便回答")
        }
    }

    func testParseTruncatedWithoutText() {
        let json = #"{"content":[{"type":"thinking","thinking":""}],"stop_reason":"max_tokens"}"#
        XCTAssertThrowsError(try ClaudeMessagesClient.parseResponseText(from: Data(json.utf8))) { error in
            guard case ClaudeMessagesClient.ClientError.truncated = error else {
                return XCTFail("应为 truncated，实际 \(error)")
            }
        }
    }

    func testModelsListParsesAnthropicShape() {
        let json = #"{"data":[{"type":"model","id":"claude-sonnet-5-5"},{"type":"model","id":"claude-opus-5-5"}],"has_more":false}"#
        XCTAssertEqual(FoodVisionSettingsStore.parseModelIDs(from: Data(json.utf8)), ["claude-opus-5-5", "claude-sonnet-5-5"])
    }
}
