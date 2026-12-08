import Foundation

/// Everything Parlo stores, as one JSON document: chats with their files,
/// assistants, providers, knowledge and settings. Secrets are included only
/// when the person asks for them.
public struct BackupArchive: Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var createdAt: Date
    public var appVersion: String
    public var providers: [Provider]
    public var assistants: [Assistant]
    public var quickPhrases: [QuickPhrase]
    public var mcpServers: [MCPServer]
    public var conversations: [Conversation]
    public var memories: [Memory]
    public var worldBooks: [WorldBook]
    public var instructions: [Instruction]
    public var skills: [Skill]
    /// App preferences by UserDefaults key.
    public var settings: [String: JSONValue]
    /// Keychain items by account: API keys, tokens and passwords. Nil when left out.
    public var secrets: [String: String]?

    public init(
        createdAt: Date = .now,
        appVersion: String,
        providers: [Provider] = [],
        assistants: [Assistant] = [],
        quickPhrases: [QuickPhrase] = [],
        mcpServers: [MCPServer] = [],
        conversations: [Conversation] = [],
        memories: [Memory] = [],
        worldBooks: [WorldBook] = [],
        instructions: [Instruction] = [],
        skills: [Skill] = [],
        settings: [String: JSONValue] = [:],
        secrets: [String: String]? = nil
    ) {
        self.version = Self.currentVersion
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.providers = providers
        self.assistants = assistants
        self.quickPhrases = quickPhrases
        self.mcpServers = mcpServers
        self.conversations = conversations
        self.memories = memories
        self.worldBooks = worldBooks
        self.instructions = instructions
        self.skills = skills
        self.settings = settings
        self.secrets = secrets
    }

    public struct Provider: Codable, Sendable, Hashable {
        public var id: UUID
        public var name: String
        public var kind: String
        public var baseURL: String
        public var modelIDs: [String]
        public var headersJSON: String
        public var extraBodyJSON: String
        public var createdAt: Date
        /// Missing from backups made before background mode existed.
        public var backgroundResponses: Bool?

        public init(
            id: UUID, name: String, kind: String, baseURL: String, modelIDs: [String], headersJSON: String, extraBodyJSON: String,
            createdAt: Date, backgroundResponses: Bool? = nil
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.baseURL = baseURL
            self.modelIDs = modelIDs
            self.headersJSON = headersJSON
            self.extraBodyJSON = extraBodyJSON
            self.createdAt = createdAt
            self.backgroundResponses = backgroundResponses
        }
    }

    public struct Assistant: Codable, Sendable, Hashable {
        public var id: UUID
        public var name: String
        public var emoji: String
        public var systemPrompt: String
        public var providerID: UUID?
        public var modelID: String?
        public var temperature: Double?
        public var topP: Double?
        public var maxOutputTokens: Int?
        public var contextMessageLimit: Int
        public var reasoningEffort: String
        public var toolGroups: String
        public var sortIndex: Int
        public var createdAt: Date

        public init(id: UUID, name: String, emoji: String, systemPrompt: String, providerID: UUID?, modelID: String?, temperature: Double?, topP: Double?, maxOutputTokens: Int?, contextMessageLimit: Int, reasoningEffort: String, toolGroups: String, sortIndex: Int, createdAt: Date) {
            self.id = id
            self.name = name
            self.emoji = emoji
            self.systemPrompt = systemPrompt
            self.providerID = providerID
            self.modelID = modelID
            self.temperature = temperature
            self.topP = topP
            self.maxOutputTokens = maxOutputTokens
            self.contextMessageLimit = contextMessageLimit
            self.reasoningEffort = reasoningEffort
            self.toolGroups = toolGroups
            self.sortIndex = sortIndex
            self.createdAt = createdAt
        }
    }

    public struct QuickPhrase: Codable, Sendable, Hashable {
        public var id: UUID
        public var title: String
        public var content: String
        public var assistantID: UUID?
        public var sortIndex: Int
        public var createdAt: Date

        public init(id: UUID, title: String, content: String, assistantID: UUID?, sortIndex: Int, createdAt: Date) {
            self.id = id
            self.title = title
            self.content = content
            self.assistantID = assistantID
            self.sortIndex = sortIndex
            self.createdAt = createdAt
        }
    }

    public struct MCPServer: Codable, Sendable, Hashable {
        public var id: UUID
        public var name: String
        public var url: String
        public var transport: String
        public var isEnabled: Bool
        public var asksBeforeRunning: Bool
        public var toolsJSON: String
        public var createdAt: Date

        public init(id: UUID, name: String, url: String, transport: String, isEnabled: Bool, asksBeforeRunning: Bool, toolsJSON: String, createdAt: Date) {
            self.id = id
            self.name = name
            self.url = url
            self.transport = transport
            self.isEnabled = isEnabled
            self.asksBeforeRunning = asksBeforeRunning
            self.toolsJSON = toolsJSON
            self.createdAt = createdAt
        }
    }

    public struct Conversation: Codable, Sendable, Hashable {
        public var id: UUID
        public var title: String
        public var createdAt: Date
        public var updatedAt: Date
        public var providerID: UUID?
        public var modelID: String?
        public var draft: String
        public var reasoningEffort: String
        public var isPinned: Bool
        public var assistantID: UUID?
        public var currentLeafID: UUID?
        public var summary: String
        public var summarizedThroughID: UUID?
        public var toolGroups: String?
        public var instructionIDs: String
        public var messages: [Message]
        public var draftAttachments: [Attachment]

        public init(id: UUID, title: String, createdAt: Date, updatedAt: Date, providerID: UUID?, modelID: String?, draft: String, reasoningEffort: String, isPinned: Bool, assistantID: UUID?, currentLeafID: UUID?, summary: String, summarizedThroughID: UUID?, toolGroups: String?, instructionIDs: String, messages: [Message], draftAttachments: [Attachment]) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.updatedAt = updatedAt
            self.providerID = providerID
            self.modelID = modelID
            self.draft = draft
            self.reasoningEffort = reasoningEffort
            self.isPinned = isPinned
            self.assistantID = assistantID
            self.currentLeafID = currentLeafID
            self.summary = summary
            self.summarizedThroughID = summarizedThroughID
            self.toolGroups = toolGroups
            self.instructionIDs = instructionIDs
            self.messages = messages
            self.draftAttachments = draftAttachments
        }
    }

    public struct Message: Codable, Sendable, Hashable {
        public var id: UUID
        public var role: String
        public var content: String
        public var reasoning: String
        public var modelID: String?
        public var providerID: UUID?
        public var errorMessage: String?
        public var inputTokens: Int
        public var outputTokens: Int
        public var cachedInputTokens: Int
        public var reasoningTokens: Int
        public var createdAt: Date
        public var parentID: UUID?
        public var toolCallsJSON: String
        public var reasoningSignature: String?
        public var translation: String?
        public var attachments: [Attachment]

        public init(id: UUID, role: String, content: String, reasoning: String, modelID: String?, providerID: UUID?, errorMessage: String?, inputTokens: Int, outputTokens: Int, cachedInputTokens: Int, reasoningTokens: Int, createdAt: Date, parentID: UUID?, toolCallsJSON: String, reasoningSignature: String?, translation: String?, attachments: [Attachment]) {
            self.id = id
            self.role = role
            self.content = content
            self.reasoning = reasoning
            self.modelID = modelID
            self.providerID = providerID
            self.errorMessage = errorMessage
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cachedInputTokens = cachedInputTokens
            self.reasoningTokens = reasoningTokens
            self.createdAt = createdAt
            self.parentID = parentID
            self.toolCallsJSON = toolCallsJSON
            self.reasoningSignature = reasoningSignature
            self.translation = translation
            self.attachments = attachments
        }
    }

    public struct Attachment: Codable, Sendable, Hashable {
        public var id: UUID
        public var filename: String
        public var mimeType: String
        public var data: Data
        public var extractedText: String?
        public var signature: String?
        public var sendsAsText: Bool
        public var createdAt: Date

        public init(id: UUID, filename: String, mimeType: String, data: Data, extractedText: String?, signature: String?, sendsAsText: Bool, createdAt: Date) {
            self.id = id
            self.filename = filename
            self.mimeType = mimeType
            self.data = data
            self.extractedText = extractedText
            self.signature = signature
            self.sendsAsText = sendsAsText
            self.createdAt = createdAt
        }
    }

    public struct Memory: Codable, Sendable, Hashable {
        public var id: UUID
        public var content: String
        public var createdAt: Date
        public var updatedAt: Date

        public init(id: UUID, content: String, createdAt: Date, updatedAt: Date) {
            self.id = id
            self.content = content
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }
    }

    public struct WorldBook: Codable, Sendable, Hashable {
        public var id: UUID
        public var name: String
        public var isEnabled: Bool
        public var assistantID: UUID?
        public var scanDepth: Int
        public var entries: [LoreEntry]
        public var sortIndex: Int
        public var createdAt: Date

        public init(id: UUID, name: String, isEnabled: Bool, assistantID: UUID?, scanDepth: Int, entries: [LoreEntry], sortIndex: Int, createdAt: Date) {
            self.id = id
            self.name = name
            self.isEnabled = isEnabled
            self.assistantID = assistantID
            self.scanDepth = scanDepth
            self.entries = entries
            self.sortIndex = sortIndex
            self.createdAt = createdAt
        }
    }

    public struct Instruction: Codable, Sendable, Hashable {
        public var id: UUID
        public var title: String
        public var content: String
        public var sortIndex: Int
        public var createdAt: Date

        public init(id: UUID, title: String, content: String, sortIndex: Int, createdAt: Date) {
            self.id = id
            self.title = title
            self.content = content
            self.sortIndex = sortIndex
            self.createdAt = createdAt
        }
    }

    /// A skill folder: its files by path relative to the folder.
    public struct Skill: Codable, Sendable, Hashable {
        public var folder: String
        public var isEnabled: Bool
        public var files: [String: Data]

        public init(folder: String, isEnabled: Bool, files: [String: Data]) {
            self.folder = folder
            self.isEnabled = isEnabled
            self.files = files
        }
    }
}

