import Foundation
import ParloKit
import SwiftData

/// A remote Model Context Protocol server whose tools chats can use.
@Model
final class MCPServer {
    @Attribute(.unique) var id: UUID
    var name: String
    var urlString: String
    /// `MCPTransport` raw value.
    var transportRaw: String
    var isEnabled: Bool = true
    /// Ask before each tool call unless the person chose "Always Allow".
    var asksBeforeRunning: Bool = true
    /// The server's tools as last listed: JSON of `[MCPTool]`.
    var toolsJSON: String = ""
    var createdAt: Date

    init(id: UUID = UUID(), name: String, urlString: String, transport: MCPTransport = .streamableHTTP, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.transportRaw = transport.rawValue
        self.createdAt = createdAt
    }

    var transport: MCPTransport {
        get { MCPTransport(rawValue: transportRaw) ?? .streamableHTTP }
        set { transportRaw = newValue.rawValue }
    }

    var tools: [MCPTool] {
        get {
            guard !toolsJSON.isEmpty, let tools = try? JSONDecoder().decode([MCPTool].self, from: Data(toolsJSON.utf8)) else { return [] }
            return tools
        }
        set {
            toolsJSON = (try? JSONEncoder().encode(newValue)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }
    }

    /// Headers often carry tokens, so they are kept in the Keychain.
    var headersAccount: String { "mcp.\(id.uuidString).headers" }

    func headers() -> [HeaderField] {
        HeaderField.decodeList(((try? KeychainStore.value(for: headersAccount)) ?? nil) ?? "")
    }

    func setHeaders(_ fields: [HeaderField]) throws {
        let kept = fields.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        if kept.isEmpty {
            try KeychainStore.removeValue(for: headersAccount)
        } else {
            try KeychainStore.setValue(HeaderField.encodeList(kept), for: headersAccount)
        }
    }

    func removeSecrets() {
        try? KeychainStore.removeValue(for: headersAccount)
    }

    var config: MCPServerConfig? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased())
        else { return nil }
        var headers: [String: String] = [:]
        for field in self.headers() {
            headers[field.name.trimmingCharacters(in: .whitespaces)] = field.value
        }
        return MCPServerConfig(url: url, transport: transport, headers: headers)
    }
}

/// Keeps one connection per MCP server and remembers what failed, for Settings.
@Observable
final class MCPConnections {
    static let shared = MCPConnections()

    enum Status: Equatable {
        case connecting
        case connected(toolCount: Int)
        case failed(String)
    }

    private(set) var status: [UUID: Status] = [:]
    @ObservationIgnored private var clients: [UUID: (config: MCPServerConfig, client: MCPClient)] = [:]

    private func client(for id: UUID, config: MCPServerConfig) -> MCPClient {
        if let existing = clients[id], existing.config == config { return existing.client }
        if let old = clients[id]?.client { Task { await old.close() } }
        let client = MCPClient(config: config)
        clients[id] = (config, client)
        return client
    }

    /// Lists the server's tools again and stores them on the server.
    @discardableResult
    func refreshTools(of server: MCPServer) async throws -> [MCPTool] {
        guard let config = server.config else {
            let message = String(localized: "The server URL is not valid.")
            status[server.id] = .failed(message)
            throw ToolError(message)
        }
        let id = server.id
        status[id] = .connecting
        do {
            let tools = try await client(for: id, config: config).listTools()
            server.tools = tools
            status[id] = .connected(toolCount: tools.count)
            return tools
        } catch {
            // A dropped session is worth one fresh connection.
            disconnect(id)
            status[id] = .failed(error.localizedDescription)
            throw error
        }
    }

    func call(_ toolName: String, arguments: JSONValue, serverID: UUID, config: MCPServerConfig) async throws -> MCPToolResult {
        do {
            return try await client(for: serverID, config: config).callTool(name: toolName, arguments: arguments)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            disconnect(serverID)
            return try await client(for: serverID, config: config).callTool(name: toolName, arguments: arguments)
        }
    }

    func disconnect(_ id: UUID) {
        if let client = clients.removeValue(forKey: id)?.client {
            Task { await client.close() }
        }
        status[id] = nil
    }
}

/// One MCP tool offered to the model.
struct MCPToolAdapter: ChatTool {
    let serverID: UUID
    let serverName: String
    let config: MCPServerConfig
    let tool: MCPTool
    /// The name the model sees; unique across servers and valid for every API.
    let exposedName: String
    let needsApproval: Bool

    var definition: ToolDefinition {
        let description = tool.description.isEmpty ? "A tool from \(serverName)." : tool.description
        return ToolDefinition(name: exposedName, description: description, parameters: tool.inputSchema)
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let result = try await MCPConnections.shared.call(tool.name, arguments: .object(arguments), serverID: serverID, config: config)
        if result.isError { throw ToolError(result.text.isEmpty ? "The tool reported an error." : result.text) }
        return result.text.isEmpty ? "Done." : result.text
    }
}
