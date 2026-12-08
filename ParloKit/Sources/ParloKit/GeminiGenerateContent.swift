import Foundation

/// The Google Gemini API (`generateContent`), at
/// `https://generativelanguage.googleapis.com/v1beta`.
public enum GeminiGenerateContent: WireProtocol {
    /// A signature Gemini accepts in place of a real one, for function calls
    /// it did not produce itself, such as calls made by another provider
    /// earlier in the conversation. Gemini 3 and later reject a function call
    /// without a signature. Documented under thought signatures:
    /// https://aistudio.google.com/docs/thought-signatures?generate-content=true
    static let skipSignatureValidation = "skip_thought_signature_validator"

    public static func chatRequest(_ request: ChatRequest, endpoint: ProviderEndpoint) throws -> URLRequest {
        var body: [String: JSONValue] = ["contents": .array(contents(request.conversation))]
        let system = request.systemPrompt
        if !system.isEmpty { body["systemInstruction"] = ["parts": [["text": .string(system)]]] }

        let parameters = request.parameters
        let makesImages = ChatAttachment.isImageOutputModel(request.model)
        var config: [String: JSONValue] = [:]
        if let value = parameters.temperature { config["temperature"] = .number(value) }
        if let value = parameters.topP { config["topP"] = .number(value) }
        // Image models do not support an output limit; Google warns that one
        // can make requests fail or end early.
        if let value = parameters.maxOutputTokens, !makesImages { config["maxOutputTokens"] = .number(Double(value)) }
        if makesImages { config["responseModalities"] = ["TEXT", "IMAGE"] }
        if let thinking = thinkingConfig(model: request.model, effort: parameters.reasoningEffort) {
            config["thinkingConfig"] = thinking
        }
        if !config.isEmpty { body["generationConfig"] = .object(config) }

        if !request.tools.isEmpty {
            body["tools"] = [[
                "functionDeclarations": .array(request.tools.map { tool in
                    // `parametersJsonSchema` takes JSON Schema as is; `parameters`
                    // takes only an OpenAPI subset and rejects keys such as
                    // `additionalProperties` or `$schema`.
                    [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parametersJsonSchema": tool.parameters,
                    ]
                }),
            ]]
        }

        var urlRequest = try endpoint.jsonRequest(
            path: "\(modelPath(request.model)):streamGenerateContent",
            body: .object(body),
            query: [URLQueryItem(name: "alt", value: "sse")]
        )
        authorize(&urlRequest, with: endpoint)
        return urlRequest
    }

    public static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest {
        var request = endpoint.getRequest(path: "models", query: [URLQueryItem(name: "pageSize", value: "1000")])
        authorize(&request, with: endpoint)
        return request
    }

    /// Decodes a `GET /models` response into the IDs of models that can chat,
    /// without the `models/` prefix.
    public static func decodeModels(_ data: Data) throws -> [String] {
        let json = try JSONValue.payload(data)
        guard let models = json["models"]?.arrayValue else { throw ProviderError.invalidResponse }
        return models.compactMap { model in
            let methods = model["supportedGenerationMethods"]?.arrayValue ?? []
            guard methods.contains("generateContent"), let name = model["name"]?.stringValue else { return nil }
            return name.hasPrefix("models/") ? String(name.dropFirst("models/".count)) : name
        }
    }

    public static func makeDecoder() -> StreamDecoder { StreamDecoder() }

    /// Decodes a non-streamed response: one `GenerateContentResponse`, or the
    /// array of them `streamGenerateContent` returns without `alt=sse`.
    public static func decodeResponse(_ data: Data) throws -> [StreamEvent] {
        let json = try JSONValue.payload(data)
        var decoder = StreamDecoder()
        var events: [StreamEvent] = []
        for chunk in json.arrayValue ?? [json] {
            events += try decoder.events(in: chunk)
        }
        return events + decoder.finish()
    }

    /// Reads the stream chunk by chunk. Each chunk is a complete
    /// `GenerateContentResponse` holding new parts, and function calls arrive
    /// whole. Usage is repeated as a running total, so the decoder keeps the
    /// latest and emits it when the stream ends.
    public struct StreamDecoder: StreamDecoding {
        /// Calls seen so far, for IDs of calls that come without one.
        private var callCount = 0
        /// Images seen so far, for their file names.
        private var imageCount = 0
        private var usage: TokenUsage?

        public mutating func decode(_ event: ServerSentEvent) throws -> StreamStep {
            StreamStep(events: try events(in: JSONValue.payload(event.data)))
        }

        public mutating func finish() -> [StreamEvent] {
            defer { usage = nil }
            return usage.map { [.usage($0)] } ?? []
        }

