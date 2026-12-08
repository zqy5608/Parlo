/// Provider-independent events produced while a reply streams in.
///
/// Every provider adapter translates its wire format into these events, so the
/// app handles text, reasoning and usage the same way for every vendor.
public enum StreamEvent: Sendable, Equatable {
    /// A piece of the visible answer.
    case text(String)
    /// A piece of the model's reasoning, shown separately from the answer.
    case reasoning(String)
    /// Token counts, usually sent once near the end of the stream.
    case usage(TokenUsage)
}

public struct TokenUsage: Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cachedInputTokens: Int

    public init(inputTokens: Int, outputTokens: Int, cachedInputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
    }
}
