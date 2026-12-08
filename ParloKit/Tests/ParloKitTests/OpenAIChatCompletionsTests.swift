import Foundation
import Testing
@testable import ParloKit

struct OpenAIChatCompletionsTests {
    @Test func buildsStreamingRequest() throws {
        let request = try OpenAIChatCompletions.chatRequest(
            ChatRequest(
                model: "gpt-test",
                messages: [ChatMessage(role: .system, content: "Be brief."), ChatMessage(role: .user, content: "Hi")],
                parameters: GenerationParameters(temperature: 0.5, maxOutputTokens: 100, reasoningEffort: .high)
            ),
            endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let body = try jsonBody(request)
        #expect(body["model"] == "gpt-test")
        #expect(body["stream"] == true)
        #expect(body["temperature"] == 0.5)
        #expect(body["max_tokens"] == 100)
        #expect(body["reasoning_effort"] == "high")
        #expect(body["messages"] == [["role": "system", "content": "Be brief."], ["role": "user", "content": "Hi"]])
        #expect(String(decoding: request.httpBody!, as: UTF8.self).contains(#""max_tokens":100"#))
    }

    @Test func omitsAuthorizationWithoutKeyAndOffEffort() throws {
        let keyless = ProviderEndpoint(baseURL: testEndpoint.baseURL, apiKey: "  ")
        let request = try OpenAIChatCompletions.chatRequest(
            ChatRequest(model: "m", messages: [], parameters: GenerationParameters(reasoningEffort: .off)),
            endpoint: keyless
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(try jsonBody(request)["reasoning_effort"] == nil)
    }

    @Test func appliesCustomHeadersAndExtraBody() throws {
        let endpoint = ProviderEndpoint(
            baseURL: testEndpoint.baseURL,
            apiKey: "sk-test",
            headers: ["X-Title": "Parlo", "Authorization": "Token custom"],
            extraBody: ["stream_options": nil, "provider": ["order": ["a"]]]
        )
        let request = try OpenAIChatCompletions.chatRequest(ChatRequest(model: "m", messages: []), endpoint: endpoint)
        #expect(request.value(forHTTPHeaderField: "X-Title") == "Parlo")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token custom")
        let body = try jsonBody(request)
        #expect(body["stream_options"] == nil)
        #expect(body["provider"] == ["order": ["a"]])
    }

    @Test func encodesToolsAndToolHistory() throws {
        let call = ToolCall(id: "call_1", name: "get_time", arguments: #"{"zone":"UTC"}"#)
        let request = try OpenAIChatCompletions.chatRequest(
            ChatRequest(
                model: "m",
                messages: [
                    ChatMessage(role: .user, content: "Time?"),
                    ChatMessage(role: .assistant, content: "", toolCalls: [call]),
                    .toolResult(for: call, content: "12:00"),
                ],
                tools: [ToolDefinition(name: "get_time", description: "Current time", parameters: ["type": "object"])]
            ),
            endpoint: testEndpoint
        )
        let body = try jsonBody(request)
        #expect(body["tools"] == [["type": "function", "function": ["name": "get_time", "description": "Current time", "parameters": ["type": "object"]]]])
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages[1]["tool_calls"] == [["id": "call_1", "type": "function", "function": ["name": "get_time", "arguments": #"{"zone":"UTC"}"#]]])
        #expect(messages[2] == ["role": "tool", "tool_call_id": "call_1", "content": "12:00"])
    }

    @Test func encodesImageAttachments() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "a.png", data: Data([1, 2, 3]))
        let request = try OpenAIChatCompletions.chatRequest(
            ChatRequest(model: "m", messages: [ChatMessage(role: .user, content: "What is this?", attachments: [image])]),
            endpoint: testEndpoint
        )
        let content = try #require(try jsonBody(request)["messages"]?.arrayValue?.first?["content"])
        #expect(content == [
            ["type": "image_url", "image_url": ["url": "data:image/png;base64,AQID"]],
            ["type": "text", "text": "What is this?"],
        ])
    }

    @Test func decodesTextReasoningAndUsage() throws {
        let events = try decodeStream(OpenAIChatCompletions.self, """
            data: {"choices":[{"index":0,"delta":{"role":"assistant","reasoning_content":"think"}}]}

            data: {"choices":[{"index":0,"delta":{"reasoning":"more"}}]}

            data: {"choices":[{"index":0,"delta":{"content":"Hel"},"finish_reason":null}]}

            data: {"choices":[],"usage":{"prompt_tokens":12,"completion_tokens":34,"prompt_tokens_details":{"cached_tokens":5},"completion_tokens_details":{"reasoning_tokens":7}}}

            data: [DONE]

            data: {"choices":[{"delta":{"content":"ignored after done"}}]}

            """)
        #expect(events == [
            .reasoning("think"), .reasoning("more"), .text("Hel"),
            .usage(TokenUsage(inputTokens: 12, outputTokens: 34, cachedInputTokens: 5, reasoningTokens: 7)),
        ])
    }

    @Test func assemblesStreamedToolCalls() throws {
        let events = try decodeStream(OpenAIChatCompletions.self, """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_a","type":"function","function":{"name":"search","arguments":""}}]}}]}

            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"q\\":"}}]}}]}

            data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"call_b","function":{"name":"time","arguments":"{}"}}]}}]}

            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"swift\\"}"}}]}}]}

            data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """)
        #expect(events == [
            .toolCall(ToolCall(id: "call_a", name: "search", arguments: #"{"q":"swift"}"#)),
            .toolCall(ToolCall(id: "call_b", name: "time", arguments: "{}")),
        ])
    }

