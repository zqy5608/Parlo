import Foundation

/// The Anthropic Messages API, spoken by Claude and by a few other vendors'
/// Anthropic-compatible endpoints.
public enum AnthropicMessages: WireProtocol {
    /// The API version sent with every request. `2023-06-01` still accepts
    /// `temperature` and `top_p` on the models that allow them.
    static let apiVersion = "2023-06-01"

    public static func chatRequest(_ request: ChatRequest, endpoint: ProviderEndpoint) throws -> URLRequest {
        let model = Model(id: request.model)
        let parameters = request.parameters
        var body: [String: JSONValue] = [
            "model": .string(request.model),
            "messages": .array(wireMessages(request.conversation)),
            "stream": true,
        ]
        let system = request.systemPrompt
        if !system.isEmpty { body["system"] = .string(system) }

        var maxTokens = parameters.maxOutputTokens ?? model.defaultMaxTokens
        var thinks = false
        switch parameters.reasoningEffort {
        case nil:
            // Leave the model's default, but make the reasoning of models that
            // think anyway visible: they hide it unless asked.
            if model.thinksByDefault {
                body["thinking"] = ["type": "adaptive", "display": "summarized"]
                thinks = true
            }
        case .off?:
            break
        case let effort?:
            thinks = true
            if model.usesAdaptiveThinking {
                body["thinking"] = ["type": "adaptive", "display": "summarized"]
                body["output_config"] = ["effort": .string(effort.rawValue)]
            } else {
                // `max_tokens` covers thinking and answer, and the budget must
                // stay below it: shrink the budget to fit the person's limit,
                // and raise the limit only when even the minimum budget does not fit.
                let budget = max(1_024, min(thinkingBudget(effort), maxTokens - 1_024))
                maxTokens = max(maxTokens, budget + 1_024)
                body["thinking"] = ["type": "enabled", "budget_tokens": .number(Double(budget))]
            }
        }
        body["max_tokens"] = .number(Double(maxTokens))

        // The API rejects sampling parameters while thinking, and newer models
        // reject them altogether.
        if !thinks, model.acceptsSampling {
            if let value = parameters.temperature { body["temperature"] = .number(value) }
            if let value = parameters.topP { body["top_p"] = .number(value) }
        }
        if !request.tools.isEmpty {
            body["tools"] = .array(request.tools.map { tool in
                ["name": .string(tool.name), "description": .string(tool.description), "input_schema": tool.parameters]
            })
        }

        var urlRequest = try endpoint.jsonRequest(path: "messages", body: .object(body))
        authorize(&urlRequest, with: endpoint)
        return urlRequest
    }

