import Foundation
import Testing
@testable import ParloKit

struct AnthropicMessagesTests {
    @Test func buildsStreamingRequest() throws {
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(
                model: "claude-sonnet-4-6",
                messages: [
                    ChatMessage(role: .system, content: "Be brief."),
                    ChatMessage(role: .user, content: "Hi"),
                    ChatMessage(role: .system, content: "Use metric units."),
                ],
                parameters: GenerationParameters(temperature: 0.5, topP: 0.9)
            ),
            endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/messages")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try jsonBody(request)
        #expect(body["model"] == "claude-sonnet-4-6")
        #expect(body["stream"] == true)
        #expect(body["system"] == "Be brief.\n\nUse metric units.")
        #expect(body["max_tokens"] == 32_000)
        #expect(body["temperature"] == 0.5)
        #expect(body["top_p"] == 0.9)
        #expect(body["thinking"] == nil)
        #expect(body["tools"] == nil)
        #expect(body["messages"] == [["role": "user", "content": [["type": "text", "text": "Hi"]]]])
    }

    @Test func omitsKeyAndSystemWhenEmpty() throws {
        let keyless = ProviderEndpoint(baseURL: testEndpoint.baseURL, apiKey: "")
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(model: "claude-opus-5-5", messages: [ChatMessage(role: .user, content: "Hi")]),
            endpoint: keyless
        )
        #expect(request.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(try jsonBody(request)["system"] == nil)
    }

    @Test func appliesCustomHeadersAndExtraBody() throws {
        let endpoint = ProviderEndpoint(
            baseURL: testEndpoint.baseURL,
            apiKey: "sk-test",
            headers: ["x-api-key": "sk-custom", "anthropic-beta": "context-1m-2025-08-07"],
            extraBody: ["metadata": ["user_id": "u1"], "stream": nil]
        )
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(model: "claude-opus-5-5", messages: [ChatMessage(role: .user, content: "Hi")]),
            endpoint: endpoint
        )
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-custom")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "context-1m-2025-08-07")
        let body = try jsonBody(request)
        #expect(body["metadata"] == ["user_id": "u1"])
        #expect(body["stream"] == nil)
    }

    @Test func mergesTurnsAndEncodesToolHistory() throws {
        let search = ToolCall(id: "toolu_1", name: "search", arguments: #"{"q":"paris weather"}"#)
        let clock = ToolCall(id: "toolu_2", name: "clock", arguments: "not json")
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(
                model: "claude-opus-5-5",
                messages: [
                    ChatMessage(role: .user, content: "Weather?"),
                    ChatMessage(role: .user, content: "In Paris."),
                    ChatMessage(role: .assistant, content: "Earlier answer.", reasoning: "Unsigned thoughts"),
                    ChatMessage(
                        role: .assistant,
                        content: "Let me check.",
                        reasoning: "Need a lookup.",
                        reasoningSignature: "sig-1",
                        toolCalls: [search, clock]
                    ),
                    .toolResult(for: search, content: "18°C"),
                    .toolResult(for: clock, content: "12:00"),
                    ChatMessage(role: .user, content: "Thanks"),
                ],
                tools: [ToolDefinition(name: "search", description: "Web search", parameters: ["type": "object"])]
            ),
            endpoint: testEndpoint
        )
        let body = try jsonBody(request)
        #expect(body["tools"] == [["name": "search", "description": "Web search", "input_schema": ["type": "object"]]])
        #expect(body["messages"] == [
            ["role": "user", "content": [["type": "text", "text": "Weather?"], ["type": "text", "text": "In Paris."]]],
            ["role": "assistant", "content": [
                ["type": "text", "text": "Earlier answer."],
                ["type": "thinking", "thinking": "Need a lookup.", "signature": "sig-1"],
                ["type": "text", "text": "Let me check."],
                ["type": "tool_use", "id": "toolu_1", "name": "search", "input": ["q": "paris weather"]],
                ["type": "tool_use", "id": "toolu_2", "name": "clock", "input": [:]],
            ]],
            ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "toolu_1", "content": "18°C"],
                ["type": "tool_result", "tool_use_id": "toolu_2", "content": "12:00"],
                ["type": "text", "text": "Thanks"],
            ]],
        ])
    }

    @Test func sendsHiddenThinkingBackWithItsSignature() throws {
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(model: "claude-opus-5-5", messages: [
                ChatMessage(role: .user, content: "Hi"),
                ChatMessage(role: .assistant, content: "", reasoningSignature: "sig"),
            ]),
            endpoint: testEndpoint
        )
        let messages = try #require(try jsonBody(request)["messages"]?.arrayValue)
        #expect(messages[1] == ["role": "assistant", "content": [["type": "thinking", "thinking": "", "signature": "sig"]]])
    }

    @Test func encodesImageAndPDFAttachments() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "a.png", data: Data([1, 2, 3]))
        let pdf = ChatAttachment(mimeType: "application/pdf", filename: "b.pdf", data: Data([4, 5]))
        let text = ChatAttachment(mimeType: "text/plain", filename: "c.txt", data: Data([6]))
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(model: "claude-opus-5-5", messages: [
                ChatMessage(role: .user, content: "What are these?", attachments: [image, pdf, text]),
            ]),
            endpoint: testEndpoint
        )
        let content = try #require(try jsonBody(request)["messages"]?.arrayValue?.first?["content"])
        #expect(content == [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AQID"]],
            ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": "BAU="]],
            ["type": "text", "text": "What are these?"],
        ])
    }

    @Test func requestsAdaptiveThinkingFromCurrentModels() throws {
        let body = try thinkingBody(model: "claude-opus-4-6", effort: .high, maxOutputTokens: 4_000, temperature: 0.7)
        #expect(body["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(body["output_config"] == ["effort": "high"])
        #expect(body["max_tokens"] == 4_000)
        #expect(body["temperature"] == nil)

        let sonnet = try thinkingBody(model: "claude-sonnet-5-5", effort: .low)
        #expect(sonnet["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(sonnet["output_config"] == ["effort": "low"])
        #expect(sonnet["max_tokens"] == 32_000)
    }

    @Test func requestsBudgetThinkingFromOlderModels() throws {
        let haiku = try thinkingBody(model: "claude-haiku-4-5-20251001", effort: .medium, temperature: 0.7)
        #expect(haiku["thinking"] == ["type": "enabled", "budget_tokens": 8_192])
        #expect(haiku["output_config"] == nil)
        #expect(haiku["max_tokens"] == 32_000)
        #expect(haiku["temperature"] == nil)

        // The budget shrinks to fit the person's limit...
        let limited = try thinkingBody(model: "claude-opus-4-5", effort: .high, maxOutputTokens: 4_000)
        #expect(limited["thinking"] == ["type": "enabled", "budget_tokens": 2_976])
        #expect(limited["max_tokens"] == 4_000)
        // ...and the limit grows only when the minimum budget does not fit.
        let tiny = try thinkingBody(model: "claude-opus-4-5", effort: .low, maxOutputTokens: 1_500)
        #expect(tiny["thinking"] == ["type": "enabled", "budget_tokens": 1_024])
        #expect(tiny["max_tokens"] == 2_048)

        // Other vendors' models get the budget form and a smaller default.
        let other = try thinkingBody(model: "deepseek-reasoner", effort: .high)
        #expect(other["thinking"] == ["type": "enabled", "budget_tokens": 7_168])
        #expect(other["max_tokens"] == 8_192)
    }

    @Test func mapsOffAndDefaultEffort() throws {
        // Off sends no thinking; sampling goes only to models that accept it.
        let opus48 = try thinkingBody(model: "claude-opus-4-8", effort: .off, temperature: 0.3)
        #expect(opus48["thinking"] == nil)
        #expect(opus48["temperature"] == nil)
        let sonnet46 = try thinkingBody(model: "claude-sonnet-4-6", effort: .off, temperature: 0.3)
        #expect(sonnet46["thinking"] == nil)
        #expect(sonnet46["temperature"] == 0.3)

        // No effort keeps the default, showing the reasoning of models that think anyway.
        let opus55 = try thinkingBody(model: "claude-opus-5-5", effort: nil)
        #expect(opus55["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(opus55["output_config"] == nil)
        let opus47 = try thinkingBody(model: "claude-opus-4-7", effort: nil)
        #expect(opus47["thinking"] == nil)
    }

    @Test func readsModelTraitsFromIDs() {
        typealias Model = AnthropicMessages.Model
        func traits(_ id: String) -> [Bool] {
            let model = Model(id: id)
            return [model.usesAdaptiveThinking, model.thinksByDefault, model.acceptsSampling]
        }
        #expect(traits("claude-opus-5-5") == [true, true, false])
        #expect(traits("claude-fable-5-2") == [true, true, false])
        #expect(traits("claude-opus-4-8") == [true, false, false])
        #expect(traits("claude-opus-4-6") == [true, false, true])
        #expect(traits("anthropic/claude-sonnet-4.6") == [true, false, true])
        #expect(traits("global.anthropic.claude-opus-4-7-v1") == [true, false, false])
        #expect(traits("claude-haiku-4-5-20251001") == [false, false, true])
        #expect(traits("us.anthropic.claude-sonnet-4-5-20250929-v1:0") == [false, false, true])
        #expect(traits("claude-opus-4-20250514") == [false, false, true])
        #expect(traits("claude-opus-4-1-20250805") == [false, false, true])
        #expect(traits("claude-3-7-sonnet-20250219") == [false, false, true])
        #expect(traits("kimi-k2") == [false, false, true])
        #expect(Model(id: "claude-3-5-haiku-20241022").defaultMaxTokens == 4_096)
    }

    @Test func decodesTextThinkingSignatureAndUsage() throws {
        let events = try decodeStream(AnthropicMessages.self, #"""
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_01","type":"message","role":"assistant","content":[],"model":"claude-opus-5-5","stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":25,"cache_creation_input_tokens":5,"cache_read_input_tokens":100,"output_tokens":1}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}

            event: ping
            data: {"type": "ping"}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Find the GCD."}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"\n1071 = 2 × 462 + 147"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"EqQBCgIYAhIM"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: content_block_start
            data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"The GCD"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":" is **21**."}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":1}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":42}}

            event: message_stop
            data: {"type":"message_stop"}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"ignored after stop"}}

            """#)
        #expect(events == [
            .reasoning("Find the GCD."), .reasoning("\n1071 = 2 × 462 + 147"), .reasoningSignature("EqQBCgIYAhIM"),
            .text("The GCD"), .text(" is **21**."),
            .usage(TokenUsage(inputTokens: 130, outputTokens: 42, cachedInputTokens: 100)),
        ])
    }

    @Test func assemblesStreamedToolCalls() throws {
        let events = try decodeStream(AnthropicMessages.self, #"""
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_02","type":"message","role":"assistant","model":"claude-opus-5-5","stop_sequence":null,"usage":{"input_tokens":472,"output_tokens":2},"content":[],"stop_reason":null}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Checking."}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: content_block_start
            data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_01T1","name":"get_weather","input":{}}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":""}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"location\":"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":" \"San Francisc"}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"o, CA\"}"}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":1}

            event: content_block_start
            data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_01T2","name":"get_time","input":{}}}

            event: content_block_stop
            data: {"type":"content_block_stop","index":2}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":89}}

            event: message_stop
            data: {"type":"message_stop"}

            """#)
        #expect(events == [
            .text("Checking."),
            .toolCall(ToolCall(id: "toolu_01T1", name: "get_weather", arguments: #"{"location": "San Francisco, CA"}"#)),
            .toolCall(ToolCall(id: "toolu_01T2", name: "get_time", arguments: "{}")),
            .usage(TokenUsage(inputTokens: 472, outputTokens: 89)),
        ])
    }

    @Test func emitsPendingCallAndUsageWhenStreamEndsEarly() throws {
        let events = try decodeStream(AnthropicMessages.self, #"""
            event: message_start
            data: {"type":"message_start","message":{"usage":{"input_tokens":10,"output_tokens":1}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_9","name":"f","input":{}}}

            event: content_block_delta
            data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"a\":1}"}}

            """#)
        #expect(events == [
            .toolCall(ToolCall(id: "toolu_9", name: "f", arguments: #"{"a":1}"#)),
            .usage(TokenUsage(inputTokens: 10, outputTokens: 1)),
        ])
    }

    @Test func throwsErrorSentInsideStream() {
        #expect(throws: ProviderError.api(message: "Overloaded")) {
            try decodeStream(AnthropicMessages.self, #"""
                event: message_start
                data: {"type":"message_start","message":{"usage":{"input_tokens":10,"output_tokens":1}}}

                event: error
                data: {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}

                """#)
        }
    }

    @Test func decodesNonStreamedMessage() throws {
        let body = Data(#"""
            {"id":"msg_1","type":"message","role":"assistant","model":"claude-opus-5-5",
            "content":[{"type":"thinking","thinking":"Hmm","signature":"sig"},{"type":"redacted_thinking","data":"xyz"},
            {"type":"text","text":"Done."},{"type":"tool_use","id":"toolu_1","name":"f","input":{"x":1}}],
            "stop_reason":"tool_use","usage":{"input_tokens":3,"cache_read_input_tokens":2,"output_tokens":4}}
            """#.utf8)
        #expect(try AnthropicMessages.decodeResponse(body) == [
            .reasoning("Hmm"), .reasoningSignature("sig"), .text("Done."),
            .toolCall(ToolCall(id: "toolu_1", name: "f", arguments: #"{"x":1}"#)),
            .usage(TokenUsage(inputTokens: 5, outputTokens: 4, cachedInputTokens: 2)),
        ])
        #expect(throws: ProviderError.api(message: "Bad request")) {
            try AnthropicMessages.decodeResponse(Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"Bad request"}}"#.utf8))
        }
    }

    @Test func requestsAndDecodesModels() throws {
        let request = AnthropicMessages.modelsRequest(endpoint: testEndpoint)
        #expect(request.url?.absoluteString == "https://api.example.com/v1/models?limit=1000")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
        #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")

        let body = Data(#"""
            {"data":[{"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5"},
            {"type":"model","id":"claude-haiku-4-5-20251001","display_name":"Claude Haiku 4.5"}],
            "has_more":false,"first_id":"claude-opus-5-5","last_id":"claude-haiku-4-5-20251001"}
            """#.utf8)
        #expect(try AnthropicMessages.decodeModels(body) == ["claude-opus-5-5", "claude-haiku-4-5-20251001"])
    }

    @Test func extractsServerErrorMessage() {
        let body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        #expect(AnthropicMessages.error(status: 401, body: body) == .http(status: 401, message: "invalid x-api-key"))
    }

    // MARK: - Helpers

    private func thinkingBody(
        model: String,
        effort: ReasoningEffort?,
        maxOutputTokens: Int? = nil,
        temperature: Double? = nil
    ) throws -> JSONValue {
        try jsonBody(AnthropicMessages.chatRequest(
            ChatRequest(
                model: model,
                messages: [ChatMessage(role: .user, content: "Hi")],
                parameters: GenerationParameters(temperature: temperature, maxOutputTokens: maxOutputTokens, reasoningEffort: effort)
            ),
            endpoint: testEndpoint
        ))
    }

    @Test func leavesAssistantImagesOutOfHistory() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)
        let request = try AnthropicMessages.chatRequest(
            ChatRequest(model: "claude-sonnet-4-6", messages: [
                ChatMessage(role: .user, content: "Draw a cat"),
                ChatMessage(role: .assistant, content: "", attachments: [image]),
                ChatMessage(role: .user, content: "Now a dog"),
                ChatMessage(role: .assistant, content: "Here it is.", attachments: [image]),
            ]),
            endpoint: testEndpoint
        )
        #expect(try jsonBody(request)["messages"] == [
            ["role": "user", "content": [["type": "text", "text": "Draw a cat"], ["type": "text", "text": "Now a dog"]]],
            ["role": "assistant", "content": [["type": "text", "text": "Here it is."]]],
        ])
    }
}
