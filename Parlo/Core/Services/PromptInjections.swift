import Foundation
import ParloKit
import SwiftData

/// Parts added to a reply's system prompt: switched-on instructions, world
/// book entries the chat brings up, memories, skills and the workspace.
enum PromptInjections {
    static func sections(
        conversation: Conversation,
        assistant: Assistant,
        path: [Message],
        groups: Set<ToolGroup>,
        context: ModelContext
    ) -> [String] {
        var sections: [String] = []

        let instructionIDs = conversation.instructionIDs
        if !instructionIDs.isEmpty {
            let instructions = (try? context.fetch(FetchDescriptor<PromptInstruction>(sortBy: [SortDescriptor(\.sortIndex), SortDescriptor(\.createdAt)]))) ?? []
            for instruction in instructions where instructionIDs.contains(instruction.id) {
                let text = instruction.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { sections.append(text) }
            }
        }

        if let background = LoreMatcher.systemSection(activeLoreEntries(for: assistant, path: path, context: context)) {
            sections.append(background)
        }

        if groups.contains(.memory) {
            sections.append(MemoryPrompts.systemSection(MemoryEntry.all(in: context).map(\.record)))
        }

        if groups.contains(.skills),
           let skills = SkillPrompts.systemSection(SkillStore.enabled().map { ($0.name, $0.document.description) }) {
            sections.append(skills)
        }

        if groups.contains(.workspace) {
            sections.append("""
                ## Workspace
                You can work with files in the person's workspace folder, which they also see in the Files app under Parlo › Workspace. \
                Use the file tools with paths relative to the workspace, and run_javascript to compute or test code. \
                Look at what is there before changing files, and tell the person which files you created or changed.
                """)
        }
        return sections
    }

    /// Entries of the assistant's enabled world books that the recent
    /// messages bring up, each book searching as far back as it is set to.
    static func activeLoreEntries(for assistant: Assistant, path: [Message], context: ModelContext) -> [LoreEntry] {
        let books = ((try? context.fetch(FetchDescriptor<WorldBook>(sortBy: [SortDescriptor(\.sortIndex), SortDescriptor(\.createdAt)]))) ?? [])
            .filter { $0.isEnabled && ($0.assistantID == nil || $0.assistantID == assistant.id) }
        guard !books.isEmpty else { return [] }
        let texts = path.filter { $0.role != .system }.map(\.content)
        return books.flatMap { book in
            LoreMatcher.activeEntries(book.entries, recentMessages: Array(texts.suffix(max(1, book.scanDepth))))
        }
    }
}

enum MemorySettings {
    /// Whether chats with Memory switched on learn memories after each reply.
    static let autoExtractKey = "memory.autoExtract"

    static var autoExtract: Bool {
        UserDefaults.standard.object(forKey: autoExtractKey) as? Bool ?? true
    }
}

extension DefaultModel {
    /// The model new chats start with, for work outside a chat.
    static func choice(in context: ModelContext) -> ModelChoice? {
        let defaults = UserDefaults.standard
        guard let selection = selection(providerID: defaults.string(forKey: providerIDKey) ?? "", modelID: defaults.string(forKey: modelIDKey) ?? "") else { return nil }
        let id = selection.providerID
        guard let provider = try? context.fetch(FetchDescriptor<Provider>(predicate: #Predicate { $0.id == id })).first else { return nil }
        return ModelChoice(provider: provider, model: selection.modelID)
    }
}
