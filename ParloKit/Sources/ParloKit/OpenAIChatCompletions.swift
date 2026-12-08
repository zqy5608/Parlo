import Foundation

/// The OpenAI Chat Completions API, which most providers and self-hosted
/// servers also implement.
public enum OpenAIChatCompletions: WireProtocol {
    public static func chatRequest(_ request: ChatRequest, endpoint: ProviderEndpoint) throws -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(request.messages.flatMap(wireMessages)),
            "stream": true,
            // Ask for token counts in the final chunk.
            "stream_options": ["include_usage": true],
        ]
        let parameters = request.parameters
        if let value = parameters.temperature { body["temperature"] = .number(value) }
        if let value = parameters.topP { body["top_p"] = .number(value) }
        if let value = parameters.maxOutputTokens { body["max_tokens"] = .number(Double(value)) }
        if let effort = parameters.reasoningEffort, effort != .off {
            body["reasoning_effort"] = .string(effort.rawValue)
        }
        // OpenRouter and compatible gateways answer with images only when asked.
        if ChatAttachment.isImageOutputModel(request.model) { body["modalities"] = ["image", "text"] }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                [
                    "type": "function",
                    "function": [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters,
                    ],
                ]
            })
        }

        var urlRequest = try endpoint.jsonRequest(path: "chat/completions", body: .object(body))
        authorize(&urlRequest, with: endpoint)
        return urlRequest
    }

    public static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest {
        var request = endpoint.getRequest(path: "models")
        authorize(&request, with: endpoint)
        return request
    }

    /// Decodes a `GET /models` response into model IDs.
    public static func decodeModels(_ data: Data) throws -> [String] {
        let json = try JSONValue.payload(data)
        guard let models = json["data"]?.arrayValue else { throw ProviderError.invalidResponse }
        return models.compactMap { $0["id"]?.stringValue }
    }

    public static func makeDecoder() -> StreamDecoder { StreamDecoder() }

    /// Decodes a non-streamed completion, for servers that ignore `stream`.
    public static func decodeResponse(_ data: Data) throws -> [StreamEvent] {
        let json = try JSONValue.payload(data)
        try throwIfError(json)
        var events: [StreamEvent] = []
        var imageCount = 0
        for choice in json["choices"]?.arrayValue ?? [] {
            guard let message = choice["message"] else { continue }
            events += contentEvents(message)
            events += imageEvents(message, count: &imageCount)
            for (index, call) in (message["tool_calls"]?.arrayValue ?? []).enumerated() {
                let function = call["function"]
                events.append(.toolCall(ToolCall(
                    id: call["id"]?.stringValue ?? "call_\(index)",
                    name: function?["name"]?.stringValue ?? "",
                    arguments: function?["arguments"]?.stringValue ?? "{}"
                )))
            }
        }
        if let usage = json["usage"] { events.append(.usage(tokenUsage(usage))) }
        return events
    }

    /// Reads the stream chunk by chunk. Tool-call arguments arrive in pieces
    /// keyed by index; the decoder joins them and emits each call once the
    /// choice finishes.
    public struct StreamDecoder: StreamDecoding {
        private var calls: [Int: PartialCall] = [:]
        /// Images seen so far, for their file names.
        private var imageCount = 0

        struct PartialCall {
            var id = ""
            var name = ""
            var arguments = ""
        }

        public mutating func decode(_ event: ServerSentEvent) throws -> StreamStep {
            let payload = event.data.trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { return StreamStep(events: finish(), isDone: true) }
            let chunk = try JSONValue.payload(payload)
            try throwIfError(chunk)

            var events: [StreamEvent] = []
            for choice in chunk["choices"]?.arrayValue ?? [] {
                if let delta = choice["delta"] {
                    events += contentEvents(delta)
                    events += imageEvents(delta, count: &imageCount)
                    for (position, piece) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
                        let index = piece["index"]?.intValue ?? position
                        var call = calls[index] ?? PartialCall()
                        if let id = piece["id"]?.stringValue, !id.isEmpty { call.id = id }
                        if let name = piece["function"]?["name"]?.stringValue { call.name += name }
                        if let arguments = piece["function"]?["arguments"]?.stringValue { call.arguments += arguments }
                        calls[index] = call
                    }
                }
                if let reason = choice["finish_reason"]?.stringValue, !reason.isEmpty {
                    events += finish()
                }
            }
            if let usage = chunk["usage"], usage != .null { events.append(.usage(tokenUsage(usage))) }
            return StreamStep(events: events)
        }

        public mutating func finish() -> [StreamEvent] {
            defer { calls.removeAll() }
            return calls.sorted { $0.key < $1.key }.map { index, call in
                .toolCall(ToolCall(
                    id: call.id.isEmpty ? "call_\(index)" : call.id,
                    name: call.name,
                    arguments: call.arguments.isEmpty ? "{}" : call.arguments
                ))
            }
        }
    }

    // MARK: - Private

    private static func authorize(_ request: inout URLRequest, with endpoint: ProviderEndpoint) {
        if !endpoint.apiKey.isEmpty {
            request.setValue("Bearer \(endpoint.apiKey)", forHTTPHeaderField: "Authorization")
        }
        endpoint.applyCustomHeaders(to: &request)
    }

    private static func wireMessages(_ message: ChatMessage) -> [JSONValue] {
        switch message.role {
        case .system:
            return [["role": "system", "content": .string(message.content)]]
        case .user:
            let files = message.attachments.filter { $0.isImage || $0.isPDF }
            guard !files.isEmpty else {
                return [["role": "user", "content": .string(message.content)]]
            }
            var parts: [JSONValue] = files.map { file in
                file.isImage
                    ? ["type": "image_url", "image_url": ["url": .string(file.dataURL)]]
                    : ["type": "file", "file": ["filename": .string(file.filename), "file_data": .string(file.dataURL)]]
            }
            if !message.content.isEmpty {
                parts.append(["type": "text", "text": .string(message.content)])
            }
            return [["role": "user", "content": .array(parts)]]
        case .assistant:
            // The API takes no images from the assistant, so they are left out,
            // and a reply that was only images is left out with them.
            if message.content.isEmpty, message.toolCalls.isEmpty, !message.attachments.isEmpty { return [] }
            var object: [String: JSONValue] = ["role": "assistant", "content": .string(message.content)]
            if !message.toolCalls.isEmpty {
                object["tool_calls"] = .array(message.toolCalls.map { call in
                    [
                        "id": .string(call.id),
                        "type": "function",
                        "function": ["name": .string(call.name), "arguments": .string(call.arguments)],
                    ]
                })
            }
            return [.object(object)]
        case .tool:
            return [[
                "role": "tool",
                "tool_call_id": .string(message.toolCallID ?? ""),
                "content": .string(message.content),
            ]]
        }
    }

    /// Text and reasoning in a `delta` or `message`. Providers name the
    /// reasoning field `reasoning_content` or `reasoning`.
    private static func contentEvents(_ content: JSONValue) -> [StreamEvent] {
        var events: [StreamEvent] = []
        let reasoning = content["reasoning_content"]?.stringValue ?? content["reasoning"]?.stringValue
        if let reasoning, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
        if let text = content["content"]?.stringValue, !text.isEmpty { events.append(.text(text)) }
        return events
    }

    /// Images in a `delta` or `message`, in OpenRouter's shape:
    /// `"images": [{"type": "image_url", "image_url": {"url": "data:image/png;base64,..."}}]`.
    /// Only data URLs are read; the API returns no other kind.
    private static func imageEvents(_ content: JSONValue, count: inout Int) -> [StreamEvent] {
        var events: [StreamEvent] = []
        for image in content["images"]?.arrayValue ?? [] {
            let url = image["image_url"]?["url"]?.stringValue ?? image["image_url"]?.stringValue ?? image["url"]?.stringValue
            guard let url, let decoded = ChatAttachment.decodeDataURL(url) else { continue }
            count += 1
            events.append(.image(.generatedImage(decoded.data, mimeType: decoded.mimeType, number: count)))
        }
        return events
    }

    private static func tokenUsage(_ usage: JSONValue) -> TokenUsage {
        TokenUsage(
            inputTokens: usage["prompt_tokens"]?.intValue ?? 0,
            outputTokens: usage["completion_tokens"]?.intValue ?? 0,
            cachedInputTokens: usage["prompt_tokens_details"]?["cached_tokens"]?.intValue ?? 0,
            reasoningTokens: usage["completion_tokens_details"]?["reasoning_tokens"]?.intValue ?? 0
        )
    }

    /// `{"error": {"message": "..."}}` or `{"error": "..."}` inside a 200 response.
    private static func throwIfError(_ json: JSONValue) throws {
        guard let error = json["error"], error != .null else { return }
        throw ProviderError.api(message: error["message"]?.stringValue ?? error.stringValue ?? "Unknown error")
    }
}
