/// Provider-independent events produced while a reply streams in.
///
/// Every provider adapter translates its wire format into these events, so the
/// app handles text, reasoning, tools and usage the same way for every vendor.
public enum StreamEvent: Sendable, Equatable {
    /// A piece of the visible answer.
    case text(String)
    /// A piece of the model's reasoning, shown separately from the answer.
    case reasoning(String)
    /// The signature over the reasoning so far (Anthropic), kept so the
    /// reasoning can be sent back during a tool-use turn.
    case reasoningSignature(String)
    /// A complete tool call. Adapters assemble streamed arguments first.
    case toolCall(ToolCall)
    /// An image the model produced, decoded, typed from its bytes and named
    /// like `image-1.png`. Kept with the reply as an attachment of the
    /// assistant message, which adapters send back where the API allows.
    case image(ChatAttachment)
    /// Token counts, usually sent once near the end of the stream.
    case usage(TokenUsage)
    /// How far a reply the server generates on its own has got, after the
    /// events before it. Keep the latest one to pick the reply up again with
    /// `ModelClient.resume(from:)` after the app closes.
    case checkpoint(ReplyCheckpoint)
}

/// A point in a reply that the server finishes even when nobody is
/// connected, such as an OpenAI Responses background response.
public struct ReplyCheckpoint: Sendable, Equatable, Codable {
    public var responseID: String
    /// The sequence number of the last event received.
    public var sequenceNumber: Int

    public init(responseID: String, sequenceNumber: Int) {
        self.responseID = responseID
        self.sequenceNumber = sequenceNumber
    }
}

public struct TokenUsage: Sendable, Equatable, Codable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int
    /// Part of `outputTokens` spent on reasoning, when the provider reports it.
    public var reasoningTokens: Int

    public init(inputTokens: Int, outputTokens: Int, cachedInputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.reasoningTokens = reasoningTokens
    }

    /// Combines usage reported in several events, keeping the largest count
    /// of each kind: providers send running totals, not increments.
    public func combined(with other: TokenUsage) -> TokenUsage {
        TokenUsage(
            inputTokens: max(inputTokens, other.inputTokens),
            outputTokens: max(outputTokens, other.outputTokens),
            cachedInputTokens: max(cachedInputTokens, other.cachedInputTokens),
            reasoningTokens: max(reasoningTokens, other.reasoningTokens)
        )
    }
}
