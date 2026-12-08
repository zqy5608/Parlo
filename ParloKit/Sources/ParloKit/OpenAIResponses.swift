import Foundation

/// The OpenAI Responses API (`POST /responses`), used statelessly: every
/// request carries the whole conversation and asks the server not to store it.
public enum OpenAIResponses: WireProtocol {
    public static func chatRequest(_ request: ChatRequest, endpoint: ProviderEndpoint) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "input": .array(request.conversation.flatMap(inputItems)),
            "stream": true,
            "store": false,
        ]
        let system = request.systemPrompt
        if !system.isEmpty { body["instructions"] = .string(system) }

        let parameters = request.parameters
        if let value = parameters.temperature { body["temperature"] = .number(value) }
        if let value = parameters.topP { body["top_p"] = .number(value) }
        if let value = parameters.maxOutputTokens { body["max_output_tokens"] = .number(Double(value)) }
        if let effort = parameters.reasoningEffort, effort != .off {
            // Without `summary` the reasoning stays hidden.
            body["reasoning"] = ["effort": .string(effort.rawValue), "summary": "auto"]
        }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "parameters": tool.parameters,
                ]
            })
        }

        var urlRequest = try endpoint.jsonRequest(path: "responses", body: .object(body))
        if !endpoint.apiKey.isEmpty {
            urlRequest.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        endpoint.applyCustomHeaders(to: &urlRequest)
        return urlRequest
    }

    /// The same `GET /models` endpoint as Chat Completions.
    public static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest {
        OpenAIChatCompletions.modelsRequest(endpoint: endpoint)
    }

    public static func decodeModels(_ data: Data) throws -> [String] {
        try OpenAIChatCompletions.decodeModels(data)
    }

    public static func makeDecoder() -> StreamDecoder { StreamDecoder() }

    /// Decodes a non-streamed response object, for servers that ignore `stream`.
    public static func decodeResponse(_ data: Data) throws -> [StreamEvent] {
        let response = try JSONValue.payload(data)
        try throwIfFailed(response)
        var events: [StreamEvent] = []
        for item in response["output"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "reasoning":
                let summary = (item["summary"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
                let content = (item["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
                let text = (summary.isEmpty ? content : summary).joined(separator: "\n\n")
                if !text.isEmpty { events.append(.reasoning(text)) }
            case "message":
                for part in item["content"]?.arrayValue ?? [] {
                    let text = part["text"]?.stringValue ?? part["refusal"]?.stringValue ?? ""
                    if !text.isEmpty { events.append(.text(text)) }
                }
            case "function_call":
                events.append(.toolCall(toolCall(item, arguments: nil)))
            default:
                break // built-in tool calls are not shown
            }
        }
        if let usage = response["usage"], usage != .null { events.append(.usage(tokenUsage(usage))) }
        return events
    }

    /// Reads the stream's typed events. A function call is announced by
    /// `response.output_item.added`, its arguments stream in by item ID, and
    /// `response.output_item.done` carries the finished call. Reasoning
    /// summaries come in numbered parts, which the decoder separates with a
    /// blank line.
    public struct StreamDecoder: StreamDecoding {
        /// Function calls still streaming, keyed by item ID, in arrival order.
        private var calls: [(itemID: String, call: PartialCall)] = []
        /// The item and part of the last summary text, to notice a new part.
        private var summaryPart: String?

        struct PartialCall {
            var callID: String
            var name: String
            var arguments: String
        }

        public mutating func decode(_ event: ServerSentEvent) throws -> StreamStep {
            let data = event.data.trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" { return StreamStep(events: finish(), isDone: true) }
            let payload = try JSONValue.payload(data)

            switch payload["type"]?.stringValue ?? event.event {
            case "response.output_text.delta", "response.refusal.delta":
                if let text = payload["delta"]?.stringValue, !text.isEmpty { return StreamStep(events: [.text(text)]) }
            case "response.reasoning_summary_text.delta":
                guard let text = payload["delta"]?.stringValue, !text.isEmpty else { break }
                let part = "\(payload["item_id"]?.stringValue ?? "")#\(payload["summary_index"]?.intValue ?? 0)"
                defer { summaryPart = part }
                return StreamStep(events: [.reasoning(summaryPart == nil || summaryPart == part ? text : "\n\n" + text)])
            case "response.reasoning_text.delta":
                if let text = payload["delta"]?.stringValue, !text.isEmpty { return StreamStep(events: [.reasoning(text)]) }
            case "response.output_item.added":
                guard let item = payload["item"], item["type"] == "function_call" else { break }
                let call = PartialCall(
                    callID: item["call_id"]?.stringValue ?? "",
                    name: item["name"]?.stringValue ?? "",
                    arguments: item["arguments"]?.stringValue ?? ""
                )
                calls.append((item["id"]?.stringValue ?? "", call))
            case "response.function_call_arguments.delta":
                let itemID = payload["item_id"]?.stringValue ?? ""
                if let index = calls.firstIndex(where: { $0.itemID == itemID }), let piece = payload["delta"]?.stringValue {
                    calls[index].call.arguments += piece
                }
            case "response.output_item.done":
                guard let item = payload["item"], item["type"] == "function_call" else { break }
                let itemID = item["id"]?.stringValue ?? ""
                let streamed = calls.firstIndex { $0.itemID == itemID }.map { calls.remove(at: $0).call }
                return StreamStep(events: [.toolCall(toolCall(item, arguments: streamed?.arguments))])
            case "response.completed", "response.incomplete":
                let response = payload["response"]
                if let response { try throwIfFailed(response) }
                var events = finish()
                if let usage = response?["usage"], usage != .null { events.append(.usage(tokenUsage(usage))) }
                return StreamStep(events: events, isDone: true)
            case "response.failed":
                if let response = payload["response"] { try throwIfFailed(response) }
                throw ProviderError.api(message: "The response failed.")
            case "error":
                let message = payload["message"]?.stringValue ?? payload["error"]?["message"]?.stringValue
                throw ProviderError.api(message: message ?? "Unknown error")
            default:
                break // lifecycle events such as `response.created`
            }
            return StreamStep()
        }

        public mutating func finish() -> [StreamEvent] {
            defer { calls.removeAll() }
            return calls.map { _, call in
                .toolCall(ToolCall(id: call.callID, name: call.name, arguments: call.arguments.isEmpty ? "{}" : call.arguments))
            }
        }
    }

    // MARK: - Private

    private static func inputItems(_ message: ChatMessage) -> [JSONValue] {
        switch message.role {
        case .system:
            return [] // sent as `instructions`
        case .user:
            var parts: [JSONValue] = message.attachments.filter { $0.isImage || $0.isPDF }.map { file in
                file.isImage
                    ? ["type": "input_image", "image_url": .string(file.dataURL)]
                    : ["type": "input_file", "filename": .string(file.filename), "file_data": .string(file.dataURL)]
            }
            if !message.content.isEmpty { parts.append(["type": "input_text", "text": .string(message.content)]) }
            return parts.isEmpty ? [] : [["role": "user", "content": .array(parts)]]
        case .assistant:
            var items: [JSONValue] = []
            if !message.content.isEmpty {
                items.append(["role": "assistant", "content": [["type": "output_text", "text": .string(message.content)]]])
            }
            // Calls go back without their item IDs: with `store: false` the
            // server has no items to look them up by.
            for call in message.toolCalls {
                items.append([
                    "type": "function_call",
                    "call_id": .string(call.id),
                    "name": .string(call.name),
                    "arguments": .string(call.arguments),
                ])
            }
            return items
        case .tool:
            return [[
                "type": "function_call_output",
                "call_id": .string(message.toolCallID ?? ""),
                "output": .string(message.content),
            ]]
        }
    }

    /// A `function_call` item as a tool call. `arguments` streamed in
    /// separately are used when the item has none.
    private static func toolCall(_ item: JSONValue, arguments streamed: String?) -> ToolCall {
        let arguments = item["arguments"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? streamed ?? ""
        return ToolCall(
            id: item["call_id"]?.stringValue ?? item["id"]?.stringValue ?? "",
            name: item["name"]?.stringValue ?? "",
            arguments: arguments.isEmpty ? "{}" : arguments
        )
    }

    private static func tokenUsage(_ usage: JSONValue) -> TokenUsage {
        TokenUsage(
            inputTokens: usage["input_tokens"]?.intValue ?? 0,
            outputTokens: usage["output_tokens"]?.intValue ?? 0,
            cachedInputTokens: usage["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0,
            reasoningTokens: usage["output_tokens_details"]?["reasoning_tokens"]?.intValue ?? 0
        )
    }

    /// The `error` of a failed or incomplete response object, if it has one.
    private static func throwIfFailed(_ response: JSONValue) throws {
        guard let error = response["error"], error != .null else { return }
        throw ProviderError.api(message: error["message"]?.stringValue ?? error.stringValue ?? "Unknown error")
    }
}
