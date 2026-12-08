import Foundation
import Testing
@testable import ParloKit

struct OpenAIResponsesTests {
    @Test func buildsStreamingRequest() throws {
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(
                model: "gpt-5.5",
                messages: [ChatMessage(role: .system, content: "Be brief."), ChatMessage(role: .user, content: "Hi")],
                parameters: GenerationParameters(temperature: 0.5, topP: 0.9, maxOutputTokens: 100, reasoningEffort: .high)
            ),
            endpoint: testEndpoint
        )
        #expect(request.url?.absoluteString == "https://api.example.com/v1/responses")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let body = try jsonBody(request)
        #expect(body["model"] == "gpt-5.5")
        #expect(body["stream"] == true)
        #expect(body["store"] == false)
        #expect(body["instructions"] == "Be brief.")
        #expect(body["input"] == [["role": "user", "content": [["type": "input_text", "text": "Hi"]]]])
        #expect(body["temperature"] == 0.5)
        #expect(body["top_p"] == 0.9)
        #expect(body["max_output_tokens"] == 100)
        #expect(body["reasoning"] == ["effort": "high", "summary": "auto"])
    }

    @Test func omitsAuthorizationWithoutKeyAndOffEffort() throws {
        let keyless = ProviderEndpoint(baseURL: testEndpoint.baseURL, apiKey: " ")
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(model: "m", messages: [], parameters: GenerationParameters(reasoningEffort: .off)),
            endpoint: keyless
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try jsonBody(request)
        #expect(body["reasoning"] == nil)
        #expect(body["instructions"] == nil)
        #expect(body["tools"] == nil)
    }

    @Test func appliesCustomHeadersAndExtraBody() throws {
        let endpoint = ProviderEndpoint(
            baseURL: testEndpoint.baseURL,
            apiKey: "sk-test",
            headers: ["Authorization": "Token custom", "OpenAI-Project": "proj_1"],
            extraBody: ["reasoning": ["summary": "detailed"], "text": ["verbosity": "low"]]
        )
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(model: "m", messages: [], parameters: GenerationParameters(reasoningEffort: .medium)),
            endpoint: endpoint
        )
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token custom")
        #expect(request.value(forHTTPHeaderField: "OpenAI-Project") == "proj_1")
        let body = try jsonBody(request)
        #expect(body["reasoning"] == ["effort": "medium", "summary": "detailed"])
        #expect(body["text"] == ["verbosity": "low"])
    }

    @Test func encodesToolsAndToolHistory() throws {
        let weather = ToolCall(id: "call_1", name: "get_weather", arguments: #"{"city":"Paris"}"#)
        let time = ToolCall(id: "call_2", name: "get_time", arguments: "{}")
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(
                model: "m",
                messages: [
                    ChatMessage(role: .user, content: "Weather and time?"),
                    ChatMessage(role: .assistant, content: "Checking.", toolCalls: [weather, time]),
                    .toolResult(for: weather, content: "18°C"),
                    .toolResult(for: time, content: "12:00"),
                    ChatMessage(role: .assistant, content: "It is 18°C at noon."),
                ],
                tools: [ToolDefinition(name: "get_weather", description: "Current weather", parameters: ["type": "object"])]
            ),
            endpoint: testEndpoint
        )
        let body = try jsonBody(request)
        #expect(body["tools"] == [["type": "function", "name": "get_weather", "description": "Current weather", "parameters": ["type": "object"]]])
        #expect(body["input"] == [
            ["role": "user", "content": [["type": "input_text", "text": "Weather and time?"]]],
            ["role": "assistant", "content": [["type": "output_text", "text": "Checking."]]],
            ["type": "function_call", "call_id": "call_1", "name": "get_weather", "arguments": #"{"city":"Paris"}"#],
            ["type": "function_call", "call_id": "call_2", "name": "get_time", "arguments": "{}"],
            ["type": "function_call_output", "call_id": "call_1", "output": "18°C"],
            ["type": "function_call_output", "call_id": "call_2", "output": "12:00"],
            ["role": "assistant", "content": [["type": "output_text", "text": "It is 18°C at noon."]]],
        ])
    }

    @Test func encodesImageAndPDFAttachments() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "a.png", data: Data([1, 2, 3]))
        let pdf = ChatAttachment(mimeType: "application/pdf", filename: "b.pdf", data: Data([4, 5]))
        let text = ChatAttachment(mimeType: "text/plain", filename: "c.txt", data: Data([6]))
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(model: "m", messages: [ChatMessage(role: .user, content: "What are these?", attachments: [image, pdf, text])]),
            endpoint: testEndpoint
        )
        #expect(try jsonBody(request)["input"] == [["role": "user", "content": [
            ["type": "input_image", "image_url": "data:image/png;base64,AQID"],
            ["type": "input_file", "filename": "b.pdf", "file_data": "data:application/pdf;base64,BAU="],
            ["type": "input_text", "text": "What are these?"],
        ]]])
    }

    @Test func decodesTextReasoningSummariesAndUsage() throws {
        let events = try decodeStream(OpenAIResponses.self, #"""
            event: response.created
            data: {"type":"response.created","sequence_number":0,"response":{"id":"resp_1","object":"response","status":"in_progress","output":[],"usage":null}}

            event: response.output_item.added
            data: {"type":"response.output_item.added","sequence_number":2,"output_index":0,"item":{"id":"rs_1","type":"reasoning","summary":[]}}

            event: response.reasoning_summary_part.added
            data: {"type":"response.reasoning_summary_part.added","sequence_number":3,"item_id":"rs_1","output_index":0,"summary_index":0,"part":{"type":"summary_text","text":""}}

            event: response.reasoning_summary_text.delta
            data: {"type":"response.reasoning_summary_text.delta","sequence_number":4,"item_id":"rs_1","output_index":0,"summary_index":0,"delta":"**Planning**"}

            event: response.reasoning_summary_text.delta
            data: {"type":"response.reasoning_summary_text.delta","sequence_number":5,"item_id":"rs_1","output_index":0,"summary_index":0,"delta":" the trip"}

            event: response.reasoning_summary_text.done
            data: {"type":"response.reasoning_summary_text.done","sequence_number":6,"item_id":"rs_1","output_index":0,"summary_index":0,"text":"**Planning** the trip"}

            event: response.reasoning_summary_part.added
            data: {"type":"response.reasoning_summary_part.added","sequence_number":7,"item_id":"rs_1","output_index":0,"summary_index":1,"part":{"type":"summary_text","text":""}}

            event: response.reasoning_summary_text.delta
            data: {"type":"response.reasoning_summary_text.delta","sequence_number":8,"item_id":"rs_1","output_index":0,"summary_index":1,"delta":"**Checking** trains"}

            event: response.output_item.done
            data: {"type":"response.output_item.done","sequence_number":9,"output_index":0,"item":{"id":"rs_1","type":"reasoning","summary":[{"type":"summary_text","text":"**Planning** the trip"},{"type":"summary_text","text":"**Checking** trains"}]}}

            event: response.output_item.added
            data: {"type":"response.output_item.added","sequence_number":10,"output_index":1,"item":{"id":"msg_1","type":"message","status":"in_progress","content":[],"role":"assistant"}}

            event: response.content_part.added
            data: {"type":"response.content_part.added","sequence_number":11,"item_id":"msg_1","output_index":1,"content_index":0,"part":{"type":"output_text","annotations":[],"text":""}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","sequence_number":12,"item_id":"msg_1","output_index":1,"content_index":0,"delta":"Take the","logprobs":[]}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","sequence_number":13,"item_id":"msg_1","output_index":1,"content_index":0,"delta":" train.","logprobs":[]}

            event: response.output_text.done
            data: {"type":"response.output_text.done","sequence_number":14,"item_id":"msg_1","output_index":1,"content_index":0,"text":"Take the train.","logprobs":[]}

            event: response.completed
            data: {"type":"response.completed","sequence_number":15,"response":{"id":"resp_1","status":"completed","error":null,"incomplete_details":null,"usage":{"input_tokens":36,"input_tokens_details":{"cached_tokens":8},"output_tokens":187,"output_tokens_details":{"reasoning_tokens":128},"total_tokens":223}}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"ignored after completion"}

            """#)
        #expect(events == [
            .reasoning("**Planning**"), .reasoning(" the trip"), .reasoning("\n\n**Checking** trains"),
            .text("Take the"), .text(" train."),
            .usage(TokenUsage(inputTokens: 36, outputTokens: 187, cachedInputTokens: 8, reasoningTokens: 128)),
        ])
    }

    @Test func passesRawReasoningText() throws {
        let events = try decodeStream(OpenAIResponses.self, #"""
            data: {"type":"response.reasoning_text.delta","item_id":"rs_1","output_index":0,"content_index":0,"delta":"Let me think"}

            data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":1,"content_index":0,"delta":"Hi"}

            """#)
        #expect(events == [.reasoning("Let me think"), .text("Hi")])
    }

    @Test func assemblesStreamedFunctionCalls() throws {
        let events = try decodeStream(OpenAIResponses.self, #"""
            event: response.output_item.added
            data: {"type":"response.output_item.added","sequence_number":3,"output_index":1,"item":{"id":"fc_1","type":"function_call","status":"in_progress","arguments":"","call_id":"call_abc","name":"get_weather"}}

            event: response.function_call_arguments.delta
            data: {"type":"response.function_call_arguments.delta","sequence_number":4,"item_id":"fc_1","output_index":1,"delta":"{\"city\":"}

            event: response.output_item.added
            data: {"type":"response.output_item.added","sequence_number":5,"output_index":2,"item":{"id":"fc_2","type":"function_call","status":"in_progress","arguments":"","call_id":"call_def","name":"get_time"}}

            event: response.function_call_arguments.delta
            data: {"type":"response.function_call_arguments.delta","sequence_number":6,"item_id":"fc_1","output_index":1,"delta":"\"Paris\"}"}

            event: response.function_call_arguments.done
            data: {"type":"response.function_call_arguments.done","sequence_number":7,"item_id":"fc_1","output_index":1,"name":"get_weather","arguments":"{\"city\":\"Paris\"}"}

            event: response.output_item.done
            data: {"type":"response.output_item.done","sequence_number":8,"output_index":1,"item":{"id":"fc_1","type":"function_call","status":"completed","arguments":"","call_id":"call_abc","name":"get_weather"}}

            event: response.output_item.done
            data: {"type":"response.output_item.done","sequence_number":9,"output_index":2,"item":{"id":"fc_2","type":"function_call","status":"completed","arguments":"{}","call_id":"call_def","name":"get_time"}}

            event: response.completed
            data: {"type":"response.completed","sequence_number":10,"response":{"id":"resp_2","status":"completed","error":null,"usage":{"input_tokens":50,"output_tokens":20}}}

            """#)
        #expect(events == [
            .toolCall(ToolCall(id: "call_abc", name: "get_weather", arguments: #"{"city":"Paris"}"#)),
            .toolCall(ToolCall(id: "call_def", name: "get_time", arguments: "{}")),
            .usage(TokenUsage(inputTokens: 50, outputTokens: 20)),
        ])
    }

    @Test func emitsUnfinishedCallsWhenStreamEnds() throws {
        let events = try decodeStream(OpenAIResponses.self, #"""
            data: {"type":"response.output_item.added","output_index":0,"item":{"id":"fc_1","type":"function_call","arguments":"","call_id":"call_1","name":"f"}}

            data: {"type":"response.function_call_arguments.delta","item_id":"fc_1","output_index":0,"delta":"{\"a\":1}"}

            """#)
        #expect(events == [.toolCall(ToolCall(id: "call_1", name: "f", arguments: #"{"a":1}"#))])
    }

    @Test func throwsStreamErrors() {
        #expect(throws: ProviderError.api(message: "Rate limit reached")) {
            try decodeStream(OpenAIResponses.self, #"""
                event: error
                data: {"type":"error","sequence_number":1,"code":"rate_limit_exceeded","message":"Rate limit reached","param":null}

                """#)
        }
        #expect(throws: ProviderError.api(message: "The server had an error")) {
            try decodeStream(OpenAIResponses.self, #"""
                event: response.failed
                data: {"type":"response.failed","sequence_number":4,"response":{"id":"resp_1","status":"failed","error":{"code":"server_error","message":"The server had an error"}}}

                """#)
        }
        #expect(throws: ProviderError.api(message: "Content was filtered")) {
            try decodeStream(OpenAIResponses.self, #"""
                data: {"type":"response.incomplete","response":{"status":"incomplete","error":{"code":"content_filter","message":"Content was filtered"},"incomplete_details":{"reason":"content_filter"}}}

                """#)
        }
    }

    @Test func finishesIncompleteResponseWithoutError() throws {
        let events = try decodeStream(OpenAIResponses.self, #"""
            data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Long"}

            data: {"type":"response.incomplete","response":{"status":"incomplete","error":null,"incomplete_details":{"reason":"max_output_tokens"},"usage":{"input_tokens":5,"output_tokens":16}}}

            """#)
        #expect(events == [.text("Long"), .usage(TokenUsage(inputTokens: 5, outputTokens: 16))])
    }

    @Test func decodesNonStreamedResponse() throws {
        let body = Data(#"""
            {"id":"resp_1","object":"response","status":"completed","error":null,"output":[
            {"id":"rs_1","type":"reasoning","summary":[{"type":"summary_text","text":"First."},{"type":"summary_text","text":"Second."}]},
            {"id":"msg_1","type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"Done.","annotations":[]}]},
            {"id":"fc_1","type":"function_call","call_id":"call_1","name":"f","arguments":"{\"x\":1}","status":"completed"}],
            "usage":{"input_tokens":1,"input_tokens_details":{"cached_tokens":0},"output_tokens":2,"output_tokens_details":{"reasoning_tokens":1}}}
            """#.utf8)
        #expect(try OpenAIResponses.decodeResponse(body) == [
            .reasoning("First.\n\nSecond."), .text("Done."),
            .toolCall(ToolCall(id: "call_1", name: "f", arguments: #"{"x":1}"#)),
            .usage(TokenUsage(inputTokens: 1, outputTokens: 2, reasoningTokens: 1)),
        ])
        #expect(throws: ProviderError.api(message: "Boom")) {
            try OpenAIResponses.decodeResponse(Data(#"{"status":"failed","error":{"code":"server_error","message":"Boom"},"output":[]}"#.utf8))
        }
    }

    @Test func requestsAndDecodesModels() throws {
        let request = OpenAIResponses.modelsRequest(endpoint: testEndpoint)
        #expect(request.url?.absoluteString == "https://api.example.com/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = Data(#"{"object":"list","data":[{"id":"gpt-5.5"},{"id":"o4-mini"}]}"#.utf8)
        #expect(try OpenAIResponses.decodeModels(body) == ["gpt-5.5", "o4-mini"])
    }

    @Test func leavesAssistantImagesOutOfHistory() throws {
        let image = ChatAttachment(mimeType: "image/png", filename: "image-1.png", data: tinyPNG)
        let request = try OpenAIResponses.chatRequest(
            ChatRequest(model: "gpt-test", messages: [
                ChatMessage(role: .user, content: "Draw a cat"),
                ChatMessage(role: .assistant, content: "", attachments: [image]),
                ChatMessage(role: .user, content: "Now a dog"),
                ChatMessage(role: .assistant, content: "Here it is.", attachments: [image]),
            ]),
            endpoint: testEndpoint
        )
        #expect(try jsonBody(request)["input"] == [
            ["role": "user", "content": [["type": "input_text", "text": "Draw a cat"]]],
            ["role": "user", "content": [["type": "input_text", "text": "Now a dog"]]],
            ["role": "assistant", "content": [["type": "output_text", "text": "Here it is."]]],
        ])
    }
}
