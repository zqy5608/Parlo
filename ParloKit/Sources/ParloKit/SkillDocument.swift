import Foundation

/// A `SKILL.md` file: YAML front matter with the skill's name and
/// description, then the instructions the model reads when it uses the skill.
public struct SkillDocument: Sendable, Hashable {
    public var name: String
    public var description: String
    public var body: String

    public init(name: String, description: String, body: String) {
        self.name = name
        self.description = description
        self.body = body
    }

    /// Reads a `SKILL.md`. Without front matter, the first heading names the
    /// skill and the first paragraph describes it.
    public static func parse(_ text: String) -> SkillDocument {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.components(separatedBy: "\n")
        var fields: [String: String] = [:]
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            fields = frontMatter(Array(lines[1..<end]))
            lines.removeSubrange(0...end)
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var name = fields["name"] ?? ""
        var description = fields["description"] ?? ""
        if name.isEmpty, let heading = body.components(separatedBy: "\n").first(where: { $0.hasPrefix("# ") }) {
            name = String(heading.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        if description.isEmpty {
            description = body.components(separatedBy: "\n\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
            description = String(description.replacingOccurrences(of: "\n", with: " ").prefix(300))
        }
        return SkillDocument(name: name, description: description, body: body)
    }

    /// The document as a `SKILL.md` file.
    public var fileText: String {
        "---\nname: \(Self.yamlScalar(name))\ndescription: \(Self.yamlScalar(description))\n---\n\n\(body)\n"
    }

    /// A folder name made from the skill's name: lowercase words joined by hyphens.
    public static func folderName(for name: String) -> String {
        let words = name.lowercased().split { !($0.isLetter || $0.isNumber) }
        let joined = words.joined(separator: "-")
        return joined.isEmpty ? "skill" : String(joined.prefix(64))
    }

    /// Keys and values of simple YAML: `key: value`, quoted values, and
    /// `|` or `>` blocks of indented lines.
    static func frontMatter(_ lines: [String]) -> [String: String] {
        var fields: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("|") || value.hasPrefix(">") {
                let folds = value.hasPrefix(">")
                var block: [String] = []
                while index < lines.count, lines[index].hasPrefix(" ") || lines[index].hasPrefix("\t") || lines[index].isEmpty {
                    block.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                value = block.joined(separator: folds ? " " : "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            } else if value.count >= 2, let first = value.first, let last = value.last, (first == "\"" && last == "\"") || (first == "'" && last == "'") {
                value = String(value.dropFirst().dropLast())
                if first == "\"" {
                    value = value.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
                } else {
                    value = value.replacingOccurrences(of: "''", with: "'")
                }
            }
            fields[key] = value
        }
        return fields
    }

    static func yamlScalar(_ value: String) -> String {
        let flat = value.replacingOccurrences(of: "\n", with: " ")
        let needsQuotes = flat.contains(":") || flat.contains("#") || flat.hasPrefix("\"") || flat.hasPrefix("'")
            || flat.hasPrefix("-") || flat.hasPrefix("[") || flat.hasPrefix("{") || flat != flat.trimmingCharacters(in: .whitespaces)
        guard needsQuotes else { return flat }
        return "\"" + flat.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// What the model sees of the skills it may use.
public enum SkillPrompts {
    public static func systemSection(_ skills: [(name: String, description: String)]) -> String? {
        guard !skills.isEmpty else { return nil }
        let list = skills.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
        return """
            ## Skills
            Skills are instructions for particular kinds of tasks. When a task matches a skill below, \
            call use_skill with its name before you start, then follow what it says.

            \(list)
            """
    }
}
