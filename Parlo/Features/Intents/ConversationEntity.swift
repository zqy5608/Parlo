import AppIntents
import SwiftData

/// A chat, as Shortcuts, Siri and Spotlight see it.
struct ConversationEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chat"
    static let defaultQuery = ConversationQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Last Updated") var updatedAt: Date

    init(id: UUID, title: String, updatedAt: Date) {
        self.id = id
        self.title = title
        self.updatedAt = updatedAt
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: title.isEmpty ? "New Chat" : "\(title)")
    }
}

extension ConversationEntity {
    @MainActor
    init(_ conversation: Conversation) {
        self.init(id: conversation.id, title: conversation.title, updatedAt: conversation.updatedAt)
    }
}

nonisolated struct ConversationQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [ConversationEntity] {
        try await fetch(FetchDescriptor<Conversation>(predicate: #Predicate { identifiers.contains($0.id) }))
    }

    func suggestedEntities() async throws -> [ConversationEntity] {
        var descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { !$0.title.isEmpty },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 20
        return try await fetch(descriptor)
    }

    func entities(matching string: String) async throws -> [ConversationEntity] {
        var descriptor = FetchDescriptor<Conversation>(
            predicate: #Predicate { $0.title.localizedStandardContains(string) },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = 50
        return try await fetch(descriptor)
    }

    private func fetch(_ descriptor: FetchDescriptor<Conversation>) async throws -> [ConversationEntity] {
        try await MainActor.run {
            try ParloStore.container.mainContext.fetch(descriptor).map(ConversationEntity.init)
        }
    }
}

/// Opens a chat in Parlo.
struct OpenConversationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Chat"
    static let description = IntentDescription("Opens one of your Parlo chats.")
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "Chat") var target: ConversationEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        LinkRouter.shared.pending = .chat(target.id)
        return .result()
    }
}
