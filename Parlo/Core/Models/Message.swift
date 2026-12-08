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
    var createdAt: Date
    var conversation: Conversation?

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
