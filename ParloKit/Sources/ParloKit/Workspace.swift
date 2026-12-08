import Foundation

/// Files a model can read and change, all inside one folder. Paths are
/// relative to that folder; a path that would lead outside it is refused.
public struct WorkspaceFileSystem: Sendable {
    public let root: URL

    /// Longest text file `read` returns whole, in bytes.
    public static let readLimit = 2_000_000
    /// Most files `glob` and `grep` look at.
    static let fileLimit = 5_000

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    // MARK: - Paths

    /// The file a workspace path names. A leading `/` means the workspace
    /// folder, not the device's root.
    public func url(for path: String) throws -> URL {
        var components: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                guard !components.isEmpty else { throw WorkspaceError.outside(path) }
                components.removeLast()
            default: components.append(String(part))
            }
        }
        let url = components.reduce(root) { $0.appendingPathComponent($1) }
        // A link inside the workspace must not lead out of it.
        let resolvedRoot = Self.canonicalPath(root)
        let resolved = Self.canonicalPath(url)
        guard resolved == resolvedRoot || resolved.hasPrefix(resolvedRoot + "/") else { throw WorkspaceError.outside(path) }
        return url
    }

    /// The path with every link resolved, also for files that don't exist
    /// yet: the deepest existing folder is resolved and the rest appended.
    static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let base = realpath(existing.path, &buffer) != nil
            ? String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            : existing.path
        return rest.reduce(base) { $0 == "/" ? "/" + $1 : $0 + "/" + $1 }
    }

    /// The workspace path of a file inside the workspace.
    public func relativePath(of url: URL) -> String {
        let rootPath = Self.canonicalPath(root)
        let path = Self.canonicalPath(url)
        guard path.hasPrefix(rootPath) else { return url.lastPathComponent }
        return String(path.dropFirst(rootPath.count).drop { $0 == "/" })
    }

    // MARK: - Reading

    /// The entries of a folder, folders first, with a `/` after folder names.
    /// `depth` above 1 also lists what the subfolders hold, indented.
    public func list(_ path: String = "", depth: Int = 1) throws -> String {
        let url = try url(for: path)
        guard isDirectory(url) else { throw WorkspaceError.notFolder(path) }
        var lines: [String] = []
        try appendListing(of: url, depth: max(1, min(depth, 5)), indent: "", into: &lines)
        if lines.isEmpty { return "(empty folder)" }
        if lines.count > 500 { return lines.prefix(500).joined(separator: "\n") + "\n[\(lines.count - 500) more entries]" }
        return lines.joined(separator: "\n")
    }

    private func appendListing(of url: URL, depth: Int, indent: String, into lines: inout [String]) throws {
        let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
            .sorted { lhs, rhs in
                let (left, right) = (isDirectory(lhs), isDirectory(rhs))
                return left != right ? left : lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
        for entry in entries {
            guard lines.count <= 500 else { return }
            if isDirectory(entry) {
                lines.append("\(indent)\(entry.lastPathComponent)/")
                if depth > 1 { try appendListing(of: entry, depth: depth - 1, indent: indent + "  ", into: &lines) }
            } else {
                let size = (try? entry.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                lines.append("\(indent)\(entry.lastPathComponent) (\(Self.formatSize(size)))")
            }
        }
    }

    /// The text of a file, from line `offset` (1-based), at most `limit` lines.
    public func read(_ path: String, offset: Int = 1, limit: Int = 2_000) throws -> String {
        let text = try readText(path)
        let lines = text.components(separatedBy: "\n")
        let start = max(1, offset)
        guard start <= lines.count else {
            return text.isEmpty ? "(empty file)" : "The file has only \(Self.lineCount(lines.count))."
        }
        let end = min(lines.count, start - 1 + max(1, limit))
        let slice = lines[(start - 1)..<end].joined(separator: "\n")
        guard start > 1 || end < lines.count else { return slice.isEmpty ? "(empty file)" : slice }
        return slice + "\n[Lines \(start)–\(end) of \(lines.count). Pass offset to read more.]"
    }

    /// The whole text of a file.
    public func readText(_ path: String) throws -> String {
        let url = try url(for: path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw WorkspaceError.notFound(path) }
        guard !isDirectory(url) else { throw WorkspaceError.isFolder(path) }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.readLimit else { throw WorkspaceError.tooLarge(path) }
        guard let text = String(data: data, encoding: .utf8) else { throw WorkspaceError.notText(path) }
        return text
    }

    /// Workspace paths of files matching a glob pattern, sorted. `*` matches
    /// within a name, `**` across folders, `?` one character and `{a,b}`
    /// either word. A pattern without `/` matches file names in any folder.
    public func glob(_ pattern: String) throws -> [String] {
        let matcher = try GlobPattern(pattern)
        return allFiles().filter { matcher.matches($0) }.sorted()
    }

    /// Lines matching a regular expression, as `path:line: text`.
    public func grep(_ pattern: String, in path: String = "", include: String? = nil, ignoreCase: Bool = false, limit: Int = 200) throws -> String {
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: ignoreCase ? [.caseInsensitive] : [])
        } catch {
            throw WorkspaceError.invalidPattern(pattern)
        }
        let base = try url(for: path)
        let filter = try include.flatMap { $0.isEmpty ? nil : try GlobPattern($0) }
        let files: [String]
        if isDirectory(base) {
            let prefix = relativePath(of: base)
            files = allFiles(under: base).sorted().map { prefix.isEmpty ? $0 : prefix + "/" + $0 }
        } else {
            files = [relativePath(of: base)]
        }
        var results: [String] = []
        for file in files where filter?.matches(file) ?? true {
            guard let text = try? readText(file) else { continue }
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard regex.firstMatch(in: line, range: range) != nil else { continue }
                results.append("\(file):\(number + 1): \(line.prefix(300))")
                if results.count >= limit {
                    return results.joined(separator: "\n") + "\n[Stopped at \(limit) matches.]"
                }
            }
        }
        return results.isEmpty ? "No matches." : results.joined(separator: "\n")
    }

    // MARK: - Changing

    /// Writes a text file, creating it and its folders when needed.
    @discardableResult
    public func write(_ path: String, content: String) throws -> String {
        let url = try url(for: path)
        guard !url.path.isEmpty, url != root else { throw WorkspaceError.isFolder(path) }
        guard !isDirectory(url) else { throw WorkspaceError.isFolder(path) }
        let existed = FileManager.default.fileExists(atPath: url.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .atomic)
        return "\(existed ? "Replaced" : "Created") \(relativePath(of: url)) (\(Self.lineCount(content.components(separatedBy: "\n").count)))."
    }

    /// Replaces `oldText` with `newText` in a file. `oldText` must occur
    /// exactly once unless `replaceAll` is set.
    @discardableResult
    public func edit(_ path: String, replacing oldText: String, with newText: String, replaceAll: Bool = false) throws -> String {
        guard !oldText.isEmpty else { throw WorkspaceError.emptySearch }
        let text = try readText(path)
        let count = text.components(separatedBy: oldText).count - 1
        guard count > 0 else { throw WorkspaceError.textNotFound(path) }
        guard count == 1 || replaceAll else { throw WorkspaceError.ambiguous(path, count) }
        let updated: String
        if replaceAll {
            updated = text.replacingOccurrences(of: oldText, with: newText)
        } else {
            updated = text.replacingCharacters(in: text.range(of: oldText)!, with: newText)
        }
        try write(path, content: updated)
        return "Replaced \(count) occurrence\(count == 1 ? "" : "s") in \(path)."
    }

    @discardableResult
    public func makeDirectory(_ path: String) throws -> String {
        let url = try url(for: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return "Created folder \(relativePath(of: url))."
    }

    @discardableResult
    public func move(_ source: String, to destination: String) throws -> String {
        let from = try url(for: source)
        let to = try url(for: destination)
        guard from != root else { throw WorkspaceError.outside(source) }
        guard FileManager.default.fileExists(atPath: from.path) else { throw WorkspaceError.notFound(source) }
        guard !FileManager.default.fileExists(atPath: to.path) else { throw WorkspaceError.exists(destination) }
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: from, to: to)
        return "Moved \(relativePath(of: from)) to \(relativePath(of: to))."
    }

    @discardableResult
    public func delete(_ path: String) throws -> String {
        let url = try url(for: path)
        guard Self.canonicalPath(url) != Self.canonicalPath(root) else { throw WorkspaceError.outside(path) }
        guard FileManager.default.fileExists(atPath: url.path) else { throw WorkspaceError.notFound(path) }
        try FileManager.default.removeItem(at: url)
        return "Deleted \(path)."
    }

    // MARK: - Helpers

    public func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Workspace paths of every file under `folder`, relative to it.
    public func allFiles(under folder: URL? = nil) -> [String] {
        let base = folder ?? root
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        let basePath = Self.canonicalPath(base)
        var files: [String] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = Self.canonicalPath(url)
            guard path.hasPrefix(basePath + "/") else { continue }
            files.append(String(path.dropFirst(basePath.count + 1)))
            if files.count >= Self.fileLimit { break }
        }
        return files
    }

    static func lineCount(_ count: Int) -> String {
        count == 1 ? "1 line" : "\(count) lines"
    }

    static func formatSize(_ bytes: Int) -> String {
        if bytes < 1_024 { return "\(bytes) B" }
        if bytes < 1_048_576 { return String(format: "%.1f KB", Double(bytes) / 1_024) }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}

