import Foundation
import ParloKit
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
    /// `ReasoningEffort` raw value, or empty for the provider's default.
    var reasoningEffortRaw: String = ""
    var isPinned: Bool = false
    /// The assistant this chat belongs to; nil means the default assistant.
    var assistantID: UUID?
    /// The leaf of the branch on screen; nil shows the newest branch.
    var currentLeafID: UUID?
    /// A summary standing in for the messages up to `summarizedThroughID`.
    var summary: String = ""
    var summarizedThroughID: UUID?
    /// Tool groups switched on for this chat (`ToolGroup.encodeSet`); nil
    /// follows the assistant.
    var toolGroupsRaw: String?
    /// IDs of the `PromptInstruction`s switched on for this chat, comma-separated.
    var instructionIDsRaw: String = ""

    @Relationship(deleteRule: .cascade, inverse: \Message.conversation)
    var messages: [Message] = []

    /// Files waiting in the input bar to go with the next message.
    @Relationship(deleteRule: .cascade, inverse: \MessageAttachment.draftConversation)
    var draftAttachments: [MessageAttachment] = []

    init(id: UUID = UUID(), title: String = "", createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    var reasoningEffort: ReasoningEffort? {
        get { ReasoningEffort(rawValue: reasoningEffortRaw) }
        set { reasoningEffortRaw = newValue?.rawValue ?? "" }
    }

    /// SwiftData relationships are unordered; read them by time.
    var orderedMessages: [Message] {
        messages.filter { !$0.isDeleted }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The messages on screen: the path from the first message to the current leaf.
    var visibleMessages: [Message] {
        Self.visiblePath(of: messages.filter { !$0.isDeleted }, leaf: currentLeafID)
    }

    static func visiblePath(of messages: [Message], leaf: UUID?) -> [Message] {
        let byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return MessageTree(messages.map(\.treeNode)).path(to: leaf).compactMap { byID[$0] }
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
