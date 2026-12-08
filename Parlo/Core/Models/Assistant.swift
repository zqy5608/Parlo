import Foundation
import ParloKit
import SwiftData

/// A persona with its own system prompt, model and sampling settings. Every
/// conversation belongs to one; deleting an assistant moves its chats to the
/// default one.
@Model
final class Assistant {
    @Attribute(.unique) var id: UUID
    var name: String
    /// An emoji shown as the assistant's avatar.
    var emoji: String
    var systemPrompt: String
    /// The model new chats with this assistant start with; nil uses the app default.
    var providerID: UUID?
    var modelID: String?
    /// Sampling settings; nil leaves the provider's default.
    var temperature: Double?
    var topP: Double?
    var maxOutputTokens: Int?
    /// How many recent messages are sent; 0 sends the whole chat.
    var contextMessageLimit: Int = 0
    /// `ReasoningEffort` raw value for new chats, or empty for the provider default.
    var reasoningEffortRaw: String = ""
    /// Tool groups new chats start with (`ToolGroup.encodeSet`).
    var toolGroupsRaw: String = ""
    var sortIndex: Int = 0
    var createdAt: Date

    init(id: UUID = UUID(), name: String, emoji: String = "💬", systemPrompt: String = "", createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.systemPrompt = systemPrompt
        self.createdAt = createdAt
    }

    var reasoningEffort: ReasoningEffort? {
        get { ReasoningEffort(rawValue: reasoningEffortRaw) }
        set { reasoningEffortRaw = newValue?.rawValue ?? "" }
    }

    var defaultModel: ModelSelection? {
        guard let providerID, let modelID else { return nil }
        return ModelSelection(providerID: providerID, modelID: modelID)
    }
}

extension Assistant {
    /// The ID of the assistant that always exists and cannot be deleted.
    static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-00000000A551")!

    var isDefault: Bool { id == Self.defaultID }

    /// The default assistant, created on first use.
    static func defaultAssistant(in context: ModelContext) -> Assistant {
        let id = defaultID
        if let existing = try? context.fetch(FetchDescriptor<Assistant>(predicate: #Predicate { $0.id == id })).first {
            return existing
        }
        let assistant = Assistant(id: id, name: String(localized: "Default Assistant"), emoji: "✨")
        assistant.sortIndex = -1
        context.insert(assistant)
        return assistant
    }

    /// The system prompt with template variables filled in.
    func resolvedSystemPrompt(modelID: String, now: Date = .now, locale: Locale = .current) -> String {
        PromptVariables.fill(systemPrompt, modelID: modelID, now: now, locale: locale)
    }
}

/// Placeholders people can use in system prompts.
enum PromptVariables {
    static let all: [(token: String, description: LocalizedStringResource)] = [
        ("{{date}}", "Today's date"),
        ("{{time}}", "The current time"),
        ("{{weekday}}", "The day of the week"),
        ("{{model}}", "The model's ID"),
        ("{{language}}", "Your device language"),
    ]

    nonisolated static func fill(_ text: String, modelID: String, now: Date, locale: Locale) -> String {
        guard text.contains("{{") else { return text }
        var result = text
        let values: [String: String] = [
            "{{date}}": now.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale)),
            "{{time}}": now.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)),
            "{{weekday}}": now.formatted(Date.FormatStyle().weekday(.wide).locale(locale)),
            "{{model}}": modelID,
            "{{language}}": locale.localizedString(forIdentifier: locale.identifier) ?? locale.identifier,
        ]
        for (token, value) in values {
            result = result.replacingOccurrences(of: token, with: value)
        }
        return result
    }
}

/// A saved snippet inserted into the input bar.
@Model
final class QuickPhrase {
    @Attribute(.unique) var id: UUID
    var title: String
    var content: String
    /// The assistant it belongs to; nil shows it for every assistant.
    var assistantID: UUID?
    var sortIndex: Int = 0
    var createdAt: Date

    init(id: UUID = UUID(), title: String, content: String, assistantID: UUID? = nil, createdAt: Date = .now) {
        self.id = id
        self.title = title
        self.content = content
        self.assistantID = assistantID
        self.createdAt = createdAt
    }
}
