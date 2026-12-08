import Foundation
import SwiftData

@Model
final class Conversation {
    /// Stable identity that survives backup, export and sync.
    @Attribute(.unique) var id: UUID
    /// Empty until the first message names the chat.
    var title: String
    var createdAt: Date
    var updatedAt: Date
    /// The model this chat uses; nil means the app default.
    var providerID: UUID?
    var modelID: String?
    /// Unsent text in the input bar. Stored on the model so it survives
    /// layout changes, such as folding an iPhone Duo, and relaunches.
    var draft: String = ""

    @Relationship(deleteRule: .cascade, inverse: \Message.conversation)
    var messages: [Message] = []

    init(id: UUID = UUID(), title: String = "", createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    /// SwiftData relationships are unordered; read them by time.
    var orderedMessages: [Message] {
        messages.filter { !$0.isDeleted }.sorted { $0.createdAt < $1.createdAt }
    }
}

extension Conversation {
    nonisolated static let titleLimit = 40

    /// A provisional title taken from the first line of the first message,
    /// shown until the model-generated title arrives.
    nonisolated static func provisionalTitle(from text: String) -> String {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        guard firstLine.count > titleLimit else { return firstLine }
        return String(firstLine.prefix(titleLimit)) + "…"
    }
}