        mutating func events(in chunk: JSONValue) throws -> [StreamEvent] {
            if let error = chunk["error"], error != .null {
                throw ProviderError.api(message: error["message"]?.stringValue ?? error.stringValue ?? "Unknown error")
            }
            if let reason = chunk["promptFeedback"]?["blockReason"]?.stringValue {
                throw ProviderError.api(message: "Gemini blocked the prompt (\(reason)).")
            }

            var events: [StreamEvent] = []
            // Only the first candidate: Parlo never asks for more than one.
            for part in chunk["candidates"]?.arrayValue?.first?["content"]?["parts"]?.arrayValue ?? [] {
                if let call = part["functionCall"] {
                    let id = call["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } ?? "call_\(callCount)"
                    callCount += 1
                    events.append(.toolCall(ToolCall(
                        id: id,
                        name: call["name"]?.stringValue ?? "",
                        arguments: call["args"]?.jsonString ?? "{}",
                        signature: part["thoughtSignature"]?.stringValue
                    )))
                } else if let text = part["text"]?.stringValue, !text.isEmpty {
                    events.append(part["thought"]?.boolValue == true ? .reasoning(text) : .text(text))
                } else if let image = Self.image(in: part, number: imageCount + 1) {
                    imageCount += 1
                    events.append(.image(image))
                }
            }
            if let metadata = chunk["usageMetadata"] {
                let latest = tokenUsage(metadata)
                usage = usage?.combined(with: latest) ?? latest
            }
            return events
        }

        /// An `inlineData` image part as an attachment, with its signature.
        /// Draft images the model makes while thinking are marked `thought`
        /// and skipped: only the final images belong to the answer.
        private static func image(in part: JSONValue, number: Int) -> ChatAttachment? {
            guard part["thought"]?.boolValue != true,
                  let inline = part["inlineData"] ?? part["inline_data"],
                  let mimeType = (inline["mimeType"] ?? inline["mime_type"])?.stringValue, mimeType.hasPrefix("image/"),
                  let base64 = inline["data"]?.stringValue,
                  let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !data.isEmpty
            else { return nil }
            return .generatedImage(data, mimeType: mimeType, number: number, signature: part["thoughtSignature"]?.stringValue)
        }
    }

    // MARK: - Thinking

    /// The `thinkingConfig` for a model and effort, or nil for models that
    /// cannot think.
    ///
    /// Gemini changed the control between generations, and sending the wrong
    /// one is an error, so the adapter reads the version from the model ID
    /// (per https://aistudio.google.com/docs/thinking?generate-content=true):
    ///
    /// - **Gemini 3 and later** take `thinkingLevel`. Effort maps to the
    ///   same level, except that Gemini 3 Pro has no `medium` and gets `high`.
    ///   None of them can turn thinking off: `off` asks for `minimal` on the
    ///   Gemini 3 Flash models that offer it (3.0 to 3.6), else `low`.
    /// - **Gemini 2.5** takes `thinkingBudget`: 1,024, 8,192 and 24,576 tokens,
    ///   which fit every 2.5 model's range. `off` sends 0, which turns thinking
    ///   off on Flash and Flash-Lite; Pro cannot turn it off and gets its
    ///   minimum of 128.
    /// - Gemini 2.0 and earlier, and other models served by the API such as
    ///   Gemma, get no thinking configuration.
    /// - Image models (`image` or `nano-banana` in the ID) keep their default level, because
    ///   the levels they accept differ by model (per
    ///   https://aistudio.google.com/docs/image-generation?generate-content=true).
    ///   Gemini 3 image models always think and get `includeThoughts`; Gemini
    ///   2.5 Flash Image does not think and gets nothing.
    ///
    /// Thought summaries are requested with `includeThoughts` unless effort is
    /// `off`. With no effort the model keeps its default level.
    static func thinkingConfig(model: String, effort: ReasoningEffort?) -> JSONValue? {
        let id = model.lowercased()
        guard id.contains("gemini") else { return nil }
        // Nil for aliases such as `gemini-flash-latest`, which point at current models.
        let version = id.firstMatch(of: #/gemini-(\d+)(?:\.(\d+))?/#).map { match in
            (Int(match.output.1) ?? 0, match.output.2.flatMap { Int($0) } ?? 0)
        }
        if let version, version < (2, 5) { return nil }
        if ChatAttachment.isImageOutputModel(id) {
            guard version.map({ $0 >= (3, 0) }) ?? true, effort != .off else { return nil }
            return ["includeThoughts": true]
        }

        var config: [String: JSONValue] = [:]
        if effort != .off { config["includeThoughts"] = true }
        guard let effort else { return .object(config) }

        if let version, version < (3, 0) {
            let budget = switch effort {
            case .off: id.contains("pro") ? 128 : 0
            case .low: 1_024
            case .medium: 8_192
            case .high: 24_576
            }
            config["thinkingBudget"] = .number(Double(budget))
        } else {
            let level = switch effort {
            case .off: version.map { $0.0 == 3 && $0 < (3, 8) && id.contains("flash") } == true ? "minimal" : "low"
            case .low: "low"
            case .medium: version.map { $0 == (3, 0) && id.contains("pro") } == true ? "high" : "medium"
            case .high: "high"
            }
            config["thinkingLevel"] = .string(level)
        }
        return .object(config)
    }

