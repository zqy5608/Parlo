import Foundation

/// One entry of a world book: background text added to the prompt when one
/// of its keywords comes up in the chat, or always when it is constant.
public struct LoreEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var title: String
    public var keywords: [String]
    public var content: String
    public var isEnabled: Bool
    /// Added to every request, whatever the chat says.
    public var isConstant: Bool
    public var isCaseSensitive: Bool

    public init(
        id: UUID = UUID(),
        title: String = "",
        keywords: [String] = [],
        content: String = "",
        isEnabled: Bool = true,
        isConstant: Bool = false,
        isCaseSensitive: Bool = false
    ) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.content = content
        self.isEnabled = isEnabled
        self.isConstant = isConstant
        self.isCaseSensitive = isCaseSensitive
    }

    /// Whether the entry applies to a chat whose recent messages are `text`.
    public func isTriggered(by text: String) -> Bool {
        guard isEnabled, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if isConstant { return true }
        return keywords.contains { LoreMatcher.text(text, contains: $0, caseSensitive: isCaseSensitive) }
    }

    public static func decodeList(_ json: String) -> [LoreEntry] {
        guard !json.isEmpty, let list = try? JSONDecoder().decode([LoreEntry].self, from: Data(json.utf8)) else { return [] }
        return list
    }

    public static func encodeList(_ list: [LoreEntry]) -> String {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Splits keywords typed as a comma-separated list.
    public static func keywords(fromList text: String) -> [String] {
        text.split { $0 == "," || $0 == "，" || $0 == "、" || $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

public enum LoreMatcher {
    /// Whether `keyword` occurs in `text`. Keywords made only of Latin letters
    /// and digits match whole words, so "cat" doesn't match "category";
    /// others, such as Chinese, match anywhere.
    public static func text(_ text: String, contains keyword: String, caseSensitive: Bool) -> Bool {
        let keyword = keyword.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return false }
        let options: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        let isWord = keyword.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == " ") }
        guard isWord else { return text.range(of: keyword, options: options) != nil }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: keyword, options: options, range: searchRange) {
            let before = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let after = found.upperBound == text.endIndex ? nil : text[found.upperBound]
            if !isWordCharacter(before), !isWordCharacter(after) { return true }
            searchRange = text.index(after: found.lowerBound)..<text.endIndex
        }
        return false
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }

    /// The entries of `entries` that the recent messages trigger, in order.
    public static func activeEntries(_ entries: [LoreEntry], recentMessages: [String]) -> [LoreEntry] {
        let text = recentMessages.joined(separator: "\n")
        return entries.filter { $0.isTriggered(by: text) }
    }

    /// The part of the system prompt holding the active entries.
    public static func systemSection(_ entries: [LoreEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        let body = entries.map { entry in
            let content = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
            return entry.title.isEmpty ? content : "### \(entry.title)\n\(content)"
        }.joined(separator: "\n\n")
        return "## Background\nUse this background information where it is relevant.\n\n" + body
    }
}

/// Reads world books shared as JSON: SillyTavern's format (`entries` keyed
/// by number, with `key`, `content`, `comment`, `constant`, `disable`) or a
/// plain list of entries.
public enum LoreImport {
    public static func entries(fromJSON text: String) -> (name: String?, entries: [LoreEntry])? {
        guard let value = try? JSONValue(parsing: text) else { return nil }
        let object = value.objectValue
        let rawEntries: [JSONValue]
        if let keyed = object?["entries"]?.objectValue {
            rawEntries = keyed.sorted { (Int($0.key) ?? 0, $0.key) < (Int($1.key) ?? 0, $1.key) }.map(\.value)
        } else if let list = object?["entries"]?.arrayValue ?? value.arrayValue {
            rawEntries = list
        } else {
            return nil
        }
        let entries = rawEntries.compactMap { raw -> LoreEntry? in
            guard let item = raw.objectValue, let content = item["content"]?.stringValue else { return nil }
            let keys = (item["key"] ?? item["keys"] ?? item["keywords"])?.arrayValue?.compactMap(\.stringValue)
                ?? (item["key"]?.stringValue).map(LoreEntry.keywords(fromList:)) ?? []
            return LoreEntry(
                title: item["comment"]?.stringValue ?? item["title"]?.stringValue ?? item["name"]?.stringValue ?? "",
                keywords: keys,
                content: content,
                isEnabled: !(item["disable"]?.boolValue ?? false) && (item["enabled"]?.boolValue ?? true),
                isConstant: item["constant"]?.boolValue ?? false,
                isCaseSensitive: item["caseSensitive"]?.boolValue ?? item["case_sensitive"]?.boolValue ?? false
            )
        }
        guard !entries.isEmpty else { return nil }
        return (object?["name"]?.stringValue, entries)
    }
}
