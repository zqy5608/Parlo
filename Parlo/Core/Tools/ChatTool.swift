import Foundation
import ParloKit

/// A tool the model can call during a reply.
protocol ChatTool {
    var definition: ToolDefinition { get }
    /// Whether running it needs the person's approval unless they chose
    /// "Always Allow". True for tools that change data or reach outside.
    var needsApproval: Bool { get }
    /// Runs the tool and returns text for the model (often JSON).
    func run(_ arguments: [String: JSONValue]) async throws -> String
    /// Runs the tool, also returning files it made, such as generated
    /// images. Defaults to `run`.
    func perform(_ arguments: [String: JSONValue]) async throws -> ToolOutput
}

extension ChatTool {
    func perform(_ arguments: [String: JSONValue]) async throws -> ToolOutput {
        ToolOutput(text: try await run(arguments))
    }
}

/// A tool's result: text for the model and files shown with the reply.
struct ToolOutput {
    var text: String
    var attachments: [ChatAttachment] = []
}

/// Tools the person switches on and off together, per chat.
enum ToolGroup: Hashable, Sendable {
    case webSearch
    case calendar
    case location
    case health
    case clipboard
    case askUser
    case imageGeneration
    case memory
    case skills
    case workspace
    case mcp(UUID)

    /// Stable text form, stored with conversations and assistants.
    var rawValue: String {
        switch self {
        case .webSearch: "webSearch"
        case .calendar: "calendar"
        case .location: "location"
        case .health: "health"
        case .clipboard: "clipboard"
        case .askUser: "askUser"
        case .imageGeneration: "imageGeneration"
        case .memory: "memory"
        case .skills: "skills"
        case .workspace: "workspace"
        case let .mcp(id): "mcp:\(id.uuidString)"
        }
    }

    init?(rawValue: String) {
        switch rawValue {
        case "webSearch": self = .webSearch
        case "calendar": self = .calendar
        case "location": self = .location
        case "health": self = .health
        case "clipboard": self = .clipboard
        case "askUser": self = .askUser
        case "imageGeneration": self = .imageGeneration
        case "memory": self = .memory
        case "skills": self = .skills
        case "workspace": self = .workspace
        default:
            guard rawValue.hasPrefix("mcp:"), let id = UUID(uuidString: String(rawValue.dropFirst(4))) else { return nil }
            self = .mcp(id)
        }
    }

    /// Groups built into the app, in menu order.
    static let builtIn: [ToolGroup] = [.webSearch, .imageGeneration, .askUser, .calendar, .location, .health, .clipboard, .memory, .skills, .workspace]

    static func decodeSet(_ text: String) -> Set<ToolGroup> {
        Set(text.split(separator: ",").compactMap { ToolGroup(rawValue: String($0)) })
    }

    static func encodeSet(_ groups: Set<ToolGroup>) -> String {
        groups.map(\.rawValue).sorted().joined(separator: ",")
    }
}

/// One tool call of a reply and what became of it, stored on the message.
nonisolated struct ToolCallRecord: Codable, Hashable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable {
        case awaitingApproval
        case awaitingAnswer
        case running
        case succeeded
        case failed
        case denied
    }

    var call: ToolCall
    var status: Status
    /// The text returned to the model: the tool's output or an error.
    var result: String = ""

    var id: String { call.id }

    var isFinished: Bool { [.succeeded, .failed, .denied].contains(status) }

    static func decodeList(_ json: String) -> [ToolCallRecord] {
        guard !json.isEmpty, let list = try? JSONDecoder().decode([ToolCallRecord].self, from: Data(json.utf8)) else { return [] }
        return list
    }

    static func encodeList(_ list: [ToolCallRecord]) -> String {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What the person decided about a tool call.
enum ToolApproval: Sendable {
    case allow
    case alwaysAllow
    case deny
}

/// Errors tools report back to the model as text.
struct ToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension [String: JSONValue] {
    /// A required string argument.
    func string(_ key: String) throws -> String {
        guard let value = self[key]?.stringValue, !value.isEmpty else {
            throw ToolError("Missing required argument \"\(key)\".")
        }
        return value
    }

    func optionalString(_ key: String) -> String? {
        self[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    func int(_ key: String) -> Int? {
        self[key]?.intValue ?? self[key]?.stringValue.flatMap { Int($0) }
    }

    func double(_ key: String) -> Double? {
        self[key]?.doubleValue ?? self[key]?.stringValue.flatMap { Double($0) }
    }

    func bool(_ key: String) -> Bool? {
        self[key]?.boolValue
    }
}

/// Encodes a tool result as compact JSON text.
func toolJSON(_ value: JSONValue) -> String { value.jsonString }
