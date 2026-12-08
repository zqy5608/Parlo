import Foundation
import ParloKit
import SwiftData

// MARK: - Memory

struct SaveMemoryTool: ChatTool {
    let context: ModelContext?
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "save_memory",
            description: "Saves a lasting fact about the person for future chats, such as a preference or an ongoing project. One short sentence.",
            parameters: ToolSchema.object(["content": ToolSchema.string("The fact to remember, in the person's language.")], required: ["content"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard let context else { throw ToolError("Memory is not available.") }
        let content = try arguments.string("content")
        let changed = MemoryEntry.apply(MemoryChanges(added: [content]), in: context)
        return changed == 0 ? "This is already saved." : "Saved."
    }
}

struct UpdateMemoryTool: ChatTool {
    let context: ModelContext?
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "update_memory",
            description: "Replaces a saved memory with corrected text.",
            parameters: ToolSchema.object([
                "id": ToolSchema.string("The memory's ID, shown in brackets in your memory list."),
                "content": ToolSchema.string("The corrected memory."),
            ], required: ["id", "content"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard let context else { throw ToolError("Memory is not available.") }
        let id = try arguments.string("id").trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        guard MemoryEntry.all(in: context).contains(where: { $0.handle == id }) else { throw ToolError("There is no memory with ID \(id).") }
        MemoryEntry.apply(MemoryChanges(updated: [id: try arguments.string("content")]), in: context)
        return "Updated."
    }
}

struct DeleteMemoryTool: ChatTool {
    let context: ModelContext?
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "delete_memory",
            description: "Deletes a saved memory that is wrong or that the person asked you to forget.",
            parameters: ToolSchema.object(["id": ToolSchema.string("The memory's ID, shown in brackets in your memory list.")], required: ["id"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard let context else { throw ToolError("Memory is not available.") }
        let id = try arguments.string("id").trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        guard MemoryEntry.all(in: context).contains(where: { $0.handle == id }) else { throw ToolError("There is no memory with ID \(id).") }
        MemoryEntry.apply(MemoryChanges(deleted: [id]), in: context)
        return "Deleted."
    }
}

// MARK: - Skills

struct UseSkillTool: ChatTool {
    static let name = "use_skill"
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Loads a skill's instructions. Call it before a task the skill covers.",
            parameters: ToolSchema.object(["name": ToolSchema.string("The skill's name, as listed under Skills.")], required: ["name"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let name = try arguments.string("name")
        guard let skill = SkillStore.skill(named: name) else {
            let names = SkillStore.enabled().map(\.name).joined(separator: ", ")
            throw ToolError("There is no skill named \(name). Available skills: \(names.isEmpty ? "none" : names).")
        }
        var text = skill.document.body
        let files = skill.files
        if !files.isEmpty {
            text += "\n\n---\nFiles in this skill (read them with read_skill_file):\n" + files.prefix(200).map { "- \($0)" }.joined(separator: "\n")
        }
        return text
    }
}

struct ReadSkillFileTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "read_skill_file",
            description: "Reads a file that comes with a skill, such as a reference or template it mentions.",
            parameters: ToolSchema.object([
                "skill": ToolSchema.string("The skill's name."),
                "path": ToolSchema.string("The file's path inside the skill, as use_skill listed it."),
            ], required: ["skill", "path"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let name = try arguments.string("skill")
        guard let skill = SkillStore.skill(named: name) else { throw ToolError("There is no skill named \(name).") }
        return try WorkspaceFileSystem(root: skill.folder).read(try arguments.string("path"))
    }
}

// MARK: - Workspace

/// Workspace tools share the folder and run their file work off the main actor.
private protocol WorkspaceTool: ChatTool {}

extension WorkspaceTool {
    var workspace: WorkspaceFileSystem { Workspace.fileSystem }

    func off<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try body() }.value
    }
}

struct ListFilesTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "list_files",
            description: "Lists a folder of the workspace. Folders end in /.",
            parameters: ToolSchema.object([
                "path": ToolSchema.string("The folder, relative to the workspace. Empty for the top."),
                "depth": ToolSchema.integer("How many levels to list, 1 to 5. Default 1."),
            ])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let (path, depth, workspace) = (arguments.optionalString("path") ?? "", arguments.int("depth") ?? 1, workspace)
        return try await off { try workspace.list(path, depth: depth) }
    }
}

struct ReadFileTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "read_file",
            description: "Reads a text file of the workspace, up to 2000 lines at a time.",
            parameters: ToolSchema.object([
                "path": ToolSchema.string("The file, relative to the workspace."),
                "offset": ToolSchema.integer("The first line to read, counting from 1."),
                "limit": ToolSchema.integer("How many lines to read."),
            ], required: ["path"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let path = try arguments.string("path")
        let (offset, limit, workspace) = (arguments.int("offset") ?? 1, arguments.int("limit") ?? 2_000, workspace)
        return try await off { try workspace.read(path, offset: offset, limit: limit) }
    }
}

