import Foundation
import ParloKit
import SwiftData

/// The tools offered for one reply, by the name the model calls them.
struct Toolbox {
    private(set) var tools: [String: any ChatTool] = [:]

    var isEmpty: Bool { tools.isEmpty }

    var definitions: [ToolDefinition] {
        tools.values.map(\.definition).sorted { $0.name < $1.name }
    }

    mutating func add(_ tool: any ChatTool) {
        tools[tool.definition.name] = tool
    }

    func tool(named name: String) -> (any ChatTool)? {
        tools[name]
    }
}

enum ToolCatalog {
    /// The built-in tools of a group; MCP groups are resolved from their server.
    static func builtInTools(in group: ToolGroup, context: ModelContext? = nil) -> [any ChatTool] {
        switch group {
        case .webSearch: [WebSearchTool(), ReadURLTool()]
        case .askUser: [AskUserTool()]
        case .imageGeneration: [GenerateImageTool(context: context)]
        case .calendar: [ListCalendarEventsTool(), CreateCalendarEventTool(), ListRemindersTool(), CreateReminderTool()]
        case .location: [CurrentLocationTool(), WeatherTool()]
        case .health: [HealthSummaryTool()]
        case .clipboard: [ReadClipboardTool(), WriteClipboardTool()]
        case .memory: [SaveMemoryTool(context: context), UpdateMemoryTool(context: context), DeleteMemoryTool(context: context)]
        case .skills: [UseSkillTool(), ReadSkillFileTool()]
        case .workspace: [
                ListFilesTool(), ReadFileTool(), WriteFileTool(), EditFileTool(), FindFilesTool(), SearchFilesTool(),
                MoveFileTool(), DeleteFileTool(), RunJavaScriptTool(),
            ] + (RemoteShell.isConfigured ? [RunRemoteCommandTool()] : [])
        case .mcp: []
        }
    }

    /// Built-in groups that have tools, in menu order.
    static var availableBuiltInGroups: [ToolGroup] {
        ToolGroup.builtIn.filter { !builtInTools(in: $0).isEmpty }
    }

    /// The groups switched on for a chat, keeping only MCP servers that still
    /// exist and are enabled.
    static func enabledGroups(for conversation: Conversation, assistant: Assistant, servers: [MCPServer]) -> Set<ToolGroup> {
        let groups = ToolGroup.decodeSet(conversation.toolGroupsRaw ?? assistant.toolGroupsRaw)
        let liveServers = Set(servers.filter(\.isEnabled).map(\.id))
        return groups.filter { group in
            if case let .mcp(id) = group { return liveServers.contains(id) }
            return true
        }
    }

    /// Collects the tools of `groups`. MCP tools come from the list saved with
    /// each server; a server never listed is asked now.
    static func toolbox(for groups: Set<ToolGroup>, in context: ModelContext) async -> Toolbox {
        var toolbox = Toolbox()
        for group in ToolGroup.builtIn where groups.contains(group) {
            for tool in builtInTools(in: group, context: context) { toolbox.add(tool) }
        }

        let serverIDs = groups.compactMap { group -> UUID? in
            if case let .mcp(id) = group { return id }
            return nil
        }
        guard !serverIDs.isEmpty else { return toolbox }
        let servers = ((try? context.fetch(FetchDescriptor<MCPServer>(sortBy: [SortDescriptor(\.createdAt)]))) ?? [])
            .filter { $0.isEnabled && serverIDs.contains($0.id) }
        for server in servers {
            guard let config = server.config else { continue }
            var tools = server.tools
            if tools.isEmpty {
                tools = (try? await MCPConnections.shared.refreshTools(of: server)) ?? []
            }
            for tool in tools {
                var name = sanitizedName(tool.name)
                if toolbox.tool(named: name) != nil {
                    name = sanitizedName("\(server.name)_\(tool.name)")
                }
                toolbox.add(MCPToolAdapter(
                    serverID: server.id,
                    serverName: server.name,
                    config: config,
                    tool: tool,
                    exposedName: name,
                    needsApproval: server.asksBeforeRunning
                ))
            }
        }
        return toolbox
    }

    /// Tool names every provider accepts: letters, digits, `_` and `-`, at most 64.
    static func sanitizedName(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let cleaned = String(name.map { allowed.contains($0) ? $0 : "_" }.prefix(64))
        return cleaned.isEmpty ? "tool" : cleaned
    }
}

/// Tools the person chose to run without asking each time.
enum ToolPermissions {
    static let key = "alwaysAllowedTools"

    static var alwaysAllowed: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func isAlwaysAllowed(_ name: String) -> Bool {
        alwaysAllowed.contains(name)
    }

    static func allowAlways(_ name: String) {
        UserDefaults.standard.set(Array(alwaysAllowed.union([name])).sorted(), forKey: key)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

extension ToolGroup {
    var title: LocalizedStringResource {
        switch self {
        case .webSearch: "Web Search"
        case .askUser: "Ask Me Questions"
        case .imageGeneration: "Image Generation"
        case .calendar: "Calendar & Reminders"
        case .location: "Location & Weather"
        case .health: "Health"
        case .clipboard: "Clipboard"
        case .memory: "Memory"
        case .skills: "Skills"
        case .workspace: "Workspace"
        case .mcp: "MCP Server"
        }
    }

    var systemImage: String {
        switch self {
        case .webSearch: "globe"
        case .askUser: "questionmark.bubble"
        case .imageGeneration: "paintbrush"
        case .calendar: "calendar"
        case .location: "location"
        case .health: "heart"
        case .clipboard: "doc.on.clipboard"
        case .memory: "brain.head.profile"
        case .skills: "wand.and.stars"
        case .workspace: "folder"
        case .mcp: "server.rack"
        }
    }
}
