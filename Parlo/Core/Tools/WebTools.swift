import Foundation
import ParloKit

/// Which search service the web search tool uses. The key lives in the Keychain.
enum WebSearchSettings {
    static let serviceKey = "webSearchService"
    static let searxngURLKey = "searxngURL"

    static func keychainAccount(for service: WebSearchService) -> String {
        "websearch.\(service.rawValue)"
    }

    static var service: WebSearchService {
        UserDefaults.standard.string(forKey: serviceKey).flatMap(WebSearchService.init(rawValue:)) ?? .tavily
    }

    static func apiKey(for service: WebSearchService) -> String {
        ((try? KeychainStore.value(for: keychainAccount(for: service))) ?? nil) ?? ""
    }

    static func setAPIKey(_ key: String, for service: WebSearchService) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try KeychainStore.removeValue(for: keychainAccount(for: service))
        } else {
            try KeychainStore.setValue(trimmed, for: keychainAccount(for: service))
        }
    }

    static var searxngURL: URL? {
        let text = UserDefaults.standard.string(forKey: searxngURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let url = URL(string: text), url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    /// Whether searching can work with what is set up.
    static var isConfigured: Bool {
        let service = service
        if service.needsAPIKey, apiKey(for: service).isEmpty { return false }
        if service.needsBaseURL, searxngURL == nil { return false }
        return true
    }

    static func client() throws -> WebSearchClient {
        guard isConfigured else {
            throw ToolError("Web search is not set up. The person can choose a search service in Settings > Web Search.")
        }
        return WebSearchClient(service: service, apiKey: apiKey(for: service), baseURL: searxngURL)
    }
}

struct WebSearchTool: ChatTool {
    static let name = "web_search"
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Searches the web. Returns results with title, URL and snippet. Use it for recent events and facts you are unsure of, then cite the pages you used as markdown links.",
            parameters: ToolSchema.object([
                "query": ToolSchema.string("What to search for."),
                "count": ToolSchema.integer("Number of results, 1 to 10. Defaults to 5."),
            ], required: ["query"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        let query = try arguments.string("query")
        let count = min(max(arguments.int("count") ?? 5, 1), 10)
        let results = try await WebSearchSettings.client().search(query, count: count)
        guard !results.isEmpty else { return "No results." }
        return toolJSON(["results": .array(results.map { result in
            ["title": .string(result.title), "url": .string(result.url), "snippet": .string(result.snippet)]
        })])
    }

    /// The pages a finished search returned, for showing as sources.
    static func sources(in result: String) -> [WebSearchResult] {
        guard let items = (try? JSONValue(parsing: result))?["results"]?.arrayValue else { return [] }
        return items.compactMap { item in
            guard let url = item["url"]?.stringValue else { return nil }
            return WebSearchResult(title: item["title"]?.stringValue ?? url, url: url, snippet: item["snippet"]?.stringValue ?? "")
        }
    }
}

struct ReadURLTool: ChatTool {
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: "read_url",
            description: "Fetches a web page and returns its readable text.",
            parameters: ToolSchema.object(["url": ToolSchema.string("The page's http or https URL.")], required: ["url"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        guard let url = URL(string: try arguments.string("url")), ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw ToolError("Give a full http or https URL.")
        }
        let page = try await WebPageReader.read(url)
        return "Title: \(page.title)\nURL: \(url.absoluteString)\n\n\(page.text)"
    }
}

/// Lets the model ask the person something. The chat engine shows the
/// question and returns the answer instead of running anything.
struct AskUserTool: ChatTool {
    static let name = "ask_user"
    let needsApproval = false

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Asks the person a question and waits for their answer. Use it when you need a detail or a decision only they can give. Offer a few short options when the likely answers are known.",
            parameters: ToolSchema.object([
                "question": ToolSchema.string("The question to ask."),
                "options": ToolSchema.stringArray("Optional short answers to choose from. The person can also type their own."),
            ], required: ["question"])
        )
    }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        throw ToolError("ask_user is answered by the person.")
    }
}