public enum BackupError: LocalizedError, Equatable {
    case newerVersion(Int)
    case notABackup

    public var errorDescription: String? {
        switch self {
        case .newerVersion:
            "This backup was made by a newer version of Parlo."
        case .notABackup:
            "This file isn’t a Parlo backup."
        }
    }
}

extension BackupArchive {
    /// The archive as JSON, with dates to the millisecond.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Self.dateFormat))
        }
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(from data: Data) throws -> BackupArchive {
        struct Header: Decodable { var version: Int; var appVersion: String }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = try? Date(text, strategy: dateFormat) { return date }
            if let date = try? Date(text, strategy: .iso8601) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unreadable date \(text)")
        }
        guard let header = try? decoder.decode(Header.self, from: data) else { throw BackupError.notABackup }
        guard header.version <= currentVersion else { throw BackupError.newerVersion(header.version) }
        return try decoder.decode(BackupArchive.self, from: data)
    }

    private static let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// A file name with the date and time, such as `Parlo-Backup-2026-03-01-0930.json`.
    public static func filename(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(format: "%04d-%02d-%02d-%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
        return "Parlo-Backup-\(stamp).json"
    }

    public static func isBackupFilename(_ name: String) -> Bool {
        name.hasPrefix("Parlo-Backup-") && name.hasSuffix(".json")
    }
}

extension JSONValue {
    /// A UserDefaults value as JSON: booleans, numbers, strings, dates as
    /// ISO 8601 text, and arrays and dictionaries of those. Nil for data and
    /// anything else JSON can't hold.
    public init?(propertyList value: Any) {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else {
                self = .number(number.doubleValue)
            }
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            var items: [JSONValue] = []
            for item in array {
                guard let value = JSONValue(propertyList: item) else { return nil }
                items.append(value)
            }
            self = .array(items)
        case let dictionary as [String: Any]:
            var object: [String: JSONValue] = [:]
            for (key, item) in dictionary {
                guard let value = JSONValue(propertyList: item) else { return nil }
                object[key] = value
            }
            self = .object(object)
        default:
            return nil
        }
    }

    /// The value to store in UserDefaults; nil for JSON null.
    public var propertyListValue: Any? {
        switch self {
        case .null: nil
        case let .bool(value): value
        case let .number(value): value.rounded() == value && abs(value) < 1e15 ? Int(value) as Any : value
        case let .string(value): value
        case let .array(items): items.compactMap(\.propertyListValue)
        case let .object(object): object.compactMapValues(\.propertyListValue)
        }
    }
}
