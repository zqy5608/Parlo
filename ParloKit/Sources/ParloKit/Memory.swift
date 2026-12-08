import Foundation

/// A fact a model remembers about the person between chats.
public struct MemoryRecord: Sendable, Hashable, Identifiable {
    /// A short handle the model uses to refer to the memory.
    public var id: String
    public var content: String

    public init(id: String, content: String) {
        self.id = id
        self.content = content
    }
}

/// What a model decided to change in the saved memories.
public struct MemoryChanges: Sendable, Equatable {
    public var added: [String]
    public var updated: [String: String]
    public var deleted: Set<String>

    public init(added: [String] = [], updated: [String: String] = [:], deleted: Set<String> = []) {
        self.added = added
        self.updated = updated
        self.deleted = deleted
    }

    public var isEmpty: Bool { added.isEmpty && updated.isEmpty && deleted.isEmpty }

    /// Drops changes that would repeat what is already saved: additions equal
    /// to an existing memory or to each other, updates and deletions of
    /// memories that don't exist, and updates that change nothing.
    public func deduplicated(against memories: [MemoryRecord]) -> MemoryChanges {
        let ids = Set(memories.map(\.id))
        var deleted = self.deleted.intersection(ids)
        var updated: [String: String] = [:]
        for (id, content) in self.updated where ids.contains(id) && !deleted.contains(id) {
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty {
                deleted.insert(id)
            } else if memories.first(where: { $0.id == id }).map({ MemoryText.normalized($0.content) }) != MemoryText.normalized(text) {
                updated[id] = text
            }
        }
        var seen = Set(memories.filter { !deleted.contains($0.id) && updated[$0.id] == nil }.map { MemoryText.normalized($0.content) })
        seen.formUnion(updated.values.map(MemoryText.normalized))
        var added: [String] = []
        for content in self.added {
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = MemoryText.normalized(text)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            added.append(text)
        }
        return MemoryChanges(added: added, updated: updated, deleted: deleted)
    }
}

public enum MemoryText {
    /// The text with case, spacing and punctuation removed, to spot repeats.
    public static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }
}

/// Prompts that let a model learn and tidy memories.
public enum MemoryPrompts {
    /// The part of the system prompt that lists what the model remembers.
    public static func systemSection(_ memories: [MemoryRecord]) -> String {
        var text = """
            ## Memory
            You remember facts about the person across chats. Use them when they help, without mentioning them otherwise. \
            When the person shares something lasting about themselves (preferences, background, ongoing projects, people in their life) \
            or asks you to remember something, save it with save_memory. Correct outdated memories with update_memory and remove wrong ones with delete_memory. \
            Don't save passing details, secrets such as passwords, or things already saved.
            """
        if memories.isEmpty {
            text += "\n\nYou have no memories yet."
        } else {
            text += "\n\nWhat you remember:\n" + memories.map { "- [\($0.id)] \($0.content)" }.joined(separator: "\n")
        }
        return text
    }

    /// Asks a model which memories to add, update or delete after an exchange.
    public static func extractionRequest(model: String, memories: [MemoryRecord], exchange: [ChatMessage]) -> ChatRequest {
        let existing = memories.isEmpty ? "(none)" : memories.map { "[\($0.id)] \($0.content)" }.joined(separator: "\n")
        let transcript = exchange
            .filter { $0.role == .user || $0.role == .assistant }
            .map { "\($0.role == .user ? "Person" : "Assistant"): \($0.content.prefix(4_000))" }
            .joined(separator: "\n\n")
        let prompt = """
            You maintain a short list of lasting facts about a person, used to personalize future chats.

            Saved memories:
            \(existing)

            Latest exchange:
            \(transcript)

            Decide what to change. Save only lasting facts the person stated about themselves or asked to be remembered: \
            preferences, background, ongoing projects, people in their life. Skip passing details, the assistant's own suggestions, and secrets. \
            Prefer updating a saved memory over adding a near duplicate, and merge memories that say the same thing. \
            Write each memory as one short sentence in the person's language.

            Reply with JSON only, in this shape:
            {"add": ["new memory"], "update": [{"id": "m1", "content": "corrected memory"}], "delete": ["m2"]}
            Use empty lists when nothing changes.
            """
        return ChatRequest(model: model, messages: [ChatMessage(role: .user, content: prompt)])
    }

    /// Asks a model to merge duplicates and drop outdated memories.
    public static func consolidationRequest(model: String, memories: [MemoryRecord]) -> ChatRequest {
        let list = memories.map { "[\($0.id)] \($0.content)" }.joined(separator: "\n")
        let prompt = """
            Tidy up this list of facts about a person. Merge entries that say the same thing or belong together, \
            drop entries that a later entry contradicts, and keep everything else. Keep each entry one short sentence, \
            in the language it was written in.

            \(list)

            Reply with JSON only, in this shape:
            {"memories": ["first fact", "second fact"]}
            """
        return ChatRequest(model: model, messages: [ChatMessage(role: .user, content: prompt)])
    }

    /// Reads a model's answer to `extractionRequest`; nil when it isn't JSON.
    public static func parseChanges(_ text: String) -> MemoryChanges? {
        guard let object = jsonObject(in: text) else { return nil }
        let added = object["add"]?.arrayValue?.compactMap(\.stringValue) ?? []
        var updated: [String: String] = [:]
        for item in object["update"]?.arrayValue ?? [] {
            if let id = item["id"]?.stringValue, let content = item["content"]?.stringValue {
                updated[id] = content
            }
        }
        let deleted = Set(object["delete"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        return MemoryChanges(added: added, updated: updated, deleted: deleted)
    }

    /// Reads a model's answer to `consolidationRequest`; nil when it isn't JSON.
    public static func parseConsolidated(_ text: String) -> [String]? {
        guard let list = jsonObject(in: text)?["memories"]?.arrayValue else { return nil }
        var seen = Set<String>()
        return list.compactMap(\.stringValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(MemoryText.normalized($0)).inserted }
    }

    /// The first JSON object in a reply, skipping thinking, code fences and prose.
    static func jsonObject(in text: String) -> [String: JSONValue]? {
        var body = Substring(text)
        if let end = body.range(of: "</think>") { body = body[end.upperBound...] }
        guard let start = body.firstIndex(of: "{"), let end = body.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSONValue(parsing: String(body[start...end])))?.objectValue
    }
}
