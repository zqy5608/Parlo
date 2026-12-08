/// Asks a model for a short conversation title and tidies its answer.
public enum TitleGeneration {
    public static func messages(userText: String, reply: String) -> [ChatMessage] {
        let prompt = """
            Write a short title for the conversation below. Use the same language as the user's message. \
            Keep it under 8 words, or under 15 characters for Chinese or Japanese. \
            Reply with the title only, without quotes or a final period.

            User: \(userText.prefix(1_000))

            Assistant: \(reply.prefix(1_000))
            """
        return [ChatMessage(role: .user, content: prompt)]
    }

    public static let maxLength = 60

    /// Strips reasoning tags, labels, quotes and trailing periods.
    public static func cleanTitle(_ raw: String) -> String {
        var text = Substring(raw)
        if let end = text.range(of: "</think>") {
            text = text[end.upperBound...]
        }
        var line = text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""

        for label in ["Title:", "title:", "标题：", "标题:"] where line.hasPrefix(label) {
            line = String(line.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
        }
        let decoration: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "「", "」", "《", "》", "*", "#", "`"]
        line = String(line.drop { decoration.contains($0) || $0 == " " })
        while let last = line.last, decoration.contains(last) || last == "." || last == "。" || last == " " {
            line.removeLast()
        }
        return String(line.prefix(maxLength))
    }
}
