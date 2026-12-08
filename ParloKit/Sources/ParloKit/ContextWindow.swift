import Foundation

/// Decides which part of a long conversation is sent to the model.
public enum ContextWindow {
    /// The last `limit` messages (0 keeps all), starting at a user message:
    /// several providers reject a history that starts with an assistant turn
    /// or a tool result cut off from its call. System messages are kept.
    public static func trim(_ messages: [ChatMessage], limit: Int) -> [ChatMessage] {
        let system = messages.filter { $0.role == .system }
        var rest = messages.filter { $0.role != .system }
        guard limit > 0, rest.count > limit else { return messages }
        rest = Array(rest.suffix(limit))
        while let first = rest.first, first.role != .user {
            rest.removeFirst()
        }
        return system + rest
    }

    /// A rough token estimate (about four characters per token, CJK
    /// characters counted as one token each), good enough to decide when a
    /// chat is getting long.
    public static func estimatedTokens(_ messages: [ChatMessage]) -> Int {
        messages.reduce(0) { total, message in
            var cjk = 0
            var other = 0
            for scalar in message.content.unicodeScalars {
                if (0x2E80...0x9FFF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value) {
                    cjk += 1
                } else {
                    other += 1
                }
            }
            let calls = message.toolCalls.reduce(0) { $0 + $1.arguments.count / 4 }
            return total + cjk + other / 4 + calls + 4
        }
    }
}

/// Folds the older part of a conversation into a summary, so long chats keep
/// their gist without sending every message.
public enum ContextCompression {
    /// The request that asks a model to summarize `messages`, extending an
    /// earlier summary when there is one.
    public static func summaryRequest(model: String, messages: [ChatMessage], previousSummary: String) -> ChatRequest {
        var transcript = ""
        if !previousSummary.isEmpty {
            transcript += "Summary of what came before:\n\(previousSummary)\n\n"
        }
        for message in messages where message.role != .system {
            let speaker: String = switch message.role {
            case .user: "User"
            case .assistant: "Assistant"
            case .tool: "Tool result"
            case .system: "System"
            }
            var text = message.content
            if !message.toolCalls.isEmpty {
                text += message.toolCalls.map { " [called \($0.name)(\($0.arguments.prefix(200)))]" }.joined()
            }
            transcript += "\(speaker): \(text.prefix(4_000))\n\n"
        }
        let prompt = """
            Summarize the conversation below so it can replace the original messages as context for continuing it. \
            Keep facts, decisions, names, numbers, code identifiers, open questions and the user's stated preferences. \
            Write in the same language as the conversation, as compact notes, without an introduction.

            \(transcript)
            """
        return ChatRequest(model: model, messages: [ChatMessage(role: .user, content: prompt)])
    }

    /// The system message that stands in for the summarized messages.
    public static func summaryMessage(_ summary: String) -> ChatMessage {
        ChatMessage(role: .system, content: "Summary of the earlier part of this conversation:\n\(summary)")
    }
}
