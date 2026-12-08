import Foundation
import ParloKit
import SwiftData

/// A lasting fact about the person, learned from chats or added by hand.
/// Models see memories in chats with Memory switched on.
@Model
final class MemoryEntry {
    @Attribute(.unique) var id: UUID
    var content: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), content: String, createdAt: Date = .now) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = createdAt
    }

    /// The short handle models use for this memory: the start of its ID.
    var handle: String { String(id.uuidString.prefix(8)).lowercased() }

    var record: MemoryRecord { MemoryRecord(id: handle, content: content) }

    static func all(in context: ModelContext) -> [MemoryEntry] {
        (try? context.fetch(FetchDescriptor<MemoryEntry>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
    }

    /// Applies changes a model asked for, skipping repeats.
    @discardableResult
    static func apply(_ changes: MemoryChanges, in context: ModelContext) -> Int {
        let entries = all(in: context)
        let changes = changes.deduplicated(against: entries.map(\.record))
        for entry in entries {
            if changes.deleted.contains(entry.handle) {
                context.delete(entry)
            } else if let content = changes.updated[entry.handle] {
                entry.content = content
                entry.updatedAt = .now
            }
        }
        for content in changes.added {
            context.insert(MemoryEntry(content: content))
        }
        return changes.added.count + changes.updated.count + changes.deleted.count
    }
}

/// A set of background entries added to the prompt when their keywords come
/// up, for settings, characters and reference material.
@Model
final class WorldBook {
    @Attribute(.unique) var id: UUID
    var name: String
    var isEnabled: Bool = true
    /// The assistant whose chats use the book; nil means every assistant.
    var assistantID: UUID?
    /// How many recent messages are searched for keywords.
    var scanDepth: Int = 4
    /// `LoreEntry.encodeList` of the entries.
    var entriesJSON: String = ""
    var sortIndex: Int = 0
    var createdAt: Date

    init(id: UUID = UUID(), name: String, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }

    var entries: [LoreEntry] {
        get { LoreEntry.decodeList(entriesJSON) }
        set { entriesJSON = LoreEntry.encodeList(newValue) }
    }
}

/// Reusable instructions a chat can switch on from the tools menu, such as
/// "answer as a tutor" or "reply in English".
@Model
final class PromptInstruction {
    @Attribute(.unique) var id: UUID
    var title: String
    var content: String
    var sortIndex: Int = 0
    var createdAt: Date

    init(id: UUID = UUID(), title: String, content: String, createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
    }
}

extension Conversation {
    /// The instructions switched on for this chat.
    var instructionIDs: Set<UUID> {
        get { Set(instructionIDsRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }
        set { instructionIDsRaw = newValue.map(\.uuidString).sorted().joined(separator: ",") }
    }
}
