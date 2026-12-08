import Foundation

/// Where a provider lives and how to authenticate with it.
public struct ProviderEndpoint: Sendable, Equatable {
    public var baseURL: URL
    /// Empty for servers that need no key, such as many local ones.
    public var apiKey: String
    /// Extra headers sent with every request; they override the adapter's own.
    public var headers: [String: String]
    /// Merged into every chat request body; `null` values remove keys.
    public var extraBody: [String: JSONValue]

    public init(baseURL: URL, apiKey: String, headers: [String: String] = [:], extraBody: [String: JSONValue] = [:]) {
        self.baseURL = baseURL
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.headers = headers
        self.extraBody = extraBody
    }

    /// Parses a base URL as a person typed or pasted it.
    ///
    /// Accepts http and https, trims whitespace and trailing slashes, and drops
    /// a pasted endpoint suffix such as `/chat/completions` or `/models`.
    public static func baseURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/chat/completions", "/responses", "/messages", "/models"] where text.lowercased().hasSuffix(suffix) {
            text.removeLast(suffix.count)
            break
        }
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    /// A POST request with a JSON body, the person's extra body merged in and
    /// their headers applied last.
    func jsonRequest(path: String, body: JSONValue, query: [URLQueryItem] = [], timeout: TimeInterval = 300) throws -> URLRequest {
        var request = URLRequest(url: url(path: path, query: query))
        request.httpMethod = "POST"
        // Reasoning models can think for minutes before the first token.
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let merged = extraBody.isEmpty ? body : body.merging(.object(extraBody))
        request.httpBody = Data(merged.jsonString.utf8)
        return request
    }

    func getRequest(path: String, query: [URLQueryItem] = []) -> URLRequest {
        var request = URLRequest(url: url(path: path, query: query))
        request.timeoutInterval = 30
        return request
    }

    /// Applies the person's custom headers, which win over the adapter's.
    func applyCustomHeaders(to request: inout URLRequest) {
        for (name, value) in headers where !name.trimmingCharacters(in: .whitespaces).isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }
    }

    private func url(path: String, query: [URLQueryItem]) -> URL {
        var url = baseURL.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        return url
    }
}