public enum WorkspaceError: LocalizedError, Equatable {
    case outside(String)
    case notFound(String)
    case notFolder(String)
    case isFolder(String)
    case notText(String)
    case tooLarge(String)
    case exists(String)
    case textNotFound(String)
    case ambiguous(String, Int)
    case emptySearch
    case invalidPattern(String)

    public var errorDescription: String? {
        switch self {
        case let .outside(path): "“\(path)” is outside the workspace."
        case let .notFound(path): "“\(path)” doesn’t exist."
        case let .notFolder(path): "“\(path)” is not a folder."
        case let .isFolder(path): "“\(path)” is a folder."
        case let .notText(path): "“\(path)” is not a UTF-8 text file."
        case let .tooLarge(path): "“\(path)” is larger than 2 MB."
        case let .exists(path): "“\(path)” already exists."
        case let .textNotFound(path): "The text to replace was not found in “\(path)”. Read the file and copy the text exactly."
        case let .ambiguous(path, count): "The text to replace occurs \(count) times in “\(path)”. Include more surrounding text, or set replace_all."
        case .emptySearch: "The text to replace is empty."
        case let .invalidPattern(pattern): "“\(pattern)” is not a valid pattern."
        }
    }
}

/// A shell-style file pattern.
public struct GlobPattern: Sendable {
    let regex: NSRegularExpression
    /// Patterns without a folder match a file's name in any folder.
    let matchesNamesOnly: Bool

