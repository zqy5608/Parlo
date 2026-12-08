import Foundation
import Testing
@testable import ParloKit

struct GeminiGenerateContentTests {
    private let gemini = ProviderEndpoint(
        baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
        apiKey: "AIza-test"
    )

    @Test func buildsStreamingRequest() throws {
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(
                model: "gemini-2.5-flash",
                messages: [
                    ChatMessage(role: .system, content: "Be brief."),
                    ChatMessage(role: .user, content: "Hi"),
                ],
                parameters: GenerationParameters(temperature: 0.5, topP: 0.9, maxOutputTokens: 100)
            ),
            endpoint: gemini
        )
        let url = try #require(request.url?.absoluteString)
        #expect(url == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse")
        #expect(!url.contains("%3A"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-test")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)

        let body = try jsonBody(request)
        #expect(body["systemInstruction"] == ["parts": [["text": "Be brief."]]])
        #expect(body["contents"] == [["role": "user", "parts": [["text": "Hi"]]]])
        #expect(body["generationConfig"] == [
            "temperature": 0.5,
            "topP": 0.9,
            "maxOutputTokens": 100,
            "thinkingConfig": ["includeThoughts": true],
        ])
        #expect(body["tools"] == nil)
    }

    @Test func keepsResourceNamesAndOmitsEmptyParts() throws {
        let keyless = ProviderEndpoint(baseURL: gemini.baseURL, apiKey: "")
        let prefixed = try GeminiGenerateContent.chatRequest(ChatRequest(model: "models/gemini-2.5-pro", messages: []), endpoint: keyless)
        #expect(prefixed.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse")
        #expect(prefixed.value(forHTTPHeaderField: "x-goog-api-key") == nil)
        let body = try jsonBody(prefixed)
        #expect(body["systemInstruction"] == nil)
        #expect(body["generationConfig"] == ["thinkingConfig": ["includeThoughts": true]])

        let tuned = try GeminiGenerateContent.chatRequest(ChatRequest(model: "tunedModels/my-model", messages: []), endpoint: keyless)
        #expect(tuned.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/tunedModels/my-model:streamGenerateContent?alt=sse")
        // Models that cannot think get no thinking configuration at all.
        let gemma = try GeminiGenerateContent.chatRequest(ChatRequest(model: "gemma-3-27b-it", messages: []), endpoint: keyless)
        #expect(try jsonBody(gemma)["generationConfig"] == nil)
    }

    @Test func appliesCustomHeadersAndExtraBody() throws {
        let endpoint = ProviderEndpoint(
            baseURL: gemini.baseURL,
            apiKey: "AIza-test",
            headers: ["x-goog-api-key": "AIza-custom", "X-Server-Timeout": "600"],
            extraBody: ["generationConfig": ["candidateCount": 1], "safetySettings": [["category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_NONE"]]]
        )
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(model: "gemini-3-flash-preview", messages: [], parameters: GenerationParameters(temperature: 1)),
            endpoint: endpoint
        )
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-custom")
        #expect(request.value(forHTTPHeaderField: "X-Server-Timeout") == "600")
        let body = try jsonBody(request)
        #expect(body["generationConfig"] == ["temperature": 1, "candidateCount": 1, "thinkingConfig": ["includeThoughts": true]])
        #expect(body["safetySettings"] == [["category": "HARM_CATEGORY_HARASSMENT", "threshold": "BLOCK_NONE"]])
    }

    @Test func mergesTurnsAndEncodesToolHistory() throws {
        let weather = ToolCall(id: "fc_1", name: "get_weather", arguments: #"{"city":"Paris"}"#, signature: "sig-A")
        let time = ToolCall(id: "fc_2", name: "get_time", arguments: "")
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(
                model: "gemini-3-flash-preview",
                messages: [
                    ChatMessage(role: .user, content: "Weather and time?"),
                    ChatMessage(role: .user, content: "In Paris."),
                    ChatMessage(role: .assistant, content: "Checking.", reasoning: "not sent back", toolCalls: [weather, time]),
                    .toolResult(for: weather, content: #"{"temp":18,"unit":"C"}"#),
                    // An older result without the tool name.
                    ChatMessage(role: .tool, content: "12:00", toolCallID: "fc_2"),
                    ChatMessage(role: .user, content: "Thanks"),
                ],
                tools: [ToolDefinition(
                    name: "get_weather",
                    description: "Current weather",
                    parameters: ["type": "object", "properties": ["city": ["type": "string"]], "additionalProperties": false]
                )]
            ),
            endpoint: gemini
        )
        let body = try jsonBody(request)
        #expect(body["tools"] == [["functionDeclarations": [[
            "name": "get_weather",
            "description": "Current weather",
            "parametersJsonSchema": ["type": "object", "properties": ["city": ["type": "string"]], "additionalProperties": false],
        ]]]])
        #expect(body["contents"] == [
            ["role": "user", "parts": [["text": "Weather and time?"], ["text": "In Paris."]]],
            ["role": "model", "parts": [
                ["text": "Checking."],
                ["functionCall": ["id": "fc_1", "name": "get_weather", "args": ["city": "Paris"]], "thoughtSignature": "sig-A"],
                ["functionCall": ["id": "fc_2", "name": "get_time", "args": [:]]],
            ]],
            ["role": "user", "parts": [
                ["functionResponse": ["id": "fc_1", "name": "get_weather", "response": ["temp": 18, "unit": "C"]]],
                ["functionResponse": ["id": "fc_2", "name": "get_time", "response": ["result": "12:00"]]],
                ["text": "Thanks"],
            ]],
        ])
    }

    @Test func marksCallsFromOtherProvidersAsUnsigned() throws {
        let call = ToolCall(id: "toolu_1", name: "search", arguments: "{}")
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(model: "gemini-3.1-pro-preview", messages: [
                ChatMessage(role: .user, content: "Search"),
                ChatMessage(role: .assistant, content: "", toolCalls: [call, ToolCall(id: "toolu_2", name: "search", arguments: "{}")]),
            ]),
            endpoint: gemini
        )
        let parts = try #require(try jsonBody(request)["contents"]?.arrayValue?.last?["parts"]?.arrayValue)
        #expect(parts[0]["thoughtSignature"] == "skip_thought_signature_validator")
        #expect(parts[1]["thoughtSignature"] == nil)
    }

    @Test func encodesImageAndPDFAttachments() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "a.png", data: Data([1, 2, 3]))
        let pdf = ChatAttachment(mimeType: "application/pdf", filename: "b.pdf", data: Data([4, 5]))
        let text = ChatAttachment(mimeType: "text/plain", filename: "c.txt", data: Data([6]))
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(model: "gemini-2.5-flash", messages: [
                ChatMessage(role: .user, content: "What are these?", attachments: [image, pdf, text]),
            ]),
            endpoint: gemini
        )
        #expect(try jsonBody(request)["contents"] == [["role": "user", "parts": [
            ["inlineData": ["mimeType": "image/png", "data": "AQID"]],
            ["inlineData": ["mimeType": "application/pdf", "data": "BAU="]],
            ["text": "What are these?"],
        ]]])
    }

    @Test func mapsReasoningEffortPerGeneration() {
        func config(_ model: String, _ effort: ReasoningEffort?) -> JSONValue? {
            GeminiGenerateContent.thinkingConfig(model: model, effort: effort)
        }
        // Gemini 3 and later: levels.
        #expect(config("gemini-4-neon", .high) == ["includeThoughts": true, "thinkingLevel": "high"])
        #expect(config("gemini-3.8-flash", .medium) == ["includeThoughts": true, "thinkingLevel": "medium"])
        #expect(config("gemini-3-pro-preview", .medium) == ["includeThoughts": true, "thinkingLevel": "high"])
        #expect(config("gemini-3.1-pro-preview", .low) == ["includeThoughts": true, "thinkingLevel": "low"])
        #expect(config("gemini-3-flash-preview", .off) == ["thinkingLevel": "minimal"])
        #expect(config("gemini-3.6-flash", .off) == ["thinkingLevel": "minimal"])
        #expect(config("gemini-3.8-flash", .off) == ["thinkingLevel": "low"])
        #expect(config("gemini-4-carbon", .off) == ["thinkingLevel": "low"])
        #expect(config("gemini-flash-latest", .medium) == ["includeThoughts": true, "thinkingLevel": "medium"])
        #expect(config("gemini-4-argon", nil) == ["includeThoughts": true])
        // Gemini 2.5: budgets.
        #expect(config("gemini-2.5-flash", .off) == ["thinkingBudget": 0])
        #expect(config("gemini-2.5-pro", .off) == ["thinkingBudget": 128])
        #expect(config("gemini-2.5-flash-lite", .low) == ["includeThoughts": true, "thinkingBudget": 1_024])
        #expect(config("gemini-2.5-pro", .high) == ["includeThoughts": true, "thinkingBudget": 24_576])
        // No thinking.
        #expect(config("gemini-2.0-flash", .high) == nil)
        #expect(config("gemma-3-27b-it", nil) == nil)
    }

    @Test func decodesThoughtsTextToolCallsAndUsage() throws {
        let events = try decodeStream(GeminiGenerateContent.self, #"""
            data: {"candidates": [{"content": {"parts": [{"text": "**Checking the forecast**\n\nThe user wants the weather.","thought": true}],"role": "model"},"index": 0}],"usageMetadata": {"promptTokenCount": 40,"totalTokenCount": 40},"modelVersion": "gemini-3-flash-preview","responseId": "r1"}

            data: {"candidates": [{"content": {"parts": [{"text": "Let me look"}],"role": "model"},"index": 0}],"usageMetadata": {"promptTokenCount": 40,"candidatesTokenCount": 3,"totalTokenCount": 43},"modelVersion": "gemini-3-flash-preview","responseId": "r1"}

            data: {"candidates": [{"content": {"parts": [{"text": " that up."},{"functionCall": {"name": "get_weather","args": {"city": "Paris"}},"thoughtSignature": "CiQB0e2Kb"},{"functionCall": {"id": "abc123","name": "get_time","args": {}}}],"role": "model"},"finishReason": "STOP","index": 0}],"usageMetadata": {"promptTokenCount": 40,"candidatesTokenCount": 25,"totalTokenCount": 177,"cachedContentTokenCount": 16,"thoughtsTokenCount": 112},"modelVersion": "gemini-3-flash-preview","responseId": "r1"}

            """#)
        #expect(events == [
            .reasoning("**Checking the forecast**\n\nThe user wants the weather."),
            .text("Let me look"),
            .text(" that up."),
            .toolCall(ToolCall(id: "call_0", name: "get_weather", arguments: #"{"city":"Paris"}"#, signature: "CiQB0e2Kb")),
            .toolCall(ToolCall(id: "abc123", name: "get_time", arguments: "{}")),
            .usage(TokenUsage(inputTokens: 40, outputTokens: 137, cachedInputTokens: 16, reasoningTokens: 112)),
        ])
    }

    @Test func throwsBlockedPromptsAndErrors() {
        #expect(throws: ProviderError.api(message: "Gemini blocked the prompt (PROHIBITED_CONTENT).")) {
            try decodeStream(GeminiGenerateContent.self, #"""
                data: {"promptFeedback": {"blockReason": "PROHIBITED_CONTENT"},"usageMetadata": {"promptTokenCount": 8,"totalTokenCount": 8}}

                """#)
        }
        #expect(throws: ProviderError.api(message: "The model is overloaded.")) {
            try decodeStream(GeminiGenerateContent.self, #"""
                data: {"candidates": [{"content": {"parts": [{"text": "Hel"}],"role": "model"}}]}

                data: {"error": {"code": 503,"message": "The model is overloaded.","status": "UNAVAILABLE"}}

                """#)
        }
    }

    @Test func decodesNonStreamedResponses() throws {
        let object = Data(#"""
            {"candidates":[{"content":{"parts":[{"text":"Thinking","thought":true},{"text":"Done."}],"role":"model"},"finishReason":"STOP"}],
            "usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":2,"totalTokenCount":5}}
            """#.utf8)
        #expect(try GeminiGenerateContent.decodeResponse(object) == [
            .reasoning("Thinking"), .text("Done."), .usage(TokenUsage(inputTokens: 3, outputTokens: 2)),
        ])

        let array = Data(#"""
            [{"candidates":[{"content":{"parts":[{"text":"Hel"}],"role":"model"}}],"usageMetadata":{"promptTokenCount":3}},
            {"candidates":[{"content":{"parts":[{"text":"lo"},{"functionCall":{"name":"f","args":{"x":1}}}],"role":"model"},"finishReason":"STOP"}],
            "usageMetadata":{"promptTokenCount":3,"candidatesTokenCount":4}}]
            """#.utf8)
        #expect(try GeminiGenerateContent.decodeResponse(array) == [
            .text("Hel"), .text("lo"), .toolCall(ToolCall(id: "call_0", name: "f", arguments: #"{"x":1}"#)),
            .usage(TokenUsage(inputTokens: 3, outputTokens: 4)),
        ])
    }

    @Test func requestsAndDecodesModels() throws {
        let request = GeminiGenerateContent.modelsRequest(endpoint: gemini)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "AIza-test")

        let body = Data(#"""
            {"models":[
            {"name":"models/gemini-2.5-flash","displayName":"Gemini 2.5 Flash","supportedGenerationMethods":["generateContent","countTokens","createCachedContent","batchGenerateContent"]},
            {"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent","countTextTokens"]},
            {"name":"models/gemini-3-pro-preview","supportedGenerationMethods":["generateContent","countTokens"]}],
            "nextPageToken":""}
            """#.utf8)
        #expect(try GeminiGenerateContent.decodeModels(body) == ["gemini-2.5-flash", "gemini-3-pro-preview"])
    }

    @Test func extractsServerErrorMessage() {
        let body = Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8)
        #expect(GeminiGenerateContent.error(status: 400, body: body)
            == .http(status: 400, message: "API key not valid. Please pass a valid API key."))
    }

    @Test func requestsImageOutputFromImageModels() throws {
        let parameters = GenerationParameters(temperature: 1, maxOutputTokens: 500, reasoningEffort: .high)
        func config(_ model: String) throws -> JSONValue? {
            let request = try GeminiGenerateContent.chatRequest(
                ChatRequest(model: model, messages: [ChatMessage(role: .user, content: "Draw a cat")], parameters: parameters),
                endpoint: gemini
            )
            return try jsonBody(request)["generationConfig"]
        }
        // No output limit, which image models do not support, and no thinking
        // level, which they accept differently per model.
        #expect(try config("gemini-3-pro-image-preview") == [
            "temperature": 1,
            "responseModalities": ["TEXT", "IMAGE"],
            "thinkingConfig": ["includeThoughts": true],
        ])
        #expect(try config("gemini-2.5-flash-image") == ["temperature": 1, "responseModalities": ["TEXT", "IMAGE"]])
        #expect(try config("gemini-nano-banana-2.1")?["responseModalities"] == ["TEXT", "IMAGE"])
        #expect(try config("gemini-2.5-flash")?["responseModalities"] == nil)
        #expect(try config("gemini-2.5-flash")?["maxOutputTokens"] == 500)
        #expect(GeminiGenerateContent.thinkingConfig(model: "gemini-3.1-flash-image", effort: .off) == nil)
        #expect(GeminiGenerateContent.thinkingConfig(model: "gemini-3.1-flash-image", effort: nil) == ["includeThoughts": true])
    }

    @Test func sendsAssistantImagesBackWithTheirSignatures() throws {
        let signed = ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: Data([1, 2, 3]), signature: "sig-image")
        let unsigned = ChatAttachment(mimeType: "image/jpeg", filename: "image-2.jpg", data: Data([4, 5]))
        let document = ChatAttachment(mimeType: "application/pdf", filename: "a.pdf", data: Data([6]))
        let request = try GeminiGenerateContent.chatRequest(
            ChatRequest(model: "gemini-3-pro-image-preview", messages: [
                ChatMessage(role: .user, content: "Draw a cat"),
                ChatMessage(role: .assistant, content: "Here it is.", attachments: [signed, unsigned, document]),
                ChatMessage(role: .user, content: "Make it blue"),
            ]),
            endpoint: gemini
        )
        #expect(try jsonBody(request)["contents"]?.arrayValue?[1] == ["role": "model", "parts": [
            ["text": "Here it is."],
            ["inlineData": ["mimeType": "image/png", "data": "AQID"], "thoughtSignature": "sig-image"],
            ["inlineData": ["mimeType": "image/jpeg", "data": "BAU="]],
        ]])
    }

    @Test func decodesStreamedImagesAndSkipsDraftImages() throws {
        let events = try decodeStream(GeminiGenerateContent.self, """
            data: {"candidates": [{"content": {"parts": [{"text": "Planning the composition.","thought": true}],"role": "model"},"index": 0}]}

            data: {"candidates": [{"content": {"parts": [{"inlineData": {"mimeType": "image/png","data": "\(tinyPNGBase64)"},"thought": true}],"role": "model"},"index": 0}]}

            data: {"candidates": [{"content": {"parts": [{"text": "Here is your cat.","thoughtSignature": "sig-text"}],"role": "model"},"index": 0}]}

            data: {"candidates": [{"content": {"parts": [{"inlineData": {"mimeType": "image/png","data": "\(tinyPNGBase64)"},"thoughtSignature": "sig-image"}],"role": "model"},"finishReason": "STOP","index": 0}],"usageMetadata": {"promptTokenCount": 10,"candidatesTokenCount": 1300,"totalTokenCount": 1310}}

            """)
        #expect(events == [
            .reasoning("Planning the composition."),
            .text("Here is your cat."),
            .image(ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG, signature: "sig-image")),
            .usage(TokenUsage(inputTokens: 10, outputTokens: 1300)),
        ])
    }

    @Test func decodesImagesInNonStreamedResponses() throws {
        let body = Data("""
            [{"candidates":[{"content":{"parts":[{"text":"Two cats."},
            {"inlineData":{"mimeType":"image/png","data":"\(tinyPNGBase64)"}},
            {"inlineData":{"mimeType":"image/jpeg","data":"/9j/4AAQ"}},
            {"inlineData":{"mimeType":"audio/wav","data":"UklGRg=="}}],"role":"model"},"finishReason":"STOP"}]}]
            """.utf8)
        #expect(try GeminiGenerateContent.decodeResponse(body) == [
            .text("Two cats."),
            .image(ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)),
            .image(ChatAttachment(mimeType: "image/jpeg", filename: "image-2.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]))),
        ])
    }
}