    @Test func throwsErrorSentInsideStream() {
        #expect(throws: ProviderError.api(message: "Rate limited")) {
            try decodeStream(OpenAIChatCompletions.self, #"data: {"error":{"message":"Rate limited","type":"rate_limit"}}"# + "\n\n")
        }
        #expect(throws: ProviderError.api(message: "Bad key")) {
            try decodeStream(OpenAIChatCompletions.self, #"data: {"error":"Bad key"}"# + "\n\n")
        }
    }

    @Test func decodesNonStreamedCompletion() throws {
        let body = Data(#"""
            {"choices":[{"message":{"role":"assistant","content":"Done.","reasoning_content":"Hmm",
            "tool_calls":[{"id":"c1","type":"function","function":{"name":"f","arguments":"{}"}}]}}],
            "usage":{"prompt_tokens":1,"completion_tokens":2}}
            """#.utf8)
        #expect(try OpenAIChatCompletions.decodeResponse(body) == [
            .reasoning("Hmm"), .text("Done."), .toolCall(ToolCall(id: "c1", name: "f", arguments: "{}")),
            .usage(TokenUsage(inputTokens: 1, outputTokens: 2)),
        ])
    }

    @Test func decodesModels() throws {
        let body = Data(#"{"object":"list","data":[{"id":"model-10"},{"id":"Model-2"},{"id":"alpha"}]}"#.utf8)
        #expect(try OpenAIChatCompletions.decodeModels(body) == ["model-10", "Model-2", "alpha"])
    }

    @Test func extractsServerErrorMessage() {
        let nested = OpenAIChatCompletions.error(status: 401, body: Data(#"{"error":{"message":"Invalid API key"}}"#.utf8))
        let flat = OpenAIChatCompletions.error(status: 400, body: Data(#"{"detail":"Unknown model"}"#.utf8))
        let gemini = OpenAIChatCompletions.error(status: 400, body: Data(#"[{"error":{"code":400,"message":"Bad"}}]"#.utf8))
        let plain = OpenAIChatCompletions.error(status: 502, body: Data("Bad Gateway".utf8))
        let empty = OpenAIChatCompletions.error(status: 500, body: Data())
        #expect(nested == .http(status: 401, message: "Invalid API key"))
        #expect(flat == .http(status: 400, message: "Unknown model"))
        #expect(gemini == .http(status: 400, message: "Bad"))
        #expect(plain == .http(status: 502, message: "Bad Gateway"))
        #expect(empty == .http(status: 500, message: nil))
        #expect(nested.suggestsTryingAnotherKey)
        #expect(!plain.suggestsTryingAnotherKey)
    }

    @Test func requestsImageOutputOnlyFromImageModels() throws {
        let image = try OpenAIChatCompletions.chatRequest(
            ChatRequest(model: "google/gemini-2.5-flash-image", messages: [ChatMessage(role: .user, content: "Draw a cat")]),
            endpoint: testEndpoint
        )
        #expect(try jsonBody(image)["modalities"] == ["image", "text"])
        let text = try OpenAIChatCompletions.chatRequest(ChatRequest(model: "gpt-test", messages: []), endpoint: testEndpoint)
        #expect(try jsonBody(text)["modalities"] == nil)
    }

    @Test func leavesAssistantImagesOutOfHistory() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)
        let request = try OpenAIChatCompletions.chatRequest(
            ChatRequest(model: "m", messages: [
                ChatMessage(role: .user, content: "Draw a cat"),
                ChatMessage(role: .assistant, content: "", attachments: [image]),
                ChatMessage(role: .user, content: "Now a dog"),
                ChatMessage(role: .assistant, content: "Here it is.", attachments: [image]),
            ]),
            endpoint: testEndpoint
        )
        #expect(try jsonBody(request)["messages"] == [
            ["role": "user", "content": "Draw a cat"],
            ["role": "user", "content": "Now a dog"],
            ["role": "assistant", "content": "Here it is."],
        ])
    }

    @Test func decodesStreamedImages() throws {
        let events = try decodeStream(OpenAIChatCompletions.self, """
            data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Here you go."}}]}

            data: {"choices":[{"index":0,"delta":{"images":[{"type":"image_url","image_url":{"url":"data:image/png;base64,\(tinyPNGBase64)"}}]}}]}

            data: {"choices":[{"index":0,"delta":{"images":[{"type":"image_url","image_url":{"url":"https://example.com/not-read.png"}},{"type":"image_url","image_url":{"url":"data:image/jpeg;base64,/9j/4AAQ"}}]}}]}

            data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """)
        #expect(events == [
            .text("Here you go."),
            .image(ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)),
            .image(ChatAttachment(mimeType: "image/jpeg", filename: "image-2.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]))),
        ])
    }

    @Test func decodesImagesInNonStreamedCompletion() throws {
        let body = Data("""
            {"choices":[{"message":{"role":"assistant","content":"A cat.",
            "images":[{"type":"image_url","image_url":{"url":"data:image/webp;base64,\(tinyPNGBase64)"}}]}}]}
            """.utf8)
        // The bytes are a PNG whatever the URL claims.
        #expect(try OpenAIChatCompletions.decodeResponse(body) == [
            .text("A cat."),
            .image(ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)),
        ])
    }
}
