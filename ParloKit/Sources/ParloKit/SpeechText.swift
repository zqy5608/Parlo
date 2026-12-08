import Foundation

/// Turns a Markdown reply into text worth reading aloud.
public enum SpeechText {
    /// Drops code blocks, images, tables' rules and Markdown markers, and
    /// keeps link and emphasis text.
    public static func plain(fromMarkdown markdown: String) -> String {
        var lines: [String] = []
        var inFence = false
        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            // Table rules like |---|:--:| carry nothing to say.
            if trimmed.hasPrefix("|"), trimmed.allSatisfy({ "|-: ".contains($0) }) { continue }
            if trimmed.allSatisfy({ "-*_ ".contains($0) }), trimmed.count >= 3 { continue }
            var line = trimmed
            line = line.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^>\s?"#, with: "", options: .regularExpression)
            line = line.replacingOccurrences(of: #"^([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#, with: "", options: .regularExpression)
            line = inline(line)
            if line.hasPrefix("|") || line.hasSuffix("|") {
                line = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            lines.append(line)
        }
        return lines
            .joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inline(_ text: String) -> String {
        var line = text
        let replacements: [(String, String)] = [
            (#"!\[[^\]]*\]\([^)]*\)"#, ""),                // images
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),             // links keep their text
            (#"<[^>]+>"#, ""),                             // HTML tags
            (#"\$\$?([^$]+)\$\$?"#, "$1"),                 // inline math keeps its source
            (#"`([^`]*)`"#, "$1"),                         // inline code
            (#"(\*\*|__)(.+?)\1"#, "$2"),                  // bold
            (#"(?<![\w*])[*_](?!\s)(.+?)(?<!\s)[*_](?![\w*])"#, "$1"), // italics
            (#"~~(.+?)~~"#, "$1"),                         // strikethrough
        ]
        for (pattern, template) in replacements {
            line = line.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return line
    }
}