struct WriteFileTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "write_file",
            description: "Creates or replaces a text file in the workspace, with its folders. To change part of an existing file, use edit_file.",
            parameters: ToolSchema.object([
                "path": ToolSchema.string("The file, relative to the workspace."),
                "content": ToolSchema.string("The whole new content."),
            ], required: ["path", "content"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let path = try arguments.string("path")
        let content = arguments["content"]?.stringValue ?? ""
        let workspace = workspace
        return try await off { try workspace.write(path, content: content) }
    }
}

struct EditFileTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "edit_file",
            description: "Replaces exact text in a workspace file. old_text must match the file exactly, including spaces, and occur once unless replace_all is true.",
            parameters: ToolSchema.object([
                "path": ToolSchema.string("The file, relative to the workspace."),
                "old_text": ToolSchema.string("The text to replace."),
                "new_text": ToolSchema.string("The replacement."),
                "replace_all": ToolSchema.boolean("Replace every occurrence. Default false."),
            ], required: ["path", "old_text", "new_text"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let path = try arguments.string("path")
        let oldText = arguments["old_text"]?.stringValue ?? ""
        let newText = arguments["new_text"]?.stringValue ?? ""
        let (replaceAll, workspace) = (arguments.bool("replace_all") ?? false, workspace)
        return try await off { try workspace.edit(path, replacing: oldText, with: newText, replaceAll: replaceAll) }
    }
}

struct FindFilesTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "find_files",
            description: "Finds workspace files by a glob pattern, such as **/*.md or src/*.{js,ts}. A pattern without / matches file names in any folder.",
            parameters: ToolSchema.object(["pattern": ToolSchema.string("The glob pattern.")], required: ["pattern"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let pattern = try arguments.string("pattern")
        let workspace = workspace
        let files = try await off { try workspace.glob(pattern) }
        guard !files.isEmpty else { return "No files match." }
        return files.prefix(500).joined(separator: "\n") + (files.count > 500 ? "\n[\(files.count - 500) more]" : "")
    }
}

struct SearchFilesTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "search_files",
            description: "Searches the text of workspace files with a regular expression and returns matching lines as path:line: text.",
            parameters: ToolSchema.object([
                "pattern": ToolSchema.string("The regular expression."),
                "path": ToolSchema.string("A folder or file to search. Empty for the whole workspace."),
                "include": ToolSchema.string("Only search files matching this glob, such as *.py."),
                "ignore_case": ToolSchema.boolean("Match regardless of case. Default false."),
            ], required: ["pattern"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let pattern = try arguments.string("pattern")
        let (path, include, ignoreCase) = (arguments.optionalString("path") ?? "", arguments.optionalString("include"), arguments.bool("ignore_case") ?? false)
        let workspace = workspace
        return try await off { try workspace.grep(pattern, in: path, include: include, ignoreCase: ignoreCase) }
    }
}

struct MoveFileTool: WorkspaceTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "move_file",
            description: "Moves or renames a workspace file or folder. Fails if the destination exists.",
            parameters: ToolSchema.object([
                "from": ToolSchema.string("The current path."),
                "to": ToolSchema.string("The new path."),
            ], required: ["from", "to"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let (from, to, workspace) = (try arguments.string("from"), try arguments.string("to"), workspace)
        return try await off { try workspace.move(from, to: to) }
    }
}

struct DeleteFileTool: WorkspaceTool {
    let needsApproval = true

    var definition: ToolDefinition {
        ToolDefinition(
            name: "delete_file",
            description: "Deletes a workspace file or folder with everything in it.",
            parameters: ToolSchema.object(["path": ToolSchema.string("The file or folder, relative to the workspace.")], required: ["path"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let (path, workspace) = (try arguments.string("path"), workspace)
        return try await off { try workspace.delete(path) }
    }
}

struct RunJavaScriptTool: WorkspaceTool {
    static let name = "run_javascript"
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: """
                Runs JavaScript (ES2023) on the device and returns what it printed with console.log and the value of the last expression; \
                a returned promise is awaited. Use it for calculations, data processing and checking code. \
                There is no network, DOM, Node or require. Workspace files are available through \
                workspace.readFile(path) → string, workspace.writeFile(path, text) and workspace.listFiles(folder) → names. \
                Scripts stop after 15 seconds.
                """,
            parameters: ToolSchema.object(["code": ToolSchema.string("The JavaScript to run.")], required: ["code"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let code = try arguments.string("code")
        return try await JavaScriptRunner.run(code, workspace: workspace).summary
    }
}