    // MARK: - Private

    private static func authorize(_ request: inout URLRequest, with endpoint: ProviderEndpoint) {
        if !endpoint.apiKey.isEmpty {
            request.setValue(endpoint.apiKey, forHTTPHeaderField: "x-goog-api-key")
        }
        endpoint.applyCustomHeaders(to: &request)
    }

    /// `models/<id>` for a plain ID; a resource name such as
    /// `models/gemini-2.5-pro` or `tunedModels/abc` is used as given.
    private static func modelPath(_ model: String) -> String {
        model.contains("/") ? model : "models/\(model)"
    }

    /// The conversation as `user` and `model` contents, consecutive turns of
    /// the same role merged. Tool results are `functionResponse` parts of a
    /// user turn.
    private static func contents(_ messages: [ChatMessage]) -> [JSONValue] {
        var turns: [(role: String, parts: [JSONValue])] = []
        // Older tool results may lack the tool's name, which Gemini requires.
        var toolNames: [String: String] = [:]
        for message in messages {
            for call in message.toolCalls { toolNames[call.id] = call.name }
            let messageParts = parts(message, toolNames: toolNames)
            guard !messageParts.isEmpty else { continue }
            let role = message.role == .assistant ? "model" : "user"
            if turns.last?.role == role {
                turns[turns.count - 1].parts += messageParts
            } else {
                turns.append((role, messageParts))
            }
        }
        return turns.map { ["role": .string($0.role), "parts": .array($0.parts)] }
    }

    private static func parts(_ message: ChatMessage, toolNames: [String: String]) -> [JSONValue] {
        switch message.role {
        case .system:
            return []
        case .user:
            var parts: [JSONValue] = message.attachments.filter { $0.isImage || $0.isPDF }.map { file in
                ["inlineData": ["mimeType": .string(file.mimeType), "data": .string(file.data.base64EncodedString())]]
            }
            if !message.content.isEmpty { parts.append(["text": .string(message.content)]) }
            return parts
        case .assistant:
            var parts: [JSONValue] = []
            if !message.content.isEmpty { parts.append(["text": .string(message.content)]) }
            // Images the model made go back so it can edit them, each with
            // the signature it came with.
            for image in message.attachments where image.isImage {
                var part: [String: JSONValue] = [
                    "inlineData": ["mimeType": .string(image.mimeType), "data": .string(image.data.base64EncodedString())],
                ]
                if let signature = image.signature { part["thoughtSignature"] = .string(signature) }
                parts.append(.object(part))
            }
            // Gemini signs only the first of parallel calls. When no call of the
            // turn carries a signature, the calls came from elsewhere.
            let signed = message.toolCalls.contains { $0.signature != nil }
            for (index, call) in message.toolCalls.enumerated() {
                var functionCall: [String: JSONValue] = ["name": .string(call.name), "args": .object(call.argumentsObject)]
                if !call.id.isEmpty { functionCall["id"] = .string(call.id) }
                var part: [String: JSONValue] = ["functionCall": .object(functionCall)]
                if let signature = call.signature ?? (!signed && index == 0 ? skipSignatureValidation : nil) {
                    part["thoughtSignature"] = .string(signature)
                }
                parts.append(.object(part))
            }
            return parts
        case .tool:
            var response: [String: JSONValue] = [
                "name": .string(message.toolName ?? message.toolCallID.flatMap { toolNames[$0] } ?? ""),
                "response": .object(functionResult(message.content)),
            ]
            if let id = message.toolCallID, !id.isEmpty { response["id"] = .string(id) }
            return [["functionResponse": .object(response)]]
        }
    }

    /// Gemini wants a tool result as a JSON object: the result itself when it
    /// is one, else the text under `result`.
    private static func functionResult(_ text: String) -> [String: JSONValue] {
        if let object = (try? JSONValue(parsing: text))?.objectValue { return object }
        return ["result": .string(text)]
    }

    /// Thought tokens are billed as output and reported separately; the prompt
    /// count already includes cached tokens.
    private static func tokenUsage(_ metadata: JSONValue) -> TokenUsage {
        let thoughts = metadata["thoughtsTokenCount"]?.intValue ?? 0
        return TokenUsage(
            inputTokens: (metadata["promptTokenCount"]?.intValue ?? 0) + (metadata["toolUsePromptTokenCount"]?.intValue ?? 0),
            outputTokens: (metadata["candidatesTokenCount"]?.intValue ?? 0) + thoughts,
            cachedInputTokens: metadata["cachedContentTokenCount"]?.intValue ?? 0,
            reasoningTokens: thoughts
        )
    }
}
