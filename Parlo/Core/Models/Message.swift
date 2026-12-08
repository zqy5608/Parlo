import Foundation
import ParloKit
import SwiftData

nonisolated enum MessageRole: String, Codable, Sendable {
    case system
    case user
    case assistant

    var chatRole: ChatMessage.Role {
        switch self {
        case .system: .system
        case .user: .user
        case .assistant: .assistant
        }
    }
}

@Model
final class Message {
    @Attribute(.unique) var id: UUID
    var role: MessageRole
    var content: String
    /// The model's reasoning, shown apart from the answer.
    var reasoning: String = ""
    /// The model that wrote an assistant message.
    var modelID: String?
    /// Set when generating this reply failed.
    var errorMessage: String?
    /// The provider that wrote an assistant message, for usage statistics.
    var providerID: UUID?
    /// Token counts the provider reported for this reply.
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cachedInputTokens: Int = 0
    var reasoningTokens: Int = 0
    var createdAt: Date
    var conversation: Conversation?
    /// The message this one follows. Siblings under the same parent are
    /// versions of the same turn; see `MessageTree`.
    var parentID: UUID?
    /// Tools this reply asked to run and what became of them: JSON of
    /// `[ToolCallRecord]`. The reply continues in a child message.
    var toolCallsJSON: String = ""
    /// Anthropic's signature over `reasoning`, sent back during tool use.
    var reasoningSignature: String?
    /// The reply translated by the Translate action, shown under it.
    var translation: String?

    @Relationship(deleteRule: .cascade, inverse: \MessageAttachment.message)
    var attachments: [MessageAttachment] = []
    /// While a reply the server finishes on its own streams, how far it has
    /// got (`ReplyCheckpoint`), so it can be picked up after the app closes.
    var resumeResponseID: String?
    var resumeSequenceNumber = 0

    init(
        id: UUID = UUID(),
        role: MessageRole,
        content: String,
        modelID: String? = nil,
        createdAt: Date = .now,
        conversation: Conversation? = nil
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.modelID = modelID
        self.createdAt = createdAt
        self.conversation = conversation
    }
}

extension Message {
    var checkpoint: ReplyCheckpoint? {
        get { resumeResponseID.map { ReplyCheckpoint(responseID: $0, sequenceNumber: resumeSequenceNumber) } }
        set {
            resumeResponseID = newValue?.responseID
            resumeSequenceNumber = newValue?.sequenceNumber ?? 0
        }
    }

    var toolCalls: [ToolCallRecord] {
        get { ToolCallRecord.decodeList(toolCallsJSON) }
        set { toolCallsJSON = ToolCallRecord.encodeList(newValue) }
    }

    var treeNode: MessageTree<UUID>.Node {
        MessageTree.Node(id: id, parentID: parentID, createdAt: createdAt)
    }
}