    public static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest {
        // The list is paginated; 1000 is the largest page and covers every provider.
        var request = endpoint.getRequest(path: "models", query: [URLQueryItem(name: "limit", value: "1000")])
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

    /// Decodes a non-streamed `message` object, for servers that ignore `stream`.
    public static func decodeResponse(_ data: Data) throws -> [StreamEvent] {
        let json = try JSONValue.payload(data)
        try throwIfError(json)
        var events: [StreamEvent] = []
        for block in json["content"]?.arrayValue ?? [] {
            switch block["type"]?.stringValue {
            case "thinking":
                if let text = block["thinking"]?.stringValue, !text.isEmpty { events.append(.reasoning(text)) }
                if let signature = block["signature"]?.stringValue, !signature.isEmpty {
                    events.append(.reasoningSignature(signature))
                }
            case "text":
                if let text = block["text"]?.stringValue, !text.isEmpty { events.append(.text(text)) }
            case "tool_use":
                events.append(.toolCall(ToolCall(
                    id: block["id"]?.stringValue ?? "",
                    name: block["name"]?.stringValue ?? "",
                    arguments: block["input"]?.jsonString ?? "{}"
                )))
            default:
                break // `redacted_thinking` and server-tool blocks are not shown
            }
        }
        if let usage = json["usage"] { events.append(.usage(tokenUsage(usage))) }
        return events
    }

    /// Reads the stream event by event. Content arrives in indexed blocks:
    /// text and thinking pass straight through, while a tool call's JSON
    /// input is collected per block and emitted when its block stops. Usage
    /// is split between `message_start` (input) and `message_delta`
    /// (output), so it is emitted once at the end.
    public struct StreamDecoder: StreamDecoding {
        private var calls: [Int: PartialCall] = [:]
        private var usage: TokenUsage?

        struct PartialCall {
            var id: String
            var name: String
            /// The input sent with `content_block_start`, used when no
            /// `input_json_delta` follows.
            var initialInput: String
            var arguments = ""

            var toolCall: ToolCall {
                let input = arguments.isEmpty ? initialInput : arguments
                return ToolCall(id: id, name: name, arguments: input.isEmpty ? "{}" : input)
            }
        }

        public mutating func decode(_ event: ServerSentEvent) throws -> StreamStep {
            let payload = try JSONValue.payload(event.data)
            let index = payload["index"]?.intValue ?? 0

            switch payload["type"]?.stringValue ?? event.event {
            case "message_start":
                if let value = payload["message"]?["usage"] { record(tokenUsage(value)) }
            case "content_block_start":
                guard let block = payload["content_block"] else { break }
                switch block["type"]?.stringValue {
                case "text":
                    if let text = block["text"]?.stringValue, !text.isEmpty { return StreamStep(events: [.text(text)]) }
                case "thinking":
                    if let text = block["thinking"]?.stringValue, !text.isEmpty { return StreamStep(events: [.reasoning(text)]) }
                case "tool_use":
                    let input = block["input"].flatMap { $0.objectValue?.isEmpty == false ? $0.jsonString : nil }
                    calls[index] = PartialCall(
                        id: block["id"]?.stringValue ?? "",
                        name: block["name"]?.stringValue ?? "",
                        initialInput: input ?? ""
                    )
                default:
                    break
                }
            case "content_block_delta":
                guard let delta = payload["delta"] else { break }
                switch delta["type"]?.stringValue {
                case "text_delta":
                    if let text = delta["text"]?.stringValue, !text.isEmpty { return StreamStep(events: [.text(text)]) }
                case "thinking_delta":
                    if let text = delta["thinking"]?.stringValue, !text.isEmpty { return StreamStep(events: [.reasoning(text)]) }
                case "signature_delta":
                    if let signature = delta["signature"]?.stringValue, !signature.isEmpty {
                        return StreamStep(events: [.reasoningSignature(signature)])
                    }
                case "input_json_delta":
                    if let piece = delta["partial_json"]?.stringValue { calls[index]?.arguments += piece }
                default:
                    break
                }
            case "content_block_stop":
                if let call = calls.removeValue(forKey: index) { return StreamStep(events: [.toolCall(call.toolCall)]) }
            case "message_delta":
                if let value = payload["usage"] { record(tokenUsage(value)) }
            case "message_stop":
                return StreamStep(events: finish(), isDone: true)
            case "error":
                try throwIfError(payload)
            default:
                break // `ping` and event types added later
            }
            return StreamStep()
        }

        public mutating func finish() -> [StreamEvent] {
            defer {
                calls.removeAll()
                usage = nil
            }
            var events: [StreamEvent] = calls.sorted { $0.key < $1.key }.map { .toolCall($0.value.toolCall) }
            if let usage { events.append(.usage(usage)) }
            return events
        }

        private mutating func record(_ value: TokenUsage) {
            usage = usage?.combined(with: value) ?? value
        }
    }

    // MARK: - Models

    /// What a model accepts, judged from its ID.
    ///
    /// Claude changed how thinking is requested, so the adapter reads the
    /// Claude version from the ID (`claude-opus-4-6`, `claude-sonnet-4-5-20250929`,
    /// `anthropic.claude-haiku-4-5-v1`, `anthropic/claude-opus-4.6`) and picks
    /// the form that model takes, per the configuration table at
    /// https://platform.claude.com/docs/en/build-with-claude/thinking :
    ///
    /// - **Claude 4.6 and later** use adaptive thinking:
    ///   `thinking: {type: "adaptive"}` with `output_config.effort` set to the
    ///   same `low`/`medium`/`high` level. Claude 4.7 and later reject
    ///   `budget_tokens` with a 400, and 4.6 deprecates it.
    /// - **Claude Opus 4.5 and Haiku 4.5**, still served, reject adaptive
    ///   thinking and take `thinking: {type: "enabled", budget_tokens}`.
    ///   Effort maps to a budget (see `thinkingBudget`).
    /// - Claude IDs without a version (Fable, Mythos, later names) get the
    ///   current behaviour; other vendors' models behind an Anthropic-compatible
    ///   endpoint get the budget form, which those servers implement.
    ///
    /// Adaptive requests also set `display: "summarized"`: Claude 4.7 and
    /// later otherwise return thinking blocks with empty text. `off` sends no
    /// `thinking` field, which turns thinking off on Claude 4.8 and earlier;
    /// Claude 5 models always think and keep their default.
    struct Model {
        /// Thinking is requested with `{type: "adaptive"}` and effort, not a budget.
        var usesAdaptiveThinking: Bool
        /// The model thinks when the request has no `thinking` field (Claude 5 and later).
        var thinksByDefault: Bool
        /// `temperature` and `top_p` are accepted. Claude 4.7 and later reject them.
        var acceptsSampling: Bool
        /// `max_tokens` when the person sets no limit. Every Claude model still
        /// served allows 32K; other vendors' models get a safer 8K.
        var defaultMaxTokens: Int

        init(id: String) {
            let id = id.lowercased()
            guard id.contains("claude") else {
                self.init(usesAdaptiveThinking: false, thinksByDefault: false, acceptsSampling: true, defaultMaxTokens: 8_192)
                return
            }
            guard !id.contains("claude-3") else {
                self.init(usesAdaptiveThinking: false, thinksByDefault: false, acceptsSampling: true, defaultMaxTokens: 4_096)
                return
            }
            guard let match = id.firstMatch(of: #/(?:opus|sonnet|haiku)-(\d{1,2})(?:[-.](\d{1,2}))?(?!\d)/#),
                  let major = Int(match.output.1)
            else {
                self.init(usesAdaptiveThinking: true, thinksByDefault: true, acceptsSampling: false, defaultMaxTokens: 32_000)
                return
            }
            let version = (major, match.output.2.flatMap { Int($0) } ?? 0)
            self.init(
                usesAdaptiveThinking: version >= (4, 6),
                thinksByDefault: version >= (5, 0),
                acceptsSampling: version < (4, 7),
                defaultMaxTokens: 32_000
            )
        }

        init(usesAdaptiveThinking: Bool, thinksByDefault: Bool, acceptsSampling: Bool, defaultMaxTokens: Int) {
            self.usesAdaptiveThinking = usesAdaptiveThinking
            self.thinksByDefault = thinksByDefault
            self.acceptsSampling = acceptsSampling
            self.defaultMaxTokens = defaultMaxTokens
        }
    }

    /// The thinking budget for models that take one. The API's minimum is
    /// 1,024; `high` still leaves room for an answer under the 32K default.
    static func thinkingBudget(_ effort: ReasoningEffort) -> Int {
        switch effort {
        case .off: 0 // not sent: `off` omits thinking
        case .low: 2_048
        case .medium: 8_192
        case .high: 24_576
        }
    }

    // MARK: - Private

    private static func authorize(_ request: inout URLRequest, with endpoint: ProviderEndpoint) {
        if !endpoint.apiKey.isEmpty {
            request.setValue(endpoint.apiKey, forHTTPHeaderField: "x-api-key")
        }
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        endpoint.applyCustomHeaders(to: &request)
    }

    /// The conversation as alternating user and assistant messages. Turns of
    /// the same role are merged, and tool results travel as `tool_result`
    /// blocks in a user message, ahead of any text the person added.
    private static func wireMessages(_ messages: [ChatMessage]) -> [JSONValue] {
        var turns: [(role: String, blocks: [JSONValue])] = []
        for message in messages {
            let blocks = contentBlocks(message)
            guard !blocks.isEmpty else { continue }
            let role = message.role == .assistant ? "assistant" : "user"
            if turns.last?.role == role {
                turns[turns.count - 1].blocks += blocks
            } else {
                turns.append((role, blocks))
            }
        }
        return turns.map { turn in
            let isResult: (JSONValue) -> Bool = { $0["type"] == "tool_result" }
            let blocks = turn.blocks.filter(isResult) + turn.blocks.filter { !isResult($0) }
            return ["role": .string(turn.role), "content": .array(blocks)]
        }
    }

    private static func contentBlocks(_ message: ChatMessage) -> [JSONValue] {
        switch message.role {
        case .system:
            return []
        case .user:
            var blocks: [JSONValue] = message.attachments.compactMap { file in
                let source: JSONValue = [
                    "type": "base64",
                    "media_type": .string(file.mimeType),
                    "data": .string(file.data.base64EncodedString()),
                ]
                if file.isImage { return ["type": "image", "source": source] }
                if file.isPDF { return ["type": "document", "source": source] }
                return nil
            }
            if !message.content.isEmpty { blocks.append(["type": "text", "text": .string(message.content)]) }
            return blocks
        case .assistant:
            var blocks: [JSONValue] = []
            // Thinking goes back only with its signature, which the API needs
            // to accept it; the text may be empty when the model hid it.
            if let signature = message.reasoningSignature {
                blocks.append(["type": "thinking", "thinking": .string(message.reasoning), "signature": .string(signature)])
            }
            if !message.content.isEmpty { blocks.append(["type": "text", "text": .string(message.content)]) }
            for call in message.toolCalls {
                blocks.append([
                    "type": "tool_use",
                    "id": .string(call.id),
                    "name": .string(call.name),
                    "input": .object(call.argumentsObject),
                ])
            }
            return blocks
        case .tool:
            return [[
                "type": "tool_result",
                "tool_use_id": .string(message.toolCallID ?? ""),
                "content": .string(message.content),
            ]]
        }
    }

    /// Input counts the cached part too, as other providers report it;
    /// Anthropic reports uncached, cache-read and cache-write tokens separately.
    private static func tokenUsage(_ usage: JSONValue) -> TokenUsage {
        let cacheRead = usage["cache_read_input_tokens"]?.intValue ?? 0
        let cacheWrite = usage["cache_creation_input_tokens"]?.intValue ?? 0
        return TokenUsage(
            inputTokens: (usage["input_tokens"]?.intValue ?? 0) + cacheRead + cacheWrite,
            outputTokens: usage["output_tokens"]?.intValue ?? 0,
            cachedInputTokens: cacheRead
        )
    }

    /// `{"type": "error", "error": {"type": "...", "message": "..."}}`, sent as
    /// a stream event or as a 200 response body.
    private static func throwIfError(_ json: JSONValue) throws {
        guard json["type"] == "error" else { return }
        throw ProviderError.api(message: json["error"]?["message"]?.stringValue ?? "Unknown error")
    }
}