    public init(_ pattern: String) throws {
        var pattern = pattern
        while pattern.hasPrefix("./") { pattern.removeFirst(2) }
        if pattern.hasPrefix("/") { pattern.removeFirst() }
        matchesNamesOnly = !pattern.contains("/")
        var expression = "^"
        var characters = Array(pattern)[...]
        var braceDepth = 0
        while let character = characters.popFirst() {
            switch character {
            case "*":
                if characters.first == "*" {
                    characters.removeFirst()
                    if characters.first == "/" {
                        characters.removeFirst()
                        expression += "(?:.*/)?"
                    } else {
                        expression += ".*"
                    }
                } else {
                    expression += "[^/]*"
                }
            case "?": expression += "[^/]"
            case "{":
                braceDepth += 1
                expression += "(?:"
            case "}" where braceDepth > 0:
                braceDepth -= 1
                expression += ")"
            case "," where braceDepth > 0: expression += "|"
            default: expression += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        expression += "$"
        do {
            regex = try NSRegularExpression(pattern: expression)
        } catch {
            throw WorkspaceError.invalidPattern(pattern)
        }
    }

    public func matches(_ path: String) -> Bool {
        let subject = matchesNamesOnly ? String(path.split(separator: "/").last ?? "") : path
        return regex.firstMatch(in: subject, range: NSRange(subject.startIndex..., in: subject)) != nil
    }
}
