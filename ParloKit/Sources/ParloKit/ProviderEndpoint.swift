import Foundation

/// Where a provider lives and how to authenticate with it.
public struct ProviderEndpoint: Sendable, Equatable {
    public var baseURL: URL
    /// Empty for servers that need no key, such as many local ones.
    public var apiKey: String

    public init(baseURL: URL, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }

    /// Parses a base URL as a person typed or pasted it.
    ///
    /// Accepts http and https, trims whitespace and trailing slashes, and drops
    /// a pasted `/chat/completions` or `/models` suffix.
    public static func baseURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/chat/completions", "/models"] where text.lowercased().hasSuffix(suffix) {
            text.removeLast(suffix.count)
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }
}
