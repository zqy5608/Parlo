import Foundation

/// Request building and response decoding for the OpenAI Chat Completions
/// API, which most providers and self-hosted servers also implement.
public enum OpenAIChatCompletions {
    /// What one `data:` payload of the stream carried.
    public enum Chunk: Sendable, Equatable {
        case events([StreamEvent])
        case done
    }

    public static func chatRequest(
        endpoint: ProviderEndpoint,
        model: String,
        messages: [ChatMessage]
    ) throws -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appending(path: "chat/completions"))
        request.httpMethod = "POST"
        // Reasoning models can think for minutes before the first token.
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        authorize(&request, with: endpoint)
        let body = RequestBody(
            model: model,
            messages: messages.map { RequestBody.Message(role: $0.role.rawValue, content: $0.content) },
            stream: true
        )
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }

    public static func modelsRequest(endpoint: ProviderEndpoint) -> URLRequest {
        var request = URLRequest(url: endpoint.baseURL.appending(path: "models"))
        request.timeoutInterval = 30
        authorize(&request, with: endpoint)
        return request
    }

    /// Decodes the `data` of one server-sent event.
    public static func decodeChunk(_ data: String) throws -> Chunk {
        let payload = data.trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        let chunk = try decoder.decode(ResponseBody.self, from: Data(payload.utf8))
        if let error = chunk.error { throw ProviderError.api(message: error.message) }

        var events: [StreamEvent] = []
        for choice in chunk.choices ?? [] {
            guard let delta = choice.delta else { continue }
            events += contentEvents(reasoning: delta.reasoningContent ?? delta.reasoning, text: delta.content)
        }
        if let usage = chunk.usage { events.append(.usage(usage.tokenUsage)) }
        return .events(events)
    }

    /// Decodes a non-streamed completion, for servers that ignore `stream`.
    public static func decodeCompletion(_ data: Data) throws -> [StreamEvent] {
        let body = try decoder.decode(ResponseBody.self, from: data)
        if let error = body.error { throw ProviderError.api(message: error.message) }

        var events: [StreamEvent] = []
        for choice in body.choices ?? [] {
            guard let message = choice.message else { continue }
            events += contentEvents(reasoning: message.reasoningContent ?? message.reasoning, text: message.content)
        }
        if let usage = body.usage { events.append(.usage(usage.tokenUsage)) }
        return events
    }

    /// Decodes a `GET /models` response into sorted model IDs.
    public static func decodeModels(_ data: Data) throws -> [String] {
        let list = try decoder.decode(ModelList.self, from: data)
        return list.data.map(\.id).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Builds an error from a failed response, using the server's own message
    /// when the body carries one.
    public static func error(status: Int, body: Data) -> ProviderError {
        ProviderError.http(status: status, message: errorMessage(in: body))
    }

    // MARK: - Private

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    private static func authorize(_ request: inout URLRequest, with endpoint: ProviderEndpoint) {
        let key = endpoint.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    private static func contentEvents(reasoning: String?, text: String?) -> [StreamEvent] {
        var events: [StreamEvent] = []
        if let reasoning, !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
        if let text, !text.isEmpty { events.append(.text(text)) }
        return events
    }

    private static func errorMessage(in body: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                return message
            }
            for key in ["error", "message", "detail"] {
                if let message = object[key] as? String { return message }
            }
        }
        let text = String(decoding: body.prefix(300), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

// MARK: - Wire types

private struct RequestBody: Encodable {
    struct Message: Encodable {
        var role: String
        var content: String
    }

    var model: String
    var messages: [Message]
    var stream: Bool
}

private struct ResponseBody: Decodable {
    struct Choice: Decodable {
        var delta: Content?
        var message: Content?
    }

    /// The `delta` of a stream chunk or the `message` of a full completion.
    /// Providers name the reasoning field `reasoning_content` or `reasoning`.
    struct Content: Decodable {
        var content: String?
        var reasoningContent: String?
        var reasoning: String?
    }

    struct Usage: Decodable {
        struct PromptDetails: Decodable {
            var cachedTokens: Int?
        }

        var promptTokens: Int?
        var completionTokens: Int?
        var promptTokensDetails: PromptDetails?

        var tokenUsage: TokenUsage {
            TokenUsage(
                inputTokens: promptTokens ?? 0,
                outputTokens: completionTokens ?? 0,
                cachedInputTokens: promptTokensDetails?.cachedTokens ?? 0
            )
        }
    }

    var choices: [Choice]?
    var usage: Usage?
    var error: ErrorBody?
}

/// `{"error": {"message": "..."}}` or `{"error": "..."}`.
private struct ErrorBody: Decodable {
    var message: String

    private enum CodingKeys: String, CodingKey {
        case message
    }

    init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            message = text
        } else {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            message = try container.decodeIfPresent(String.self, forKey: .message) ?? "Unknown error"
        }
    }
}

private struct ModelList: Decodable {
    struct Model: Decodable {
        var id: String
    }

    var data: [Model]
}
