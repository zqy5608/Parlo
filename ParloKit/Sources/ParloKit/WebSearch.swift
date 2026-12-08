import Foundation

/// The web search services Parlo can query.
public enum WebSearchService: String, Codable, Sendable, CaseIterable {
    case tavily
    case brave
    case exa
    case searxng

    public var needsAPIKey: Bool { self != .searxng }
    /// SearXNG is self-hosted, so it needs the address of an instance.
    public var needsBaseURL: Bool { self == .searxng }

    public var displayName: String {
        switch self {
        case .tavily: "Tavily"
        case .brave: "Brave Search"
        case .exa: "Exa"
        case .searxng: "SearXNG"
        }
    }
}

public struct WebSearchResult: Codable, Sendable, Hashable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

public struct WebSearchClient: Sendable {
    public let service: WebSearchService
    private let apiKey: String
    private let baseURL: URL?
    private let session: URLSession

    static let snippetLimit = 600

    public init(service: WebSearchService, apiKey: String, baseURL: URL?, session: URLSession = .shared) {
        self.service = service
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = baseURL
        self.session = session
    }

    /// Up to `count` results for a query, best first.
    public func search(_ query: String, count: Int = 5) async throws -> [WebSearchResult] {
        let count = min(max(count, 1), 20)
        let (data, response) = try await session.data(for: request(for: query, count: count))
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.http(status: http.statusCode, message: Self.errorMessage(in: data))
        }
        return Array(try Self.results(from: data, service: service).prefix(count))
    }

    func request(for query: String, count: Int) throws -> URLRequest {
        if service.needsAPIKey, apiKey.isEmpty {
            throw ProviderError.unavailable("\(service.displayName) needs an API key.")
        }
        var request: URLRequest
        switch service {
        case .tavily:
            request = Self.jsonPost(to: "https://api.tavily.com/search", body: [
                "query": .string(query),
                "max_results": .number(Double(count)),
                "search_depth": "basic",
            ])
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        case .brave:
            let url = URL(string: "https://api.search.brave.com/res/v1/web/search?q=\(Self.queryEncoded(query))&count=\(count)")!
            request = URLRequest(url: url)
            request.setValue(apiKey, forHTTPHeaderField: "X-Subscription-Token")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        case .exa:
            request = Self.jsonPost(to: "https://api.exa.ai/search", body: [
                "query": .string(query),
                "numResults": .number(Double(count)),
                "contents": ["text": ["maxCharacters": 1000]],
            ])
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        case .searxng:
            guard let url = Self.searxngURL(baseURL, query: query) else {
                throw ProviderError.unavailable("SearXNG needs the address of an instance.")
            }
            request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        request.timeoutInterval = 30
        return request
    }

    static func results(from data: Data, service: WebSearchService) throws -> [WebSearchResult] {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ProviderError.invalidResponse }
        let items: [JSONValue]?
        let snippetKey: String
        switch service {
        case .tavily, .searxng:
            items = json["results"]?.arrayValue
            snippetKey = "content"
        case .brave:
            // Brave leaves out `web` entirely when nothing matched.
            items = json["web"] == nil ? [] : json["web"]?["results"]?.arrayValue
            snippetKey = "description"
        case .exa:
            items = json["results"]?.arrayValue
            snippetKey = "text"
        }
        guard let items else { throw ProviderError.invalidResponse }

        return items.compactMap { item in
            guard let url = item["url"]?.stringValue, !url.isEmpty else { return nil }
            var title = item["title"]?.stringValue ?? ""
            var snippet = item[snippetKey]?.stringValue ?? ""
            if service == .brave {
                // Brave marks matched words with <strong> and escapes entities.
                title = WebPageReader.inlineText(fromHTML: title)
                snippet = WebPageReader.inlineText(fromHTML: snippet)
            } else {
                title = WebPageReader.collapsingWhitespace(title)
                snippet = WebPageReader.collapsingWhitespace(snippet)
            }
            return WebSearchResult(
                title: title.isEmpty ? url : title,
                url: url,
                snippet: WebPageReader.truncated(snippet, limit: snippetLimit)
            )
        }
    }

    private static func jsonPost(to address: String, body: JSONValue) -> URLRequest {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.jsonString.utf8)
        return request
    }

    /// The instance's search endpoint, whether or not the address the person
    /// entered already ends in `/search`.
    static func searxngURL(_ baseURL: URL?, query: String) -> URL? {
        guard let baseURL,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.host?.isEmpty == false
        else { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if !path.lowercased().hasSuffix("/search") { path += "/search" }
        components.path = path
        components.percentEncodedQuery = "q=\(queryEncoded(query))&format=json"
        return components.url
    }

    /// Percent-encodes everything but unreserved ASCII, so `+` and `&` in a
    /// query survive; `URLComponents.queryItems` leaves `+` alone, which
    /// servers read as a space.
    static func queryEncoded(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// The message in an error body, including Brave's `{"error": {"detail"}}`
    /// and Tavily's `{"detail": {"error"}}` shapes.
    static func errorMessage(in data: Data) -> String? {
        if let json = try? JSONDecoder().decode(JSONValue.self, from: data),
           let message = json["error"]?["detail"]?.stringValue ?? json["detail"]?["error"]?.stringValue {
            return message
        }
        return ProviderError.message(in: data)
    }
}

/// Fetches a web page and reduces it to readable text.
public enum WebPageReader {
    public static func read(_ url: URL, session: URLSession = .shared, limit: Int = 20_000) async throws -> (title: String, text: String) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw URLError(.unsupportedURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.http(status: http.statusCode, message: nil)
        }
        // Servers that send no type often come through as octet-stream; the
        // content decides for those.
        var mimeType = http.mimeType?.lowercased() ?? ""
        if mimeType == "application/octet-stream" { mimeType = "" }
        guard isText(mimeType) else {
            throw ProviderError.unavailable("The page is not text (\(mimeType)).")
        }

        // Caps memory for links that turn out to be huge files.
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= 5_000_000 { break }
        }
        if mimeType.isEmpty, data.prefix(1_024).contains(0) {
            throw ProviderError.unavailable("The page is not text.")
        }
        let content = decode(data, charset: http.textEncodingName)

        var page: (title: String, text: String)
        if mimeType.contains("html") || (mimeType.isEmpty && looksLikeHTML(content)) {
            page = text(fromHTML: content)
        } else {
            page = ("", content.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if page.title.isEmpty {
            let name = url.lastPathComponent
            page.title = name.isEmpty || name == "/" ? (url.host() ?? url.absoluteString) : name
        }
        return (page.title, truncated(page.text, limit: limit))
    }

    /// Readable text of an HTML document: the `<title>`, and the body with
    /// scripts, styles and markup removed, one block element per line and a
    /// blank line between paragraphs.
    public static func text(fromHTML html: String) -> (title: String, text: String) {
        let bytes = Array(html.utf8)
        let lower = bytes.map(asciiLowercased)
        var title = ""
        if let open = find(Array("<title".utf8), in: lower, from: 0),
           let start = lower[open...].firstIndex(of: UInt8(ascii: ">")),
           let end = find(Array("</title".utf8), in: lower, from: start + 1) {
            title = collapsingWhitespace(String(decoding: decodingEntities(bytes[(start + 1)..<end]), as: UTF8.self))
        }

        var output: [UInt8] = []
        output.reserveCapacity(bytes.count / 2)
        var index = 0
        // Line breaks in the source are only formatting, except inside <pre>.
        var preDepth = 0
        while index < bytes.count {
            let byte = bytes[index]
            if preDepth == 0, byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\t") {
                output.append(UInt8(ascii: " "))
                index += 1
                continue
            }
            if byte == UInt8(ascii: "&") {
                let (decoded, length) = entity(in: bytes, at: index)
                output += decoded
                index += length
                continue
            }
            guard byte == UInt8(ascii: "<"), let tag = parseTag(bytes, lower: lower, at: index) else {
                output.append(byte)
                index += 1
                continue
            }
            index = tag.end
            if tag.name == "pre" { preDepth = max(0, preDepth + (tag.isClosing ? -1 : 1)) }
            if !tag.isClosing, !tag.isSelfClosing, hiddenElements.contains(tag.name),
               let close = find(Array("</\(tag.name)".utf8), in: lower, from: tag.end) {
                index = lower[close...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? bytes.count
            } else if !tag.isClosing, !tag.isSelfClosing, tag.name != "head", hiddenElements.contains(tag.name) {
                // An unclosed script or style hides the rest of the page; an
                // unclosed head does not, or nothing would be left.
                index = bytes.count
            } else if blockElements.contains(tag.name) || (!tag.isClosing && lineElements.contains(tag.name)) {
                output.append(UInt8(ascii: "\n"))
            } else if !tag.isClosing, tag.name == "td" || tag.name == "th" {
                output.append(UInt8(ascii: " "))
            }
        }
        return (title, collapsingWhitespace(String(decoding: output, as: UTF8.self), keepingLines: true))
    }

    // MARK: - Helpers

    /// Elements whose content is not body text. The title is returned on its
    /// own, and is listed for pages that never close their head.
    private static let hiddenElements: Set<String> = ["script", "style", "noscript", "svg", "head", "title", "template"]
    /// Elements that start and end on their own lines.
    private static let blockElements: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "header", "footer", "nav", "main",
        "aside", "ul", "ol", "dl", "table", "blockquote", "pre", "figure", "figcaption", "form", "hr", "address",
        "details", "summary", "fieldset",
    ]
    /// Elements that start a new line but run on into the next one.
    private static let lineElements: Set<String> = ["br", "li", "tr", "dt", "dd", "option"]

    private struct Tag {
        var name: String
        var isClosing: Bool
        var isSelfClosing: Bool
        /// The index just past the tag's `>`.
        var end: Int
    }

    /// Reads the tag starting at `start`, or returns nil when the `<` is
    /// ordinary text, as in `a < b`. Comments and doctypes come back as
    /// tags with an empty name.
    private static func parseTag(_ bytes: [UInt8], lower: [UInt8], at start: Int) -> Tag? {
        var index = start + 1
        guard index < bytes.count else { return nil }
        if lower[index...].starts(with: Array("!--".utf8)) {
            let end = find(Array("-->".utf8), in: lower, from: index + 3).map { $0 + 3 } ?? bytes.count
            return Tag(name: "", isClosing: false, isSelfClosing: true, end: end)
        }
        if bytes[index] == UInt8(ascii: "!") || bytes[index] == UInt8(ascii: "?") {
            let end = bytes[index...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? bytes.count
            return Tag(name: "", isClosing: false, isSelfClosing: true, end: end)
        }
        let isClosing = bytes[index] == UInt8(ascii: "/")
        if isClosing { index += 1 }
        let nameStart = index
        while index < bytes.count, isNameByte(lower[index]) { index += 1 }
        guard index > nameStart, isLetter(lower[nameStart]) else { return nil }
        let name = String(decoding: lower[nameStart..<index], as: UTF8.self)

        // Find the closing `>`, skipping any inside quoted attribute values.
        // A quote only opens a value right after `=`, so a stray apostrophe
        // cannot swallow the rest of the page.
        var quote: UInt8?
        var previous: UInt8 = 0
        while index < bytes.count {
            let byte = bytes[index]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: ">") {
                break
            } else if (byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'")) && previous == UInt8(ascii: "=") {
                quote = byte
            }
            if byte != UInt8(ascii: " ") { previous = byte }
            index += 1
        }
        let isSelfClosing = index > 0 && index < bytes.count && bytes[index - 1] == UInt8(ascii: "/")
        return Tag(name: name, isClosing: isClosing, isSelfClosing: isSelfClosing, end: min(index + 1, bytes.count))
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":")
    }

    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte + 32 : byte
    }

    private static func find(_ needle: [UInt8], in haystack: [UInt8], from start: Int) -> Int? {
        guard let first = needle.first, needle.count <= haystack.count else { return nil }
        var index = start
        while index <= haystack.count - needle.count {
            if haystack[index] == first, haystack[index..<(index + needle.count)].elementsEqual(needle) { return index }
            index += 1
        }
        return nil
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "emsp": " ",
        "thinsp": " ", "shy": "", "zwj": "", "zwnj": "", "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘",
        "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "laquo": "«", "raquo": "»",
        "middot": "·", "bull": "•", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±",
        "times": "×", "divide": "÷", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§",
        "para": "¶", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
    ]

    /// The bytes an entity starting at `start` stands for and its length, or
    /// the `&` alone when it does not start a known entity.
    private static func entity(in bytes: [UInt8], at start: Int) -> (bytes: [UInt8], length: Int) {
        let literal = ([UInt8(ascii: "&")], 1)
        let limit = min(bytes.count, start + 12)
        guard let semicolon = bytes[(start + 1)..<limit].firstIndex(of: UInt8(ascii: ";")), semicolon > start + 1 else {
            return literal
        }
        let name = String(decoding: bytes[(start + 1)..<semicolon], as: UTF8.self)
        let length = semicolon - start + 1
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16)
                : UInt32(digits, radix: 10)
            guard let value else { return literal }
            let scalar = value == 0 ? nil : Unicode.Scalar(value)
            return (Array(String(Character(scalar ?? "\u{FFFD}")).utf8), length)
        }
        guard let text = namedEntities[name] else { return literal }
        return (Array(text.utf8), length)
    }

    private static func decodingEntities(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        let bytes = Array(bytes)
        var output: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "&") {
                let (decoded, length) = entity(in: bytes, at: index)
                output += decoded
                index += length
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        return output
    }

    /// Plain text of an HTML fragment on one line, for search snippets.
    static func inlineText(fromHTML html: String) -> String {
        collapsingWhitespace(text(fromHTML: html).text)
    }

    /// Collapses runs of whitespace to single spaces. With `keepingLines`,
    /// line breaks survive, and runs of blank lines become one blank line.
    static func collapsingWhitespace(_ text: String, keepingLines: Bool = false) -> String {
        guard keepingLines else {
            return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var lines: [String] = []
        var pendingBlank = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if line.isEmpty {
                pendingBlank = !lines.isEmpty
            } else {
                if pendingBlank { lines.append("") }
                pendingBlank = false
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n")
    }

    static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return text.prefix(max(limit, 0)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func isText(_ mimeType: String) -> Bool {
        mimeType.isEmpty || mimeType.hasPrefix("text/")
            || ["json", "xml", "javascript"].contains { mimeType.contains($0) }
    }

    private static func looksLikeHTML(_ text: String) -> Bool {
        let start = text.prefix(1_000).lowercased()
        return start.contains("<html") || start.contains("<!doctype html")
    }

    /// Decodes a page in the charset its headers name, or failing that its
    /// `<meta charset>`, falling back to UTF-8.
    private static func decode(_ data: Data, charset: String?) -> String {
        if let name = charset ?? sniffedCharset(data) {
            let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return text
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func sniffedCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(2_048), as: UTF8.self).lowercased()
        guard let range = head.range(of: "charset=") else { return nil }
        let name = head[range.upperBound...]
            .drop { $0 == "\"" || $0 == "'" || $0 == " " }
            .prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return name.isEmpty ? nil : String(name)
    }
}
