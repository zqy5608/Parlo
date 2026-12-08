import Foundation

/// One message as sent to a model, independent of how the app stores it.
public struct ChatMessage: Sendable, Equatable {
    public enum Role: String, Sendable, Equatable {
        case system
        case user
        case assistant
        /// The result of a tool call, answering `toolCallID`.
        case tool
    }

    public var role: Role
    public var content: String
    /// Images and documents sent with a user message, or images an assistant
    /// produced. Adapters send assistant images back only where the API takes
    /// them (Gemini) and skip them elsewhere.
    public var attachments: [ChatAttachment]
    /// Reasoning of an earlier assistant turn. Only sent back where a provider
    /// requires it, together with `reasoningSignature`.
    public var reasoning: String
    /// Anthropic's signature over `reasoning`, needed to send thinking back
    /// in the middle of a tool-use turn.
    public var reasoningSignature: String?
    /// Tools an assistant message asked to run.
    public var toolCalls: [ToolCall]
    /// For `.tool` messages: the call this result answers.
    public var toolCallID: String?
    /// For `.tool` messages: the name of the tool that ran (Gemini needs it).
    public var toolName: String?

    public init(
        role: Role,
        content: String,
        attachments: [ChatAttachment] = [],
        reasoning: String = "",
        reasoningSignature: String? = nil,
        toolCalls: [ToolCall] = [],
        toolCallID: String? = nil,
        toolName: String? = nil
    ) {
        self.role = role
        self.content = content
        self.attachments = attachments
        self.reasoning = reasoning
        self.reasoningSignature = reasoningSignature
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
    }

    public static func toolResult(for call: ToolCall, content: String) -> ChatMessage {
        ChatMessage(role: .tool, content: content, toolCallID: call.id, toolName: call.name)
    }
}

/// A file sent to the model inline. Adapters send images and PDFs natively
/// and skip other types; the app turns text files into message text.
public struct ChatAttachment: Sendable, Equatable {
    public var mimeType: String
    public var filename: String
    public var data: Data
    /// Gemini's thought signature on an image the model produced, which must
    /// be sent back with the image in later turns. Nil for everything else.
    public var signature: String?

    public init(mimeType: String, filename: String, data: Data, signature: String? = nil) {
        self.mimeType = mimeType
        self.filename = filename
        self.data = data
        self.signature = signature
    }

    public var isImage: Bool { mimeType.hasPrefix("image/") }
    public var isPDF: Bool { mimeType == "application/pdf" }

    public var dataURL: String {
        "data:\(mimeType);base64,\(data.base64EncodedString())"
    }
}

/// A tool the model asked to run.
public struct ToolCall: Sendable, Equatable, Hashable, Codable {
    /// The provider's call ID, echoed back with the result.
    public var id: String
    public var name: String
    /// The arguments as JSON text, exactly as the model produced them.
    public var arguments: String
    /// Gemini's thought signature, which must be sent back with the call.
    public var signature: String?

    public init(id: String, name: String, arguments: String, signature: String? = nil) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.signature = signature
    }

    /// The arguments parsed as a JSON object; empty when they are not one.
    public var argumentsObject: [String: JSONValue] {
        let text = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let value = try? JSONValue(parsing: text) else { return [:] }
        return value.objectValue ?? [:]
    }
}

/// A tool offered to the model.
public struct ToolDefinition: Sendable, Equatable {
    public var name: String
    public var description: String
    /// JSON Schema of the arguments, an object schema.
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

/// How hard a reasoning model should think. `nil` in a request leaves the
/// provider's default.
public enum ReasoningEffort: String, Sendable, Codable, CaseIterable {
    case off
    case low
    case medium
    case high
}

public struct GenerationParameters: Sendable, Equatable {
    public var temperature: Double?
    public var topP: Double?
    public var maxOutputTokens: Int?
    public var reasoningEffort: ReasoningEffort?

    public init(
        temperature: Double? = nil,
        topP: Double? = nil,
        maxOutputTokens: Int? = nil,
        reasoningEffort: ReasoningEffort? = nil
    ) {
        self.temperature = temperature
        self.topP = topP
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEffort = reasoningEffort
    }
}

/// Everything one generation needs, independent of the wire protocol.
public struct ChatRequest: Sendable, Equatable {
    public var model: String
    /// The conversation, oldest first. System messages may appear anywhere;
    /// adapters whose API takes a separate system prompt collect them.
    public var messages: [ChatMessage]
    public var parameters: GenerationParameters
    public var tools: [ToolDefinition]
    /// Asks the server to finish the reply on its own, even when the
    /// connection drops, where the API can (OpenAI Responses background
    /// mode). The stream then reports `.checkpoint` events.
    public var runsInBackground: Bool

    public init(
        model: String,
        messages: [ChatMessage],
        parameters: GenerationParameters = GenerationParameters(),
        tools: [ToolDefinition] = [],
        runsInBackground: Bool = false
    ) {
        self.model = model
        self.messages = messages
        self.parameters = parameters
        self.tools = tools
        self.runsInBackground = runsInBackground
    }

    /// The text of all system messages, joined by blank lines.
    public var systemPrompt: String {
        messages.filter { $0.role == .system }.map(\.content).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The messages without system messages.
    public var conversation: [ChatMessage] {
        messages.filter { $0.role != .system }
    }
}
